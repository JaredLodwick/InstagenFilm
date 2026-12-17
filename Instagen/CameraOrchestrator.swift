//
//  CameraOrchestrator.swift
//  Instagen
//
//  Created by Jared Lodwick on 8/18/25.
//

import Foundation
import Combine
import SwiftUI
import AVFoundation
import Photos
import MediaPlayer
import UIKit

// The camera surface the views bind to: only the surviving capture and
// session surface. The gallery-sync protocol and the credits, BYOK,
// prompt-module and job members died with their systems (REMOVALS.md §4).
protocol CameraCoordinating: ObservableObject {
    var lastPhoto: UIImage? { get }
    var hudMessage: String? { get }
    var showCameraDeniedAlert: Bool { get set }
    var physicalOrientation: UIDeviceOrientation { get set }

    // Film: the stock currently loaded in the camera (PHASE3-NOTES §1).
    var loadedStockID: FilmStockID { get set }

    var availableCameras: [(label: String, uniqueID: String)] { get }
    var activeCameraID: String? { get }
    var isUsingFrontCamera: Bool { get }
    var currentZoomLevel: CGFloat { get }
    var zoomPresets: [CameraEngine.ZoomPreset] { get }
    var userFacingZoomRange: ClosedRange<CGFloat> { get }
    var isCameraControlActive: Bool { get }
    var isRecordingVideo: Bool { get }
    var videoRecordingProgress: Double { get }
    var videoRecordingStartTime: Date? { get }
    var maxVideoRecordingDuration: TimeInterval { get }
    @MainActor var isCaptureCooldownActive: Bool { get }

    var session: AVCaptureSession { get }
    var flashIcon: String { get }

    func onAppear()
    func onDisappear()
    func toggleFlashMode()
    func setFlashMode(_ mode: CameraEngine.FlashMode)
    func capturePhoto()
    func startVideoRecording()
    func stopVideoRecording()
    func switchCamera(to uniqueID: String)
    func switchCamera()
    func cycleLens()
    func setZoomLevel(_ level: CGFloat)

    func startSession()
    func stopSession()
}


final class CameraOrchestrator: NSObject, CameraCoordinating {
    // Public UI state
    @MainActor @Published var lastPhoto: UIImage?
    @MainActor @Published var lastDepthData: AVDepthData?
    @MainActor @Published var hudMessage: String?
    @MainActor @Published var showCameraDeniedAlert = false

    // Capture cooldown (prevents rapid successive captures)
    @MainActor @Published var isCaptureCooldownActive: Bool = false
    private var captureCooldownUntil: Date? = nil

    // Media preview seam (dormant): the fork never parks a capture for
    // review - handleProcessedPhoto enqueues straight to the film lab -
    // so these are never assigned. Kept per REMOVALS.md §4 while the
    // seam's fate is decided; the presenting cover is gone.
    @MainActor @Published var pendingPreviewPhoto: UIImage? = nil
    @MainActor @Published var pendingPreviewVideoURL: URL? = nil

    // The film stock currently "loaded" in the camera. It is bound to
    // each shot at capture time (PHASE3-NOTES §1) and persisted across
    // launches, like a roll left in the camera.
    @MainActor @Published var loadedStockID: FilmStockID {
        didSet {
            UserDefaults.standard.set(loadedStockID.rawValue, forKey: Self.loadedStockDefaultsKey)
        }
    }

    private static let loadedStockDefaultsKey = "film.loadedStockID"

    // The development lab, injected from the app entry (PHASE3-NOTES §1).
    // Optional so Xcode previews and the static `preview` instance can
    // build an orchestrator without a roll; captures then only update
    // lastPhoto and are not enqueued.
    private let lab: DevelopmentQueue?

    private let cameraEngine: CameraEngine
    private var engineCancellable: AnyCancellable?

    // Physical orientation from gyroscope gravity (bypasses orientation lock)
    var physicalOrientation: UIDeviceOrientation = .portrait {
        didSet { cameraEngine.physicalOrientation = physicalOrientation }
    }

    // Volume button observer
    private var volumeObserver: Any?

    // Flash
    var flashIcon: String { cameraEngine.flashIcon }
    var flashLabel: String { cameraEngine.flashLabel }
    var session: AVCaptureSession { cameraEngine.session }
    var availableCameras: [(label: String, uniqueID: String)] { cameraEngine.availableCameras }
    var activeCameraID: String? { cameraEngine.activeCameraID }
    var isUsingFrontCamera: Bool { cameraEngine.isUsingFrontCamera }
    var currentZoomLevel: CGFloat { cameraEngine.currentZoomLevel }
    var zoomPresets: [CameraEngine.ZoomPreset] { cameraEngine.zoomPresets }
    var userFacingZoomRange: ClosedRange<CGFloat> { cameraEngine.userFacingZoomRange }
    var isCameraControlActive: Bool { cameraEngine.isCameraControlActive }
    var isRecordingVideo: Bool { cameraEngine.isRecordingVideo }
    var videoRecordingProgress: Double { cameraEngine.videoRecordingProgress }
    var videoRecordingStartTime: Date? { cameraEngine.videoRecordingStartTime }
    var maxVideoRecordingDuration: TimeInterval { cameraEngine.maxVideoRecordingDuration }

    // MARK: Preview detection
    private var isRunningInPreview: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }


    // The lab is injected from the app entry (PHASE3-NOTES §1); the
    // default nil lab exists for previews/tests only.
    init(lab: DevelopmentQueue? = nil,
         cameraEngine: CameraEngine = CameraEngine()) {
        self.lab = lab
        self.cameraEngine = cameraEngine
        self.loadedStockID = FilmStockID(
            rawValue: UserDefaults.standard.string(forKey: Self.loadedStockDefaultsKey) ?? ""
        ) ?? .tungsten800T
        super.init()

        engineCancellable = cameraEngine.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }

        cameraEngine.onHUDMessage = { [weak self] message in
            Task { @MainActor in
                self?.postHUD(message)
            }
        }

        cameraEngine.onCameraAccessDenied = { [weak self] in
            self?.showCameraDeniedAlert = true
        }

        cameraEngine.onLastPhoto = { [weak self] image in
            guard let self else { return }
            Task { @MainActor in
                self.lastPhoto = image
            }
        }

        cameraEngine.onCapture = { [weak self] capture in
            guard let self else { return }
            Task { @MainActor in
                self.lastDepthData = capture.depthData
                self.handleProcessedPhoto(capture)
            }
        }

        cameraEngine.onVideoRecordingFinished = { [weak self] url in
            guard let self else { return }
            Task { @MainActor in
                self.handleCapturedVideo(url)
            }
        }
    }


    private func startCaptureCooldown() {
        let cooldown: TimeInterval = 3.0
        let until = Date().addingTimeInterval(cooldown)
        captureCooldownUntil = until
        Task { @MainActor in
            self.isCaptureCooldownActive = true
        }
        Task.detached { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(cooldown * 1_000_000_000))
            await MainActor.run { [weak self] in
                guard let self else { return }
                // Only clear if no newer cooldown superseded it
                if self.captureCooldownUntil == until {
                    self.isCaptureCooldownActive = false
                    self.captureCooldownUntil = nil
                }
            }
        }
    }

    // MARK: Lifecycle
    func onAppear() {
        AppLogger.shared.log(.info, "Camera", "CameraOrchestrator appeared")

        if isRunningInPreview {
            // Avoid hardware/network work in Xcode previews.
            return
        }

        Task { @MainActor in AppLogger.shared.log(.info, "Camera", "onAppear: preparing camera session") }
        Task { await prepare() }
        startObservingVolumeButtons()
    }


    func onDisappear() {
        AppLogger.shared.log(.info, "Camera", "CameraOrchestrator disappeared")
        if isRunningInPreview {
            return
        }
        cameraEngine.stopSession()
        stopObservingVolumeButtons()
    }

    // MARK: - Camera Session Control (for 3D carousel visibility)
    
    func startSession() {
        guard UserDefaults.standard.string(forKey: "settings.screenshotBackgroundFilename")?.isEmpty ?? true else { return }
        cameraEngine.startSession()
    }
    
    func stopSession() {
        cameraEngine.stopSession()
    }

    private func startObservingVolumeButtons() {
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? audioSession.setActive(true, options: [])
        _ = audioSession.outputVolume

        volumeObserver = audioSession.observe(\AVAudioSession.outputVolume, options: [.new, .old]) { [weak self] _, change in
            guard self != nil else { return }
            guard let oldValue = change.oldValue, let newValue = change.newValue else { return }
            if newValue != oldValue {
                DispatchQueue.main.async {
                    // Respect capture cooldown for hardware volume shutter
                    if let until = self?.captureCooldownUntil, Date() < until { return }
                    // Match shutter button haptic
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    NotificationCenter.default.post(name: .cameraShutterPressed, object: nil)
                }
            }
        }
        // Add a transparent MPVolumeView to the window to ensure hardware volume buttons are monitored (required by iOS)
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            if window.viewWithTag(8675309) == nil {
                let volumeView = MPVolumeView(frame: .zero)
                volumeView.isUserInteractionEnabled = false
                volumeView.alpha = 0.01
                volumeView.tag = 8675309
                window.addSubview(volumeView)
            }
        }
    }

    private func stopObservingVolumeButtons() {
        if let observer = volumeObserver as? NSKeyValueObservation {
            observer.invalidate()
            volumeObserver = nil
        }
        // Remove the MPVolumeView if added
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            if let volumeView = window.viewWithTag(8675309) {
                volumeView.removeFromSuperview()
            }
        }
    }

    // MARK: Setup & Permissions

    func prepare() async {
        if isRunningInPreview {
            // Avoid any hardware/permission prompts in previews.
            return
        }

        await cameraEngine.prepare()
    }

    /// Pre-warm the camera by configuring the session without starting it.
    /// Call this early (e.g., when login animation begins) to reduce lag when
    /// ContentView appears.
    func prewarm() async {
        if isRunningInPreview { return }
        await cameraEngine.prewarm()
    }


    func capturePhoto() {
        // Respect cooldown
        if let until = captureCooldownUntil, Date() < until { return }
        startCaptureCooldown()
        // Instant capture feedback at tap time: the shutter click sounds
        // here (single funnel for on-screen, volume and Camera Control
        // captures); the on-screen path adds its haptic + flash in
        // CameraScreen.handleShutterPress.
        AudioClickPlayer.shared.playRandomClick()
        cameraEngine.capturePhoto()
    }

    func startVideoRecording() {
        // Respect cooldown
        if let until = captureCooldownUntil, Date() < until { return }
        startCaptureCooldown()
        let fileName = "\(UUID().uuidString)_original.mov"
        guard let videoURL = videoOutputURL(fileName: fileName) else {
            AppLogger.shared.log(.error, "Camera", "Failed to create video file URL")
            return
        }
        // Fixed 10-second cap (the original capped duration by credit
        // balance; the fork has no credits).
        cameraEngine.startVideoRecording(to: videoURL, maxDuration: 10)
    }

    func stopVideoRecording() {
        cameraEngine.stopVideoRecording()
    }

    @MainActor
    private func handleCapturedVideo(_ videoURL: URL) {
        // The fork is photo-first (PHASE3-NOTES open question 1): video
        // has no develop path yet, so a finished recording is saved to
        // Photos and otherwise left alone - no parking, no submission.
        saveVideoToPhotos(videoURL: videoURL)
    }


    private func videoOutputURL(fileName: String) -> URL? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return docs.appendingPathComponent(fileName)
    }

    @MainActor
    private func handleProcessedPhoto(_ capture: CapturedPhoto) {
        // Immediately reflect in the footer thumbnail.
        self.lastPhoto = capture.image

        // No parking, no submission, no Photos save of the original:
        // the shot goes straight to the lab with the stock that was
        // loaded at capture time (PHASE3-NOTES §1). The companion lives
        // in the roll; developed prints are saved to Photos from
        // FilmRollView on demand.
        _ = lab?.enqueue(capture: capture, stockID: loadedStockID)
    }


    private func saveToPhotos(image: UIImage) {
        AppLogger.shared.log(.info, "Gallery", "Saving image to Photos library")
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }) { success, error in
            Task { @MainActor in
                if success {
                    AppLogger.shared.log(.info, "Gallery", "Image saved to Photos successfully")
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    // Recents will be fully reloaded when the gallery opens; we also already inserted a provisional item.
                } else {
                    let errMsg = error?.localizedDescription ?? "unknown error"
                    AppLogger.shared.log(.error, "Gallery", "Failed to save image to Photos: \(errMsg)")
                }
            }
        }
    }

    private func saveVideoToPhotos(videoURL: URL) {
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: videoURL)
        }) { success, error in
            Task { @MainActor in
                if success {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } else {
                    let errMsg = error?.localizedDescription ?? "unknown error"
                    AppLogger.shared.log(.error, "Gallery", "Failed to save video to Photos: \(errMsg)")
                }
            }
        }
    }

    // MARK: Camera controls
    func toggleFlashMode() {
        cameraEngine.toggleFlashMode()
    }

    func setFlashMode(_ mode: CameraEngine.FlashMode) {
        cameraEngine.setFlashMode(mode)
    }

    // Front/back toggle (uses single source of truth and removes any existing video inputs first)
    func switchCamera() {
        cameraEngine.switchCamera()
    }

    // Back-camera lens switcher (0.5x / 1x / 2x / 5x)
    func switchCamera(to uniqueID: String) {
        cameraEngine.switchCamera(to: uniqueID)
    }

    func cycleLens() {
        cameraEngine.cycleLens()
    }

    func setZoomLevel(_ level: CGFloat) {
        cameraEngine.setZoomLevel(level)
    }

    @MainActor
    private func postHUD(_ text: String, duration: TimeInterval = 1.2) {
        self.hudMessage = text
        Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if self.hudMessage == text {
                withAnimation { self.hudMessage = nil }
            }
        }
    }

    static func errorDescription(_ error: Any?) -> String {
        if let error = error as? Error { return error.localizedDescription }
        if let error = error as? String { return error }
        return "unknown error"
    }

    // Convenience for SwiftUI previews if you want to inject the model directly
    static var preview: CameraOrchestrator {
        let vm = CameraOrchestrator()
        return vm
    }
}

// MARK: - UIImage helpers for processing
extension UIImage {
    // Normalize orientation to .up for consistent pixel math
    func normalizedOrientation() -> UIImage {
        if imageOrientation == .up { return self }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            self.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // Resize so that resulting JPEG is exactly targetSize pixels (renderer scale = 1.0)
    func resized(to targetSize: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            self.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

