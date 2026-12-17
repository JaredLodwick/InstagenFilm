//
//  CameraFooterView.swift
//  Instagen
//
//  Created by Assistant on 2025-09-18.
//

import SwiftUI
import Combine
import UIKit
import CoreHaptics


// MARK: - Preference Keys for Geometry Tracking

// NEW: Shutter frame preference so CameraScreen can pin the emitting glass to it.
struct ShutterFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

struct ZoomButtonCenterYPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next != 0 { value = next }
    }
}

// MARK: - Compatibility helpers used by shutter icon swap

private struct PreiOS18ContentTransitionCompat: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content
                .transition(.opacity.combined(with: .scale))
        }
    }
}

private extension View {
    @ViewBuilder
    func applyBlurReplaceIfAvailable() -> some View {
        self
    }
}

// Liquid metal parameters for footer button strokes (.light preset)
private let footerStrokeParams = PresetStyle.light.makeParameters()

// MARK: - Full Footer with film stock carousel, roll button and shutter

struct CameraFooterView<C: CameraCoordinating & ObservableObject>: View {
    @ObservedObject var camera: C
    // The roll is injected at the app root; the footer reads it for the
    // roll-button thumbnail and the developing badge (PHASE3-NOTES §3).
    @EnvironmentObject private var rollStore: FilmRollStore
    var onShutter: () -> Void
    var onStartVideo: () -> Void
    var onStopVideo: () -> Void
    var openRoll: () -> Void
    var bottomSafeInset: CGFloat

    @Binding var isZoomSliderExpanded: Bool
    @Binding var isZoomNotchDepthExpanded: Bool
    @Binding var zoomCloseTimer: DispatchWorkItem?

    // Film stock menu (grid) open state, owned by CameraScreen,
    // which mounts the FilmStockMenuOverlay; the footer drives it
    // from the carousel (tap / long-press / swipe-up to open, tap
    // the CLOSE pill to close).
    @Binding var isFilmMenuOpen: Bool
    @State private var isStockPickerActive: Bool = false

    // Rotation angle for UI elements
    var rotationAngle: Angle = .zero

    // Gyro angle for shutter rim stroke (passed from CameraScreen)
    var angleDegrees: Double = -22

    @State private var didStartVideoOnPress: Bool = false
    @State private var longPressWorkItem: DispatchWorkItem?
    @State private var zoomSliderDragStart: CGFloat? = nil
    @State private var zoomSliderActivationTimer: DispatchWorkItem? = nil
    @State private var latestPrint: UIImage? = nil

    private let bottomBarHeight: CGFloat = 48
    private let gapZoomToShutter: CGFloat = 42
    private let gapButtonsToBottomBar: CGFloat = 24
    private let bottomBarBottomPadding: CGFloat = 100

    private var anchorPadding: CGFloat { bottomBarBottomPadding + max(bottomSafeInset, 0) }
    private var buttonsBottomPadding: CGFloat { anchorPadding + bottomBarHeight + gapButtonsToBottomBar }

    // TODO: DELETE WHEN DONE - Debug toggle for testing IntelligenceGlow
    @AppStorage("settings.fakeProcessingGlow") private var fakeProcessingGlow: Bool = false

    private var isDeveloping: Bool {
        // TODO: DELETE WHEN DONE - If debug toggle is on, always show glow
        if fakeProcessingGlow { return true }
        return rollStore.developingCount > 0
    }

    // The roll thumbnail and swap buttons slide out (offset
    // -80/+80, faded) while the stock carousel is active - a drag
    // expands its track to full width and the buttons must get
    // out of the way - and while the stock grid is open. This
    // mirrors the original Instagen footer, whose
    // shouldHideAccessoryButtons included the carousel's
    // isPickerActive; the first port draft wired the carousel's
    // isPickerActive binding but never consumed it here, so the
    // expanded track ran underneath the stationary buttons
    // (Jared, Dec 16, 2026).
    private var shouldHideAccessoryButtons: Bool {
        isStockPickerActive || isFilmMenuOpen || camera.isRecordingVideo
    }

    /// Roll-button thumbnail: the latest developed print when one exists,
    /// otherwise the most recent capture (PHASE3-NOTES §3).
    private var rollThumbnail: UIImage? {
        latestPrint ?? camera.lastPhoto
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                // Film stock carousel (ported Dec 16, 2026 from
                // the GitHub StyleCarousel; re-ported Dec 17, 2026
                // from the LOCAL original's PromptModuleCarouselView
                // - a ScrollView that centers the selected label by
                // scrollTo(anchor: .center), after the computed-
                // offset version let the selected label drift off
                // the pill's center): the loaded film is chosen by
                // dragging stock labels through the glass pill;
                // tap / long-press / swipe-up opens the stock grid.
                // Deliberately NOT wrapped in `.equatable()`:
                // neither original gates its carousel, and the
                // gate could swallow the carousel's internal
                // onChange(of: isPickerActive) - the handler that
                // drives its collapse - whenever the selection
                // did not change in the same update, desyncing
                // the carousel's expanded state from this
                // footer's buttons (Dec 17, 2026).
                FilmStockCarousel(
                    stocks: FilmStockID.allCases,
                    selection: Binding(
                        get: { camera.loadedStockID },
                        set: { camera.loadedStockID = $0 }
                    ),
                    isPickerActive: $isStockPickerActive,
                    isMenuOpen: isFilmMenuOpen,
                    onOpenMenu: {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            isFilmMenuOpen = true
                        }
                    },
                    onCloseMenu: {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            isFilmMenuOpen = false
                        }
                    }
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: bottomBarHeight)
                    .opacity(camera.isRecordingVideo ? 0 : 1)
                    .allowsHitTesting(!camera.isRecordingVideo)
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isFilmMenuOpen)
                    .animation(.easeInOut(duration: 0.2), value: camera.isRecordingVideo)
                    // Swipe up on the carousel opens the stock grid
                    .simultaneousGesture(
                        isFilmMenuOpen ? nil :
                            DragGesture(minimumDistance: 12, coordinateSpace: .local)
                            .onEnded { value in
                                if value.translation.height < -20 && abs(value.translation.width) < abs(value.translation.height) {
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                        isFilmMenuOpen = true
                                    }
                                }
                            }
                    )


                HStack(alignment: .bottom) {
                    Group {
                        ZStack {
                            if let thumb = rollThumbnail {
                                Button(action: {
                                    AppLogger.shared.log(.info, "Camera", "Roll thumbnail tapped")
                                    let generator = UIImpactFeedbackGenerator(style: .medium)
                                    generator.prepare()
                                    generator.impactOccurred()
                                    openRoll()
                                }) {
                                    ZStack {
                                        Image(uiImage: thumb)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 44, height: 44)
                                            .clipShape(Circle())
                                            .rotationEffect(rotationAngle)

                                        LiquidMetalStroke(
                                            diameter: 48,
                                            parameters: footerStrokeParams
                                        )
                                    }
                                    .accessibilityLabel("Open Film Roll")
                                }
                                // Visual size remains 46x46 inside, but the tappable area is increased:
                                .frame(width: 48, height: 48, alignment: .center)
                                .contentShape(Rectangle())
                                .frame(width: 56, height: 56, alignment: .center)
                            } else {
                                Button(action: {
                                    AppLogger.shared.log(.info, "Camera", "Roll thumbnail tapped")
                                    let generator = UIImpactFeedbackGenerator(style: .medium)
                                    generator.prepare()
                                    generator.impactOccurred()
                                    openRoll()
                                }) {
                                    Circle()
                                        .fill(Color.black.opacity(0.3))
                                        .frame(width: 46, height: 46)
                                        .overlay {
                                            LiquidMetalStroke(
                                                diameter: 48,
                                                parameters: footerStrokeParams
                                            )
                                        }
                                }
                                .accessibilityLabel("Open Film Roll")
                                .frame(width: 56, height: 56, alignment: .center)
                                .contentShape(Rectangle())
                            }

                            if isDeveloping {
                                TimelineView(.animation(minimumInterval: 0.1)) { timeline in
                                    let phase = CGFloat(timeline.date.timeIntervalSinceReferenceDate
                                        .truncatingRemainder(dividingBy: 5.0) / 5.0)
                                    let t = (sin(phase * 2 * .pi - .pi / 2) + 1) / 2
                                    let sparkle = 0.45 * t

                                    Circle()
                                        .intelligenceStroke(
                                            strokeWidth: 1.0, blurRadius: 0.0, isInside: true,
                                            segmentLength: 1.0, extraBlur: 30.0,
                                            loopDuration: 2.03,
                                            taperWidth: 0.5, glowIntensity: 5.0,
                                            waveAmplitude: 0.0, waveSpeed: 0.0, waveFrequency: 1.0,
                                            symmetricTaper: true, colorSpread: 0.11, coreBlur: 0.0,
                                            glareIntensity: 0.47, glareSize: 0.47,
                                            bloomTightness: 1.0, sparkleAmount: sparkle,
                                            breathingMode: true, shimmerPoints: 2,
                                            breathingSpeed: 2.0, breathingMin: 0.25, breathingMax: 1.0
                                        )
                                        .frame(width: 48, height: 48)
                                }
                                .transition(.opacity)
                                .allowsHitTesting(false)
                            }
                        }
                    }
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        if rollStore.developingCount > 0 {
                            Text("\(rollStore.developingCount)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Capsule().fill(Color.orange))
                                .offset(x: 4, y: -4)
                                .allowsHitTesting(false)
                        }
                    }
                    .offset(x: shouldHideAccessoryButtons ? -80 : 0)
                    .opacity(shouldHideAccessoryButtons ? 0 : 1)
                    .allowsHitTesting(!shouldHideAccessoryButtons)
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: shouldHideAccessoryButtons)

                    Spacer(minLength: 12)
                    Spacer()
                    Spacer(minLength: 12)

                    Button {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        swapFrontRearCamera()
                    } label: {
                        Group {
                            if #available(iOS 18.0, *) {
                                GlassContainer(in: Circle(), level: .clear) {
                                    Image(systemName: "arrow.2.circlepath")
                                        .font(.system(size: 18, weight: .semibold))
                                        .frame(width: 46, height: 46, alignment: .center)
                                        .rotationEffect(rotationAngle)
                                }
                            } else {
                                ZStack {
                                    Circle().fill(.ultraThinMaterial)
                                    Image(systemName: "arrow.2.circlepath")
                                        .font(.system(size: 18, weight: .semibold))
                                        .rotationEffect(rotationAngle)
                                }
                                .frame(width: 46, height: 46)
                            }
                        }
                        .overlay {
                            LiquidMetalStroke(
                                diameter: 48,
                                parameters: footerStrokeParams
                            )
                        }
                    }
                    .foregroundColor(.white)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Swap Camera")
                    // Visual remains 46x46; tappable area increased to 56x56:
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
                    .frame(width: 56, height: 56)
                    .offset(x: shouldHideAccessoryButtons ? 80 : 0)
                    .opacity(shouldHideAccessoryButtons ? 0 : 1)
                    .allowsHitTesting(!shouldHideAccessoryButtons)
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: shouldHideAccessoryButtons)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            .frame(height: bottomBarHeight)
            .padding(.bottom, anchorPadding)

            VStack(spacing: gapZoomToShutter) {
                Button {
                    // Tap-to-cycle handled in simultaneousGesture .onEnded
                } label: {
                    let presets = camera.zoomPresets
                    let zoom = camera.currentZoomLevel
                    let currentLabel: String = {
                        if !presets.isEmpty {
                            // Virtual device path: match against zoom presets
                            if let match = presets.first(where: { abs($0.factor - zoom) < 0.05 }) {
                                return match.label
                            }
                        } else {
                            // Legacy path: match against availableCameras
                            let cams = camera.availableCameras
                            if let presetLabel = cams.first(where: { $0.uniqueID == camera.activeCameraID })?.label {
                                let presetValue: CGFloat? = {
                                    switch presetLabel {
                                    case ".5x": return 0.5
                                    case "1x": return 1.0
                                    case "2x": return 2.0
                                    case "5x": return 5.0
                                    default: return nil
                                    }
                                }()
                                if let pv = presetValue, abs(zoom - pv) < 0.05 {
                                    return presetLabel
                                }
                            }
                        }
                        // Fallback: show actual zoom level
                        if zoom < 1.0 {
                            return String(format: "%.1fx", zoom)
                        } else if zoom == floor(zoom) {
                            return "\(Int(zoom))x"
                        } else {
                            return String(format: "%.1fx", zoom)
                        }
                    }()

                    let expandedLabel = String(format: "%.1fx", zoom)
                    let displayLabel = isZoomSliderExpanded ? expandedLabel : currentLabel
                    let pillWidth: CGFloat = isZoomSliderExpanded ? 72 : 42

                    ZStack {
                        if #available(iOS 18.0, *) {
                            GlassContainer(in: Capsule(), level: .clear) {
                                Text(displayLabel)
                                    .font(isZoomSliderExpanded
                                        ? .system(size: 16, weight: .bold, design: .rounded)
                                        : .caption2.weight(.semibold))
                                    .minimumScaleFactor(0.6)
                                    .lineLimit(1)
                                    .frame(width: pillWidth - 6, height: 36, alignment: .center)
                            }
                        } else {
                            ZStack {
                                Capsule().fill(.ultraThinMaterial)
                                Text(displayLabel)
                                    .font(isZoomSliderExpanded
                                        ? .system(size: 16, weight: .bold, design: .rounded)
                                        : .caption2.weight(.semibold))
                                    .minimumScaleFactor(0.6)
                                    .lineLimit(1)
                            }
                            .frame(width: pillWidth, height: 42)
                            .overlay(
                                Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.5)
                            )
                        }
                    }
                    .frame(width: pillWidth, height: 42, alignment: .center)
                    .contentShape(Rectangle())
                }
                .foregroundColor(isZoomSliderExpanded ? .orange : .white)
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom")
                .frame(width: isZoomSliderExpanded ? 72 : 42, height: 42)
                .padding(21)
                .contentShape(Rectangle())
                .padding(-21)
                .offset(y: {
                    guard isZoomNotchDepthExpanded else { return 0 }
                    let base: CGFloat = -26
                    // When rotated 90°, the pill is visually taller — shift up to maintain gap
                    let isLandscape = abs(rotationAngle.degrees) > 45
                    return isLandscape ? base - 15 : base
                }())
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: ZoomButtonCenterYPreferenceKey.self,
                            value: geo.frame(in: .named("CameraScreenSpace")).midY
                        )
                    }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            // Cancel any pending close timer on re-engagement
                            zoomCloseTimer?.cancel()
                            zoomCloseTimer = nil
                            // Schedule activation timer on first touch
                            if zoomSliderActivationTimer == nil && !isZoomSliderExpanded && !camera.isUsingFrontCamera {
                                let item = DispatchWorkItem { [self] in
                                    guard !isZoomSliderExpanded else { return }
                                    let gen = UIImpactFeedbackGenerator(style: .medium)
                                    gen.impactOccurred()
                                    zoomSliderDragStart = camera.currentZoomLevel
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                        isZoomSliderExpanded = true
                                    }
                                }
                                zoomSliderActivationTimer = item
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
                            }
                            // Once active, map drag to zoom
                            if isZoomSliderExpanded, let startZoom = zoomSliderDragStart {
                                let zoomPerNotch: CGFloat = 0.1
                                let notchStep: CGFloat = 5.0
                                let delta = -value.translation.width / notchStep * zoomPerNotch
                                let newZoom = max(0.5, min(25.0, startZoom + delta))
                                camera.setZoomLevel(newZoom)
                            }
                        }
                        .onEnded { _ in
                            // Cancel timer if finger lifted before 0.3s
                            zoomSliderActivationTimer?.cancel()
                            zoomSliderActivationTimer = nil
                            if isZoomSliderExpanded {
                                let changed = zoomSliderDragStart.map { abs(camera.currentZoomLevel - $0) > 0.05 } ?? false
                                let delay: Double = changed ? 2.0 : 3.0
                                zoomCloseTimer?.cancel()
                                let item = DispatchWorkItem {
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                        isZoomSliderExpanded = false
                                    }
                                }
                                zoomCloseTimer = item
                                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
                            } else {
                                // Short tap (< 0.3s) — cycle lens
                                let generator = UIImpactFeedbackGenerator(style: .medium)
                                generator.prepare()
                                generator.impactOccurred()
                                camera.cycleLens()
                            }
                            zoomSliderDragStart = nil
                        }
                )
                .opacity(camera.isCameraControlActive ? 0 : 1)
                .allowsHitTesting(!isZoomSliderExpanded && !camera.isCameraControlActive)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: camera.isCameraControlActive)
                .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isZoomNotchDepthExpanded)
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: isZoomSliderExpanded)

                Button(action: {
                    // Intentionally empty. All touch logic is handled by simultaneousGesture below
                    // to differentiate between tap (photo) and hold (video).
                }) {
                    ShutterButton(
                        isRecordingVideo: camera.isRecordingVideo,
                        videoRecordingStartTime: camera.videoRecordingStartTime,
                        maxVideoRecordingDuration: camera.maxVideoRecordingDuration,
                        isCaptureCooldownActive: camera.isCaptureCooldownActive,
                        angleDegrees: angleDegrees
                    )
                }
                .accessibilityLabel("Shutter")
                .buttonStyle(.plain)
                .frame(width: 80, height: 80)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            // Don't start a new hold-to-record if already recording
                            if longPressWorkItem == nil && !didStartVideoOnPress && !camera.isRecordingVideo {
                                let item = DispatchWorkItem {
                                    didStartVideoOnPress = true
                                    AppLogger.shared.log(.info, "Camera", "Video recording started (long press)")
                                    onStartVideo()
                                    // Trigger haptic feedback when recording starts
                                    let generator = UIImpactFeedbackGenerator(style: .heavy)
                                    generator.prepare()
                                    generator.impactOccurred()
                                }
                                longPressWorkItem = item
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
                            }
                        }
                        .onEnded { _ in
                            // Cancel pending long-press if it hasn't fired yet
                            if let item = longPressWorkItem {
                                item.cancel()
                                longPressWorkItem = nil
                            }

                            if didStartVideoOnPress || camera.isRecordingVideo {
                                // Stop video: either we started it on this press, or
                                // recording is still active (e.g. previous release missed)
                                AppLogger.shared.log(.info, "Camera", "Video recording stopped")
                                onStopVideo()
                                didStartVideoOnPress = false
                            } else {
                                // Quick tap -> take photo
                                AppLogger.shared.log(.info, "Camera", "Shutter tapped (photo)")
                                onShutter()
                            }
                        }
                )
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .preference(
                                key: ShutterFramePreferenceKey.self,
                                value: geo.frame(in: .named("CameraScreenSpace"))
                            )
                    }
                )
                .allowsHitTesting(!camera.isCaptureCooldownActive)
            }
            .padding(.bottom, buttonsBottomPadding)
            // The zoom + shutter row steps aside while the film
            // stock grid is open (the carousel stays, showing its
            // CLOSE pill) - same behavior as the original footer.
            .opacity(isFilmMenuOpen ? 0 : 1)
            .allowsHitTesting(!isFilmMenuOpen)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isFilmMenuOpen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(Color.clear)
        .overlay(alignment: .bottom) { EmptyView() }
        .onAppear {
            refreshLatestPrint()
        }
        .onChangeCompat(of: rollStore.shots) { _ in
            refreshLatestPrint()
        }
        .logLifecycle("CameraFooter")
    }

    private func refreshLatestPrint() {
        // shots is newest-first (FilmRollStore keeps it sorted by
        // capturedAt descending), so the latest print is .first -
        // this used .last until Dec 16, 2026, which surfaced the
        // OLDEST developed shot: a Dec 15 print from the split-
        // print bug era, whose file really is half blank.
        guard let shot = rollStore.shots.first(where: { $0.state == .developed }),
              let name = shot.developedFilename else {
            latestPrint = nil
            return
        }
        // Load through the roll grid's ImageIO thumbnail path, NOT
        // UIImage(contentsOfFile:): the full-size load left the
        // print's EXIF orientation for SwiftUI to apply, and in
        // this 44pt button the fill render split - half blank,
        // half picture (Jared, Dec 16, 2026; the roll itself,
        // which thumbnails with transform, always rendered the
        // same files fine). The thumbnail path bakes orientation
        // into the pixels, and a 200px decode is cheaper anyway.
        let url = rollStore.url(for: name)
        Task.detached(priority: .utility) {
            let thumb = FilmFileImage.downsampledImage(at: url, maxPixelSize: 200)
            await MainActor.run { latestPrint = thumb }
        }
    }

    private func swapFrontRearCamera() {
        camera.switchCamera()
    }
}

// MARK: - Loaded film picker

// The loaded-film capsule + SwiftUI Menu that used to sit here
// was replaced on Dec 16, 2026 by FilmStockCarousel (Components/
// FilmStockCarousel.swift), the port of the original Instagen
// Mobile style carousel, with FilmStockMenuOverlay as its
// two-column grid. The capsule's Equatable isolation from gyro /
// progress republishes carries over to the carousel.
