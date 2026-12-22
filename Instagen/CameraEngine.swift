//
//  CameraEngine.swift
//  Instagen
//
//  Created by Assistant on 2025-09-18.
//

import AVFoundation
import Combine
import Photos
import UIKit

/// Encapsulates camera session ownership, device discovery, flash state, and still capture.
final class CameraEngine: NSObject, ObservableObject, AVCaptureSessionControlsDelegate {
    enum FlashMode: CaseIterable { case off, on, auto }

    // MARK: Published UI-facing state
    @Published private(set) var flashMode: FlashMode = .off
    @Published private(set) var availableCameras: [(label: String, uniqueID: String)] = []
    @Published private(set) var activeCameraID: String?
    /// The lens most recently asked for via switchCamera(to:), recorded
    /// synchronously on the caller's (main) thread before the switch
    /// dispatches to sessionQueue. activeCameraID only catches up when
    /// the switch lands, so anything that needs "the lens we are on or
    /// heading to" mid-switch (cycleLens) reads this instead.
    /// Main-thread access only, like the pill that consumes it.
    private var lastRequestedCameraID: String?

    var isUsingFrontCamera: Bool {
        currentVideoDeviceInput?.device.position == .front
    }

    // Physical orientation derived from gyroscope gravity data (bypasses orientation lock)
    var physicalOrientation: UIDeviceOrientation = .portrait

    // MARK: Session + IO
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private var isSessionConfigured = false

    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    /// Always in the session (configured below) but delegate-less
    /// until the print preview is switched on: it feeds
    /// FilmPreview.swift's viewfinder approximation. With no
    /// delegate attached it delivers nothing and costs the
    /// session nothing; the photo path never reads it.
    private let previewVideoOutput = AVCaptureVideoDataOutput()
    private var videoDevices: [AVCaptureDevice] = []
    private var currentVideoDeviceInput: AVCaptureDeviceInput?
    private var currentAudioDeviceInput: AVCaptureDeviceInput?
    private var photoCaptureProcessor: PhotoCaptureProcessor?
    private var videoRecordingTimer: Timer?
    @Published private(set) var videoRecordingStartTime: Date?
    private var currentRecordingURL: URL?
    private var videoRecordingDelegate: VideoRecordingDelegate?
    private var recordingStartedAt: Date?  // accessed on sessionQueue only

    struct ZoomPreset: Equatable {
        let label: String       // ".5x", "1x", "2x", "5x"
        let factor: CGFloat     // The videoZoomFactor value (= user-facing zoom on virtual devices)
    }

    @Published private(set) var currentZoomLevel: CGFloat = 1.0
    @Published private(set) var isCameraControlActive: Bool = false
    @Published private(set) var zoomPresets: [ZoomPreset] = []
    @Published private(set) var userFacingZoomRange: ClosedRange<CGFloat> = 0.5...10.0
    private var isVirtualBackCamera: Bool = false
    /// The raw videoZoomFactor that corresponds to the wide (1x) lens on a virtual device.
    /// User-facing zoom = videoZoomFactor / virtualWideZoomFactor.
    private var virtualWideZoomFactor: CGFloat = 1.0
    private var zoomObservation: NSKeyValueObservation?

    // Zoom coalescing — prevents sessionQueue backlog from rapid slider updates
    private let zoomLock = NSLock()
    private var _pendingRawZoom: CGFloat?
    private var _zoomInFlight = false

    @Published private(set) var isRecordingVideo: Bool = false
    @Published private(set) var videoRecordingProgress: Double = 0.0
    @Published private(set) var maxVideoRecordingDuration: TimeInterval = 10

    // Discovery list includes all standard camera types for maximum lens availability
    private let discoveryDeviceTypes: [AVCaptureDevice.DeviceType] = [
        .builtInTripleCamera,      // Pro models (ultra-wide + wide + telephoto in one virtual device)
        .builtInDualCamera,
        .builtInDualWideCamera,
        .builtInTrueDepthCamera,
        .builtInWideAngleCamera,
        .builtInUltraWideCamera,
        .builtInTelephotoCamera
    ]

    // MARK: External hooks
    var onHUDMessage: ((String) -> Void)?

    // Live histogram (HistogramSampler.swift): the sampler
    // bins the feed on its own queue; bins arrive here.
    var onHistogram: (([Float], [Float], [Float]) -> Void)? {
        didSet { histogramSampler.onBins = onHistogram }
    }
    private let histogramOutput = AVCaptureVideoDataOutput()
    private let histogramSampler = HistogramSampler()

    // Viewfinder layers (ViewfinderLayerSampler.swift):
    // peaking reads its own BGRA output, the depth map
    // a depth data output. Both are added once at
    // session configuration with their connections
    // disabled; setLayerMode enables one at a time.
    // Neither is in the capture path - the photo output
    // and its RAW configuration are never touched by a
    // layer toggle.
    var onLayerImage: ((ViewfinderLayer, CGImage) -> Void)? {
        didSet {
            layerSampler.onPeakingImage = { [weak self] image in self?.onLayerImage?(.peaking, image) }
            layerSampler.onDepthImage = { [weak self] image in self?.onLayerImage?(.depth, image) }
        }
    }
    private let layerVideoOutput = AVCaptureVideoDataOutput()
    private let depthDataOutput = AVCaptureDepthDataOutput()
    private let layerSampler = ViewfinderLayerSampler()
    var onCameraAccessDenied: (() -> Void)?
    var onLastPhoto: ((UIImage) -> Void)?
    var onCapture: ((CapturedPhoto) -> Void)?
    var onVideoRecordingFinished: ((URL) -> Void)?

    // Desired output size for captured stills (portrait 2:3) if you want to scale after cropping
    private let desiredTargetSize = CGSize(width: 1024, height: 1536)

    // MARK: Permissions + setup

    func prepare() async {
        let cameraOK = await checkCameraAuth()
        if !cameraOK {
            await MainActor.run { self.onCameraAccessDenied?() }
            return
        }

        await ensurePhotoAuth()

        if !isSessionConfigured {
            await configureSession()
        }
        // Notify that the session is ready; the app entry starts it
        // (the fork's only screen is the camera, always visible).
        NotificationCenter.default.post(name: .cameraSessionReady, object: nil)
    }

    /// Pre-warm the camera session without starting it.
    /// This performs authorization checks and session configuration on a background thread
    /// so the camera is ready to start instantly when needed.
    func prewarm() async {
        let cameraOK = await checkCameraAuth()
        if !cameraOK {
            await MainActor.run { self.onCameraAccessDenied?() }
            return
        }

        // Also check photo auth during prewarm to avoid permission dialogs during animation
        await ensurePhotoAuth()

        if !isSessionConfigured {
            await configureSession()
        }
        // Don't start the session yet - that happens when ContentView appears
    }

    private func checkCameraAuth() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    private func ensurePhotoAuth() async {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            _ = await withCheckedContinuation { (cont: CheckedContinuation<PHAuthorizationStatus, Never>) in
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
                    cont.resume(returning: newStatus)
                }
            }
        }
    }

    private func configureSession() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            sessionQueue.async {
                self.isSessionConfigured = true
                self.session.beginConfiguration()
                self.session.automaticallyConfiguresApplicationAudioSession = false
                self.session.sessionPreset = .inputPriority

                // Check user preference for default camera position
                let defaultToFront = UserDefaults.standard.bool(forKey: "settings.defaultToFrontCamera")
                let initialPosition: AVCaptureDevice.Position = defaultToFront ? .front : .back

                // Attempt to load the preferred device
                guard let device = self.bestDevice(position: initialPosition),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    self.onHUDMessage?("Failed to access camera")
                    cont.resume()
                    return
                }
                self.session.addInput(input)
                self.currentVideoDeviceInput = input
                self.selectBestPhotoFormat(for: device)
                self.pinZoomToUnity(for: device)
                DispatchQueue.main.async {
                    self.activeCameraID = device.uniqueID
                    self.lastRequestedCameraID = device.uniqueID
                }

                self.prepareAvailableCameras()

                if !self.session.outputs.contains(self.photoOutput) {
                    if self.session.canAddOutput(self.photoOutput) {
                        self.session.addOutput(self.photoOutput)
                    } else {
                        self.session.commitConfiguration()
                        self.onHUDMessage?("Failed to add photo output.")
                        cont.resume()
                        return
                    }
                }

                // Unlock full computational photography pipeline (Deep Fusion, multi-frame fusion, Smart HDR).
                // Without this, per-capture .quality is silently capped at .balanced.
                self.photoOutput.maxPhotoQualityPrioritization = .quality

                // Enable Apple ProRAW as a fallback RAW source. The RAW
                // format list is MODAL: ProRAW formats only appear in
                // availableRawPhotoPixelFormatTypes while this is on, and
                // Bayer RAW formats only appear while it is OFF - the flag
                // selects which family the list describes. (An earlier
                // version of this comment claimed Bayer formats "are listed
                // regardless"; that was wrong, and it is why every build
                // through round 2 only ever listed l64r.) This assertion is
                // just the starting state: ensureRawCapableFormat, at the
                // end of this configuration block, probes each physical
                // lens in both modes and leaves the flag matching the
                // winning mode.
                if self.photoOutput.isAppleProRAWSupported {
                    self.photoOutput.isAppleProRAWEnabled = true
                }

                // Enable responsive capture (rolling frame buffer) and zero shutter lag
                if self.photoOutput.isResponsiveCaptureSupported {
                    self.photoOutput.isResponsiveCaptureEnabled = true
                }
                if self.photoOutput.isFastCapturePrioritizationSupported {
                    self.photoOutput.isFastCapturePrioritizationEnabled = true
                }

                if !self.session.outputs.contains(self.movieOutput) {
                    if self.session.canAddOutput(self.movieOutput) {
                        self.session.addOutput(self.movieOutput)
                    } else {
                        self.session.commitConfiguration()
                        self.onHUDMessage?("Failed to add movie output.")
                        cont.resume()
                        return
                    }
                }

                // Print-preview feed (FilmPreview.swift): a plain
                // BGRA video data output. No delegate is set here -
                // the preview controller attaches its own when the
                // preview is enabled and detaches on disable, so
                // the capture path is untouched either way.
                if !self.session.outputs.contains(self.previewVideoOutput) {
                    self.previewVideoOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    self.previewVideoOutput.alwaysDiscardsLateVideoFrames = true
                    if self.session.canAddOutput(self.previewVideoOutput) {
                        self.session.addOutput(self.previewVideoOutput)
                    }
                }

                // Live histogram feed (HistogramSampler.swift):
                // its own BGRA output, delegate attached for
                // the session's life; the connection stays
                // disabled until the viewfinder's histogram
                // toggle enables it, so an off histogram
                // delivers no frames and costs nothing.
                if !self.session.outputs.contains(self.histogramOutput) {
                    self.histogramOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    self.histogramOutput.alwaysDiscardsLateVideoFrames = true
                    self.histogramOutput.setSampleBufferDelegate(self.histogramSampler,
                                                                  queue: self.histogramSampler.queue)
                    if self.session.canAddOutput(self.histogramOutput) {
                        self.session.addOutput(self.histogramOutput)
                        self.histogramOutput.connection(with: .video)?.isEnabled = self.histogramSampler.isEnabled
                    }
                }

                // Viewfinder layers feed (ViewfinderLayerSampler.swift):
                // a third BGRA output for peaking plus a depth
                // data output for the depth map, delegates
                // attached, connections disabled - setLayerMode
                // enables one at a time. If the active format
                // offers no depth, the depth output simply
                // never delivers; nothing forces a format
                // change for it.
                if !self.session.outputs.contains(self.layerVideoOutput) {
                    self.layerVideoOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    self.layerVideoOutput.alwaysDiscardsLateVideoFrames = true
                    self.layerVideoOutput.setSampleBufferDelegate(self.layerSampler,
                                                                   queue: self.layerSampler.queue)
                    if self.session.canAddOutput(self.layerVideoOutput) {
                        self.session.addOutput(self.layerVideoOutput)
                        self.layerVideoOutput.connection(with: .video)?.isEnabled = false
                    }
                }
                if !self.session.outputs.contains(self.depthDataOutput) {
                    self.depthDataOutput.setDelegate(self.layerSampler, callbackQueue: self.layerSampler.queue)
                    self.depthDataOutput.isFilteringEnabled = true
                    if self.session.canAddOutput(self.depthDataOutput) {
                        self.session.addOutput(self.depthDataOutput)
                        self.depthDataOutput.connection(with: .depthData)?.isEnabled = false
                    }
                }
                let depthCapableFormats = device.formats.filter { !$0.supportedDepthDataFormats.isEmpty }.count
                AppLogger.shared.log(.info, "Layers", "config: layerVideo in session=\(self.session.outputs.contains(self.layerVideoOutput)), depth in session=\(self.session.outputs.contains(self.depthDataOutput)), device=\(device.deviceType.rawValue), active format depth formats=\(device.activeFormat.supportedDepthDataFormats.count), depth-capable formats on device=\(depthCapableFormats)/\(device.formats.count)")
                self.layerSampler.orientationProvider = { [weak self] in
                    (self?.currentVideoRotationAngle() ?? 90, self?.isUsingFrontCamera ?? false)
                }

                self.configureDepthDelivery()
                self.configureDefaultFocusAndExposure(for: device)
                self.configureVideoStabilization()
                // Last step before commit, with the photo output in the
                // session and every output switch set: make sure the
                // active format actually offers RAW (see
                // ensureRawCapableFormat). selectBestPhotoFormat picks
                // on video criteria and can land on a RAW-less format.
                self.ensureRawCapableFormat(for: device)

                // One-time joint census: can any device
                // offer ProRAW and depth together (the
                // portrait question)? Runs here, inside
                // the configuration block and before the
                // session starts, so its input rotations
                // are invisible.
                self.probeProRAWDepthSupport(currentDevice: device)

                self.session.commitConfiguration()

                if let device = self.currentVideoDeviceInput?.device {
                    self.observeZoomFactor(on: device)
                    self.configureCameraControls(for: device)
                }

                cont.resume()
            }
        }
    }

    func startSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    // MARK: Flash

    var flashIcon: String {
        switch flashMode {
        case .off:  return "bolt.slash"
        case .on:   return "bolt.fill"
        case .auto: return "bolt.badge.a"
        }
    }

    var flashLabel: String {
        switch flashMode {
        case .off:  return "Flash Off"
        case .on:   return "Flash On"
        case .auto: return "Auto"
        }
    }

    func toggleFlashMode() {
        let all = FlashMode.allCases
        if let idx = all.firstIndex(of: flashMode) {
            flashMode = all[(idx + 1) % all.count]
        }
    }

    func setFlashMode(_ mode: FlashMode) {
        flashMode = mode
    }

    // MARK: Capture

    /// Whether the in-flight capture is riding the
    /// capture-time film-ISO pin (see capturePhoto):
    /// handleCaptureResult restores continuous auto
    /// exposure once the shot is in.
    private var capturePinApplied = false

    func capturePhoto() {
        // ISO priority, the way a film camera does it
        // (Jared, 2026-12-21): the loaded stock's ISO
        // is the capture's ISO and the shutter duration
        // does the adapting. The pin cannot live on the
        // device full-time: .custom mode does not
        // meter, so this morning's standing pin froze
        // the exposure outright - auto brightness never
        // worked, and every lens swap froze the fresh
        // device at its unconverged default duration
        // (the blowout in Jared's video). So the
        // viewfinder runs true continuous auto
        // exposure, and the pin is applied for the
        // capture alone: read the metered duration and
        // ISO, rescale the duration so the exposure
        // value survives the ISO change (duration x
        // meteredISO / filmISO, clamped to the
        // format's range), shoot custom, then restore
        // auto when the result lands. Manual exposure,
        // an AE lock and flash captures skip the pin:
        // the settings in force are already the user's
        // or the flash system's.
        let device = currentVideoDeviceInput?.device
        guard !manualExposureActive,
              flashMode == .off,
              let device,
              device.exposureMode == .continuousAutoExposure,
              device.isExposureModeSupported(.custom) else {
            performCapture()
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard let device = self.currentVideoDeviceInput?.device else {
                self.performCapture()
                return
            }
            do {
                try device.lockForConfiguration()
                let meteredDuration = device.exposureDuration
                let meteredISO = device.iso
                let format = device.activeFormat
                let targetISO = min(max(self.filmISO, format.minISO), format.maxISO)
                let range = Self.exposureDurationRange(for: format)
                let scaled = meteredDuration.seconds * Double(meteredISO / targetISO)
                let clamped = min(max(scaled, range.start.seconds), range.end.seconds)
                // The custom call must be made WHILE the
                // configuration lock is held: unlocking
                // first raises an AVFoundation exception
                // ("may not be called without first
                // successfully gaining exclusive
                // ownership") that no do/catch can catch -
                // it crashed every capture (Jared's crash,
                // read from his paused debugger,
                // 2026-12-21). The first version of this
                // pin unlocked one line too early.
                device.setExposureModeCustom(
                    duration: CMTime(seconds: clamped, preferredTimescale: 1_000_000),
                    iso: targetISO) { [weak self] _ in
                    self?.capturePinApplied = true
                    self?.sessionQueue.async { self?.performCapture() }
                }
                device.unlockForConfiguration()
            } catch {
                self.performCapture()
            }
        }
    }

    private func performCapture() {
        configureDepthDelivery()

        // Update photo output orientation based on device orientation
        if let connection = photoOutput.connection(with: .video) {
            let angle = currentVideoRotationAngle()
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }

        // Prefer a RAW capture (with a processed companion for the preview
        // image) so the film pipeline gets sensor data; fall back to the
        // standard processed-only settings when the active device/format
        // offers no RAW. PhotoCaptureProcessor buffers both deliveries.
        // Since the Bayer switch the active back device is a PHYSICAL
        // lens - but the first device run showed every physical lens
        // listing NO RAW formats at all, because the RAW list is a
        // per-active-format property and selectBestPhotoFormat chooses
        // on video criteria alone. Device activation now runs
        // ensureRawCapableFormat, which probes the device's formats
        // in both RAW modes (the list is modal: Bayer formats list
        // only with ProRAW disabled) and leaves the winning format
        // active with the flag in the winning mode; this read shows
        // what it left us with.
        let device = currentVideoDeviceInput?.device
        let rawFormat = preferredRawPixelFormatType()
        let isBayer = rawFormat.map { Self.bayerRawPixelFormatTypes.contains($0) } ?? false

        // Log the full RAW inventory the active device/format offers, so
        // a device run shows the decision inputs, not just the outcome.
        // The same inventory is appended to the carried diagnostics
        // line (rawOffered=) so a share package settles RAW questions
        // without the console log.
        let availableRaw = photoOutput.availableRawPhotoPixelFormatTypes
        let rawOfferedDescription = availableRaw.isEmpty ? "none" : availableRaw.map { Self.rawFormatCode($0) }.joined(separator: ",")
        AppLogger.shared.log(.debug, "Camera", "capture: device=\(Self.lensName(for: device)) available RAW formats: \(availableRaw.isEmpty ? "none" : availableRaw.map { Self.describeRawPixelFormat($0) }.joined(separator: ", "))")

        // Bayer RAW restriction: the device zoom factor must be exactly
        // 1.0 at capture. Physical lenses are pinned at activation and
        // no UI path can move them (setZoomLevel is virtual-only), so
        // this is a defensive re-pin - and it logs if it ever fires.
        if isBayer, let device, device.position == .back, device.videoZoomFactor != 1.0 {
            AppLogger.shared.log(.info, "Camera", "capture: videoZoomFactor was \(device.videoZoomFactor); pinning to 1.0 for Bayer RAW")
            pinZoomToUnity(for: device)
        }
        let settings: AVCapturePhotoSettings
        if let rawFormat {
            // (No `.heic` member on AVVideoCodecType in the iOS 26 SDK;
            // match the HEIC codec by its raw value instead.)
            let codec: AVVideoCodecType = photoOutput.availablePhotoCodecTypes.first { $0.rawValue == "heic" } ?? .jpeg
            settings = AVCapturePhotoSettings(
                rawPixelFormatType: rawFormat,
                processedFormat: [AVVideoCodecKey: codec.rawValue]
            )
        } else {
            settings = AVCapturePhotoSettings()
        }
        if let device = currentVideoDeviceInput?.device, device.hasFlash {
            switch flashMode {
            case .off:  settings.flashMode = .off
            case .on:   settings.flashMode = .on
            case .auto: settings.flashMode = .auto
            }
        }

        // Apply HDR/Quality preference (default to true if missing to ensure best quality).
        // Bayer RAW overrides it: AVFoundation requires .speed
        // prioritization for Bayer RAW captures, so with a Bayer format
        // selected the applied quality is .speed whatever the toggle
        // says. The toggle still governs ProRAW and processed captures.
        // (The Dec 16 HDR test shots settled the older question: both
        // toggle states kept their RAW negative - the toggle never
        // decided RAW survival.)
        let enableSmartHDR = UserDefaults.standard.object(forKey: "settings.enableSmartHDR") as? Bool ?? true
        settings.photoQualityPrioritization = isBayer ? .speed : (enableSmartHDR ? .quality : .balanced)

        // Manual exposure must be the capture's exposure.
        // With auto still-image stabilization left on, the
        // photo pipeline can substitute its own stabilized
        // composite for the dialled exposure - the
        // viewfinder honours the custom duration while the
        // photo comes out as if shot fast (Jared's 1-second
        // test, 2026-12-19: tack-sharp). In custom exposure
        // mode, the dialled settings rule.
        // Only a genuinely dialled exposure disables
        // it - an auto capture (including one riding
        // the capture-time film-ISO pin) keeps it.
        if let device, manualExposureActive {
            settings.isAutoStillImageStabilizationEnabled = false
        }

        // Capture-path instrumentation (2026-12-16): this one line
        // states the full settings side of the capture - active lens,
        // HDR toggle, the quality prioritization actually applied, the
        // requested RAW format with its family, and the full RAW
        // inventory the active device/format offered (rawOffered=).
        // It is logged here, carried on the CapturedPhoto, and written
        // into the shot's diagnostics by the development queue.
        let qualityDescription: String
        switch settings.photoQualityPrioritization {
        case .quality: qualityDescription = "quality"
        case .balanced: qualityDescription = "balanced"
        case .speed: qualityDescription = "speed"
        @unknown default: qualityDescription = "unknown(\(settings.photoQualityPrioritization.rawValue))"
        }
        // The device's exposure state at capture, carried
        // into the shot's diagnostics: settles "did the
        // capture honour the manual exposure" from the
        // share package alone (2026-12-19).
        let exposureDescription = device.map {
            "expMode=\($0.exposureMode.rawValue) expDur=\(String(format: "%.4f", $0.exposureDuration.seconds))s iso=\(Int($0.iso))"
        } ?? "expMode=?"
        let captureDiagnostics = "capture: device=\(Self.lensName(for: device)) smartHDR=\(enableSmartHDR ? "on" : "off") quality=\(qualityDescription) \(exposureDescription) rawFormat=\(Self.describeRawPixelFormat(rawFormat)) rawOffered=\(rawOfferedDescription)"
        AppLogger.shared.log(.info, "Camera", captureDiagnostics)

        if #available(iOS 16.0, *) {
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
        } else {
            settings.isHighResolutionPhotoEnabled = true
        }

        // Depth data delivery: never requested for a Bayer RAW capture.
        // Depth is a dual-camera / TrueDepth feature (single physical
        // lenses generally report isDepthDataDeliverySupported == false,
        // so configureDepthDelivery() has already left the output-level
        // switch off), and nothing in the film pipeline consumes depth
        // data - it is only stored, unread, by CameraOrchestrator.
        // Requesting it alongside RAW would also force the processed
        // render pipeline configuration that RAW capture restricts.
        // ProRAW and processed captures keep the previous behavior.
        if photoOutput.isDepthDataDeliverySupported {
            settings.isDepthDataDeliveryEnabled = !isBayer
            if isBayer {
                AppLogger.shared.log(.info, "Camera", "capture: depth data delivery disabled for Bayer RAW capture")
            }
        }

        // Log capture settings for diagnostics
        if let device = currentVideoDeviceInput?.device {
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            AppLogger.shared.log(.debug, "Camera", "Device format dimensions: \(dims.width)x\(dims.height)")
        }
        if #available(iOS 16.0, *) {
            AppLogger.shared.log(.debug, "Camera", "Max photo dimensions: \(settings.maxPhotoDimensions)")
        }

        let processor = PhotoCaptureProcessor(willCapturePhoto: nil,
                                              captureDiagnostics: captureDiagnostics) { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                self.handleCaptureResult(result)
            }
        }

        self.photoCaptureProcessor = processor
        photoOutput.capturePhoto(with: settings, delegate: processor)
    }

    @MainActor
    private func handleCaptureResult(_ result: Result<CapturedPhoto, Error>) {
        switch result {
        case .success(let capture):
            let cropped = process(image: capture.image)
            // The 2:3 crop applies to the preview image only. The RAW DNG
            // (when present) is carried through untouched at full sensor
            // size - for the film pipeline the crop is a print crop,
            // applied after development, not a capture crop. The
            // processed photo's delivered bytes ride along equally
            // untouched: they are the un-cropped "normal photo" the
            // lab keeps for RAW shots (see FilmShot.normalPhotoFilename).
            let output = CapturedPhoto(image: cropped, depthData: capture.depthData,
                                       rawImageData: capture.rawImageData,
                                       captureDiagnostics: capture.captureDiagnostics,
                                       processedImageData: capture.processedImageData)
            onLastPhoto?(output.image)
            onCapture?(output)
        case .failure(let error):
            onHUDMessage?("Capture failed: \(error.localizedDescription)")
        }
        // The capture-time film-ISO pin comes off as
        // soon as the shot is in: the viewfinder goes
        // back to true continuous auto exposure.
        if capturePinApplied {
            capturePinApplied = false
            sessionQueue.async { [weak self] in
                guard let self, !manualExposureActive,
                      let device = self.currentVideoDeviceInput?.device,
                      device.exposureMode == .custom else { return }
                do {
                    try device.lockForConfiguration()
                    applyContinuousAutoExposureLocked(device)
                    device.unlockForConfiguration()
                } catch { }
            }
        }
        self.photoCaptureProcessor = nil
    }

    // MARK: - Dynamic Audio Input for Video Recording

    /// Adds a microphone input to the capture session for video recording.
    /// Must be called on `sessionQueue`.
    private func addAudioInput() {
        guard currentAudioDeviceInput == nil,
              let audioDevice = AVCaptureDevice.default(for: .audio),
              let audioInput = try? AVCaptureDeviceInput(device: audioDevice) else { return }
        session.beginConfiguration()
        if session.canAddInput(audioInput) {
            session.addInput(audioInput)
            currentAudioDeviceInput = audioInput
        }
        session.commitConfiguration()
    }

    /// Removes the microphone input from the capture session after recording.
    /// Must be called on `sessionQueue`.
    private func removeAudioInput() {
        guard let audioInput = currentAudioDeviceInput else { return }
        session.beginConfiguration()
        session.removeInput(audioInput)
        session.commitConfiguration()
        currentAudioDeviceInput = nil
    }

    func startVideoRecording(to fileURL: URL, maxDuration: TimeInterval = 10) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard !self.movieOutput.isRecording else { return }

            // Configure audio session for recording and add microphone input
            let audioSession = AVAudioSession.sharedInstance()
            try? audioSession.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetooth])
            try? audioSession.setActive(true)
            self.addAudioInput()

            // Set video orientation before starting recording
            if let connection = self.movieOutput.connection(with: .video) {
                let angle = self.currentVideoRotationAngle()
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }

            self.movieOutput.maxRecordedDuration = CMTimeMakeWithSeconds(maxDuration, preferredTimescale: 600)
            self.currentRecordingURL = fileURL

            if FileManager.default.fileExists(atPath: fileURL.path) {
                try? FileManager.default.removeItem(at: fileURL)
            }

            // Create a non-isolated delegate to avoid MainActor conformance issues
            // Store as instance property so it stays alive for the duration of recording
            self.videoRecordingDelegate = VideoRecordingDelegate { [weak self] url, error in
                DispatchQueue.main.async {
                    self?.finishVideoRecording(url: url, error: error)
                }
            }

            self.recordingStartedAt = Date()

            // Hop to the main actor to use the main-actor-isolated delegate conformance in Swift 6
            Task { @MainActor in
                self.movieOutput.startRecording(to: fileURL, recordingDelegate: self.videoRecordingDelegate!)
            }

            DispatchQueue.main.async {
                self.beginVideoProgress(maxDuration: maxDuration)
            }
        }
    }

    func stopVideoRecording() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.movieOutput.isRecording else { return }

            // Enforce 1-second minimum recording duration
            let minDuration: TimeInterval = 1.0
            if let start = self.recordingStartedAt {
                let elapsed = Date().timeIntervalSince(start)
                if elapsed < minDuration {
                    let remaining = minDuration - elapsed
                    self.sessionQueue.asyncAfter(deadline: .now() + remaining) { [weak self] in
                        guard let self else { return }
                        if self.movieOutput.isRecording {
                            self.movieOutput.stopRecording()
                        }
                    }
                    return
                }
            }

            self.movieOutput.stopRecording()
        }
    }

    @MainActor
    private func beginVideoProgress(maxDuration: TimeInterval) {
        videoRecordingTimer?.invalidate()
        maxVideoRecordingDuration = maxDuration
        videoRecordingStartTime = Date()
        videoRecordingProgress = 0.0
        isRecordingVideo = true

        // Timer only for auto-stop at max duration; progress is computed
        // in IntelligenceGlowView's TimelineView from videoRecordingStartTime.
        videoRecordingTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard let start = self.videoRecordingStartTime else { return }
            let elapsed = Date().timeIntervalSince(start)
            if elapsed >= maxDuration, self.movieOutput.isRecording {
                self.stopVideoRecording()
            }
        }
    }

    @MainActor
    private func endVideoProgress() {
        videoRecordingTimer?.invalidate()
        videoRecordingTimer = nil
        videoRecordingStartTime = nil
        isRecordingVideo = false
        videoRecordingProgress = 0.0
    }

    @MainActor
    private func finishVideoRecording(url: URL, error: Error?) {
        // Remove microphone and restore ambient audio so background music resumes
        sessionQueue.async { [weak self] in
            self?.removeAudioInput()
            let audioSession = AVAudioSession.sharedInstance()
            try? audioSession.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try? audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        }
        self.endVideoProgress()
        self.videoRecordingDelegate = nil
        self.recordingStartedAt = nil
        if let error = error {
            let nserror = error as NSError
            let successfullyFinished = nserror.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false
            if !successfullyFinished {
                self.onHUDMessage?("Video capture failed: \(error.localizedDescription)")
                return
            }
        }
        self.onVideoRecordingFinished?(url)
    }

    func process(image: UIImage) -> UIImage {
        let normalized = image.normalizedOrientation()
        let isLandscape = normalized.size.width > normalized.size.height
        return centerCropToAspect(normalized, aspectWidth: isLandscape ? 3 : 2, aspectHeight: isLandscape ? 2 : 3)
    }

    // Center-crop to a specific aspect (e.g., 2:3 portrait) without scaling.
    private func centerCropToAspect(_ image: UIImage, aspectWidth: CGFloat, aspectHeight: CGFloat) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let pixelW = CGFloat(cg.width)
        let pixelH = CGFloat(cg.height)
        let targetAspect = aspectWidth / aspectHeight
        let imageAspect = pixelW / pixelH

        let cropRect: CGRect
        if imageAspect > targetAspect {
            // Image is wider than target; trim sides
            let newW = pixelH * targetAspect
            let x = (pixelW - newW) / 2.0
            cropRect = CGRect(x: x, y: 0, width: newW, height: pixelH)
        } else {
            // Image is taller than target; trim top/bottom
            let newH = pixelW / targetAspect
            let y = (pixelH - newH) / 2.0
            cropRect = CGRect(x: 0, y: y, width: pixelW, height: newH)
        }

        guard let cropped = cg.cropping(to: cropRect.integral) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: .up)
    }

    // MARK: Camera switching

    func switchCamera() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let currentPos = self.currentVideoDeviceInput?.device.position ?? .back
            let newPos: AVCaptureDevice.Position = (currentPos == .back) ? .front : .back

            guard let newDevice = self.bestDevice(position: newPos) else { return }

            do {
                let newInput = try AVCaptureDeviceInput(device: newDevice)
                self.session.beginConfiguration()
                self.removeAllVideoInputs()
                if self.session.canAddInput(newInput) {
                    self.session.addInput(newInput)
                    self.currentVideoDeviceInput = newInput
                    self.selectBestPhotoFormat(for: newDevice)
                    self.ensureRawCapableFormat(for: newDevice)
                    let virtualTypes: Set<AVCaptureDevice.DeviceType> = [
                        .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera
                    ]
                    let isVirtual = virtualTypes.contains(newDevice.deviceType)
                    let settledZoom = self.baseMultiplier(for: newDevice)
                    DispatchQueue.main.async {
                        self.activeCameraID = newDevice.uniqueID
                        self.lastRequestedCameraID = newDevice.uniqueID
                        // Publish the settled zoom in the same block as
                        // the camera ID: the footer pill gates its lens
                        // label on the two agreeing, and publishing them
                        // separately lets it transiently show the wrong
                        // lens (see cycleLens).
                        if !isVirtual {
                            self.currentZoomLevel = settledZoom
                        }
                    }
                }
                self.configureDepthDelivery()
                self.configureDefaultFocusAndExposure(for: newDevice)
                self.configureVideoStabilization()
                self.session.commitConfiguration()

                // Reset zoom to 1x (wide lens) and rebuild presets for the new device
                if newPos == .back {
                    self.prepareAvailableCameras()
                    // Set zoom to the wide lens factor on virtual back cameras
                    if self.isVirtualBackCamera {
                        do {
                            try newDevice.lockForConfiguration()
                            newDevice.videoZoomFactor = self.virtualWideZoomFactor
                            newDevice.unlockForConfiguration()
                        } catch {}
                    } else {
                        // Physical back lens: pin to its native framing
                        // (Bayer RAW requires videoZoomFactor == 1.0).
                        self.pinZoomToUnity(for: newDevice)
                    }
                } else {
                    self.isVirtualBackCamera = false
                    self.virtualWideZoomFactor = 1.0
                    DispatchQueue.main.async { self.zoomPresets = [] }
                }

                self.observeZoomFactor(on: newDevice)
                self.configureCameraControls(for: newDevice)
            } catch {
                self.onHUDMessage?("Failed to switch camera")
            }
        }
    }

    func switchCamera(to uniqueID: String) {
        guard let device = videoDevices.first(where: { $0.uniqueID == uniqueID }) else {
            AppLogger.shared.log(.error, "Camera", "Device not found: \(uniqueID)")
            return
        }

        // Record the request synchronously (all callers are on the
        // main thread): cycleLens() derives the "next" lens from this,
        // so rapid pill taps advance from the lens actually being
        // switched to, not from the still-stale activeCameraID.
        lastRequestedCameraID = uniqueID

        AppLogger.shared.log(.info, "Camera", "Switching to device: \(device.deviceType.rawValue), uniqueID: \(uniqueID)")

        sessionQueue.async {
            do {
                let newInput = try AVCaptureDeviceInput(device: device)
                self.session.beginConfiguration()
                self.removeAllVideoInputs()
                if self.session.canAddInput(newInput) {
                    self.session.addInput(newInput)
                    self.currentVideoDeviceInput = newInput
                    self.selectBestPhotoFormat(for: device)
                    self.pinZoomToUnity(for: device)
                    self.ensureRawCapableFormat(for: device)
                    AppLogger.shared.log(.info, "Camera", "Input changed successfully")
                }
                self.configureDepthDelivery()
                self.configureDefaultFocusAndExposure(for: device)
                self.configureVideoStabilization()
                self.session.commitConfiguration()
                self.observeZoomFactor(on: device)
                self.configureCameraControls(for: device)

                let virtualTypes: Set<AVCaptureDevice.DeviceType> = [
                    .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera
                ]
                let isVirtual = virtualTypes.contains(device.deviceType)
                let settledZoom = self.baseMultiplier(for: device)
                DispatchQueue.main.async {
                    self.activeCameraID = uniqueID
                    self.lastRequestedCameraID = uniqueID
                    // Same-block publish of the settled zoom, as in
                    // switchCamera(): the footer pill's lens label is
                    // gated on activeCameraID and currentZoomLevel
                    // agreeing.
                    if !isVirtual {
                        self.currentZoomLevel = settledZoom
                    }
                    AppLogger.shared.log(.info, "Camera", "Updated state - activeID: \(uniqueID)")
                }
            } catch {
                AppLogger.shared.log(.error, "Camera", "Failed to switch camera: \(error)")
                self.onHUDMessage?("Failed to switch camera")
            }
        }
    }

    // Build zoom presets from the virtual device, or fall back to physical camera enumeration.
    func prepareAvailableCameras() {
        let discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: discoveryDeviceTypes,
            mediaType: .video,
            position: .unspecified
        )

        // Keep a master list for ID lookups when switching by uniqueID
        videoDevices = discoverySession.devices

        // Check if the current back camera is a virtual multi-camera device
        if let device = currentVideoDeviceInput?.device, device.position == .back {
            let virtualTypes: Set<AVCaptureDevice.DeviceType> = [
                .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera
            ]
            if virtualTypes.contains(device.deviceType) {
                isVirtualBackCamera = true
                buildZoomPresets(for: device)
                AppLogger.shared.log(.info, "Camera", "Using virtual device: \(device.deviceType.rawValue), presets: \(zoomPresets.map { $0.label })")

                // Still populate availableCameras as empty since we use zoomPresets instead
                DispatchQueue.main.async {
                    self.availableCameras = []
                }
                return
            }
        }

        // Legacy path: physical camera enumeration for non-virtual devices
        isVirtualBackCamera = false
        DispatchQueue.main.async { self.zoomPresets = [] }

        var backDevices = discoverySession.devices.filter { $0.position == .back }

        // Remove virtual device types from the physical camera list
        backDevices.removeAll { d in
            [.builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera].contains(d.deviceType)
        }

        func rank(_ d: AVCaptureDevice) -> Int {
            switch d.deviceType {
            case .builtInUltraWideCamera: return 0
            case .builtInWideAngleCamera: return 1
            case .builtInTelephotoCamera: return 2
            default: return 3
            }
        }
        backDevices.sort { rank($0) < rank($1) }

        var cameras: [(label: String, uniqueID: String)] = []
        for device in backDevices {
            let label: String
            switch device.deviceType {
            case .builtInUltraWideCamera:
                label = ".5x"
            case .builtInWideAngleCamera:
                label = "1x"
            case .builtInTelephotoCamera:
                let fov = device.activeFormat.videoFieldOfView
                label = fov < 30 ? "5x" : "2x"
            default:
                label = "Back"
            }
            cameras.append((label: label, uniqueID: device.uniqueID))
            AppLogger.shared.log(.debug, "Camera", "Added \(label) lens (deviceType: \(device.deviceType.rawValue))")
        }

        AppLogger.shared.log(.info, "Camera", "Final camera list (legacy): \(cameras.map { $0.label }.joined(separator: ", "))")

        DispatchQueue.main.async {
            self.availableCameras = cameras
            if self.activeCameraID == nil, let firstID = cameras.first?.uniqueID {
                self.activeCameraID = firstID
                self.switchCamera(to: firstID)
            }
        }
    }

    /// Build zoom presets from a virtual device's switchover factors.
    /// Presets store user-facing zoom values (0.5x, 1x, 2x, 5x) in `factor`.
    private func buildZoomPresets(for device: AVCaptureDevice) {
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }

        // Determine the raw videoZoomFactor that corresponds to the wide (1x) lens.
        // On triple/dual-wide cameras, ultra-wide is the base so the first switchover = wide lens.
        // On dual camera (wide + tele), wide is the base so wideZoomFactor = 1.0.
        let wideZoomFactor: CGFloat
        if (device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera),
           let firstSwitchOver = switchOvers.first {
            wideZoomFactor = firstSwitchOver
        } else {
            wideZoomFactor = 1.0
        }
        self.virtualWideZoomFactor = wideZoomFactor

        AppLogger.shared.log(.debug, "Camera", "Virtual device wide zoom factor: \(wideZoomFactor), switchovers: \(switchOvers)")

        var presets: [ZoomPreset] = []

        // Ultra-wide preset from minAvailableVideoZoomFactor
        let minFactor = device.minAvailableVideoZoomFactor
        let userFacingMin = minFactor / wideZoomFactor
        if userFacingMin < 1.0 {
            let label = abs(userFacingMin - 0.5) < 0.05 ? ".5x" : String(format: "%.1fx", userFacingMin)
            presets.append(ZoomPreset(label: label, factor: userFacingMin))
        }

        // Wide preset (always 1x user-facing)
        presets.append(ZoomPreset(label: "1x", factor: 1.0))

        // Telephoto presets from switchover factors beyond the wide lens
        for rawFactor in switchOvers {
            if rawFactor <= wideZoomFactor { continue } // skip the wide switchover itself
            let userFacing = rawFactor / wideZoomFactor
            let label: String
            if userFacing == floor(userFacing) {
                label = "\(Int(userFacing))x"
            } else {
                label = String(format: "%.1fx", userFacing)
            }
            presets.append(ZoomPreset(label: label, factor: userFacing))
        }

        // Compute user-facing zoom range
        let minUser = device.minAvailableVideoZoomFactor / wideZoomFactor
        let maxUser = device.maxAvailableVideoZoomFactor / wideZoomFactor
        let range = minUser...maxUser

        DispatchQueue.main.async {
            self.zoomPresets = presets
            self.userFacingZoomRange = range
        }
    }

    /// Set zoom to a specific user-facing level (e.g. 0.5 = ultra-wide, 1.0 = wide, 2.0 = telephoto).
    /// Coalesces rapid updates so at most one lock/unlock cycle is in-flight on sessionQueue.
    func setZoomLevel(_ level: CGFloat) {
        guard isVirtualBackCamera else { return }
        let rawTarget = level * virtualWideZoomFactor

        zoomLock.lock()
        _pendingRawZoom = rawTarget
        let shouldDispatch = !_zoomInFlight
        if shouldDispatch { _zoomInFlight = true }
        zoomLock.unlock()

        if shouldDispatch {
            sessionQueue.async { [weak self] in
                self?.drainPendingZoom()
            }
        }
    }

    private func drainPendingZoom() {
        zoomLock.lock()
        guard let target = _pendingRawZoom else {
            _zoomInFlight = false
            zoomLock.unlock()
            return
        }
        _pendingRawZoom = nil
        zoomLock.unlock()

        guard let device = currentVideoDeviceInput?.device else {
            zoomLock.lock()
            _zoomInFlight = false
            zoomLock.unlock()
            return
        }

        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                          min(target, device.maxAvailableVideoZoomFactor))
            device.unlockForConfiguration()
        } catch {
            AppLogger.shared.log(.error, "Camera", "Failed to set zoom level: \(error)")
        }

        // If more updates arrived while we were applying, drain again immediately
        zoomLock.lock()
        let hasMore = _pendingRawZoom != nil
        if !hasMore { _zoomInFlight = false }
        zoomLock.unlock()

        if hasMore {
            drainPendingZoom()
        }
    }

    /// The lens stops the lens menu offers: the zoom
    /// presets on a virtual device, the physical cameras
    /// otherwise.
    var lensOptionCount: Int {
        isVirtualBackCamera ? zoomPresets.count : availableCameras.count
    }

    /// Where the camera currently sits among the lens
    /// options: the preset nearest the live zoom factor,
    /// or the last requested physical camera (a switch
    /// lands asynchronously, so the requested lens is the
    /// truth mid-switch - the same rule cycleLens uses).
    var currentLensIndex: Int {
        if isVirtualBackCamera {
            let presets = zoomPresets
            guard !presets.isEmpty else { return 0 }
            return presets.enumerated()
                .min(by: { abs($0.element.factor - currentZoomLevel) < abs($1.element.factor - currentZoomLevel) })?
                .offset ?? 0
        }
        let currentID = lastRequestedCameraID ?? activeCameraID
        return availableCameras.firstIndex(where: { $0.uniqueID == currentID }) ?? 0
    }

    /// Select a lens directly (the lens menu's scrub and
    /// taps): the preset at the index on a virtual device,
    /// the physical camera at the index otherwise.
    func selectLens(at index: Int) {
        if isVirtualBackCamera {
            let presets = zoomPresets
            guard presets.indices.contains(index) else { return }
            let rawTarget = presets[index].factor * virtualWideZoomFactor
            sessionQueue.async {
                guard let device = self.currentVideoDeviceInput?.device else { return }
                do {
                    try device.lockForConfiguration()
                    device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                                  min(rawTarget, device.maxAvailableVideoZoomFactor))
                    device.unlockForConfiguration()
                } catch {
                    AppLogger.shared.log(.error, "Camera", "Failed to set zoom factor: \(error)")
                }
            }
        } else {
            let cams = availableCameras
            guard cams.indices.contains(index) else { return }
            switchCamera(to: cams[index].uniqueID)
        }
    }

    /// Cycle through lens presets (virtual device) or physical cameras (legacy).
    func cycleLens() {
        if isVirtualBackCamera {
            let presets = zoomPresets
            guard !presets.isEmpty else { return }
            let current = currentZoomLevel  // user-facing zoom
            let nearestIdx = presets.enumerated()
                .min(by: { abs($0.element.factor - current) < abs($1.element.factor - current) })?
                .offset ?? 0
            let nextIdx = (nearestIdx + 1) % presets.count
            // Convert user-facing factor back to raw videoZoomFactor
            let rawTarget = presets[nextIdx].factor * virtualWideZoomFactor

            sessionQueue.async {
                guard let device = self.currentVideoDeviceInput?.device else { return }
                do {
                    try device.lockForConfiguration()
                    device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                                  min(rawTarget, device.maxAvailableVideoZoomFactor))
                    device.unlockForConfiguration()
                } catch {
                    AppLogger.shared.log(.error, "Camera", "Failed to set zoom factor: \(error)")
                }
            }
        } else {
            // Legacy: cycle through physical cameras. Advance from the
            // last REQUESTED lens, not activeCameraID: a switch lands
            // asynchronously (sessionQueue work, then a main-queue
            // publish), so a second tap during the switch would
            // otherwise re-derive "next" from the pre-switch lens and
            // land one lens short of where the user counted to.
            let cams = availableCameras
            guard !cams.isEmpty else { return }
            let currentID = lastRequestedCameraID ?? activeCameraID
            let currentIndex = cams.firstIndex(where: { $0.uniqueID == currentID }) ?? -1
            let nextIndex = (currentIndex + 1) % cams.count
            switchCamera(to: cams[nextIndex].uniqueID)
        }
    }

    @MainActor
    func seedPreviewState(cameras: [(label: String, uniqueID: String)], activeID: String?) {
        availableCameras = cameras
        activeCameraID = activeID
    }

    // MARK: Helpers

    private func removeAllVideoInputs() {
        for input in session.inputs {
            if let deviceInput = input as? AVCaptureDeviceInput,
                deviceInput.device.hasMediaType(.video) {
                session.removeInput(deviceInput)
            }
        }
    }

    private func bestDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: discoveryDeviceTypes,
            mediaType: .video,
            position: position
        )

        if position == .front {
            // Prefer TrueDepth for front camera, then fall back to wide
            if let trueDepth = discoverySession.devices.first(where: { $0.deviceType == .builtInTrueDepthCamera }) {
                return trueDepth
            }
            if let wide = discoverySession.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) {
                return wide
            }
        } else {
            // Back cameras: prefer PHYSICAL lenses. The virtual
            // multi-camera devices (triple / dual-wide / dual) offer no
            // Bayer RAW formats at all - with ProRAW enabled they list
            // only ProRAW (l64r), whose baked-in processing lifts blacks
            // and caps highlights before the film engine ever sees the
            // scene. True Bayer RAW requires driving the physical
            // devices individually (the legacy lens-switching path), so
            // the wide lens is the default and the other physical
            // lenses are reached through switchCamera(to:). The virtual
            // devices remain as a last-resort fallback so the camera
            // still opens on hardware with no discoverable physical
            // back lens.
            if let wide = discoverySession.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) {
                return wide         // 1x - the default lens
            }
            if let ultraWide = discoverySession.devices.first(where: { $0.deviceType == .builtInUltraWideCamera }) {
                return ultraWide    // .5x
            }
            if let tele = discoverySession.devices.first(where: { $0.deviceType == .builtInTelephotoCamera }) {
                return tele         // 2x / 5x depending on model
            }
            if let triple = discoverySession.devices.first(where: { $0.deviceType == .builtInTripleCamera }) {
                return triple       // Virtual fallback (ProRAW only)
            }
            if let dualWide = discoverySession.devices.first(where: { $0.deviceType == .builtInDualWideCamera }) {
                return dualWide     // Virtual fallback (ProRAW only)
            }
            if let dual = discoverySession.devices.first(where: { $0.deviceType == .builtInDualCamera }) {
                return dual         // Virtual fallback (ProRAW only)
            }
        }

        return discoverySession.devices.first ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
    }

    private func selectBestPhotoFormat(for device: AVCaptureDevice) {
        // With .inputPriority preset, we manually select the format that Apple flags
        // as best for photo quality. This unlocks the highest-tier algorithms.
        let targetFPS: Double = 24
        let candidates = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let mediaType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let supports24 = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= targetFPS && $0.maxFrameRate >= targetFPS
            }
            // Only consider formats that support video (420v/420f), have reasonable resolution, and support 24fps
            return (mediaType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                    mediaType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) &&
                   dims.width >= 1920 && supports24
        }

        // Prefer formats flagged as highest photo quality, then largest resolution
        let best = candidates
            .sorted { a, b in
                let aHighQ = a.isHighestPhotoQualitySupported
                let bHighQ = b.isHighestPhotoQualitySupported
                if aHighQ != bHighQ { return aHighQ }
                let aDims = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                let bDims = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(aDims.width) * Int(aDims.height) > Int(bDims.width) * Int(bDims.height)
            }
            .first

        if let best = best {
            do {
                try device.lockForConfiguration()
                device.activeFormat = best
                // Lock frame rate to 24fps for cinematic video capture
                device.activeVideoMinFrameDuration = CMTimeMake(value: 1, timescale: Int32(targetFPS))
                device.activeVideoMaxFrameDuration = CMTimeMake(value: 1, timescale: Int32(targetFPS))
                device.unlockForConfiguration()
                let dims = CMVideoFormatDescriptionGetDimensions(best.formatDescription)
                AppLogger.shared.log(.debug, "Camera", "Selected format \(dims.width)x\(dims.height), highestPhotoQuality: \(best.isHighestPhotoQualitySupported), fps: \(targetFPS)")
            } catch {
                AppLogger.shared.log(.error, "Camera", "Failed to set format: \(error)")
            }
        }
    }

    private func configureDefaultFocusAndExposure(for device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            // Auto exposure starts as true continuous
            // auto exposure. (The film's ISO is honored
            // at capture time and in manual exposure -
            // never as a standing .custom pin, which
            // does not meter: see capturePhoto.) If a
            // manual exposure was somehow in force, the
            // orchestrator re-applies it after
            // activation, as it does on lens switches.
            applyContinuousAutoExposureLocked(device)
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.unlockForConfiguration()
        } catch { }
    }

    // MARK: Manual controls

    /// The loaded film's rated ISO (set by the
    /// orchestrator whenever the stock changes). It is
    /// the capture's ISO: on the auto path it is
    /// applied for the capture alone, with the duration
    /// rescaled to hold the metered exposure (see
    /// capturePhoto); on the manual path the
    /// orchestrator's manual exposure carries it. It is
    /// never a standing device pin - .custom mode does
    /// not meter, so a standing pin froze the exposure
    /// and killed auto brightness outright (Jared's
    /// lens-swap blowout, 2026-12-21).
    private(set) var filmISO: Float = 160

    /// True only while a genuinely dialled manual
    /// exposure is in force (setManualExposure). Every
    /// "is the user holding exposure manually" branch
    /// keys on this flag - tap metering, the AE lock
    /// and the capture stabilization rule.
    private var manualExposureActive = false

    /// Continuous auto exposure, applied to a device
    /// whose configuration lock the caller already
    /// holds.
    private func applyContinuousAutoExposureLocked(_ device: AVCaptureDevice) {
        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
    }

    /// Set the loaded film's rated ISO. No device
    /// write on the auto path (capturePhoto reads the
    /// value when it pins the capture); on the manual
    /// path the orchestrator re-applies the manual
    /// exposure with the new ISO (it owns the dialled
    /// duration).
    func setFilmISO(_ iso: Float) {
        sessionQueue.async { [weak self] in
            self?.filmISO = iso
        }
    }

    /// A snapshot of the active device's manual-control state
    /// and ranges, read by the orchestrator for the manual
    /// panel. Device property reads are safe from any thread;
    /// all writes go through sessionQueue, like the rest of
    /// the engine.
    struct ManualControlState {
        var iso: Float
        var exposureSeconds: Double
        var minISO: Float
        var maxISO: Float
        var minExposureSeconds: Double
        var maxExposureSeconds: Double
        var lensPosition: Float
        var minFocusDistance: Float
        var whiteBalanceTemperature: Float
        var exposureBias: Float
        var minExposureBias: Float
        var maxExposureBias: Float
    }

    /// Closest focus per device type, anchoring the
    /// manual focus distance readout's diopter model
    /// (Jared, 2026-12-21). No API publishes this; the
    /// anchors are the documented / commonly measured
    /// minima - the ultra wide's 2 cm macro is Apple's
    /// own published number. Virtual devices focus
    /// through their wide constituent, so they fall
    /// through to the wide anchor.
    private static func minFocusDistanceMeters(for deviceType: AVCaptureDevice.DeviceType) -> Float {
        switch deviceType {
        case .builtInUltraWideCamera: return 0.02
        case .builtInTelephotoCamera: return 1.2
        case .builtInTrueDepthCamera: return 0.25
        default: return 0.20
        }
    }

    /// The exposure-duration range the active format
    /// supports. Format exposes no exposure range of its
    /// own; the bounds are its frame-rate range - the
    /// fastest frame duration is the shortest exposure,
    /// the slowest frame duration the longest.
    private static func exposureDurationRange(for format: AVCaptureDevice.Format) -> CMTimeRange {
        guard let frameRange = format.videoSupportedFrameRateRanges.first else {
            return CMTimeRange(start: CMTime(value: 1, timescale: 1000),
                               end: CMTime(value: 1, timescale: 3))
        }
        return CMTimeRange(start: frameRange.minFrameDuration,
                           end: frameRange.maxFrameDuration)
    }

    func manualControlState() -> ManualControlState? {
        guard let device = currentVideoDeviceInput?.device else { return nil }
        let format = device.activeFormat
        let durationRange = Self.exposureDurationRange(for: format)
        return ManualControlState(
            iso: device.iso,
            exposureSeconds: device.exposureDuration.seconds,
            minISO: format.minISO,
            maxISO: format.maxISO,
            minExposureSeconds: durationRange.start.seconds,
            maxExposureSeconds: durationRange.end.seconds,
            lensPosition: device.lensPosition,
            minFocusDistance: Self.minFocusDistanceMeters(for: device.deviceType),
            // The balance the device is running right
            // now, read back from its current gains -
            // in auto they track the live adjustment, in
            // locked they are the locked gains.
            whiteBalanceTemperature: device.temperatureAndTintValues(for: device.deviceWhiteBalanceGains).temperature,
            exposureBias: device.exposureTargetBias,
            minExposureBias: device.minExposureTargetBias,
            maxExposureBias: device.maxExposureTargetBias)
    }

    /// Full manual exposure: the negative is exposed exactly
    /// as dialled (values clamped to the active format's
    /// ranges). ProRAW capture accepts custom exposure, and
    /// the film engine meters the negative it actually gets -
    /// manual exposure changes the negative, never the
    /// pipeline.
    func setManualExposure(iso: Float, seconds: Double) {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device else { return }
            self?.manualExposureActive = true
            let format = device.activeFormat
            let clampedISO = min(max(iso, format.minISO), format.maxISO)
            let durationRange = Self.exposureDurationRange(for: format)
            let clampedSeconds = min(max(seconds, durationRange.start.seconds),
                                     durationRange.end.seconds)
            do {
                try device.lockForConfiguration()
                device.setExposureModeCustom(
                    duration: CMTime(seconds: clampedSeconds, preferredTimescale: 1_000_000),
                    iso: clampedISO, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                AppLogger.shared.log(.error, "Camera", "Manual exposure failed: \(error)")
            }
        }
    }

    /// "Auto" exposure: true continuous auto exposure.
    /// The film's ISO is honored at capture time (see
    /// capturePhoto), not as a standing pin.
    func setAutoExposure() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentVideoDeviceInput?.device else { return }
            manualExposureActive = false
            do {
                try device.lockForConfiguration()
                applyContinuousAutoExposureLocked(device)
                device.unlockForConfiguration()
            } catch { }
        }
    }

    /// Exposure compensation in auto exposure: steers the
    /// auto system without taking it over.
    func setExposureBias(_ bias: Float) {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device else { return }
            let clamped = min(max(bias, device.minExposureTargetBias),
                              device.maxExposureTargetBias)
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch { }
        }
    }

    /// Tap-to-focus/expose, routed through the engine so the
    /// manual modes are respected: a system the user is
    /// holding manually (custom exposure, locked focus) is
    /// never stomped by a tap. Auto systems get a one-shot at
    /// the point, then return to their continuous modes -
    /// which keep the point as their aim - once the
    /// adjustment settles.
    func focusAndExpose(at devicePoint: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentVideoDeviceInput?.device else {
                AppLogger.shared.log(.error, "Camera",
                    "tap focus: no current device input - nothing applied")
                return
            }
            // Logged end to end (2026-12-20): Jared's taps
            // showed the reticle but the focus never moved,
            // and every step of this path used to be silent -
            // the same invisibility that hid the viewer's
            // missing data table. The log now names the
            // device, the point, the modes before and after,
            // and any guard that declines to act.
            AppLogger.shared.log(.info, "Camera",
                "tap focus: device=\(device.localizedName) point=(\(String(format: "%.3f", devicePoint.x)), \(String(format: "%.3f", devicePoint.y))) focusMode=\(device.focusMode.rawValue) focusPOI=\(device.isFocusPointOfInterestSupported) exposureMode=\(device.exposureMode.rawValue) exposurePOI=\(device.isExposurePointOfInterestSupported) lens=\(String(format: "%.3f", device.lensPosition))")
            do {
                try device.lockForConfiguration()
                if device.focusMode != .locked,
                   device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                } else {
                    AppLogger.shared.log(.info, "Camera",
                        "tap focus: FOCUS HALF DECLINED - focusMode=\(device.focusMode.rawValue) (0 means locked) focusPOI=\(device.isFocusPointOfInterestSupported)")
                }
                // The gate is the manual flag, not the
                // mode: a tap still gets its one-shot
                // meter at the point on the auto path.
                if !manualExposureActive,
                   device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                } else {
                    AppLogger.shared.log(.info, "Camera",
                        "tap focus: EXPOSURE HALF DECLINED - exposureMode=\(device.exposureMode.rawValue) (3 means custom) exposurePOI=\(device.isExposurePointOfInterestSupported)")
                }
                device.unlockForConfiguration()
                AppLogger.shared.log(.info, "Camera",
                    "tap focus: applied - focusMode now \(device.focusMode.rawValue), exposureMode now \(device.exposureMode.rawValue)")
            } catch {
                AppLogger.shared.log(.error, "Camera",
                    "tap focus: lockForConfiguration failed: \(error)")
            }
            self.restoreContinuousAfterSettle()
        }
    }

    /// Restore the continuous modes once the one-shot has
    /// genuinely settled. The first version checked at
    /// +0.6s and restored the moment the adjusting flags
    /// read false - but those flags lag: a one-shot that
    /// has not yet engaged reads as settled, so the
    /// restore could switch the mode back before the
    /// focus ever moved, cancelling the tap (Jared's
    /// report, 2026-12-20: the reticle showed, the focus
    /// never adjusted). Now the restore waits out a
    /// minimum dwell and needs TWO consecutive settled
    /// readings before it touches the modes.
    private func restoreContinuousAfterSettle(attempt: Int = 0,
                                              settledReadings: Int = 0) {
        sessionQueue.asyncAfter(deadline: .now() + (attempt == 0 ? 1.2 : 0.4)) { [weak self] in
            guard let self, let device = self.currentVideoDeviceInput?.device else { return }
            let adjusting = device.isAdjustingFocus || device.isAdjustingExposure
            if adjusting || settledReadings < 1 {
                if attempt < 10 {
                    self.restoreContinuousAfterSettle(
                        attempt: attempt + 1,
                        settledReadings: adjusting ? 0 : settledReadings + 1)
                }
                return
            }
            // A focus adopt owns the focus mode while it
            // runs - stand down rather than restoring
            // continuous under it (Jared, 2026-12-21).
            if self.focusAdoptInFlight { return }
            do {
                try device.lockForConfiguration()
                if device.focusMode == .autoFocus,
                   device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.exposureMode == .autoExpose {
                    // Back to continuous auto exposure.
                    applyContinuousAutoExposureLocked(device)
                }
                device.unlockForConfiguration()
                AppLogger.shared.log(.info, "Camera",
                    "tap focus: settled, continuous restored - lens=\(String(format: "%.3f", device.lensPosition)) focusMode=\(device.focusMode.rawValue) exposureMode=\(device.exposureMode.rawValue)")
            } catch { }
        }
    }

    /// Whether a focus adopt is in flight: the tap
    /// restore stands down while one runs, so the two
    /// settle-watchers never fight over the focus mode.
    private var focusAdoptInFlight = false

    /// Focus adopt for manual focus (Jared, 2026-12-21):
    /// a one-shot autofocus at the point - with the
    /// usual one-shot meter at the point alongside,
    /// unless exposure is manual - run even though the
    /// focus mode is locked. When the one-shot settles,
    /// the completion receives the lens position it
    /// found (the caller locks it in as the manual
    /// value); if it never settles, nil (the caller
    /// restores the previous position). Exposure is
    /// left as the tap flow leaves it: continuous auto.
    func adoptFocus(at devicePoint: CGPoint, completion: @escaping (Float?) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentVideoDeviceInput?.device else {
                completion(nil)
                return
            }
            self.focusAdoptInFlight = true
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                }
                if !self.manualExposureActive,
                   device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                }
                device.unlockForConfiguration()
            } catch {
                self.focusAdoptInFlight = false
                completion(nil)
                return
            }
            self.watchAdoptSettle(device: device, completion: completion)
        }
    }

    /// The adopt's settle watch, on the tap restore's
    /// discipline (a minimum dwell, then two consecutive
    /// settled readings) with one addition: the lens
    /// position itself must be stable between readings -
    /// the adjusting flags alone can read settled while
    /// the lens is still creeping.
    private func watchAdoptSettle(device: AVCaptureDevice, attempt: Int = 0,
                                  settledReadings: Int = 0, lastLens: Float? = nil,
                                  completion: @escaping (Float?) -> Void) {
        sessionQueue.asyncAfter(deadline: .now() + (attempt == 0 ? 1.0 : 0.4)) { [weak self] in
            guard let self else { return }
            // A device switch mid-adopt voids it.
            guard self.currentVideoDeviceInput?.device == device else {
                self.focusAdoptInFlight = false
                completion(nil)
                return
            }
            let lens = device.lensPosition
            let stable = lastLens.map { abs(lens - $0) <= 0.002 } ?? false
            if device.isAdjustingFocus || !stable {
                if attempt < 9 {
                    self.watchAdoptSettle(device: device, attempt: attempt + 1,
                                          settledReadings: 0, lastLens: lens,
                                          completion: completion)
                } else {
                    self.finishAdopt(device: device, found: nil, completion: completion)
                }
                return
            }
            if settledReadings < 1 {
                self.watchAdoptSettle(device: device, attempt: attempt + 1,
                                      settledReadings: settledReadings + 1, lastLens: lens,
                                      completion: completion)
                return
            }
            self.finishAdopt(device: device, found: lens, completion: completion)
        }
    }

    private func finishAdopt(device: AVCaptureDevice, found: Float?,
                             completion: @escaping (Float?) -> Void) {
        // Leave exposure as the tap flow leaves it:
        // continuous auto (the adopt's one-shot meter
        // was the point's reading, now released).
        do {
            try device.lockForConfiguration()
            if device.exposureMode == .autoExpose {
                applyContinuousAutoExposureLocked(device)
            }
            device.unlockForConfiguration()
        } catch { }
        focusAdoptInFlight = false
        completion(found)
    }

    /// Long-press lock: hold focus and exposure at a point.
    /// Only the auto systems lock - a manual system is
    /// already being held by the user.
    func lockFocusAndExposure(at devicePoint: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.focusMode != .locked,
                   device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                }
                if self?.manualExposureActive != true,
                   device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                }
                if device.focusMode != .locked,
                   device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                }
                if self?.manualExposureActive != true,
                   device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
                device.unlockForConfiguration()
            } catch { }
        }
    }

    /// Release a tap lock back to continuous auto. Manual
    /// exposure is never in the .locked state, so it is
    /// untouched; manual focus is guarded by the
    /// orchestrator, which supersedes the lock when manual
    /// focus engages.
    func unlockFocusAndExposure() {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.focusMode == .locked,
                   device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.exposureMode == .locked {
                    // Release to continuous auto
                    // exposure, like every auto restore.
                    self?.applyContinuousAutoExposureLocked(device)
                }
                device.unlockForConfiguration()
            } catch { }
        }
    }

    /// Manual focus: lens position 0 (closest) to 1
    /// (infinity).
    func setManualFocus(lensPosition: Float) {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                device.setFocusModeLocked(lensPosition: min(max(lensPosition, 0), 1),
                                          completionHandler: nil)
                device.unlockForConfiguration()
            } catch { }
        }
    }

    func setAutoFocus() {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device,
                  device.isFocusModeSupported(.continuousAutoFocus) else { return }
            do {
                try device.lockForConfiguration()
                device.focusMode = .continuousAutoFocus
                device.unlockForConfiguration()
            } catch { }
        }
    }

    /// Locked white balance from a temperature (tint
    /// neutral): gains are computed for this device and
    /// clamped to its maximum. The negative records the
    /// balance and the stocks grade on top of it - the
    /// digital equivalent of shooting under a filter.
    func setWhiteBalanceTemperature(_ kelvin: Float) {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device,
                  device.isWhiteBalanceModeSupported(.locked) else { return }
            let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: 0)
            var gains = device.deviceWhiteBalanceGains(for: values)
            let maxGain = device.maxWhiteBalanceGain
            gains.redGain = min(max(gains.redGain, 1), maxGain)
            gains.greenGain = min(max(gains.greenGain, 1), maxGain)
            gains.blueGain = min(max(gains.blueGain, 1), maxGain)
            do {
                try device.lockForConfiguration()
                device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                device.unlockForConfiguration()
            } catch { }
        }
    }

    func setAutoWhiteBalance() {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentVideoDeviceInput?.device,
                  device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) else { return }
            do {
                try device.lockForConfiguration()
                device.whiteBalanceMode = .continuousAutoWhiteBalance
                device.unlockForConfiguration()
            } catch { }
        }
    }

    // MARK: Live histogram

    /// Gate the histogram's frame delivery. The sampler
    /// also checks its own flag, so a frame already in
    /// flight when the toggle drops is discarded, not binned.
    func setHistogramEnabled(_ enabled: Bool) {
        histogramSampler.isEnabled = enabled
        sessionQueue.async { [weak self] in
            self?.histogramOutput.connection(with: .video)?.isEnabled = enabled
        }
    }

    // MARK: Viewfinder layers

    /// Turn one viewfinder layer on, or all off. The two
    /// layers are mutually exclusive (Jared, 2026-12-20):
    /// enabling one disables the other's feed, and off
    /// disables both. Only data-output connections
    /// change - the session is never reconfigured and
    /// the photo output is untouched, so RAW capture
    /// cannot be affected by a layer toggle.
    func setLayerMode(_ mode: ViewfinderLayer) {
        layerSampler.peakingEnabled = mode == .peaking
        layerSampler.depthEnabled = mode == .depth
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.layerVideoOutput.connection(with: .video)?.isEnabled = mode == .peaking
            self.depthDataOutput.connection(with: .depthData)?.isEnabled = mode == .depth
            let vc = self.layerVideoOutput.connection(with: .video)
            let dc = self.depthDataOutput.connection(with: .depthData)
            AppLogger.shared.log(.info, "Layers", "setLayerMode \(mode): video conn exists=\(vc != nil) enabled=\(vc?.isEnabled ?? false) active=\(vc?.isActive ?? false); depth conn exists=\(dc != nil) enabled=\(dc?.isEnabled ?? false) active=\(dc?.isActive ?? false)")
            if mode == .depth {
                // Census EVERY discovered device at runtime:
                // the session's devices have all read 0 so
                // far (wide at config, ultra-wide live), and
                // depth on modern iPhones is a dual/virtual
                // device feature - if any device in the list
                // reports depth formats, that device is the
                // depth layer's route.
                let census = self.videoDevices.map { dev in
                    "\(dev.deviceType.rawValue)=\(dev.formats.filter { !$0.supportedDepthDataFormats.isEmpty }.count)"
                }.joined(separator: ", ")
                AppLogger.shared.log(.info, "Layers", "depth all-device census: \(census)")
            }
        }
    }

    private func configureVideoStabilization() {
        for output in session.outputs {
            if let connection = output.connection(with: .video),
               connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .auto
            }
        }
    }

    // MARK: Zoom observation

    /// Returns the "user-facing" base zoom for a given device type.
    func baseMultiplier(for device: AVCaptureDevice) -> CGFloat {
        switch device.deviceType {
        case .builtInUltraWideCamera: return 0.5
        case .builtInWideAngleCamera, .builtInDualWideCamera: return 1.0
        case .builtInTelephotoCamera:
            let fov = device.activeFormat.videoFieldOfView
            return fov < 30 ? 5.0 : 2.0
        default: return 1.0
        }
    }

    private func observeZoomFactor(on device: AVCaptureDevice) {
        zoomObservation?.invalidate()
        if isVirtualBackCamera {
            // Virtual device: convert raw videoZoomFactor to user-facing zoom
            let wide = virtualWideZoomFactor
            DispatchQueue.main.async { self.currentZoomLevel = device.videoZoomFactor / wide }
            zoomObservation = device.observe(\.videoZoomFactor, options: [.new]) { [weak self] dev, _ in
                DispatchQueue.main.async { self?.currentZoomLevel = dev.videoZoomFactor / wide }
            }
        } else {
            // Legacy: physical camera base multiplier math
            let base = baseMultiplier(for: device)
            let nativeZoom = device.videoZoomFactor
            DispatchQueue.main.async { self.currentZoomLevel = base }
            zoomObservation = device.observe(\.videoZoomFactor, options: [.new]) { [weak self] dev, _ in
                let level = base * (dev.videoZoomFactor / nativeZoom)
                DispatchQueue.main.async { self?.currentZoomLevel = level }
            }
        }

    }

    // MARK: Camera Control (hardware button)

    private func configureCameraControls(for device: AVCaptureDevice) {
        guard session.supportsControls else { return }

        // Remove any existing controls (zoom slider, etc.)
        for control in session.controls {
            session.removeControl(control)
        }

        session.setControlsDelegate(self, queue: sessionQueue)
    }

    // MARK: AVCaptureSessionControlsDelegate

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        DispatchQueue.main.async { self.isCameraControlActive = true }
    }

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        DispatchQueue.main.async { self.isCameraControlActive = false }
    }

    private func configureDepthDelivery() {
        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = true
        } else {
            photoOutput.isDepthDataDeliveryEnabled = false
        }
    }

    // MARK: RAW format selection

    /// The 14-bit Bayer RAW pixel format types AVFoundation exposes.
    /// Anything else in `availableRawPhotoPixelFormatTypes` is an Apple
    /// ProRAW format (already demosaiced, linear DNG).
    private static let bayerRawPixelFormatTypes: [OSType] = [
        kCVPixelFormatType_14Bayer_RGGB,
        kCVPixelFormatType_14Bayer_BGGR,
        kCVPixelFormatType_14Bayer_GBRG,
        kCVPixelFormatType_14Bayer_GRBG
    ]

    /// Compact code for one RAW pixel format: the FourCC when all
    /// four bytes are printable ASCII, hex otherwise. No family
    /// suffix - used where space matters (the rawOffered= inventory
    /// in the capture diagnostics line, activation logs).
    private static func rawFormatCode(_ format: OSType) -> String {
        let bytes: [UInt8] = [24, 16, 8, 0].map { UInt8((format >> $0) & 0xFF) }
        if bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }),
           let fourCC = String(bytes: bytes, encoding: .ascii) {
            return fourCC
        }
        return String(format: "0x%08x", format)
    }

    /// Human-readable form of a RAW pixel format for the capture
    /// diagnostics line: the FourCC when all four bytes are printable
    /// ASCII, hex otherwise, suffixed with the format family (Bayer
    /// vs ProRAW, per the classification in
    /// `preferredRawPixelFormatType`). "none" when no RAW format was
    /// offered at all.
    private static func describeRawPixelFormat(_ format: OSType?) -> String {
        guard let format else { return "none" }
        let kind = bayerRawPixelFormatTypes.contains(format) ? "bayer" : "proraw"
        return "\(rawFormatCode(format)) (\(kind))"
    }

    /// Pin a physical back lens to its native framing
    /// (videoZoomFactor == 1.0). Bayer RAW capture requires the zoom
    /// factor to be exactly 1.0, and on a physical device any other
    /// value is digital zoom, which a fixed-lens film camera does not
    /// offer - focal length changes happen by switching lenses
    /// (switchCamera(to:)), never by zooming. No-op for the front
    /// camera and for virtual devices (their 1x lives at
    /// virtualWideZoomFactor, not 1.0).
    private func pinZoomToUnity(for device: AVCaptureDevice) {
        guard device.position == .back else { return }
        let virtualTypes: Set<AVCaptureDevice.DeviceType> = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera
        ]
        guard !virtualTypes.contains(device.deviceType) else { return }
        do {
            try device.lockForConfiguration()
            if device.videoZoomFactor != 1.0 {
                device.videoZoomFactor = 1.0
            }
            device.unlockForConfiguration()
        } catch {
            AppLogger.shared.log(.error, "Camera", "Failed to pin zoom to 1.0 for \(device.deviceType.rawValue): \(error)")
        }
    }

    /// Short lens name for the capture diagnostics line:
    /// "ultrawide" / "wide" / "tele" for the physical back lenses,
    /// "front" for any front device, "virtual" for the multi-camera
    /// fallback devices, "none" when there is no active device.
    private static func lensName(for device: AVCaptureDevice?) -> String {
        guard let device else { return "none" }
        if device.position == .front { return "front" }
        switch device.deviceType {
        case .builtInUltraWideCamera: return "ultrawide"
        case .builtInWideAngleCamera: return "wide"
        case .builtInTelephotoCamera: return "tele"
        case .builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera: return "virtual"
        default: return "other"
        }
    }

    /// The RAW pixel format to request for the next capture, if any.
    /// Recomputed per capture because the available formats change with
    /// the active device/format. Prefers true Bayer RAW (unmosaiced
    /// sensor data - what the film engine wants); falls back to ProRAW
    /// (enabled at session configure time) and returns nil when the
    /// active device/format offers no RAW at all.
    private func preferredRawPixelFormatType() -> OSType? {
        let available = photoOutput.availableRawPhotoPixelFormatTypes
        guard !available.isEmpty else { return nil }
        if let bayer = available.first(where: { Self.bayerRawPixelFormatTypes.contains($0) }) {
            return bayer
        }
        return available.first
    }

    // MARK: RAW-capable format assurance

    /// Turn ProRAW on if this configuration supports it and it is not
    /// already on. configureSession does this once, but the flag is
    /// only ever SET there: `isAppleProRAWSupported` is evaluated
    /// against whatever device/format is active at that moment, and
    /// the switch paths never re-assert it - so a configuration that
    /// evaluated "unsupported" at session setup (or whose format
    /// changed since) silently lists no ProRAW formats forever.
    /// Round 3 role: this is the state-restoration assertion - the
    /// front-camera path and ensureRawCapableFormat's settle steps
    /// use it to leave the flag in the pre-round-3 state (enabled if
    /// supported). The probe's per-format mode flips go through
    /// rawPixelFormatTypes(proRAWMode:) instead, which does not log.
    private func enableProRAWIfSupported() {
        if photoOutput.isAppleProRAWSupported, !photoOutput.isAppleProRAWEnabled {
            photoOutput.isAppleProRAWEnabled = true
            AppLogger.shared.log(.info, "Camera", "activate: ProRAW enabled for the current device/format (was off)")
        }
    }

    /// Read `availableRawPhotoPixelFormatTypes` for the currently
    /// active format in one of the output's two RAW modes. The list
    /// is MODAL: Apple's contract for `isAppleProRAWEnabled` is that
    /// the flag selects which RAW family the list describes -
    /// enabled -> Apple ProRAW formats only; disabled -> Bayer RAW
    /// formats only. A read therefore has to set the mode first;
    /// reading "the list" without choosing a mode returns whichever
    /// family the flag last selected. (Rounds 1-2 always read with
    /// the flag on, so they could only ever see ProRAW.) No logging
    /// here: the probe flips the mode per format, and
    /// ensureRawCapableFormat logs the outcome once.
    ///
    /// Must be called inside a session configuration block (every
    /// caller is): `isAppleProRAWEnabled` may only change while the
    /// session is stopped or inside begin/commitConfiguration.
    private func rawPixelFormatTypes(proRAWMode: Bool) -> [OSType] {
        if proRAWMode {
            if photoOutput.isAppleProRAWSupported {
                photoOutput.isAppleProRAWEnabled = true
            }
        } else {
            photoOutput.isAppleProRAWEnabled = false
        }
        return photoOutput.availableRawPhotoPixelFormatTypes
    }

    /// The Bayer-classified entries of a RAW format list (the four
    /// 14-bit Bayer FourCCs); anything else in a list is an Apple
    /// ProRAW format.
    private static func bayerFormats(in formats: [OSType]) -> [OSType] {
        formats.filter { bayerRawPixelFormatTypes.contains($0) }
    }

    /// "[bgg4,grbg]"-style rendering of a RAW format list for the
    /// activation logs ("none" when the list is empty).
    private static func rawInventoryDescription(_ formats: [OSType]) -> String {
        formats.isEmpty ? "none" : "[\(formats.map { rawFormatCode($0) }.joined(separator: ","))]"
    }

    /// The photo-intent predicate selectBestPhotoFormat filters on
    /// (kept in sync by hand - it defines which formats the app is
    /// willing to run): a 420 video-range/full-range format, at least
    /// 1920 wide, that can run at 24fps.
    private static func isPhotoIntentFormat(_ format: AVCaptureDevice.Format) -> Bool {
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let mediaType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        let supports24 = format.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= 24 && $0.maxFrameRate >= 24
        }
        return (mediaType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                mediaType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) &&
               dims.width >= 1920 && supports24
    }

    private static func formatSupports24fps(_ format: AVCaptureDevice.Format) -> Bool {
        format.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= 24 && $0.maxFrameRate >= 24
        }
    }

    /// Set the device's active format and re-apply the 24fps frame
    /// duration lock selectBestPhotoFormat uses, when the format can
    /// run at 24fps. Callers are inside a session configuration block
    /// (all device activations are), so flips here are batched and
    /// cost no session restart. Returns false if the device refused
    /// the configuration lock.
    private func applyPhotoFormat(_ format: AVCaptureDevice.Format, to device: AVCaptureDevice) -> Bool {
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            if Self.formatSupports24fps(format) {
                device.activeVideoMinFrameDuration = CMTimeMake(value: 1, timescale: 24)
                device.activeVideoMaxFrameDuration = CMTimeMake(value: 1, timescale: 24)
            }
            device.unlockForConfiguration()
            return true
        } catch {
            AppLogger.shared.log(.error, "Camera", "activate: failed to set format during RAW probe: \(error)")
            return false
        }
    }

    private var portraitProbeDone = false

    /// The portrait hinge (Jared, 2026-12-20): is there a
    /// device + format on this phone that offers Apple
    /// ProRAW and depth data delivery TOGETHER? The
    /// depth-pipeline formats are a free format property
    /// (supportedDepthDataFormats); photo depth delivery
    /// itself is the photo output's verdict for the
    /// applied format, and the ProRAW offer is modal -
    /// both can only be
    /// read for the session's CURRENT input device, with
    /// the candidate format applied. So, once, during the
    /// initial configuration (session not yet running):
    /// every depth-capable device takes a brief turn as
    /// the input while its depth formats are applied and
    /// read, then everything is put back - the live
    /// device's format is restored by re-running
    /// ensureRawCapableFormat, the others by re-applying
    /// the format each had. Verdicts land in the log
    /// under "PortraitProbe".
    private func probeProRAWDepthSupport(currentDevice: AVCaptureDevice) {
        guard !portraitProbeDone else { return }
        portraitProbeDone = true
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: discoveryDeviceTypes,
            mediaType: .video,
            position: .unspecified
        )
        var hinge: [String] = []
        for device in discovery.devices {
            let lens = Self.lensName(for: device)
            let depthFormats = device.formats.filter { !$0.supportedDepthDataFormats.isEmpty }
            guard !depthFormats.isEmpty else {
                AppLogger.shared.log(.info, "PortraitProbe", "\(lens): depth-capable formats 0/\(device.formats.count) - no photo depth on this device")
                continue
            }
            // Photo-intent depth formats first; cap the
            // sweep so a format-rich device stays quick.
            let ordered = depthFormats.filter { Self.isPhotoIntentFormat($0) }
                + depthFormats.filter { !Self.isPhotoIntentFormat($0) }
            let isLive = device.uniqueID == currentDevice.uniqueID
            let savedFormat = device.activeFormat
            var swappedIn = false
            var probeInput: AVCaptureDeviceInput?
            if !isLive {
                guard let liveInput = currentVideoDeviceInput,
                      let candidate = try? AVCaptureDeviceInput(device: device) else {
                    AppLogger.shared.log(.info, "PortraitProbe", "\(lens): depth-capable formats \(depthFormats.count)/\(device.formats.count) - could not build an input; not swept")
                    continue
                }
                // The canAdd check must come AFTER removing
                // the live input: with it still added, the
                // session refuses every second video input,
                // so the first probe run (2026-12-20) checked
                // first and every depth device was refused
                // unswept - its HINGE line was void.
                session.removeInput(liveInput)
                if session.canAddInput(candidate) {
                    session.addInput(candidate)
                    probeInput = candidate
                    swappedIn = true
                } else {
                    session.addInput(liveInput)
                    AppLogger.shared.log(.info, "PortraitProbe", "\(lens): depth-capable formats \(depthFormats.count)/\(device.formats.count) - session refused the input even with the live one removed; not swept")
                    continue
                }
            }
            var joint: [String] = []
            var swept = 0
            for format in ordered.prefix(16) {
                guard applyPhotoFormat(format, to: device) else { continue }
                swept += 1
                // Photo depth support is not a format
                // property (an earlier draft used a member
                // that does not exist and failed the build,
                // 2026-12-20): it is the photo OUTPUT's
                // verdict for the format currently applied,
                // read here alongside the ProRAW offer - the
                // two together are the joint test.
                let depthOK = photoOutput.isDepthDataDeliverySupported
                let offered = rawPixelFormatTypes(proRAWMode: true)
                let proRAW = offered.filter { !Self.bayerRawPixelFormatTypes.contains($0) }
                if depthOK && !proRAW.isEmpty {
                    let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                    joint.append("\(dims.width)x\(dims.height) offers \(Self.rawInventoryDescription(proRAW))")
                }
            }
            if isLive {
                // Restore the live device exactly as the
                // normal flow left it.
                ensureRawCapableFormat(for: device)
            } else {
                _ = applyPhotoFormat(savedFormat, to: device)
                if swappedIn, let liveInput = currentVideoDeviceInput, let probeInput {
                    session.removeInput(probeInput)
                    if session.canAddInput(liveInput) {
                        session.addInput(liveInput)
                    } else {
                        AppLogger.shared.log(.error, "PortraitProbe", "\(lens): FAILED to restore the live input after the sweep")
                    }
                }
            }
            if !joint.isEmpty { hinge.append("\(lens) [\(device.deviceType.rawValue)]") }
            AppLogger.shared.log(.info, "PortraitProbe", "\(lens) [\(device.deviceType.rawValue)]: depth-capable formats \(depthFormats.count)/\(device.formats.count), swept \(swept), ProRAW+depth joint formats \(joint.count): \(joint.isEmpty ? "none" : joint.joined(separator: "; "))")
        }
        AppLogger.shared.log(.info, "PortraitProbe", "HINGE: ProRAW + depth together is offered by: \(hinge.isEmpty ? "NO device on this phone" : hinge.joined(separator: ", "))")
    }

    /// Guarantee, as far as the hardware allows, that the active
    /// format of a freshly activated device offers RAW - and, on a
    /// physical back lens, that the RAW it offers is Bayer if any
    /// format on the device offers Bayer.
    ///
    /// Why this exists, round 3: `availableRawPhotoPixelFormatTypes`
    /// is a per-ACTIVE-FORMAT property (round 2's problem: the format
    /// selectBestPhotoFormat picks on video criteria can list no
    /// RAW at all) AND it is modal (this round's problem: with
    /// `isAppleProRAWEnabled` on, the list describes ProRAW formats
    /// only; Bayer formats list only with it off). The round-2 probe
    /// called enableProRAWIfSupported() immediately before EVERY
    /// list read, so it could only ever see ProRAW. Device evidence
    /// for round 2: the probe worked - it found a RAW-offering
    /// format on the wide lens and RAW captures resumed - but the
    /// inventory was rawOffered=[l64r] and nothing else, and across
    /// every shot ever taken, on virtual and physical devices alike,
    /// l64r is the only RAW format that has ever been listed. Our
    /// own enablement was masking Bayer.
    ///
    /// The probe therefore reads each candidate format in BOTH
    /// modes, Bayer first, under a device-wide preference: any Bayer
    /// offer beats any ProRAW-only offer. It runs once per device
    /// activation (configureSession, switchCamera, switchCamera(to:)
    /// - always inside the session configuration block, which is
    /// also the only place the ProRAW flag may be flipped; never per
    /// capture):
    ///
    /// 1. The format selectBestPhotoFormat chose, read in Bayer
    ///    mode. A Bayer-classified entry finishes the probe: that
    ///    format stays active and ProRAW is left DISABLED, so the
    ///    capture-time list stays in Bayer mode and capturePhoto's
    ///    Bayer rules (.speed, depth gating, zoom re-pin) engage.
    /// 2. The same format read in ProRAW mode. A ProRAW offer is
    ///    remembered as the fallback candidate (it is the closest
    ///    possible) but does NOT finish the probe - Bayer anywhere
    ///    on the device wins over ProRAW here.
    /// 3. The device's other formats, closest first to the chosen
    ///    format's resolution/aspect: tier 1 is the photo-intent
    ///    formats (same predicate as selectBestPhotoFormat); tier 2
    ///    relaxes only the 420-subtype clause while keeping the
    ///    >=1920 / 24fps requirements, so video behavior is
    ///    preserved. Each is read in Bayer mode, then ProRAW mode
    ///    (first ProRAW offer remembered). The first Bayer hit
    ///    finishes as in step 1.
    /// 4. No Bayer anywhere: finish on the remembered ProRAW format
    ///    with ProRAW ENABLED. If no format offered even ProRAW,
    ///    restore the originally chosen format and the pre-round-3
    ///    flag state (enabled if supported); the companion fallback
    ///    proceeds as before.
    ///
    /// The virtual multi-camera fallback and the front camera keep
    /// their round-2 behavior exactly: the virtual device is read
    /// only in ProRAW mode (its round-2 flow, including
    /// probe-if-empty and first-offer-wins), and the front camera
    /// is never probed and its flag state is never driven down.
    ///
    /// Every outcome is logged at activation with its mode and the
    /// offered inventory, and every capture line carries the live
    /// inventory (rawOffered=), so a share package shows which case
    /// a shot fell into. A mode=proraw (or mode=none) outcome whose
    /// formatsProbed covers the selected format plus every
    /// candidate is a provable negative: Bayer was read for, and
    /// not found on, every probed format.
    private func ensureRawCapableFormat(for device: AVCaptureDevice) {
        let lens = Self.lensName(for: device)
        let originalFormat = device.activeFormat
        let originalDims = CMVideoFormatDescriptionGetDimensions(originalFormat.formatDescription)

        // Front camera: round-2 behavior, unchanged. Re-assert
        // ProRAW, read once, log; never probed, and the flag is
        // never driven down here (front devices offer no RAW in
        // either mode - the list is empty regardless).
        guard device.position == .back else {
            enableProRAWIfSupported()
            let offered = photoOutput.availableRawPhotoPixelFormatTypes
            if offered.isEmpty {
                AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) format=\(originalDims.width)x\(originalDims.height) rawOffered=none (front camera offers no RAW; probe skipped)")
            } else {
                AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) format=\(originalDims.width)x\(originalDims.height) rawOffered=\(Self.rawInventoryDescription(offered)) (selected format already offers RAW; no probe)")
            }
            return
        }

        let virtualTypes: Set<AVCaptureDevice.DeviceType> = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera
        ]
        // The Bayer sweep applies to physical back lenses only; the
        // virtual fallback keeps its round-2 ProRAW-only flow.
        let seekBayer = !virtualTypes.contains(device.deviceType)

        // Formats read in Bayer mode, the selected format included -
        // the provable-negative count in the mode= outcomes below.
        var formatsChecked = 0
        // Candidate formats successfully applied during the sweep
        // (the round-2 "probed" count, used by the virtual flow).
        var candidatesProbed = 0
        // Closest ProRAW offer seen so far, kept in case no format
        // offers Bayer: the format that offered it and the list as
        // read there.
        var proRAWCandidate: (format: AVCaptureDevice.Format, offered: [OSType])?

        // Read the currently active format in ProRAW mode and
        // remember the offer if it is the first (closest) one. Only
        // non-Bayer entries count as a ProRAW offer: on a format
        // where ProRAW is unsupported the flag cannot take effect,
        // and such a read can come back in Bayer mode.
        func noteProRAWOffer(on format: AVCaptureDevice.Format) {
            let offered = rawPixelFormatTypes(proRAWMode: true)
            let proRAWEntries = offered.filter { !Self.bayerRawPixelFormatTypes.contains($0) }
            if proRAWCandidate == nil && !proRAWEntries.isEmpty {
                proRAWCandidate = (format, offered)
            }
        }

        // Steps 1-2: the selected format, Bayer mode first.
        if seekBayer {
            let bayerOffered = rawPixelFormatTypes(proRAWMode: false)
            formatsChecked += 1
            if !Self.bayerFormats(in: bayerOffered).isEmpty {
                AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) mode=bayer formatsProbed=\(formatsChecked) format=\(originalDims.width)x\(originalDims.height) rawOffered=\(Self.rawInventoryDescription(bayerOffered)) (selected format offers Bayer; no probe)")
                return
            }
            if !bayerOffered.isEmpty {
                // Per the modal contract a Bayer-mode list holds
                // Bayer formats only; a non-empty list with no
                // Bayer-classified entry would break it. Log it
                // rather than finish on a format capturePhoto could
                // not request with ProRAW disabled.
                AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) Bayer-mode read on selected format returned non-Bayer entries \(Self.rawInventoryDescription(bayerOffered)); continuing probe")
            }
        }
        noteProRAWOffer(on: originalFormat)
        if !seekBayer, let candidate = proRAWCandidate {
            // Virtual fallback, round-2 fast path.
            AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) format=\(originalDims.width)x\(originalDims.height) rawOffered=\(Self.rawInventoryDescription(candidate.offered)) (selected format already offers RAW; no probe)")
            return
        }

        // Step 3: probe the other formats, closest first.
        let originalArea = Double(originalDims.width) * Double(originalDims.height)
        let originalAspect = Double(originalDims.width) / Double(max(originalDims.height, 1))
        func closeness(_ format: AVCaptureDevice.Format) -> (areaGap: Double, aspectGap: Double) {
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return (abs(Double(d.width) * Double(d.height) - originalArea),
                    abs(Double(d.width) / Double(max(d.height, 1)) - originalAspect))
        }
        let others = device.formats.filter { $0 !== originalFormat }
        let tier1 = others.filter { Self.isPhotoIntentFormat($0) }
        let tier1IDs = Set(tier1.map { ObjectIdentifier($0) })
        let tier2 = others.filter { format in
            !tier1IDs.contains(ObjectIdentifier(format)) &&
            CMVideoFormatDescriptionGetDimensions(format.formatDescription).width >= 1920 &&
            Self.formatSupports24fps(format)
        }
        let byCloseness: (AVCaptureDevice.Format, AVCaptureDevice.Format) -> Bool = { a, b in
            let ca = closeness(a), cb = closeness(b)
            if ca.areaGap != cb.areaGap { return ca.areaGap < cb.areaGap }
            return ca.aspectGap < cb.aspectGap
        }
        let candidates = tier1.sorted(by: byCloseness) + tier2.sorted(by: byCloseness)

        for format in candidates {
            guard applyPhotoFormat(format, to: device) else { continue }
            candidatesProbed += 1
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            if seekBayer {
                let bayerOffered = rawPixelFormatTypes(proRAWMode: false)
                formatsChecked += 1
                if !Self.bayerFormats(in: bayerOffered).isEmpty {
                    AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) mode=bayer formatsProbed=\(formatsChecked) format=\(dims.width)x\(dims.height) rawOffered=\(Self.rawInventoryDescription(bayerOffered)) (selected format \(originalDims.width)x\(originalDims.height) offered no Bayer; switched)")
                    return
                }
                if !bayerOffered.isEmpty {
                    // Same modal-contract anomaly as on the selected
                    // format: log and keep probing.
                    AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) Bayer-mode read on probed format \(dims.width)x\(dims.height) returned non-Bayer entries \(Self.rawInventoryDescription(bayerOffered)); continuing probe")
                }
            }
            let hadCandidate = proRAWCandidate != nil
            noteProRAWOffer(on: format)
            if !seekBayer && !hadCandidate, let candidate = proRAWCandidate {
                // Virtual fallback, round-2 semantics: the first
                // RAW-offering format wins and stays active.
                AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) selected format \(originalDims.width)x\(originalDims.height) offered no RAW; probed \(candidatesProbed) format(s) to find RAW; switched to \(dims.width)x\(dims.height) rawOffered=\(Self.rawInventoryDescription(candidate.offered))")
                return
            }
        }

        // Step 4a: no Bayer anywhere - settle for the closest ProRAW
        // offer, with ProRAW enabled on that format.
        if let candidate = proRAWCandidate {
            if device.activeFormat !== candidate.format {
                _ = applyPhotoFormat(candidate.format, to: device)
            }
            enableProRAWIfSupported()
            let dims = CMVideoFormatDescriptionGetDimensions(candidate.format.formatDescription)
            if seekBayer {
                AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) mode=proraw formatsProbed=\(formatsChecked) format=\(dims.width)x\(dims.height) rawOffered=\(Self.rawInventoryDescription(candidate.offered)) (no Bayer on \(formatsChecked) format(s); closest ProRAW format selected)")
            } else {
                // The virtual flow returns on its first offer above,
                // so a virtual device cannot reach this line with a
                // candidate; logged in round-2 terms regardless.
                AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) format=\(dims.width)x\(dims.height) rawOffered=\(Self.rawInventoryDescription(candidate.offered)) (probed \(candidatesProbed) format(s) to find RAW)")
            }
            return
        }

        // Step 4b: no format offers RAW in either mode. Restore the
        // originally chosen format and the pre-round-3 flag state
        // (enabled if supported); the companion fallback proceeds.
        _ = applyPhotoFormat(originalFormat, to: device)
        enableProRAWIfSupported()
        if seekBayer {
            AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) mode=none formatsProbed=\(formatsChecked) format=\(originalDims.width)x\(originalDims.height) rawOffered=none (no RAW in either mode on \(formatsChecked) format(s); original format restored)")
        } else {
            AppLogger.shared.log(.info, "Camera", "activate: device=\(lens) format=\(originalDims.width)x\(originalDims.height) rawOffered=none (probed \(candidatesProbed) format(s), none offer RAW; original format restored)")
        }
    }

    private func currentVideoRotationAngle() -> CGFloat {
        // Uses gyroscope-derived physicalOrientation which works even when orientation lock is on
        switch physicalOrientation {
        case .portrait:
            return 90
        case .portraitUpsideDown:
            return 270
        case .landscapeLeft:
            return 0
        case .landscapeRight:
            return 180
        default:
            return 90
        }
    }
}

/// A dedicated non-isolated delegate for video recording to avoid
/// MainActor isolation issues when CameraEngine is used as the delegate.
private final class VideoRecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate {
    private let onFinish: (URL, Error?) -> Void

    init(onFinish: @escaping (URL, Error?) -> Void) {
        self.onFinish = onFinish
    }

    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        onFinish(outputFileURL, error)
    }
}

