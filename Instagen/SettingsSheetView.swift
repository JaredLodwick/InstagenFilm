//
//  SettingsSheetView.swift
//  InstagenFilm
//
//  Gutted for the fork (REMOVALS.md §5): the account, username,
//  Unlimited/BYOK, restore-purchases, test-mode and delete-account
//  sections all died with the backend. What remains is genuinely local:
//  the photo-library permission, the camera toggles the engine reads,
//  the developer toggles, and the screenshot-background picker (the
//  orchestrator's startSession reads that setting).
//

import SwiftUI
import PhotosUI
import Photos
import UIKit
import UniformTypeIdentifiers

// MARK: - Video Transferable for PhotosPicker

private struct VideoTransferable: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(received.file.lastPathComponent)
            try? FileManager.default.removeItem(at: tempURL)
            try FileManager.default.copyItem(at: received.file, to: tempURL)
            return VideoTransferable(url: tempURL)
        }
    }
}

// MARK: - Developer Settings Flag
// Set to false before deployment to hide debug toggles
private let showDeveloperSettings = true

// Tracks the settings sheet's vertical position so the parent can
// bind camera blur/opacity to the drag offset.
private struct SheetOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// Stroke parameters for settings section borders
private let settingsStrokeParams = PresetStyle.ultraLight.makeParameters()

/// Dark rounded background with liquid metal stroke for settings list groups
struct SettingsGroupBg: View {
    var body: some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color(white: 0.10))
                .overlay {
                    LiquidMetalRectStroke(
                        width: geo.size.width,
                        height: geo.size.height,
                        cornerRadius: 26,
                        parameters: settingsStrokeParams
                    )
                }
        }
    }
}

struct SettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    /// 0 = sheet fully presented, 1 = sheet fully dismissed.
    /// Updated continuously during drag so the parent can bind camera effects.
    var dismissProgress: Binding<CGFloat>

    @State private var presentedMinY: CGFloat = .greatestFiniteMagnitude

    @AppStorage("settings.defaultToFrontCamera") private var defaultToFrontCamera: Bool = false
    @AppStorage("settings.enableSmartHDR") private var enableSmartHDR: Bool = true

    // Paper sheen in the photo viewer (read by the viewer's stage)
    @AppStorage("settings.paperSheen") private var paperSheen: Bool = true
    @AppStorage("settings.paperSheenAmount") private var paperSheenAmount: Double = 3.0

    // Debug toggle (no-op beyond showing debug overlays)
    @AppStorage("settings.debugView") private var debugView: Bool = false

    // Debug toggle for testing the IntelligenceGlow animation (read by the camera footer)
    @AppStorage("settings.fakeProcessingGlow") private var fakeProcessingGlow: Bool = false

    // Screenshot background image for app store screenshots
    @AppStorage("settings.screenshotBackgroundFilename") private var screenshotBackgroundFilename: String = ""
    @State private var screenshotPickerItem: PhotosPickerItem?

    // Photo permissions state
    @State private var isPhotoLibraryAuthorized: Bool = false
    @State private var showSettingsAlert: Bool = false

    private var versionString: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "Version \(ver)(\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                // Permission Warning (only if needed)
                if !isPhotoLibraryAuthorized {
                    Section {
                        Toggle("Allow access to Camera roll", isOn: Binding(
                            get: { isPhotoLibraryAuthorized },
                            set: { newValue in handlePhotoPermissionChange(newValue) }
                        ))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(SettingsGroupBg())
                    }
                }

                // Camera Settings
                Section {
                    VStack(spacing: 0) {
                        Toggle("Enable HDR capture", isOn: $enableSmartHDR)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .debugBorder()
                        Divider().padding(.leading, 16)
                        Toggle("Default to front camera", isOn: $defaultToFrontCamera)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .debugBorder()
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(SettingsGroupBg())
                }

                // Viewer Settings
                Section {
                    VStack(spacing: 0) {
                        Toggle("Paper sheen", isOn: $paperSheen)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .debugBorder()
                        if paperSheen {
                            Divider().padding(.leading, 16)
                            VStack(spacing: 6) {
                                HStack {
                                    Text("Glint amount")
                                    Spacer()
                                    Text("\(Int(paperSheenAmount.rounded()))%")
                                        .foregroundStyle(.white.opacity(0.6))
                                }
                                Slider(value: $paperSheenAmount, in: 0.5...10, step: 0.5)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .debugBorder()
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(SettingsGroupBg())
                }

                // Debug - controlled by showDeveloperSettings flag
                if showDeveloperSettings {
                    Section {
                        VStack(spacing: 0) {
                            Toggle("Debug view", isOn: $debugView)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .debugBorder()
                            Divider().padding(.leading, 16)
                            Toggle("Fake processing glow", isOn: $fakeProcessingGlow)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .debugBorder()
                            Divider().padding(.leading, 16)
                            // Screenshot background image/video picker
                            HStack {
                                PhotosPicker(selection: $screenshotPickerItem, matching: .any(of: [.images, .videos])) {
                                    Text("Screenshot Background")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if !screenshotBackgroundFilename.isEmpty {
                                    if let img = loadScreenshotBackground() {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 36, height: 36)
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    } else if screenshotBackgroundFilename.hasSuffix(".mp4") {
                                        Image(systemName: "video.fill")
                                            .frame(width: 36, height: 36)
                                            .foregroundStyle(.white.opacity(0.6))
                                    }
                                    Button {
                                        clearScreenshotBackground()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.white.opacity(0.5))
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .debugBorder()
                            .onChange(of: screenshotPickerItem) { _, newItem in
                                Task {
                                    await saveScreenshotBackground(from: newItem)
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(SettingsGroupBg())
                    }
                }

                // Version Footer
                Section {
                    Text(versionString)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .debugBorder()
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(white: 0.06))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        dismiss()
                    }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .preference(key: SheetOffsetKey.self, value: geo.frame(in: .global).minY)
            }
        )
        .logLifecycle("Settings")
        .onPreferenceChange(SheetOffsetKey.self) { minY in
            presentedMinY = min(presentedMinY, minY)
            let screenH = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? 852
            let range = screenH - presentedMinY
            guard range > 0 else { return }
            let progress = (minY - presentedMinY) / range
            dismissProgress.wrappedValue = max(0, min(1, progress))
        }
        .onAppear {
            presentedMinY = .greatestFiniteMagnitude
        }
        .task {
            // Check permissions immediately on load
            checkPhotoLibraryAuthorization()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                checkPhotoLibraryAuthorization()
            }
        }
        .onChange(of: defaultToFrontCamera) { _, newValue in
            AppLogger.shared.log(.info, "Settings", "Toggle defaultToFrontCamera changed to \(newValue)")
        }
        .onChange(of: enableSmartHDR) { _, newValue in
            AppLogger.shared.log(.info, "Settings", "Toggle enableSmartHDR changed to \(newValue)")
        }
        .onChange(of: paperSheen) { _, newValue in
            AppLogger.shared.log(.info, "Settings", "Toggle paperSheen changed to \(newValue)")
        }
        .onChange(of: paperSheenAmount) { _, newValue in
            AppLogger.shared.log(.info, "Settings", "Paper sheen amount changed to \(newValue)")
        }
        .onChange(of: debugView) { _, newValue in
            AppLogger.shared.log(.info, "Settings", "Toggle debugView changed to \(newValue)")
        }
        .onChange(of: fakeProcessingGlow) { _, newValue in
            AppLogger.shared.log(.info, "Settings", "Toggle fakeProcessingGlow changed to \(newValue)")
        }
        .alert("Permission Required", isPresented: $showSettingsAlert) {
            Button("App Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The app needs access to your Photo Library to function correctly. Please tap 'Settings > Photos' and grant Full Access")
        }
    }

    private func checkPhotoLibraryAuthorization() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            isPhotoLibraryAuthorized = true
        default:
            isPhotoLibraryAuthorized = false
        }
    }

    private func handlePhotoPermissionChange(_ newValue: Bool) {
        if newValue {
            // User trying to turn ON
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            switch status {
            case .notDetermined:
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                    Task { @MainActor in
                        self.checkPhotoLibraryAuthorization()
                    }
                }
            case .denied, .restricted:
                showSettingsAlert = true
                checkPhotoLibraryAuthorization()
            default:
                checkPhotoLibraryAuthorization()
            }
        } else {
            showSettingsAlert = true
            checkPhotoLibraryAuthorization()
        }
    }

    // MARK: - Screenshot Background Helpers

    private func screenshotBackgroundURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("screenshot_bg.jpg")
    }

    private func loadScreenshotBackground() -> UIImage? {
        guard !screenshotBackgroundFilename.isEmpty else { return nil }
        let url = screenshotBackgroundURL()
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private func saveScreenshotBackground(from item: PhotosPickerItem?) async {
        guard let item else { return }
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

        // Try video first
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            if let videoURL = try? await item.loadTransferable(type: VideoTransferable.self)?.url {
                let dest = docsDir.appendingPathComponent("screenshot_bg.mp4")
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.copyItem(at: videoURL, to: dest)
                // Also clean up old image file
                try? FileManager.default.removeItem(at: docsDir.appendingPathComponent("screenshot_bg.jpg"))
                await MainActor.run {
                    screenshotBackgroundFilename = "screenshot_bg.mp4"
                }
                return
            }
        }

        // Fall back to image
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data),
              let jpegData = image.jpegData(compressionQuality: 0.9) else { return }
        let url = screenshotBackgroundURL()
        try? jpegData.write(to: url)
        // Clean up old video file
        try? FileManager.default.removeItem(at: docsDir.appendingPathComponent("screenshot_bg.mp4"))
        await MainActor.run {
            screenshotBackgroundFilename = "screenshot_bg.jpg"
        }
    }

    private func clearScreenshotBackground() {
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: docsDir.appendingPathComponent("screenshot_bg.jpg"))
        try? FileManager.default.removeItem(at: docsDir.appendingPathComponent("screenshot_bg.mp4"))
        screenshotBackgroundFilename = ""
    }
}

// MARK: - Helper Components

struct SettingsSection<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct SettingsToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(.white)
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct SettingsLinkRow: View {
    let title: String
    var textColor: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(textColor)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.3))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
