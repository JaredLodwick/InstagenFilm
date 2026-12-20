//
//  CameraPreview.swift
//  Instagen
//
//  Created by Jared Lodwick on 8/18/25.
//

import Foundation
import SwiftUI
import AVFoundation
import AVKit
import UIKit
import CoreHaptics
import CoreImage.CIFilterBuiltins
import QuartzCore
import Combine

extension Notification.Name {
    static let cameraShutterPressed = Notification.Name("CameraShutterPressed")
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var viewFinderRect: CGRect = .zero
    var horizontalSwipesEnabled: Bool = true
    var onSwipeUp: (() -> Void)? = nil
    var onTap: (() -> Void)? = nil
    /// Tap-to-focus: receives the point in device coordinates
    /// (converted exactly by the preview layer) and in view
    /// coordinates (for the reticle). The engine applies it,
    /// respecting the manual modes.
    var onFocusTap: ((CGPoint, CGPoint) -> Void)? = nil
    /// Long-press: lock focus/exposure at the point.
    var onLockTap: ((CGPoint, CGPoint) -> Void)? = nil

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill

        AppLogger.shared.log(.debug, "Camera", "CameraPreview makeUIView - initial layer bounds: \(view.videoPreviewLayer.bounds)")

        // Add left/right swipe recognizers
        let left = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipe(_:)))
        left.direction = .left
        left.numberOfTouchesRequired = 1

        let right = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipe(_:)))
        right.direction = .right
        right.numberOfTouchesRequired = 1

        let up = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipe(_:)))
        up.direction = .up
        up.numberOfTouchesRequired = 1

        // Added: down swipe recognizer
        let down = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipe(_:)))
        down.direction = .down
        down.numberOfTouchesRequired = 1

        // Added: Tap to focus recognizer
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleFocusTap(_:)))
        tap.numberOfTapsRequired = 1

        // Long-press: lock focus/exposure at the point
        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLockPress(_:)))
        longPress.minimumPressDuration = 0.5

        // Allow simultaneous recognition with other gestures (e.g., focus tap)
        left.cancelsTouchesInView = false
        right.cancelsTouchesInView = false
        up.cancelsTouchesInView = false
        down.cancelsTouchesInView = false
        tap.cancelsTouchesInView = false

        view.addGestureRecognizer(left)
        view.addGestureRecognizer(right)
        view.addGestureRecognizer(up)
        view.addGestureRecognizer(down)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(longPress)

        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        // Keep gravity correct if environment changes
        uiView.videoPreviewLayer.videoGravity = .resizeAspectFill
        context.coordinator.viewFinderRect = viewFinderRect
        context.coordinator.horizontalSwipesEnabled = horizontalSwipesEnabled
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwipeUp: onSwipeUp, onTap: onTap,
                    onFocusTap: onFocusTap, onLockTap: onLockTap)
    }

    @MainActor
    final class Coordinator: NSObject {
        // Cooldown between accepted swipes to ensure only one step per gesture sequence
        private var lastAcceptedSwipeTime: TimeInterval = 0
        private let minSwipeInterval: TimeInterval = 0.30 // 300 ms

        private let onSwipeUp: (() -> Void)?
        private let onTap: (() -> Void)?
        private let onFocusTap: ((CGPoint, CGPoint) -> Void)?
        private let onLockTap: ((CGPoint, CGPoint) -> Void)?
        var viewFinderRect: CGRect = .zero
        var horizontalSwipesEnabled: Bool = true

        init(onSwipeUp: (() -> Void)?, onTap: (() -> Void)?,
             onFocusTap: ((CGPoint, CGPoint) -> Void)?,
             onLockTap: ((CGPoint, CGPoint) -> Void)?) {
            self.onSwipeUp = onSwipeUp
            self.onTap = onTap
            self.onFocusTap = onFocusTap
            self.onLockTap = onLockTap
        }

        @objc func handleSwipe(_ gesture: UISwipeGestureRecognizer) {
            let now = CACurrentMediaTime()
            guard now - lastAcceptedSwipeTime >= minSwipeInterval else {
                return // ignore swipes that occur too quickly after the last one
            }

            // If checking left/right swipes, ensure they are inside the viewfinder rect
            // and that horizontal swipes are enabled (disabled when zoom slider is open)
            if gesture.direction == .left || gesture.direction == .right {
                guard horizontalSwipesEnabled else { return }
                let location = gesture.location(in: gesture.view)
                // If we have a valid rect and the swipe is outside, ignore it.
                if !viewFinderRect.isEmpty, !viewFinderRect.contains(location) {
                    return
                }
            }
            
            lastAcceptedSwipeTime = now

            switch gesture.direction {
            case .left:
                // Swipe left/right used to step the prompt-module picker.
                // The fork has no picker, so horizontal swipes are inert.
                AppLogger.shared.log(.debug, "Camera", "User swiped screen left (no action)")
            case .right:
                AppLogger.shared.log(.debug, "Camera", "User swiped screen right (no action)")
            case .up:
                // Log swipe up
                AppLogger.shared.log(.info, "Camera", "User swiped screen up (open gallery)")
                // Swipe up on the camera view -> open gallery
                onSwipeUp?()
            case .down:
                // Log swipe down (no action yet)
                AppLogger.shared.log(.debug, "Camera", "User swiped screen down (no action)")
                // No-op for now
                break
            default:
                break
            }
        }

        @objc func handleFocusTap(_ gesture: UITapGestureRecognizer) {
            guard let previewView = gesture.view as? PreviewView else { return }
            let point = gesture.location(in: previewView)

            AppLogger.shared.log(.debug, "Camera", "Focus tap at (\(Int(point.x)), \(Int(point.y)))")
            onTap?()
            // The layer converts the point exactly (it owns
            // the crop and rotation); the engine applies it so
            // the manual modes are respected, and the screen
            // draws the reticle at the view point.
            let devicePoint = previewView.videoPreviewLayer.captureDevicePointConverted(fromLayerPoint: point)
            onFocusTap?(devicePoint, point)
        }

        @objc func handleLockPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began,
                  let previewView = gesture.view as? PreviewView else { return }
            let point = gesture.location(in: previewView)
            let devicePoint = previewView.videoPreviewLayer.captureDevicePointConverted(fromLayerPoint: point)
            onLockTap?(devicePoint, point)
        }
    }
    
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }

        override func layoutSubviews() {
            // Disable implicit Core Animation so the preview layer follows
            // SwiftUI's animation curve instead of CA's default 0.25s ease.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            super.layoutSubviews()
            CATransaction.commit()
        }
    }
}

// MARK: - Standard blur (UIVisualEffectView) helper

private struct VisualEffectBlurView: UIViewRepresentable {
    var style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        // UIBlurEffect doesn't expose a readable 'style'; just reassign the effect.
        uiView.effect = UIBlurEffect(style: style)
    }
}

// MARK: - Inverse mask (full rect minus a rounded-rect cutout)

/// Draws an alpha mask that is opaque (1) everywhere except a rounded-rect
/// cutout (0) at `rect` with `cornerRadius`. Use as `.mask(...)`.
private struct InverseRoundedRectMask: View, Animatable {
    var rect: CGRect
    var cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var notchDepth: CGFloat = 0
    var notchWidthFraction: CGFloat = 0.65
    var outerHalfWidth: CGFloat = 155
    var innerHalfWidth: CGFloat = 90
    var leftNotchDepth: CGFloat = 0
    var leftOuterHalfHeight: CGFloat = 20
    var leftInnerHalfHeight: CGFloat = 5

    // Animate Y, Height, bottom corner radius, both notches'
    // depths and half-extents
    var animatableData: AnimatablePair<AnimatablePair<AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>, AnimatablePair<CGFloat, CGFloat>>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(
                AnimatablePair(AnimatablePair(AnimatablePair(rect.origin.y, rect.size.height), AnimatablePair(bottomCornerRadius, notchDepth)), AnimatablePair(outerHalfWidth, innerHalfWidth)),
                AnimatablePair(leftNotchDepth, AnimatablePair(leftOuterHalfHeight, leftInnerHalfHeight))
            )
        }
        set {
            rect.origin.y = newValue.first.first.first.first
            rect.size.height = newValue.first.first.first.second
            bottomCornerRadius = newValue.first.first.second.first
            notchDepth = newValue.first.first.second.second
            outerHalfWidth = newValue.first.second.first
            innerHalfWidth = newValue.first.second.second
            leftNotchDepth = newValue.second.first
            leftOuterHalfHeight = newValue.second.second.first
            leftInnerHalfHeight = newValue.second.second.second
        }
    }

    var body: some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size)
            let cutoutRect = CGRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
            let cutoutPath = ViewfinderNotchedShape(
                cornerRadius: cornerRadius,
                bottomCornerRadius: bottomCornerRadius,
                notchDepth: notchDepth,
                notchWidthFraction: notchWidthFraction,
                outerHalfWidth: outerHalfWidth,
                innerHalfWidth: innerHalfWidth,
                leftNotchDepth: leftNotchDepth,
                leftOuterHalfHeight: leftOuterHalfHeight,
                leftInnerHalfHeight: leftInnerHalfHeight
            ).path(in: cutoutRect)

            Path { p in
                p.addRect(full)
                p.addPath(cutoutPath)
            }
            .fill(Color.white, style: FillStyle(eoFill: true))
        }
    }
}

// MARK: - Preference Keys

private struct ViewFinderRectPreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

// Preset parameters for the viewfinder metallic background
private let metallicBgParams: EffectParameters = {
    let p = EffectParameters()
    p.bgHighlightIntensity = 0.15
    p.bgHighlightWidth = 0.45
    p.bgNoiseScale = 1.1
    p.bgNoiseSpeed = 0.02
    p.chromaticAberration = 0.4
    return p
}()
// Preset parameters for the viewfinder liquid metal edge (.light preset)
private let liquidMetalEdgeParams = PresetStyle.light.makeParameters()

@MainActor
struct CameraScreen<C: CameraCoordinating & ObservableObject>: View {
    @ObservedObject var camera: C
    @State private var shutterFlashOpacity: Double = 0.0

    /// The film roll sheet, presented from the footer's roll button
    /// (PHASE3-NOTES §3).
    @State private var showFilmRoll: Bool = false

    /// Manual controls panel visibility (the "M" button in
    /// the preview controls row).
    /// Which manual section's panel is open, if any - one
    /// per stack button (exposure / focus / white balance).
    @State private var manualSection: ManualPanelSection? = nil

    /// The tap-to-focus reticle, in the viewfinder stack's
    /// own coordinates: where it sits, whether it is a lock
    /// (persists, amber) or a plain tap (fades), and a token
    /// so a stale fade timer cannot clear a newer reticle.
    @State private var reticlePoint: CGPoint?
    @State private var reticleLocked = false
    @State private var reticleToken = 0

    // The viewfinder Lab Controls were retired on Dec 16, 2026:
    // the stocks are dialed in, so the camera screen carries no
    // EXP/CON/... chips or slider cards, and captures develop the
    // pure loaded stock. Per-shot Lab Controls remain in the
    // roll's shot detail (LabControlsView in FilmRollView.swift).

    // Print preview (FilmPreview.swift): the viewfinder shows the
    // loaded stock's approximate print instead of the raw feed.
    // Both toggles persist across launches; the controller is fed
    // the loaded stock alone (no overrides), exactly as a capture
    // now develops the pure stock.
    @AppStorage("film.printPreviewEnabled") private var printPreviewEnabled: Bool = false
    // Capture grid over the viewfinder: 0 = off, 1 = rule of
    // thirds, 2 = golden ratio. Cycled by the grid button in
    // the viewfinder's control row; persists across launches.
    @AppStorage("settings.captureGrid") private var captureGrid: Int = 0
    // The grid option gauge (press-drag on the grid button,
    // Jared 2026-12-19): while the drag runs, the matte's
    // left edge grows its notch at vertical centre - the
    // zoom ruler's treatment, rotated - with the two style
    // glyphs inside it, and the drag scrubs the selection
    // vertically. Transient - the selection itself lives in
    // captureGrid above.
    @State private var gridGaugeActive = false
    @State private var gridDragStart = 0
    @State private var gridSelectionFeedback = UISelectionFeedbackGenerator()

    /// Live histogram in the viewfinder: the raw feed's RGB
    /// distribution (not the print preview's) - the exposure
    /// readout for the manual controls. Persisted like the
    /// grid.
    @AppStorage("settings.liveHistogram") private var liveHistogram = false
    // (The film.printPreviewGrain AppStorage went with the
    // GRAIN toggle, Dec 16, 2026: preview grain is always on.)
    @StateObject private var previewController = FilmPreviewController()
    @Environment(\.scenePhase) private var scenePhase

    // Settings sheet presentation
    @State private var showSettingsSheet: Bool = false
    /// 0 = sheet fully presented (camera hidden), 1 = sheet dismissed (camera visible)
    @State private var settingsDismissProgress: CGFloat = 0

    // NEW: Recording timer state
    @State private var recordingStartTime: Date?
    @State private var recordingDuration: TimeInterval = 0
    
    // ADDED: Track rotation state
    @State private var rotationAngle: Angle = .zero

    // Camera Control (iPhone 16 hardware button)
    @State private var cameraControlHoldWork: DispatchWorkItem? = nil
    @State private var didStartVideoFromCameraControl: Bool = false

    // Screenshot background for app store screenshots
    @AppStorage("settings.screenshotBackgroundFilename") private var screenshotBackgroundFilename: String = ""
    @AppStorage("settings.debugView") private var debugView: Bool = false
    private func deviceSupportsHaptics() -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(iOS 13.0, *) {
            return CHHapticEngine.capabilitiesForHardware().supportsHaptics
        } else {
            return false
        }
        #endif
    }
    
    private func formattedRecordingDuration(_ duration: TimeInterval) -> String {
        let totalSeconds = Int(duration)
        let mm = totalSeconds / 60
        let ss = totalSeconds % 60
        return String(format: "%02d:%02d", mm, ss)
    }

    // MARK: - Geometry state

    @State private var headerFrame: CGRect = .zero
    @State private var footerFrame: CGRect = .zero
    @State private var viewFinderFrame: CGRect = .zero
    
    // Corner radius heuristic based on the current container size (avoids UIScreen.main)
    private func deviceCornerRadius(for containerSize: CGSize) -> CGFloat {
        let maxDimension = max(containerSize.width, containerSize.height)
        switch maxDimension {
        case 932...: // iPhone 16 Pro Max, 15 Pro Max, 14 Pro Max (6.7" display)
            return 64.0
        case 926..<932: // iPhone 16 Plus, 15 Plus, 14 Plus (6.7" display)
            return 64.0
        case 852..<926: // iPhone 16 Pro, 15 Pro, 14 Pro (6.1" display with ProMotion)
            return 64.0
        case 844..<852: // iPhone 16, 15, 14, 13 (6.1" display standard)
            return 47.0
        case 812..<844: // iPhone 12/13 mini, X, XS (5.4"-5.8" displays)
            return 39.0
        default: // Older devices or unknown
            return 39.0
        }
    }

    private let motion = SharedMotionService.shared

    // New: expanded style menu state
    @State private var isZoomSliderExpanded: Bool = false
    @State private var zoomCloseTimer: DispatchWorkItem? = nil
    @State private var isZoomSliderVisible: Bool = false
    @State private var isZoomNotchDepthExpanded: Bool = false
    @State private var isZoomNotchWidthExpanded: Bool = false
    // The left-edge notch that seats the side controls'
    // option gauge (the grid picker first): same two-phase
    // grow as the zoom notch - depth, then width.
    @State private var isGridNotchDepthExpanded: Bool = false
    @State private var isGridNotchWidthExpanded: Bool = false
    @State private var zoomButtonCenterY: CGFloat = 0
    @State private var styleMenuProgress: CGFloat = 0

    // Film stock grid menu (FilmStockMenuOverlay): isFilmMenuOpen
    // is the animated open state shared with the footer carousel;
    // showFilmMenuOverlay keeps the overlay mounted until its
    // close animation completes (onClosed unmounts it).
    @State private var isFilmMenuOpen: Bool = false
    @State private var showFilmMenuOverlay: Bool = false

    // Use the shared spring for all style menu progress animations
    private let styleMenuAnimation: Animation = AnimationTokens.cameraChromeSpring



    // MARK: - Extracted sections to reduce type-checker load

    @ViewBuilder
    private func previewView(width: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat, baseViewFinderHeight: CGFloat, slideUpDistance: CGFloat) -> some View {
        // Use the fixed base height so the camera layer never resizes during
        // layout changes.  The viewfinder cutout overlay (zIndex 0.1)
        // masks the excess, keeping the visible area in perfect sync with
        // its Animatable mask animation.
        ZStack {
            CameraPreview(session: camera.session, viewFinderRect: viewFinderFrame, horizontalSwipesEnabled: !isZoomSliderExpanded, onSwipeUp: {
                if deviceSupportsHaptics() {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                }
                showFilmRoll = true
            }, onTap: {
                if isZoomSliderExpanded {
                    zoomCloseTimer?.cancel()
                    zoomCloseTimer = nil
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        isZoomSliderExpanded = false
                    }
                }
            }, onFocusTap: { devicePoint, viewPoint in
                // A fresh tap releases a lock before re-aiming.
                if camera.focusExposureLocked {
                    camera.unlockFocusAndExposure()
                }
                camera.focusAndExpose(at: devicePoint)
                showReticle(at: viewPoint, locked: false)
            }, onLockTap: { devicePoint, viewPoint in
                if camera.focusExposureLocked {
                    camera.unlockFocusAndExposure()
                    reticlePoint = nil
                    reticleLocked = false
                } else {
                    camera.lockFocusAndExposure(at: devicePoint)
                    showReticle(at: viewPoint, locked: true)
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                }
            })
            // The print preview replaces what the viewfinder SHOWS
            // when on; the raw layer stays mounted underneath for
            // its tap-to-focus / swipe gestures (the Metal view
            // takes no touches).
            if printPreviewEnabled {
                FilmPreviewView(controller: previewController)
                    .allowsHitTesting(false)
            }

            // Shutter blink: a black dip INSIDE the feed's frame
            // (this ZStack is clipped to the viewfinder's rounded
            // rect, so the blink covers the camera feed only -
            // never the toolbars or footer). Jared, Dec 16, 2026:
            // the old full-screen white flash overlay read as a
            // UI flash, not a shutter; a mirror-style blackout
            // blink on the feed is the honest feedback. (White
            // replaced an earlier black blink on Dec 15 as too
            // easy to miss full-screen; scoped to the feed, black
            // is unmistakable.)
            Color.black
                .opacity(shutterFlashOpacity)
                .allowsHitTesting(false)

            // Tap-to-focus reticle (amber while locked). It
            // lives in the preview view's own coordinate space,
            // so the point the coordinator reports lands
            // exactly under the user's finger.
            if let reticlePoint {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(reticleLocked ? Color.yellow : Color.white, lineWidth: 1.5)
                    .frame(width: 64, height: 64)
                    .position(reticlePoint)
                    .allowsHitTesting(false)
            }
        }
        .logLifecycle("CameraPreview")
        .frame(width: width, height: baseViewFinderHeight)
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .position(x: width / 2, y: viewFinderTop + baseViewFinderHeight / 2)
        .offset(y: -styleMenuProgress * slideUpDistance)
        .animation(styleMenuAnimation, value: styleMenuProgress)
        .zIndex(0)
        // Print preview lifecycle: enable/disable with the toggle,
        // follow the loaded stock, re-point the feed when the
        // camera changes, and pause while the roll or settings
        // cover the camera or the app is backgrounded.
        .onAppear {
            previewController.update(stock: camera.loadedStockID.stock,
                                     overrides: nil)
            // Preview grain is simply on (the GRAIN toggle was
            // removed Dec 16, 2026 - Jared: leave it on by
            // default, no button).
            previewController.setGrainEnabled(true)
            if printPreviewEnabled {
                previewController.setEnabled(true, session: camera.session)
            }
        }
        .onChangeCompat(of: printPreviewEnabled) { on in
            previewController.setEnabled(on, session: camera.session)
        }
        .onChangeCompat(of: camera.loadedStockID) { _ in
            previewController.update(stock: camera.loadedStockID.stock,
                                     overrides: nil)
        }
        .onChangeCompat(of: camera.activeCameraID) { _ in
            previewController.refreshConnection()
            // A camera switch resets the device to auto
            // everything; the manual state follows it.
            camera.resetManualControls()
            manualSection = nil
            reticlePoint = nil
            reticleLocked = false
        }
        .onChangeCompat(of: showFilmRoll) { isOpen in
            updatePreviewPause()
            // The roll is a full page now, not a sheet: while it
            // (or the shot viewer inside it) is up, the camera
            // session stops outright - a sheet left the sensor
            // running underneath (2026-12-17).
            if isOpen { camera.stopSession() }
        }
        .onChangeCompat(of: showSettingsSheet) { _ in
            updatePreviewPause()
        }
        .onChangeCompat(of: scenePhase) { _ in
            updatePreviewPause()
        }
    }

    /// The preview pauses when ANY cover is up (roll sheet,
    /// settings sheet) or the app leaves the foreground - the
    /// sources are OR-ed so one closing never unpauses another.
    private func updatePreviewPause() {
        previewController.setPaused(showFilmRoll || showSettingsSheet || scenePhase != .active)
    }

    @ViewBuilder
    private func viewFinderCutoutOverlay(width: CGFloat, height: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat, glassOuterCornerRadius: CGFloat, slideUpDistance: CGFloat, bottomCornerRadius: CGFloat, safeAreaTop: CGFloat = 0, notchDepth: CGFloat = 0, notchWidthFraction: CGFloat = 0.65, outerHalfWidth: CGFloat = 155, innerHalfWidth: CGFloat = 90, leftNotchDepth: CGFloat = 0, leftOuterHalfHeight: CGFloat = 20, leftInnerHalfHeight: CGFloat = 5) -> some View {
        let shiftedCutoutY = viewFinderTop + safeAreaTop - styleMenuProgress * slideUpDistance
        let shiftedCutoutRect = CGRect(x: 0, y: shiftedCutoutY, width: width, height: viewFinderHeight)

        // Metallic background fill with viewfinder cutout
        MetallicBackgroundView(
            parameters: metallicBgParams
        )
        .frame(width: width, height: height + safeAreaTop)
        .compositingGroup()
        .mask(
            InverseRoundedRectMask(
                rect: shiftedCutoutRect,
                cornerRadius: 36,
                bottomCornerRadius: bottomCornerRadius,
                notchDepth: notchDepth,
                notchWidthFraction: notchWidthFraction,
                outerHalfWidth: outerHalfWidth,
                innerHalfWidth: innerHalfWidth,
                leftNotchDepth: leftNotchDepth,
                leftOuterHalfHeight: leftOuterHalfHeight,
                leftInnerHalfHeight: leftInnerHalfHeight
            )
        )
        .overlay {
            // Liquid metal bevel edge around the viewfinder perimeter
            LiquidMetalRectStroke(
                width: shiftedCutoutRect.width,
                height: shiftedCutoutRect.height,
                cornerRadius: 36,
                bottomCornerRadius: bottomCornerRadius,
                notchDepth: notchDepth,
                notchWidthFraction: notchWidthFraction,
                outerHalfWidth: outerHalfWidth,
                innerHalfWidth: innerHalfWidth,
                leftNotchDepth: leftNotchDepth,
                leftOuterHalfHeight: leftOuterHalfHeight,
                leftInnerHalfHeight: leftInnerHalfHeight,
                parameters: liquidMetalEdgeParams
            )
            .position(x: shiftedCutoutRect.midX, y: shiftedCutoutRect.midY)
            .clipShape(RoundedRectangle(cornerRadius: glassOuterCornerRadius, style: .continuous))
        }
        .offset(y: -safeAreaTop)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .zIndex(0.1)
        .animation(styleMenuAnimation, value: styleMenuProgress)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isZoomNotchDepthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isZoomNotchWidthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGridNotchDepthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGridNotchWidthExpanded)
        .onChange(of: isZoomSliderExpanded) { _, expanded in
            if expanded {
                isZoomSliderVisible = true
                // Open: depth drops first, width spreads slightly after
                isZoomNotchDepthExpanded = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    isZoomNotchWidthExpanded = true
                }
            } else {
                // Close: wait for slider notches to nearly finish, then depth, then width
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    isZoomNotchDepthExpanded = false
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.31) {
                    isZoomNotchWidthExpanded = false
                }
                // Delay removal so all animations complete
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                    isZoomSliderVisible = false
                }
            }
        }
        .onChange(of: gridGaugeActive) { _, active in
            if active {
                // Open: depth first, width spreads slightly
                // after - the zoom notch's choreography.
                isGridNotchDepthExpanded = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    isGridNotchWidthExpanded = true
                }
            } else {
                // Close: depth, then width.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    isGridNotchDepthExpanded = false
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                    isGridNotchWidthExpanded = false
                }
            }
        }
    }

    /// Show the focus reticle; a plain tap's reticle fades
    /// after a moment, a lock's stays until it is released.
    private func showReticle(at point: CGPoint, locked: Bool) {
        reticleToken += 1
        let token = reticleToken
        reticlePoint = point
        reticleLocked = locked
        if !locked {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if reticleToken == token, !reticleLocked {
                    reticlePoint = nil
                }
            }
        }
    }

    private func viewFinderGuideOverlay(width: CGFloat, height: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat, slideUpDistance: CGFloat) -> some View {
        // Viewfinder area used for capture guide + position
        Color.clear
            .frame(width: width, height: viewFinderHeight, alignment: .top)
            .frame(maxWidth: CGFloat.infinity, maxHeight: CGFloat.infinity, alignment: .top)
            .offset(y: viewFinderTop - styleMenuProgress * slideUpDistance)
            .background(
                // Use GeometryReader here to capture the interpolated frame during animation
                GeometryReader { geo in
                    Color.clear.preference(key: ViewFinderRectPreferenceKey.self, value: geo.frame(in: .named("CameraScreenSpace")))
                }
            )
            .onAppear {
                viewFinderFrame = CGRect(x: 0, y: viewFinderTop, width: width, height: viewFinderHeight)
            }
            .onPreferenceChange(ViewFinderRectPreferenceKey.self) { newFrame in
                viewFinderFrame = newFrame
            }
            .allowsHitTesting(false)
            .zIndex(0.2)
            .animation(styleMenuAnimation, value: styleMenuProgress)
    }

    /// The zoom stack button's label: the current zoom
    /// factor (1.0x, 2.5x, 24x).
    private var zoomLabel: String {
        let z = camera.currentZoomLevel
        return z >= 10 ? "\(Int(z.rounded()))x" : String(format: "%.1fx", z)
    }

    // MARK: - Print preview controls

    /// Print preview controls: the row inside the viewfinder on
    /// the viewfinder's tool stack (Jared, 2026-12-19): a
    /// vertical stack of buttons centred vertically on the
    /// viewfinder's left edge (it started the day anchored to
    /// the bottom-left corner; Jared centred it the same
    /// evening) - the three manual systems as
    /// their own buttons (exposure, focus, white balance),
    /// then grid, print preview, and zoom at the bottom.
    /// (Flash started the day at the stack's top and the
    /// histogram toggle under it; Jared moved flash back to
    /// the top toolbar's left corner and the histogram to
    /// the toolbar's centre slot, aligned with flash and
    /// settings and its own toggle, the same evening.) The stack's frame
    /// is the viewfinder's own extent, aligned
    /// bottom-leading with 12pt insets, so the buttons
    /// live inside the viewfinder container and follow it
    /// if its size or aspect ever changes. The stack hides
    /// while the zoom slider is expanded. Built like
    /// topToolbar (a full-screen flow container) - a bare
    /// .position()-ed Button in the content ZStack rendered fine
    /// but never received taps; the preview's tap-to-focus won
    /// them (first on-device test, 2026-12-15).
    @ViewBuilder
    private func previewControlsOverlay(width: CGFloat, height: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat) -> some View {
        VStack(spacing: 8) {
                // Manual exposure: opens the panel on the
                // exposure section. Lit while exposure is
                // manual or its section is open.
                GlassCircleButton(size: 44) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    withAnimation(.easeInOut(duration: 0.25)) {
                        manualSection = manualSection == .exposure ? nil : .exposure
                    }
                } label: {
                    Image(systemName: "camera.aperture")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .opacity(camera.manualExposureEnabled || manualSection == .exposure ? 1 : 0.5)
                }
                .accessibilityLabel("Exposure controls")
                // Manual focus: opens the panel on the focus
                // section.
                GlassCircleButton(size: 44) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    withAnimation(.easeInOut(duration: 0.25)) {
                        manualSection = manualSection == .focus ? nil : .focus
                    }
                } label: {
                    Image(systemName: "focus")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .opacity(camera.manualFocusEnabled || manualSection == .focus ? 1 : 0.5)
                }
                .accessibilityLabel("Focus controls")
                // Manual white balance: opens the panel on
                // the white balance section.
                GlassCircleButton(size: 44) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    withAnimation(.easeInOut(duration: 0.25)) {
                        manualSection = manualSection == .whiteBalance ? nil : .whiteBalance
                    }
                } label: {
                    Image(systemName: "thermometer.sun")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .opacity(camera.manualWBEnabled || manualSection == .whiteBalance ? 1 : 0.5)
                }
                .accessibilityLabel("White balance controls")
                // Capture grid: a multi-select, not a toggle.
                // The button shows the active style's own
                // glyph (dimmed empty outline when off) and
                // never takes the white on-state or the close
                // badge. Tap cycles off -> rule of thirds ->
                // golden ratio. Press and drag grows the
                // option gauge's notch out of the
                // viewfinder's left edge at vertical centre -
                // the zoom ruler's frame treatment, rotated -
                // with the two style glyphs inside it; the
                // thumb stays down and scrubs vertically,
                // about 64pt per step across off / thirds /
                // golden (down = next style), the grid itself
                // updating live; releasing closes the notch
                // with the selection standing. Gesture-driven
                // rather than a Button: a Button's own press
                // handling swallows long-press gestures
                // entirely (on-device, 2026-12-19).
                GlassContainer(in: Circle(), level: .clear) {
                    CaptureGridGlyph(mode: captureGrid)
                        .foregroundStyle(.primary)
                        .opacity(captureGrid == 0 ? 0.5 : 1)
                        .frame(width: 44, height: 44)
                }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .onTapGesture {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    captureGrid = (captureGrid + 1) % 3
                }
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            if !gridGaugeActive {
                                gridGaugeActive = true
                                gridDragStart = captureGrid
                                gridSelectionFeedback.prepare()
                            }
                            let position = CGFloat(gridDragStart) + value.translation.height / 64
                            let scrubbed = min(2, max(0, Int(position.rounded())))
                            if scrubbed != captureGrid {
                                captureGrid = scrubbed
                                gridSelectionFeedback.selectionChanged()
                                gridSelectionFeedback.prepare()
                            }
                        }
                        .onEnded { _ in
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                gridGaugeActive = false
                            }
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(captureGrid == 0 ? "Capture grid off"
                                    : captureGrid == 1 ? "Capture grid: rule of thirds"
                                    : "Capture grid: golden ratio")
                // Print preview toggle: the viewfinder shows the
                // loaded stock's approximate print. On state
                // (Jared, 2026-12-19): white frosted glass,
                // black icon, and the close badge at the
                // button's bottom-right corner - the shared
                // GlassCircleButton isOn treatment. Nothing
                // else in the stack hides while it is on.
                GlassCircleButton(size: 44, isOn: printPreviewEnabled) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        printPreviewEnabled.toggle()
                    }
                } label: {
                    Image(systemName: printPreviewEnabled ? "eye.fill" : "eye")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(printPreviewEnabled ? .black : .primary)
                }
                .accessibilityLabel(printPreviewEnabled ? "Print preview on" : "Print preview off")
                // Zoom: the stack's bottom button; cycles
                // the available lenses (the footer's old
                // zoom pill - which also opened the
                // continuous slider - was removed at Jared's
                // direction, 2026-12-19).
                GlassCircleButton(size: 44) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    camera.cycleLens()
                } label: {
                    Text(zoomLabel)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("Zoom")
        }
        .padding(.leading, 12)
        .frame(width: width, height: viewFinderHeight, alignment: .leading)
        .frame(width: width, height: height, alignment: .top)
        .offset(y: viewFinderTop)
        // The stack also fades while the grid gauge's notch
        // is open (its glyphs take the buttons' place on the
        // left edge) - opacity only there: the press-drag
        // driving the gauge is in flight on the grid button,
        // so its hit testing must stay live.
        .opacity(camera.isRecordingVideo || isZoomSliderExpanded || gridGaugeActive ? 0 : 1)
        .allowsHitTesting(!camera.isRecordingVideo && !isZoomSliderExpanded)
        .animation(.easeInOut(duration: 0.2), value: isZoomSliderExpanded)
        .zIndex(7)
    }

    // One glyph inside the grid option gauge's notch: the
    // style's own miniature, in the stock picker's amber
    // (Color.orange, the house selection colour) when it is
    // the selected style - no filled state behind it.
    @ViewBuilder
    private func gridGaugeGlyph(style: Int) -> some View {
        CaptureGridGlyph(mode: style)
            .foregroundStyle(captureGrid == style ? Color.orange : Color.white.opacity(0.85))
            .frame(width: 44, height: 44)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: captureGrid)
    }

    // The PRINT PREVIEW badge that used to pin to the
    // viewfinder's top-left was removed Dec 16, 2026 (Jared:
    // no label announcing the preview state; the eye toggle's
    // filled/open state is the indicator).

    @ViewBuilder
    private func topToolbar(width: CGFloat, height: CGFloat, headerHeight: CGFloat, slideUpDistance: CGFloat, viewFinderTop: CGFloat = 62) -> some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top) {
                // Flash: tap cycles the flash modes, fixed in
                // the top-left corner. (It spent a few hours
                // in the viewfinder tool stack on 2026-12-19;
                // Jared wanted it back here.)
                GlassCircleButton(size: 44) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    camera.toggleFlashMode()
                } label: {
                    Image(systemName: camera.flashIcon)
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .rotationEffect(rotationAngle)
                        .animation(.easeInOut, value: rotationAngle)
                }
                .accessibilityLabel("Flash")

                Spacer()

                // Status pill: recording timer while filming, transient
                // HUD messages otherwise. (The credits counter that used
                // to occupy this slot died with the credits system.)
                if camera.isRecordingVideo || camera.hudMessage != nil {
                    GlassContainer(in: Capsule(), tint: camera.isRecordingVideo ? Color.red.opacity(0.35) : Color.clear) {
                        HStack(spacing: 6) {
                            if camera.isRecordingVideo {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 8, height: 8)
                                Text(formattedRecordingDuration(recordingDuration))
                                    .font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1)
                            } else if let hud = camera.hudMessage {
                                Text(hud)
                                    .font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                    }
                    .transition(.opacity)
                } else if liveHistogram {
                    // The live histogram, centred in the
                    // toolbar row so it aligns vertically
                    // with the flash and settings buttons
                    // (Jared, 2026-12-19). It yields the
                    // centre slot to the status pill above.
                    // Tapping it collapses it into the chart
                    // button below. Its appear/disappear
                    // drives the engine's frame delivery, so
                    // a collapsed histogram costs nothing.
                    Button {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        liveHistogram = false
                    } label: {
                        HistogramView(red: camera.histogramRed,
                                      green: camera.histogramGreen,
                                      blue: camera.histogramBlue)
                            .frame(width: 118, height: 38)
                    }
                    .buttonStyle(.plain)
                    .onAppear { camera.setHistogramEnabled(true) }
                    .onDisappear { camera.setHistogramEnabled(false) }
                    .accessibilityLabel("Live histogram - tap to collapse")
                } else {
                    // The histogram, collapsed: tap to open
                    // it (it then sits here, in the toolbar's
                    // centre). Same glass circle as the other
                    // toolbar buttons.
                    GlassCircleButton(size: 44) {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        liveHistogram = true
                    } label: {
                        Image(systemName: "chart.bar.xaxis")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .opacity(0.5)
                    }
                    .accessibilityLabel("Show live histogram")
                }


                Spacer()

                // Settings button - using GlassCircleButton for native liquid glass
                GlassCircleButton(size: 44) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    settingsDismissProgress = 0
                    showSettingsSheet = true
                    camera.stopSession()
                } label: {
                    Image(systemName: "gearshape")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.primary)
                        .rotationEffect(rotationAngle)
                        .animation(.easeInOut, value: rotationAngle)
                }
                .opacity(camera.isRecordingVideo ? 0 : 1)
                .disabled(camera.isRecordingVideo)
                .animation(.easeInOut(duration: 0.2), value: camera.isRecordingVideo)
                .sheet(isPresented: $showSettingsSheet, onDismiss: {
                    // The fork's only screen is the camera, so "ready"
                    // always means "start the session".
                    NotificationCenter.default.post(name: .cameraSessionReady, object: nil)
                }) {
                    SettingsSheetView(dismissProgress: $settingsDismissProgress)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: headerHeight, alignment: .top)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            headerFrame = geo.frame(in: .named("CameraScreenSpace"))
                        }
                        .onChangeCompat(of: geo.size) { _ in
                            headerFrame = geo.frame(in: .named("CameraScreenSpace"))
                        }
                }
            )
        }
        .padding(.top, 16 + viewFinderTop)
        // Do NOT set a white foreground at the container level; it overrides adaptive icons.
        .frame(width: width, height: height, alignment: .top)
        .offset(y: -styleMenuProgress * slideUpDistance)
        .zIndex(2)
        .animation(styleMenuAnimation, value: styleMenuProgress)
        // Timer Logic using structured concurrency
        .task(id: camera.isRecordingVideo) {
            if camera.isRecordingVideo {
                recordingStartTime = Date()
                recordingDuration = 0
                // Use a tighter loop to ensure smoother updates (100ms or less)
                while !Task.isCancelled && camera.isRecordingVideo {
                    try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s
                    if let start = recordingStartTime {
                        recordingDuration = Date().timeIntervalSince(start)
                    }
                }
            } else {
                recordingStartTime = nil
                recordingDuration = 0
            }
        }
        .onChangeCompat(of: screenshotBackgroundFilename) { newValue in
            if newValue.isEmpty {
                camera.startSession()
            } else {
                camera.stopSession()
            }
        }
    }

    @ViewBuilder
    private func bottomFooter(width: CGFloat, height: CGFloat, bottomSafeInset: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer()

            let footerHeight = max(0, height - (viewFinderTop + viewFinderHeight))
            let showFooterDebugStroke = false
            CameraFooterView(
                camera: camera,
                onShutter: {
                    handleShutterPress()
                },
                onStartVideo: {
                    handleVideoPressStart()
                },
                onStopVideo: {
                    handleVideoPressEnd()
                },
                openRoll: {
                    showFilmRoll = true
                },
                bottomSafeInset: bottomSafeInset,
                isZoomSliderExpanded: $isZoomSliderExpanded,
                isZoomNotchDepthExpanded: $isZoomNotchDepthExpanded,
                zoomCloseTimer: $zoomCloseTimer,
                isFilmMenuOpen: $isFilmMenuOpen,
                rotationAngle: rotationAngle,
                // Pass gyro angle for shutter rim stroke
                angleDegrees: motion.angleDegrees
            )
            .frame(maxWidth: CGFloat.infinity)
            .frame(height: footerHeight)
            .animation(AnimationTokens.cameraChromeSpring, value: footerHeight)
            .overlay(alignment: .center) {
                if showFooterDebugStroke {
                    Rectangle().stroke(Color.red, lineWidth: 1)
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            footerFrame = geo.frame(in: .named("CameraScreenSpace"))
                        }
                        .onChangeCompat(of: geo.size) { _ in
                            footerFrame = geo.frame(in: .named("CameraScreenSpace"))
                        }
                }
            )
            .background(Color.clear)
        }
        .frame(width: width, height: height, alignment: .bottom)
        .zIndex(2)
    }

    @MainActor
    private func handleShutterPress() {
        guard !camera.isCaptureCooldownActive else { return }
        guard !camera.isRecordingVideo else { return }

        if deviceSupportsHaptics() {
            let generator = UIImpactFeedbackGenerator(style: .heavy)
            generator.prepare()
            generator.impactOccurred()
        }

        Task { @MainActor in
            withAnimation(.easeOut(duration: 0.07)) {
                shutterFlashOpacity = 1.0
            }
            try? await Task.sleep(nanoseconds: 70_000_000)
            withAnimation(.easeIn(duration: 0.28)) {
                shutterFlashOpacity = 0.0
            }
        }

        camera.capturePhoto()
    }


    @MainActor
    private func handleVideoPressStart() {
        guard !camera.isCaptureCooldownActive else { return }
        guard !camera.isRecordingVideo else { return }

        if deviceSupportsHaptics() {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.prepare()
            generator.impactOccurred()
        }

        camera.startVideoRecording()
    }


    @MainActor
    private func handleVideoPressEnd() {
        guard camera.isRecordingVideo else { return }
        camera.stopVideoRecording()
    }

    // MARK: - Main content

    private func cameraContent(width: CGFloat, height: CGFloat, safeAreaTop: CGFloat, bottomSafeInset: CGFloat) -> some View {
        // Detect iPad vs iPhone (moved up for viewFinderTop calculation)
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad

        // iPad 11-inch models need a reduced top gap so the footer carousel isn't cut off.
        // iPad 11" Pro: 834×1210, Air 11": 820×1180 → height range 1150–1220
        let isIPad11Inch = isIPad && height >= 1150 && height <= 1220
        let defaultViewFinderTop: CGFloat = isIPad11Inch ? 4 : 62


        // FIXED: Calculate responsive viewfinder height that works on all devices
        // Reserve space for header toolbar (approx 132pt = 78pt top padding + 54pt height)
        let headerReservedSpace: CGFloat = 154

        // Footer reserved space calculation (updated to match actual footer layout):
        // - bottomBarBottomPadding: 34pt
        // - bottomSafeInset: ~34pt
        // - bottomBarHeight: 48pt
        // - gapButtonsToBottomBar: 28pt
        // - shutter (74pt) + zoom (42pt) + gap (24pt): 140pt
        // Total: 34 + 34 + 48 + 28 + 140 = 285pt (use 245pt + bottomSafeInset for dynamic calculation)
        let footerMinReservedSpace: CGFloat = 0 + bottomSafeInset

        // Calculate maximum available height for viewfinder
        let maxAvailableHeight = height - headerReservedSpace - footerMinReservedSpace
        
        // Ideal viewfinder aspect ratio:
        // - iPad: 1:1 (square)
        // - iPhone: 2:3 (height = width * 1.5)
        let idealViewFinderHeight = isIPad ? width : (width * 1.5)
        
        // Use the smaller of ideal or available space to ensure footer is always visible
        let baseViewFinderHeight = min(idealViewFinderHeight, maxAvailableHeight)

        // Dynamic viewFinderTop: shrink the top gap if the footer would be too short.
        // Minimum footer needed: style carousel + shutter + zoom ≈ 132pt + bottomSafeInset
        let minFooterSpace: CGFloat = 132 + bottomSafeInset
        let footerWithDefault = height - (defaultViewFinderTop + baseViewFinderHeight)
        let viewFinderTop: CGFloat = footerWithDefault >= minFooterSpace
            ? defaultViewFinderTop
            : max(0, defaultViewFinderTop - (minFooterSpace - footerWithDefault))
        
        let viewFinderHeight: CGFloat = baseViewFinderHeight


        // Use device-specific corner radius to match the physical screen
        let glassOuterCornerRadius: CGFloat = deviceCornerRadius(for: CGSize(width: width, height: height))
        let slideUpDistance = (viewFinderTop + viewFinderHeight)

        return ZStack {
            // Device info overlay — visible when Debug View is enabled in Settings
            if debugView {
                Text(verbatim: "geoH=\(Int(height)) w=\(Int(width)) iPad=\(isIPad) vfTop=\(Int(viewFinderTop))")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.yellow)
                    .padding(6)
                    .background(Color.black.opacity(0.8))
                    .cornerRadius(6)
                    .position(x: width / 2, y: height / 2)
                    .zIndex(999)
            }

            previewView(width: width, viewFinderTop: viewFinderTop, viewFinderHeight: viewFinderHeight, baseViewFinderHeight: baseViewFinderHeight, slideUpDistance: slideUpDistance)
                // Blur/opacity bound to settings sheet drag progress
                .blur(radius: showSettingsSheet ? 40 * (1 - settingsDismissProgress) : 0)
                .opacity(screenshotBackgroundFilename.isEmpty ? (showSettingsSheet ? Double(settingsDismissProgress) : 1.0) : 0)
                .animation(.easeInOut(duration: 0.5), value: showSettingsSheet)

            // Screenshot background image/video — fits within the viewfinder cutout
            if !screenshotBackgroundFilename.isEmpty,
               let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(screenshotBackgroundFilename) {
                if screenshotBackgroundFilename.hasSuffix(".mp4") {
                    LoopingVideoView(url: url)
                        .frame(width: width, height: viewFinderHeight)
                        .clipped()
                        .position(x: width / 2, y: viewFinderTop + viewFinderHeight / 2)
                        .blur(radius: showSettingsSheet ? 40 * (1 - settingsDismissProgress) : 0)
                        .opacity(showSettingsSheet ? Double(settingsDismissProgress) : 1.0)
                        .animation(.easeInOut(duration: 0.5), value: showSettingsSheet)
                        .allowsHitTesting(false)
                        .zIndex(0.05)
                } else if let data = try? Data(contentsOf: url),
                          let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: viewFinderHeight, alignment: .top)
                        .clipped()
                        .position(x: width / 2, y: viewFinderTop + viewFinderHeight / 2)
                        .blur(radius: showSettingsSheet ? 40 * (1 - settingsDismissProgress) : 0)
                        .opacity(showSettingsSheet ? Double(settingsDismissProgress) : 1.0)
                        .animation(.easeInOut(duration: 0.5), value: showSettingsSheet)
                        .allowsHitTesting(false)
                        .zIndex(0.05)
                }
            }

            viewFinderCutoutOverlay(
                width: width,
                height: height,
                viewFinderTop: viewFinderTop,
                viewFinderHeight: viewFinderHeight,
                glassOuterCornerRadius: glassOuterCornerRadius,
                slideUpDistance: slideUpDistance,
                bottomCornerRadius: 36,
                safeAreaTop: safeAreaTop,
                notchDepth: isZoomNotchDepthExpanded ? 36 : 0,
                notchWidthFraction: 0.80,
                outerHalfWidth: isZoomNotchWidthExpanded ? 155 : 20,
                innerHalfWidth: isZoomNotchWidthExpanded ? 90 : 5,
                leftNotchDepth: isGridNotchDepthExpanded ? 48 : 0,
                leftOuterHalfHeight: isGridNotchWidthExpanded ? 110 : 20,
                leftInnerHalfHeight: isGridNotchWidthExpanded ? 58 : 5
            )

            viewFinderGuideOverlay(
                width: width,
                height: height,
                viewFinderTop: viewFinderTop,
                viewFinderHeight: viewFinderHeight,
                slideUpDistance: slideUpDistance
            )

            // Capture grid, inside the viewfinder rect, riding
            // the same slide as the guide overlay. It renders
            // BENEATH the matte (the cutout overlay, 0.1) so
            // the frame's shapes - the option gauge's notch
            // included - cover the lines where they cross
            // (Jared, 2026-12-19).
            if captureGrid > 0 {
                CaptureGridView(mode: captureGrid)
                    .frame(width: width, height: viewFinderHeight)
                    .position(x: width / 2, y: viewFinderTop + viewFinderHeight / 2)
                    .offset(y: -styleMenuProgress * slideUpDistance)
                    .allowsHitTesting(false)
                    .zIndex(0.05)
            }

            // (The live histogram lives in the top toolbar's
            // centre slot, aligned with the flash and
            // settings buttons - see topToolbar.)

            // The level gauge, dead centre of the viewfinder.
            // Only while the viewfinder is actually on
            // screen: the roll and the settings sheet cover
            // it, and a live gauge under a cover is wasted
            // motion updates (Jared, 2026-12-19). Removing it
            // also releases the motion service (its
            // onDisappear), so it costs nothing while hidden.
            if !showFilmRoll && !showSettingsSheet {
                LevelGaugeView(rotationAngle: rotationAngle)
                    .position(x: width / 2, y: viewFinderTop + viewFinderHeight / 2)
                    .offset(y: -styleMenuProgress * slideUpDistance)
                    .allowsHitTesting(false)
                    .zIndex(0.3)
                    .transition(.opacity)
            }

            if isZoomSliderVisible {
                ZoomSlider(camera: camera, isExpanded: $isZoomSliderExpanded, showLabel: false, closeTimer: $zoomCloseTimer)
                    .frame(width: width)
                    .position(x: width / 2, y: viewFinderTop + viewFinderHeight - 18)
                    .zIndex(5)
            }

            // The grid option gauge's contents, seated in
            // the left-edge notch the matte grows while the
            // grid button is press-dragged (the notch itself
            // is drawn by viewFinderCutoutOverlay): the two
            // style glyphs stacked at the viewfinder's
            // vertical centre, the selected one in the
            // picker's amber, and the selection's name just
            // right of the notch, the way the zoom label
            // rides its
            // ruler. Display only - the button's drag drives
            // the selection.
            if gridGaugeActive {
                VStack(spacing: 8) {
                    gridGaugeGlyph(style: 1)
                    gridGaugeGlyph(style: 2)
                }
                .position(x: 24, y: viewFinderTop + viewFinderHeight / 2)
                .zIndex(6)
                .allowsHitTesting(false)
                .transition(.opacity)

                Text(captureGrid == 1 ? "Rule of thirds"
                     : captureGrid == 2 ? "Golden ratio"
                     : "No grid")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
                    .frame(width: 180, alignment: .leading)
                    .position(x: 60 + 90, y: viewFinderTop + viewFinderHeight / 2)
                    .zIndex(6)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            previewControlsOverlay(
                width: width,
                height: height,
                viewFinderTop: viewFinderTop,
                viewFinderHeight: viewFinderHeight
            )

            // The manual controls panel, docked over the
            // viewfinder's lower edge while open.
            // The open manual section's panel, docked over
            // the viewfinder's lower edge and shifted right
            // of the tool stack so it never hides under it.
            if let section = manualSection {
                ManualControlsPanel(camera: camera, section: section) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        manualSection = nil
                    }
                }
                .frame(width: width - 68)
                .position(x: 68 + (width - 68) / 2, y: viewFinderTop + viewFinderHeight - 92)
                .zIndex(4)
                .transition(.opacity)
            }

            topToolbar(
                width: width,
                height: height,
                headerHeight: 54,
                slideUpDistance: slideUpDistance,
                viewFinderTop: viewFinderTop
            )

            bottomFooter(
                width: width,
                height: height,
                bottomSafeInset: bottomSafeInset,
                viewFinderTop: viewFinderTop,
                viewFinderHeight: viewFinderHeight
            )

            filmMenuOverlayView()
        }
        .frame(width: width, height: height, alignment: .top)
        .coordinateSpace(name: "CameraScreenSpace")
        .onPreferenceChange(ZoomButtonCenterYPreferenceKey.self) { y in
            zoomButtonCenterY = y
        }
        .onChangeCompat(of: isFilmMenuOpen) { open in
            // Slide the camera chrome up as the stock grid opens
            // (the styleMenuProgress plumbing kept from the
            // original app) and keep the overlay mounted until its
            // own close animation reports completion.
            withAnimation(styleMenuAnimation) {
                styleMenuProgress = open ? 1 : 0
            }
            if open {
                showFilmMenuOverlay = true
            }
        }
    }

    /// The two-column film stock grid, mounted while
    /// `showFilmMenuOverlay` (kept mounted through the close
    /// animation; the overlay's onClosed unmounts it).
    @ViewBuilder
    private func filmMenuOverlayView() -> some View {
        if showFilmMenuOverlay {
            FilmStockMenuOverlay(
                stocks: FilmStockID.allCases,
                selected: Binding(
                    get: { camera.loadedStockID },
                    set: { camera.loadedStockID = $0 }
                ),
                onSelect: { stock in
                    camera.loadedStockID = stock
                },
                onClose: {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        isFilmMenuOpen = false
                    }
                },
                isOpen: $isFilmMenuOpen,
                onClosed: {
                    showFilmMenuOverlay = false
                },
                finalSidePaddingBottomMode: 8,
                finalBottomInset: 112,
                startCircleSize: 74
            )
            .frame(maxWidth: CGFloat.infinity, maxHeight: CGFloat.infinity)
            .ignoresSafeArea()
            .transition(.identity)
            .animation(AnimationTokens.cameraChromeSpring, value: isFilmMenuOpen)
            .zIndex(10)
        } else {
            EmptyView()
        }
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let safeTop = geo.safeAreaInsets.top
            let bottomSafe = geo.safeAreaInsets.bottom

            cameraContent(width: width, height: height, safeAreaTop: safeTop, bottomSafeInset: bottomSafe)
        }
        .background(Color.black)
        .ignoresSafeArea()
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            motion.retain()
        }
        .onAppear {
            // Dismiss any active keyboard (fixes bug where iOS password autofill keyboard stays visible)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

            updateRotation()
        }
        .onChangeCompat(of: motion.physicalOrientation) { newOrientation in
            guard !showSettingsSheet else { return }
            updateRotation(for: newOrientation)
            camera.physicalOrientation = newOrientation
        }
        .onReceive(NotificationCenter.default.publisher(for: .cameraShutterPressed)) { _ in
            handleShutterPress()
        }
        .onCameraCaptureEvent { event in
            switch event.phase {
            case .began:
                let work = DispatchWorkItem { @MainActor in
                    didStartVideoFromCameraControl = true
                    handleVideoPressStart()
                }
                cameraControlHoldWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            case .ended:
                if didStartVideoFromCameraControl || camera.isRecordingVideo {
                    handleVideoPressEnd()
                    didStartVideoFromCameraControl = false
                } else {
                    cameraControlHoldWork?.cancel()
                    handleShutterPress()
                }
                cameraControlHoldWork = nil
            case .cancelled:
                cameraControlHoldWork?.cancel()
                cameraControlHoldWork = nil
                if didStartVideoFromCameraControl {
                    handleVideoPressEnd()
                }
                didStartVideoFromCameraControl = false
            @unknown default:
                break
            }
        }
        .onDisappear {
            motion.release()
        }
        // Full page, not a sheet (2026-12-17): the roll and the
        // shot viewer inside it cover the camera completely, the
        // session stops while they are up (see the showFilmRoll
        // change handler), and restarts when the page closes.
        .fullScreenCover(isPresented: $showFilmRoll, onDismiss: {
            camera.startSession()
        }) {
            FilmRollView()
        }
    }


    @discardableResult
    private func updateRotation(for orientation: UIDeviceOrientation? = nil) -> Bool {
        let orientation = orientation ?? motion.physicalOrientation

        // Determine the target angle for this orientation
        let targetDegrees: Double
        switch orientation {
        case .landscapeLeft:
            targetDegrees = 90
        case .landscapeRight:
            targetDegrees = -90
        case .portrait:
            targetDegrees = 0
        case .portraitUpsideDown:
            targetDegrees = 180
        default:
            return false // Don't change for faceUp, faceDown, or unknown
        }

        // Get current angle in degrees
        let currentDegrees = rotationAngle.degrees

        // Find the equivalent target angle that's closest to current angle.
        // Angles repeat every 360°, so we check target, target+360, and target-360
        let candidates = [targetDegrees, targetDegrees + 360, targetDegrees - 360]
        let closest = candidates.min(by: { abs($0 - currentDegrees) < abs($1 - currentDegrees) }) ?? targetDegrees

        guard closest != currentDegrees else { return false }
        withAnimation(.easeInOut) {
            rotationAngle = .degrees(closest)
        }
        return true
    }
}

// MARK: - Compatibility helpers for content transitions

private struct BlurScaleModifier: ViewModifier {
    var blur: CGFloat
    var scale: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .blur(radius: blur)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static var blurScale: AnyTransition {
        .modifier(
            active: BlurScaleModifier(blur: 10, scale: 0.85, opacity: 0.0),
            identity: BlurScaleModifier(blur: 0, scale: 1.0, opacity: 1.0)
        )
    }
}

private struct PreiOS18ContentTransitionCompat: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content
                .transition(.asymmetric(insertion: .blurScale, removal: .blurScale))
        }
    }
}

private extension View {
    @ViewBuilder
    func applyBlurReplaceIfAvailable() -> some View {
        self
    }

    // Lightweight type erasure to help the compiler when needed
    func eraseToAnyView() -> AnyView {
        AnyView(self)
    }
}

// MARK: - Looping Video View (for debug screenshot background)

private struct LoopingVideoView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> LoopingPlayerUIView {
        LoopingPlayerUIView(url: url)
    }

    func updateUIView(_ uiView: LoopingPlayerUIView, context: Context) {}
}

private final class LoopingPlayerUIView: UIView {
    private var playerLayer: AVPlayerLayer?
    private var loopObserver: Any?
    private var sizeObserver: NSKeyValueObservation?

    init(url: URL) {
        super.init(frame: .zero)
        clipsToBounds = true

        let player = AVPlayer(url: url)
        player.actionAtItemEnd = .none

        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resize // We size the layer manually for top-alignment
        self.layer.addSublayer(layer)
        self.playerLayer = layer

        sizeObserver = player.currentItem?.observe(\.presentationSize, options: [.new, .initial]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.setNeedsLayout()
            }
        }

        loopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { _ in
            player.seek(to: .zero)
            player.play()
        }

        player.play()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let playerLayer else { return }
        let videoSize = playerLayer.player?.currentItem?.presentationSize ?? .zero
        guard videoSize.width > 0, videoSize.height > 0 else {
            playerLayer.frame = bounds
            return
        }
        // Aspect-fill, top-aligned
        let scale = max(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let scaledWidth = videoSize.width * scale
        let scaledHeight = videoSize.height * scale
        playerLayer.frame = CGRect(
            x: (bounds.width - scaledWidth) / 2,
            y: 0,
            width: scaledWidth,
            height: scaledHeight
        )
    }

    deinit {
        if let obs = loopObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        sizeObserver?.invalidate()
    }
}

// Make onChangeCompat visible to other files (internal by default)
extension View {
    // Compatibility wrapper for onChange to silence iOS 17 warnings
    @ViewBuilder
    func onChangeCompat<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            self.onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}

