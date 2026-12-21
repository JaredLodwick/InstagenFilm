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
    var lensOptionCount: Int { get }
    var currentLensIndex: Int { get }
    func selectLens(at index: Int)
    func setZoomLevel(_ level: CGFloat)

    func startSession()
    func stopSession()

    // Manual controls: whatever the hardware exposes
    // (manual exposure, manual focus, locked white balance,
    // exposure compensation) without breaking the RAW
    // pipeline - see CameraEngine's manual section.
    @MainActor var manualExposureEnabled: Bool { get set }
    @MainActor var manualISO: Float { get set }
    @MainActor var manualShutterSeconds: Double { get set }
    @MainActor var manualISORange: ClosedRange<Float> { get }
    @MainActor var manualShutterRange: ClosedRange<Double> { get }
    @MainActor var exposureBias: Float { get set }
    @MainActor var exposureBiasRange: ClosedRange<Float> { get }
    @MainActor var manualFocusEnabled: Bool { get set }
    @MainActor var manualLensPosition: Float { get set }
    @MainActor var manualWBEnabled: Bool { get set }
    @MainActor var wbTemperature: Float { get set }
    @MainActor var focusExposureLocked: Bool { get }

    @MainActor func setManualExposureEnabled(_ enabled: Bool)
    @MainActor func applyManualExposure()
    @MainActor func setExposureBias(_ bias: Float)
    @MainActor func setManualFocusEnabled(_ enabled: Bool)
    @MainActor func applyManualFocus()
    @MainActor func setManualWBEnabled(_ enabled: Bool)
    @MainActor func applyManualWB()
    @MainActor func adoptFocusDistance(at devicePoint: CGPoint)
    @MainActor func focusDistanceText(_ position: Float, compact: Bool) -> String
    @MainActor func focusAndExpose(at devicePoint: CGPoint)
    @MainActor func lockFocusAndExposure(at devicePoint: CGPoint)
    @MainActor func unlockFocusAndExposure()
    @MainActor func resetManualControls()

    // Live histogram: normalised RGB bins of the raw feed.
    @MainActor var histogramRed: [Float] { get }
    @MainActor var histogramGreen: [Float] { get }
    @MainActor var histogramBlue: [Float] { get }
    @MainActor var histogramEnabled: Bool { get }
    @MainActor func setHistogramEnabled(_ enabled: Bool)
    @MainActor var layerMode: ViewfinderLayer { get }
    @MainActor func setLayerMode(_ mode: ViewfinderLayer)
    @MainActor var peakingImage: CGImage? { get }
    @MainActor var depthImage: CGImage? { get }
    @MainActor func stepLens(up: Bool) -> Bool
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
            // The film is the ISO selector: push the new
            // stock's rating to the engine (it re-pins the
            // auto path itself), and on the manual path
            // re-apply so the dialled exposure carries the
            // new film's ISO.
            cameraEngine.setFilmISO(loadedStockID.ratedISO)
            if manualExposureEnabled { applyManualExposure() }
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
        ) ?? .trueColor160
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

        cameraEngine.onHistogram = { [weak self] red, green, blue in
            Task { @MainActor in
                self?.histogramRed = red
                self?.histogramGreen = green
                self?.histogramBlue = blue
            }
        }

        cameraEngine.onLayerImage = { [weak self] layer, image in
            Task { @MainActor in
                switch layer {
                case .peaking: self?.peakingImage = image
                case .depth: self?.depthImage = image
                case .off: break
                }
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
        // Seed the engine's film ISO before the session
        // configures its first device (the pin applies at
        // activation; on later appears this re-pins the
        // running auto path).
        cameraEngine.setFilmISO(loadedStockID.ratedISO)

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
        lab?.setCaptureFirst(false)
        stopObservingVolumeButtons()
    }

    // MARK: - Camera Session Control (for 3D carousel visibility)
    
    func startSession() {
        guard UserDefaults.standard.string(forKey: "settings.screenshotBackgroundFilename")?.isEmpty ?? true else { return }
        cameraEngine.startSession()
        // The camera is live: development yields to it.
        lab?.setCaptureFirst(true)
    }

    func stopSession() {
        cameraEngine.stopSession()
        // The camera is off (the gallery is up): the lab gets
        // full priority until the session restarts.
        lab?.setCaptureFirst(false)
    }

    // MARK: Manual controls

    @MainActor @Published var manualExposureEnabled = false
    @MainActor @Published var manualISO: Float = 100
    @MainActor @Published var manualShutterSeconds: Double = 1.0 / 60
    @MainActor @Published var manualISORange: ClosedRange<Float> = 50...1600
    @MainActor @Published var manualShutterRange: ClosedRange<Double> = (1.0 / 2000)...1.0
    @MainActor @Published var exposureBias: Float = 0
    @MainActor @Published var exposureBiasRange: ClosedRange<Float> = -2...2
    @MainActor @Published var manualFocusEnabled = false
    @MainActor @Published var manualLensPosition: Float = 1
    @MainActor @Published var manualWBEnabled = false
    @MainActor @Published var wbTemperature: Float = 5600
    @MainActor @Published var focusExposureLocked = false

    @MainActor
    func setManualExposureEnabled(_ enabled: Bool) {
        manualExposureEnabled = enabled
        if enabled {
            // Seed from wherever auto had landed so manual
            // starts from a sane exposure, and learn the
            // active format's ranges for the panel's sliders.
            if let state = cameraEngine.manualControlState() {
                // The ISO is the film's now - manual
                // exposure dials the shutter only.
                manualISO = loadedStockID.ratedISO
                manualShutterSeconds = state.exposureSeconds
                manualISORange = state.minISO...state.maxISO
                manualShutterRange = state.minExposureSeconds...state.maxExposureSeconds
                exposureBiasRange = state.minExposureBias...state.maxExposureBias
            }
            applyManualExposure()
        } else {
            cameraEngine.setAutoExposure()
        }
    }

    @MainActor
    func applyManualExposure() {
        guard manualExposureEnabled else { return }
        // The ISO parameter is always the loaded film's
        // rating (kept in manualISO for the panel state).
        manualISO = loadedStockID.ratedISO
        cameraEngine.setManualExposure(iso: loadedStockID.ratedISO, seconds: manualShutterSeconds)
    }

    @MainActor
    func setExposureBias(_ bias: Float) {
        exposureBias = bias
        cameraEngine.setExposureBias(bias)
    }

    @MainActor
    func setManualFocusEnabled(_ enabled: Bool) {
        manualFocusEnabled = enabled
        if enabled {
            // Manual focus supersedes a tap lock (both hold
            // the lens; the device cannot tell them apart).
            focusExposureLocked = false
            if let state = cameraEngine.manualControlState() {
                manualLensPosition = state.lensPosition
            }
            applyManualFocus()
        } else {
            cameraEngine.setAutoFocus()
        }
    }

    @MainActor
    func applyManualFocus() {
        guard manualFocusEnabled else { return }
        // A hand on the slider supersedes a focus adopt
        // still in flight.
        focusAdoptGeneration += 1
        cameraEngine.setManualFocus(lensPosition: manualLensPosition)
    }

    private var focusAdoptGeneration = 0

    /// Adopt the distance autofocus finds at a point
    /// as the manual focus value (Jared, 2026-12-21 -
    /// invoked only by a tap while the focus gauge is
    /// open, where the tap's meaning is unambiguous).
    /// A scrub or a mode change cancels it; if the
    /// one-shot never settles, the previous position
    /// is restored untouched.
    @MainActor
    func adoptFocusDistance(at devicePoint: CGPoint) {
        guard manualFocusEnabled else { return }
        focusAdoptGeneration += 1
        let generation = focusAdoptGeneration
        let prior = manualLensPosition
        cameraEngine.adoptFocus(at: devicePoint) { [weak self] found in
            Task { @MainActor in
                guard let self, generation == self.focusAdoptGeneration,
                      self.manualFocusEnabled else { return }
                self.manualLensPosition = found ?? prior
                self.applyManualFocus()
            }
        }
    }

    /// The focus distance a lens position stands for,
    /// as a measurement (Jared, 2026-12-21) - the
    /// percentage is gone. The model is the thin-lens
    /// one every printed lens scale uses: focus power
    /// (diopters) is linear in lens travel, so
    /// distance = 1 / (maxDiopters x (1 - position)),
    /// anchored on the active lens's closest focus
    /// (the engine's table, read fresh so a lens
    /// switch is honoured). An estimate, like a lens
    /// barrel's printed scale; distances past ~20 m
    /// read as infinity, and infinity's label is its
    /// symbol.
    @MainActor
    func focusDistanceText(_ position: Float, compact: Bool) -> String {
        if position >= 0.995 { return "∞" }
        let minMeters = cameraEngine.manualControlState()?.minFocusDistance ?? 0.2
        let maxDiopters = 1.0 / Double(minMeters)
        let diopters = maxDiopters * (1.0 - Double(min(max(position, 0), 1)))
        guard diopters > 0 else { return "∞" }
        let meters = 1.0 / diopters
        if meters >= 20 { return "∞" }
        let gap = compact ? "" : " "
        if meters < 1 {
            return "\(Int((meters * 100).rounded()))\(gap)cm"
        }
        if meters < 9.95 {
            return String(format: "%.1f\(gap)m", meters)
        }
        return "\(Int(meters.rounded()))\(gap)m"
    }

    @MainActor
    func setManualWBEnabled(_ enabled: Bool) {
        manualWBEnabled = enabled
        if enabled {
            // Adopt the balance the camera is running
            // right now (Jared, 2026-12-21): the gauge
            // opens where the white balance actually is,
            // not at the stored default - the focus
            // enable has always adopted the live lens
            // position the same way.
            if let state = cameraEngine.manualControlState() {
                wbTemperature = min(8000, max(2500, state.whiteBalanceTemperature))
            }
            applyManualWB()
        } else {
            cameraEngine.setAutoWhiteBalance()
        }
    }

    @MainActor
    func applyManualWB() {
        guard manualWBEnabled else { return }
        cameraEngine.setWhiteBalanceTemperature(wbTemperature)
    }

    @MainActor
    func focusAndExpose(at devicePoint: CGPoint) {
        cameraEngine.focusAndExpose(at: devicePoint)
    }

    @MainActor
    func lockFocusAndExposure(at devicePoint: CGPoint) {
        focusExposureLocked = true
        cameraEngine.lockFocusAndExposure(at: devicePoint)
    }

    @MainActor
    func unlockFocusAndExposure() {
        focusExposureLocked = false
        cameraEngine.unlockFocusAndExposure()
    }

    // MARK: Live histogram

    @MainActor @Published var histogramRed: [Float] = []
    @MainActor @Published var histogramGreen: [Float] = []
    @MainActor @Published var histogramBlue: [Float] = []
    @MainActor @Published var histogramEnabled = false
    @MainActor @Published var layerMode: ViewfinderLayer = .off
    @MainActor @Published var peakingImage: CGImage?
    @MainActor @Published var depthImage: CGImage?

    @MainActor
    func setHistogramEnabled(_ enabled: Bool) {
        histogramEnabled = enabled
        cameraEngine.setHistogramEnabled(enabled)
    }

    @MainActor
    func setLayerMode(_ mode: ViewfinderLayer) {
        layerMode = mode
        cameraEngine.setLayerMode(mode)
    }

    /// Pinch stepping (the viewfinder's pinch
    /// recognizer): one lens up or down from the
    /// current one, clamped at both ends - no cycling
    /// (Jared, 2026-12-20). Returns true when a switch
    /// actually happened, so the caller can pop the
    /// haptic only then. The zoom button's label follows
    /// on its own: this is the same selectLens path the
    /// lens gauge uses, and nothing here opens the menu.
    @MainActor
    func stepLens(up: Bool) -> Bool {
        let count = lensOptionCount
        guard count > 1 else { return false }
        let target = currentLensIndex + (up ? 1 : -1)
        guard target >= 0, target < count else { return false }
        selectLens(at: target)
        return true
    }

    /// A camera switch resets the device itself to auto
    /// everything (configureDefaultFocusAndExposure); mirror
    /// that here so the panel never claims a state the
    /// device is not actually in.
    @MainActor
    func resetManualControls() {
        manualExposureEnabled = false
        manualFocusEnabled = false
        manualWBEnabled = false
        focusExposureLocked = false
        exposureBias = 0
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

    var lensOptionCount: Int { cameraEngine.lensOptionCount }
    var currentLensIndex: Int { cameraEngine.currentLensIndex }

    func selectLens(at index: Int) {
        cameraEngine.selectLens(at: index)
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

