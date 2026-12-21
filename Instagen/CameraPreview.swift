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

/// The phases of the viewfinder's vertical pan, routed
/// to the open gauge's scrub while a menu is open.
enum ViewfinderPanPhase {
    case began, changed, ended
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var viewFinderRect: CGRect = .zero
    var horizontalSwipesEnabled: Bool = true
    var onSwipeUp: (() -> Void)? = nil
    var onSwipeDown: (() -> Void)? = nil
    /// Pinch on the viewfinder: true steps one lens up,
    /// false one lens down (the screen clamps, no cycling).
    var onPinchLens: ((Bool) -> Void)? = nil
    /// True while any gauge menu is open: the up/down
    /// swipes (gallery / settings) stand down, and a
    /// vertical pan on the viewfinder scrubs the open
    /// gauge instead (Jared, 2026-12-20).
    var gaugeMenuOpen: Bool = false
    /// The viewfinder pan while a gauge menu is open:
    /// phase, vertical translation and vertical velocity
    /// (points and points/sec, down positive).
    var onGaugePan: ((ViewfinderPanPhase, CGFloat, CGFloat) -> Void)? = nil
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

        // Pinch: snap one lens down (closed) or up (out)
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.cancelsTouchesInView = false

        // Vertical pan: the open gauge's scrub surface.
        // Its delegate keeps it dormant unless a gauge
        // menu is open, so the swipes, taps and pinch are
        // exactly as they were when no menu is up.
        let gaugePan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleGaugePan(_:)))
        gaugePan.maximumNumberOfTouches = 1
        gaugePan.cancelsTouchesInView = false
        gaugePan.delegate = context.coordinator

        view.addGestureRecognizer(left)
        view.addGestureRecognizer(right)
        view.addGestureRecognizer(up)
        view.addGestureRecognizer(down)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(gaugePan)

        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        // Keep gravity correct if environment changes
        uiView.videoPreviewLayer.videoGravity = .resizeAspectFill
        context.coordinator.viewFinderRect = viewFinderRect
        context.coordinator.horizontalSwipesEnabled = horizontalSwipesEnabled
        context.coordinator.gaugeMenuOpen = gaugeMenuOpen
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwipeUp: onSwipeUp, onSwipeDown: onSwipeDown, onPinchLens: onPinchLens, onGaugePan: onGaugePan, onTap: onTap,
                    onFocusTap: onFocusTap, onLockTap: onLockTap)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // Cooldown between accepted swipes to ensure only one step per gesture sequence
        private var lastAcceptedSwipeTime: TimeInterval = 0
        private let minSwipeInterval: TimeInterval = 0.30 // 300 ms

        private let onSwipeUp: (() -> Void)?
        private let onSwipeDown: (() -> Void)?
        private let onPinchLens: ((Bool) -> Void)?
        private let onGaugePan: ((ViewfinderPanPhase, CGFloat, CGFloat) -> Void)?
        /// Mirrored from the representable on every
        /// update: a gauge menu is open, so the up/down
        /// swipes stand down and the pan may begin.
        var gaugeMenuOpen: Bool = false
        /// One lens step per pinch, however far it travels.
        private var pinchStepped = false
        private let onTap: (() -> Void)?
        private let onFocusTap: ((CGPoint, CGPoint) -> Void)?
        private let onLockTap: ((CGPoint, CGPoint) -> Void)?
        var viewFinderRect: CGRect = .zero
        var horizontalSwipesEnabled: Bool = true

        init(onSwipeUp: (() -> Void)?, onSwipeDown: (() -> Void)?, onPinchLens: ((Bool) -> Void)?, onGaugePan: ((ViewfinderPanPhase, CGFloat, CGFloat) -> Void)?, onTap: (() -> Void)?,
             onFocusTap: ((CGPoint, CGPoint) -> Void)?,
             onLockTap: ((CGPoint, CGPoint) -> Void)?) {
            self.onSwipeUp = onSwipeUp
            self.onSwipeDown = onSwipeDown
            self.onPinchLens = onPinchLens
            self.onGaugePan = onGaugePan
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

            // A gauge menu owns the vertical axis while
            // it is open: the gallery / settings swipes
            // stand down (the viewfinder pan scrubs the
            // gauge instead).
            if gesture.direction == .up || gesture.direction == .down {
                guard !gaugeMenuOpen else { return }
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
                // Swipe down on the camera view -> open settings
                AppLogger.shared.log(.info, "Camera", "User swiped screen down (open settings)")
                onSwipeDown?()
            default:
                break
            }
        }

        /// Pinch to snap lenses: crossing the threshold
        /// steps exactly one lens - out to the next
        /// highest, closed to the next lowest - and the
        /// latch holds until the fingers lift, so one
        /// pinch is one step (Jared, 2026-12-20).
        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                pinchStepped = false
            case .changed:
                guard !pinchStepped else { return }
                if gesture.scale > 1.22 {
                    pinchStepped = true
                    onPinchLens?(true)
                } else if gesture.scale < 0.82 {
                    pinchStepped = true
                    onPinchLens?(false)
                }
            default:
                break
            }
        }

        /// The pan exists only for the open gauge: with
        /// no menu up it never begins, so the viewfinder's
        /// other gestures are untouched.
        nonisolated func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer is UIPanGestureRecognizer {
                return MainActor.assumeIsolated { gaugeMenuOpen }
            }
            return true
        }

        /// The EV hold pairs the long-press with the
        /// gauge pan: the press opens the EV gauge and
        /// the same finger's drag scrubs it, so those
        /// two recognizers may run together (Jared,
        /// 2026-12-21). Every other pairing keeps the
        /// default exclusivity.
        nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer is UILongPressGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
                || (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UILongPressGestureRecognizer)
        }

        @objc func handleGaugePan(_ gesture: UIPanGestureRecognizer) {
            guard gaugeMenuOpen else { return }
            let translationY = gesture.translation(in: gesture.view).y
            let velocityY = gesture.velocity(in: gesture.view).y
            switch gesture.state {
            case .began:
                onGaugePan?(.began, translationY, velocityY)
            case .changed:
                onGaugePan?(.changed, translationY, velocityY)
            case .ended, .cancelled, .failed:
                onGaugePan?(.ended, translationY, velocityY)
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
    var rightNotchDepth: CGFloat = 0
    var rightOuterHalfHeight: CGFloat = 20
    var rightInnerHalfHeight: CGFloat = 5

    // Animate Y, Height, bottom corner radius, all three
    // notches' depths and half-extents
    var animatableData: AnimatablePair<AnimatablePair<AnimatablePair<AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>, AnimatablePair<CGFloat, CGFloat>>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(
                AnimatablePair(
                    AnimatablePair(AnimatablePair(AnimatablePair(rect.origin.y, rect.size.height), AnimatablePair(bottomCornerRadius, notchDepth)), AnimatablePair(outerHalfWidth, innerHalfWidth)),
                    AnimatablePair(leftNotchDepth, AnimatablePair(leftOuterHalfHeight, leftInnerHalfHeight))
                ),
                AnimatablePair(rightNotchDepth, AnimatablePair(rightOuterHalfHeight, rightInnerHalfHeight))
            )
        }
        set {
            rect.origin.y = newValue.first.first.first.first.first
            rect.size.height = newValue.first.first.first.first.second
            bottomCornerRadius = newValue.first.first.first.second.first
            notchDepth = newValue.first.first.first.second.second
            outerHalfWidth = newValue.first.first.second.first
            innerHalfWidth = newValue.first.first.second.second
            leftNotchDepth = newValue.first.second.first
            leftOuterHalfHeight = newValue.first.second.second.first
            leftInnerHalfHeight = newValue.first.second.second.second
            rightNotchDepth = newValue.second.first
            rightOuterHalfHeight = newValue.second.second.first
            rightInnerHalfHeight = newValue.second.second.second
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
                leftInnerHalfHeight: leftInnerHalfHeight,
                rightNotchDepth: rightNotchDepth,
                rightOuterHalfHeight: rightOuterHalfHeight,
                rightInnerHalfHeight: rightInnerHalfHeight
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
    /// The coupled gallery sheet (Jared, 2026-12-20): the
    /// roll is an overlay, not a cover, and ONE offset drives
    /// both pages - the roll sits at rollOffset while the
    /// camera page rides at rollOffset - rollScreenHeight, so
    /// opening slides the camera up off the top as the roll
    /// rises, and closing (button or the roll's own pull)
    /// brings it back down. One sheet, two pages.
    @State private var rollPresented = false
    @State private var rollOffset: CGFloat = 0
    /// The settings page is the roll's mirror image: it
    /// parks one screen ABOVE (settingsOffset counts from
    /// a full screen height down to 0 as it opens) while
    /// the camera page rides down by the same amount, so
    /// the two slide together like one sheet - the
    /// opposite of the swipe-up gallery (Jared,
    /// 2026-12-20).
    @State private var settingsPresented = false
    @State private var settingsOffset: CGFloat = 0
    @State private var rollScreenHeight: CGFloat = UIScreen.main.bounds.height

    /// The tap-to-focus reticle, in the viewfinder stack's
    /// own coordinates: where it sits, whether it is a lock
    /// (persists, amber) or a plain tap (fades), and a token
    /// so a stale fade timer cannot clear a newer reticle.
    @State private var reticlePoint: CGPoint?
    @State private var reticleLocked = false
    @State private var reticleToken = 0
    /// The reticle's entrance and blink, driven from
    /// showReticle: it fades in while shrinking from
    /// 1.4x to rest, blinks once to 25%, returns to full,
    /// then fades out (Jared, 2026-12-20).
    @State private var reticleScale: CGFloat = 1.0
    @State private var reticleOpacity: Double = 0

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
    // The viewfinder gauges (Jared, 2026-12-19): the
    // matte's left edge grows its notch at vertical centre -
    // the zoom ruler's frame treatment, rotated - and hosts
    // one gauge at a time: the grid picker, or a manual
    // control (exposure, focus, white balance) with an Auto
    // step and the zoom ruler reborn as its manual slider.
    // A gauge opens by press-drag (scrubs; closes on
    // release), or by press-hold / a manual button's tap
    // (pins open until a choice is tapped or the viewfinder
    // dismisses it).
    /// Which control the left-edge notch gauge is showing.
    enum GaugeKind {
        case grid, exposure, iso, focus, whiteBalance, lens, ev
    }
    @State private var activeGauge: GaugeKind? = nil
    @State private var lastGaugeKind: GaugeKind = .grid
    @State private var gaugePinned = false
    /// Which edge the EV gauge opened on - set by the
    /// viewfinder hold that summoned it (Jared,
    /// 2026-12-21): the side the finger pressed.
    @State private var evGaugeOnRight = false
    @State private var gaugeFeedback = UISelectionFeedbackGenerator()
    // The snap-over pop: a small impact when a scrub
    // crosses between the Auto detent and the manual
    // gauge, in either direction (Jared, 2026-12-19).
    @State private var gaugePopFeedback = UIImpactFeedbackGenerator(style: .medium)
    // Scrub captures, taken when a drag starts.
    @State private var gaugeDragStartGrid = 0
    @State private var gaugeDragStartLens = 0
    /// The discrete pickers' (grid, lens) stream position,
    /// in option steps: fractional while a drag or a
    /// settle is travelling, nil at rest (the stream then
    /// sits exactly on the selection). The options scroll
    /// with the finger like the ruler's detents, and the
    /// option resting at the centre - level with the
    /// label - is the selected one (Jared, 2026-12-20).
    @State private var gaugeDiscretePosition: Double? = nil
    @State private var gaugeDiscreteSettleToken = UUID()
    /// The discrete stream's pitch: one option every 52pt
    /// (a 44pt cell on an 8pt gap), so a drag of one pitch
    /// moves the stream exactly one option - 1:1.
    private let gaugeDiscretePitch: CGFloat = 52
    /// The lens gauge's selected option while it is open:
    /// captured from the camera when the gauge opens or a
    /// drag begins, then driven by the scrub and the pinned
    /// taps (the camera's own lens index derives from the
    /// live zoom factor and lags a scrub by a few frames).
    @State private var gaugeLensSelection = 0
    @State private var gaugeDragStartValue = 0.0
    @State private var gaugeDragStartAuto = true
    @State private var gaugeDragCaptured = false
    /// When the active drag last moved. The auto-close
    /// deadline trusts a captured drag only while this is
    /// fresh - a drag whose end event was swallowed (the
    /// 5x constituent switch rebuilds the view mid-drag)
    /// would otherwise hold the menu open forever
    /// (Jared, 2026-12-20).
    @State private var gaugeLastDragActivity = Date()
    @State private var gaugeLastNotch = Int.min
    // The live scrubbed value of a slider gauge, in ruler
    // units; nil while the scrub sits in the Auto step (or
    // no scrub is running) - the ruler then shows the
    // camera's own stored value.
    @State private var gaugeScrubValue: Double? = nil
    // Release momentum (Jared, 2026-12-19): while the
    // finger is down the stream tracks it 1:1; on a flick
    // release this value takes over - it starts at the
    // release value and springs to the projected rest
    // point, overshooting into the bounce at the ends.
    // The camera follows it (clamped) while it runs.
    @State private var gaugeMomentumValue: Double? = nil
    // The throw's coast driver (Jared, 2026-12-21): a
    // 60fps timer integrating the release velocity with
    // exponential decay, writing gaugeMomentumValue per
    // tick so the ruler and the camera travel together.
    @State private var gaugeMomentumTimer: Timer? = nil
    @State private var gaugeMomentumVelocity: Double = 0
    @State private var gaugeMomentumKind: GaugeKind? = nil
    @State private var gaugeMomentumLastTick = Date()
    // The drag's own recent values, for measuring the
    // release velocity from the finger's actual last
    // motion rather than the gesture's report.
    @State private var gaugeScrubSamples: [(time: TimeInterval, value: Double)] = []
    // The discrete streams' throw (lens, grid): the
    // same coast shape as the rulers', driven on
    // gaugeDiscretePosition, with stiffer friction.
    @State private var gaugeDiscreteMomentumTimer: Timer? = nil
    @State private var gaugeDiscreteVelocity: Double = 0
    @State private var gaugeDiscreteLastTick = Date()
    @State private var gaugeDiscreteSamples: [(time: TimeInterval, value: Double)] = []
    // The value a drag adopted when it crossed out of
    // Auto mid-drag: the crossing's continuation is
    // anchored there, not at the range minimum.
    @State private var gaugeAutoCrossAnchor: Double? = nil
    @State private var gaugeMomentumToken = UUID()
    // Non-nil while an animated mode switch is travelling
    // (the stream springing between the minimum detent
    // and the A position): true = into Auto, false = out
    // of Auto into the manual gauge.
    @State private var gaugeSwitchToAuto: Bool? = nil
    // The idle auto-close: the gauge menu closes two
    // seconds after the last interaction (Jared,
    // 2026-12-19). Every interaction re-arms this token;
    // only the latest arm can fire.
    @State private var gaugeCloseToken = UUID()
    // The gauge contents' own opacity, driven separately
    // so a close can fade the contents out BEFORE the
    // notch background collapses (Jared's video,
    // 2026-12-19: the ruler and label outlived the
    // notch).
    @State private var gaugeContentsOpacity: Double = 1

    /// Live histogram in the viewfinder: the raw feed's RGB
    /// distribution (not the print preview's) - the exposure
    /// readout for the manual controls. The feed is always
    /// on (Jared, 2026-12-20); this persists only whether
    /// the toolbar control sits expanded or collapsed.
    @AppStorage("settings.liveHistogram") private var histogramExpanded = false
    // (The film.printPreviewGrain AppStorage went with the
    // GRAIN toggle, Dec 16, 2026. Preview grain itself was
    // switched off Dec 21, 2026 - see the onAppear below.)
    @StateObject private var previewController = FilmPreviewController()
    @Environment(\.scenePhase) private var scenePhase

    // Settings sheet presentation

    /// 0 = sheet fully presented (camera hidden), 1 = sheet dismissed (camera visible)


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
    // Control layout schema (see SettingsSheetView):
    // Style 1 keeps every control on the viewfinder tool
    // stack; Style 2 moves the focus and lens buttons
    // into the camera footer, so the stack drops them.
    @AppStorage("settings.controlLayout") private var controlLayout: Int = 1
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
    // The left-edge notch that seats the viewfinder
    // gauges: same two-phase grow as the zoom notch -
    // depth, then width.
    // The edge notches' expansion is PER SIDE (Jared,
    // 2026-12-21): a switch animates the outgoing side
    // closed and the incoming side open at the same
    // time, which one shared pair of flags cannot
    // express - the shared version either sequenced
    // the two (too slow) or flipped the single notch
    // instantly (no animation at all).
    @State private var isGaugeLeftNotchDepthExpanded: Bool = false
    @State private var isGaugeLeftNotchWidthExpanded: Bool = false
    @State private var isGaugeRightNotchDepthExpanded: Bool = false
    @State private var isGaugeRightNotchWidthExpanded: Bool = false
    // The kind each side's notch is sized for: while
    // both sides are mid-animation, each keeps its own
    // gauge's dimensions until it has landed.
    @State private var gaugeLeftNotchKind: GaugeKind = .grid
    @State private var gaugeRightNotchKind: GaugeKind = .grid
    // The same notch, rotated: Style 2's lens gauge
    // grows the matte's BOTTOM notch (the shape the old
    // zoom slider used) instead of the left one.
    @State private var isGaugeBottomNotchDepthExpanded: Bool = false
    @State private var isGaugeBottomNotchWidthExpanded: Bool = false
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
                openRoll()
            }, onSwipeDown: {
                if !rollPresented && !settingsPresented { openSettings() }
            }, onPinchLens: { up in
                // One lens step, clamped at the ends (the
                // engine reports whether a switch really
                // happened) - the pop fires only on a
                // switch, the zoom button's label follows
                // the published lens, and the lens menu
                // stays shut (Jared, 2026-12-20).
                guard !camera.isRecordingVideo else { return }
                if camera.stepLens(up: up) {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                }
            }, gaugeMenuOpen: activeGauge != nil, onGaugePan: { phase, translationY, velocityY in
                routeViewfinderPanToGauge(phase: phase, translationY: translationY, velocityY: velocityY)
            }, onTap: {
                // A viewfinder tap dismisses an open gauge -
                // pinned ones by design, and any other open
                // gauge once its drag has gone quiet, so a
                // wedged-open menu always has a way out.
                if activeGauge != nil && Date().timeIntervalSince(gaugeLastDragActivity) > 0.5 { closeGauge() }
                if isZoomSliderExpanded {
                    zoomCloseTimer?.cancel()
                    zoomCloseTimer = nil
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        isZoomSliderExpanded = false
                    }
                }
            }, onFocusTap: { devicePoint, viewPoint in
                // With the focus gauge open in manual
                // focus, a tap means "focus there": the
                // one-shot autofocus runs at the point
                // and the distance it finds becomes the
                // manual value (Jared, 2026-12-21). The
                // scoping is the point - everywhere else
                // a tap in manual focus only meters, so
                // a set distance is never overwritten by
                // a metering tap.
                let adoptFocus = activeGauge == .focus && camera.manualFocusEnabled
                if gaugePinned && !adoptFocus { closeGauge() }
                // A fresh tap releases a lock before re-aiming.
                if camera.focusExposureLocked {
                    camera.unlockFocusAndExposure()
                }
                // A small haptic bump under the tap, so the
                // focus point is felt as well as seen (Jared,
                // 2026-12-20). Light on purpose - the lock's
                // medium thump stays the bigger event.
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.prepare()
                generator.impactOccurred()
                if adoptFocus {
                    // The adopt runs its own one-shot
                    // meter at the point (unless exposure
                    // is manual), so it replaces the
                    // normal tap path wholesale here.
                    camera.adoptFocusDistance(at: devicePoint)
                    scheduleGaugeAutoClose()
                } else {
                    camera.focusAndExpose(at: devicePoint)
                }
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
                // The same hold brings up the EV
                // (brightness) slider (Jared, 2026-12-21):
                // it pops up on whichever edge of the
                // viewfinder the press landed, and the
                // finger is already down on it - the
                // viewfinder's gauge pan, now allowed to
                // run alongside the long-press, scrubs it
                // as the hold slides up or down, and the
                // release ends the scrub like any gauge
                // drag. This hold is how EV is reached;
                // there is no EV button.
                evGaugeOnRight = viewPoint.x >= width / 2
                if activeGauge != .ev { openGauge(.ev, pinned: false) }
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
                // A circle, not the rounded square (Jared,
                // 2026-12-20 - the circle is how it should
                // read, and how he remembers it).
                Circle()
                    .stroke(reticleLocked ? Color.orange : Color.white, lineWidth: 1.5)
                    .frame(width: 64, height: 64)
                    .scaleEffect(reticleScale)
                    .opacity(reticleOpacity)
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
            // Preview grain is OFF (Jared, 2026-12-21): the
            // per-frame noise read as digital crunch over
            // the colour. The preview shows colour, contrast
            // and key; the print brings the grain.
            previewController.setGrainEnabled(false)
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
            // The lens menu causes back-to-back camera
            // switches itself (the legacy path picks lenses
            // by switching inputs) - it must survive its own
            // picks, or it blinks shut and reopens on every
            // change (Jared, 2026-12-20). It still tears
            // down when the new camera cannot serve it: a
            // flip to the front camera, or a single-lens
            // device.
            if activeGauge != .lens || camera.isUsingFrontCamera || camera.lensOptionCount <= 1 {
                activeGauge = nil
                gaugePinned = false
            }
            reticlePoint = nil
            reticleLocked = false
        }
        .onChangeCompat(of: rollPresented) { isOpen in
            updatePreviewPause()
            // The roll is a full page now, not a sheet: while it
            // (or the shot viewer inside it) is up, the camera
            // session stops outright - a sheet left the sensor
            // running underneath (2026-12-17).
            if isOpen { camera.stopSession() }
        }
        .onChangeCompat(of: settingsPresented) { isOpen in
            updatePreviewPause()
            // A full page, like the roll: the session stops
            // while it is up.
            if isOpen { camera.stopSession() }
        }
        .onChangeCompat(of: scenePhase) { _ in
            updatePreviewPause()
        }
    }

    /// The preview pauses when ANY cover is up (roll sheet,
    /// settings sheet) or the app leaves the foreground - the
    /// sources are OR-ed so one closing never unpauses another.
    private func updatePreviewPause() {
        previewController.setPaused(rollPresented || settingsPresented || scenePhase != .active)
    }

    /// Open the coupled sheet: mount the roll one screen
    /// below, then slide the pair up together.
    private func openRoll() {
        rollOffset = rollScreenHeight
        rollPresented = true
        withAnimation(.spring(response: 0.42, dampingFraction: 0.92)) {
            rollOffset = 0
        }
    }

    /// Close the coupled sheet from wherever the shared
    /// offset currently stands (rest, or a pull release):
    /// slide the pair down, then unmount the roll and
    /// restart the session - the old cover's onDismiss job.
    /// The guard keeps a reopen mid-close from unmounting
    /// a roll that is on its way back up.
    private func closeRoll() {
        withAnimation(.easeInOut(duration: 0.3)) {
            rollOffset = rollScreenHeight
        } completion: {
            guard rollOffset >= rollScreenHeight - 1 else { return }
            rollPresented = false
            camera.startSession()
        }
    }

    /// Open the settings page, the mirror of openRoll:
    /// mount it one screen above, then slide the pair
    /// down together - the camera page exits at the
    /// bottom as the settings page lands.
    private func openSettings() {
        settingsOffset = rollScreenHeight
        settingsPresented = true
        withAnimation(.spring(response: 0.42, dampingFraction: 0.92)) {
            settingsOffset = 0
        }
    }

    /// Close the settings page: slide the pair back up,
    /// then unmount it and restart the session.
    private func closeSettings() {
        withAnimation(.easeInOut(duration: 0.3)) {
            settingsOffset = rollScreenHeight
        } completion: {
            guard settingsOffset >= rollScreenHeight - 1 else { return }
            settingsPresented = false
            camera.startSession()
        }
    }

    @ViewBuilder
    private func viewFinderCutoutOverlay(width: CGFloat, height: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat, glassOuterCornerRadius: CGFloat, slideUpDistance: CGFloat, bottomCornerRadius: CGFloat, safeAreaTop: CGFloat = 0, notchDepth: CGFloat = 0, notchWidthFraction: CGFloat = 0.65, outerHalfWidth: CGFloat = 155, innerHalfWidth: CGFloat = 90, leftNotchDepth: CGFloat = 0, leftOuterHalfHeight: CGFloat = 20, leftInnerHalfHeight: CGFloat = 5, rightNotchDepth: CGFloat = 0, rightOuterHalfHeight: CGFloat = 20, rightInnerHalfHeight: CGFloat = 5) -> some View {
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
                leftInnerHalfHeight: leftInnerHalfHeight,
                rightNotchDepth: rightNotchDepth,
                rightOuterHalfHeight: rightOuterHalfHeight,
                rightInnerHalfHeight: rightInnerHalfHeight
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
                rightNotchDepth: rightNotchDepth,
                rightOuterHalfHeight: rightOuterHalfHeight,
                rightInnerHalfHeight: rightInnerHalfHeight,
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
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGaugeLeftNotchDepthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGaugeLeftNotchWidthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGaugeRightNotchDepthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGaugeRightNotchWidthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGaugeBottomNotchDepthExpanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isGaugeBottomNotchWidthExpanded)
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
        .onChange(of: activeGauge) { oldKind, kind in
            // Style 2's lens gauge lives in the horizontal
            // bar, not the notch: opening it must not grow
            // the left-edge notch (an empty black bulge
            // otherwise - Jared's screenshot, 2026-12-21).
            let notchGaugeOpen = kind != nil && !(kind == .lens && controlLayout == 2)
            // The outgoing gauge's side collapses with
            // its own choreography (depth, then width)
            // whenever the seat moves away from it: a
            // close, a switch to the other edge, or the
            // bottom lens bar taking over. In a switch
            // this runs CONCURRENTLY with the incoming
            // side's growth below - each side animates
            // in place, at the same time (Jared,
            // 2026-12-21). Every step re-checks the live
            // state: a side the current gauge seats on
            // is never collapsed under it (rapid
            // close/reopen cycles used to leave the
            // spline collapsed under open contents,
            // Jared, 2026-12-20).
            if let oldKind, oldKind != kind, !(oldKind == .lens && controlLayout == 2) {
                let oldOnRight = gaugeSeatOnRight(oldKind)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    if !notchSeatIsActive(onRight: oldOnRight, kind: activeGauge) {
                        setNotchDepth(onRight: oldOnRight, false)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if !notchSeatIsActive(onRight: oldOnRight, kind: activeGauge) {
                        setNotchWidth(onRight: oldOnRight, false)
                    }
                }
            }
            if notchGaugeOpen, let kind {
                // Open (or the incoming half of a switch):
                // the side's notch kind is set first, so
                // the notch grows at this gauge's own
                // dimensions; then depth, width spreading
                // slightly after - the zoom notch's
                // choreography.
                let onRight = gaugeSeatOnRight(kind)
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                    if onRight { gaugeRightNotchKind = kind } else { gaugeLeftNotchKind = kind }
                }
                setNotchDepth(onRight: onRight, true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    if activeGauge == kind { setNotchWidth(onRight: onRight, true) }
                }
            }
            // The rotated notch: Style 2's lens gauge
            // grows the BOTTOM notch with the same
            // depth-then-width choreography (and the
            // same live-state guards on the way down).
            let bottomGaugeOpen = kind == .lens && controlLayout == 2
            if bottomGaugeOpen {
                isGaugeBottomNotchDepthExpanded = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    if activeGauge == .lens && controlLayout == 2 { isGaugeBottomNotchWidthExpanded = true }
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    if !(activeGauge == .lens && controlLayout == 2) { isGaugeBottomNotchDepthExpanded = false }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if !(activeGauge == .lens && controlLayout == 2) { isGaugeBottomNotchWidthExpanded = false }
                }
            }
        }
    }

    /// Show the focus reticle with its little performance
    /// (Jared, 2026-12-20): it fades in from nothing while
    /// shrinking from larger than life to its resting size;
    /// once it lands, it blinks once - down to 25% opacity,
    /// never all the way out - comes back to full, and then
    /// fades away. A lock's reticle plays the entrance and
    /// then stays, amber, until it is released. Every step
    /// checks the token, so a fresh tap restarts the whole
    /// sequence cleanly and no stale step clears a newer
    /// reticle. The plain tap's full run is one second.
    private func showReticle(at point: CGPoint, locked: Bool) {
        reticleToken += 1
        let token = reticleToken
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            reticleScale = 1.4
            reticleOpacity = 0
            reticlePoint = point
            reticleLocked = locked
        }
        withAnimation(.easeOut(duration: 0.25)) {
            reticleOpacity = 1
            reticleScale = 1.0
        }
        if !locked {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard reticleToken == token, !reticleLocked else { return }
                withAnimation(.easeInOut(duration: 0.12)) {
                    reticleOpacity = 0.25
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard reticleToken == token, !reticleLocked else { return }
                    withAnimation(.easeInOut(duration: 0.12)) {
                        reticleOpacity = 1
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                guard reticleToken == token, !reticleLocked else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    reticleOpacity = 0
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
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
    /// then zoom at the bottom. (The capture grid and
    /// the print preview toggle both left the stack on
    /// 2026-12-21 - they live in the Layers menu now, in
    /// both layout styles.)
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
                // No shutter button (Jared, 2026-12-21,
                // "for now"): brightness is the EV hold
                // now - press and hold the viewfinder and
                // the EV slider pops up on the pressed
                // side. The shutter gauge machinery stays
                // in the gauge system, unreachable, like
                // the ISO gauge's.
                // No ISO button (Jared, 2026-12-21, both
                // layout styles): the ISO is the loaded
                // film's rated ISO now - the engine pins it
                // on the auto path and the manual path
                // alike, and the shutter gauge dials the
                // shutter only. The ISO gauge machinery
                // stays in the gauge system, unreachable,
                // like the grid gauge's.
                if controlLayout == 1 {
                    // Manual focus: its gauge is the lens
                    // ruler with an Auto step. Lit while focus
                    // is manual or its gauge is open.
                    gaugeButton(kind: .focus, systemImage: "focus",
                                lit: camera.manualFocusEnabled || activeGauge == .focus,
                                label: "Focus controls")
                }
                if controlLayout == 1 {
                    // Manual white balance (Style 1 only -
                    // under Style 2 the white balance button
                    // lives in the camera footer and opens
                    // this same gauge): its gauge is the
                    // temperature ruler with an Auto step. Lit
                    // while white balance is manual or its
                    // gauge is open.
                    gaugeButton(kind: .whiteBalance, systemImage: "thermometer.sun",
                                lit: camera.manualWBEnabled || activeGauge == .whiteBalance,
                                label: "White balance controls")
                }
                if controlLayout == 1 {
                    // Zoom / lens selection (Style 1 only -
                    // under Style 2 the lens button lives in
                    // the camera footer, above the roll
                    // thumbnail): a multi-select,
                    // on the capture grid's pattern (Jared,
                    // 2026-12-20 - he asked for the lens control
                    // to use the same slider menu with the three
                    // options inside). The button shows the live
                    // zoom factor. Tap cycles the lenses. Press
                    // and drag grows the lens gauge's notch out
                    // of the viewfinder's left edge with the
                    // lens options inside it; the thumb stays
                    // down and the options scroll with it 1:1,
                    // the lens at the centre selected and
                    // switching live; releasing settles the
                    // stream with the selection centred. Press and hold instead
                    // pins the notch open - tap an option to
                    // pick, or tap the viewfinder to dismiss.
                    // Gesture-driven rather than a Button, for
                    // the grid button's reason: a Button's own
                    // press handling swallows long-press
                    // gestures entirely.
                    GlassContainer(in: Circle(), level: .clear) {
                        Text(zoomLabel)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .rotationEffect(rotationAngle)
                            .animation(.easeInOut, value: rotationAngle)
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .onTapGesture {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        camera.cycleLens()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { value in
                                if activeGauge != .lens { openGauge(.lens, pinned: false) }
                                if !gaugeDragCaptured { beginGaugeDrag(.lens) }
                                scrubGauge(.lens, translationHeight: value.translation.height)
                            }
                            .onEnded { value in endGaugeDrag(velocityY: value.velocity.height) }
                    )
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.3)
                            .onEnded { _ in
                                let generator = UIImpactFeedbackGenerator(style: .medium)
                                generator.prepare()
                                generator.impactOccurred()
                                openGauge(.lens, pinned: true)
                            }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Zoom")
                }
        }
        .padding(.leading, 12)
        .frame(width: width, height: viewFinderHeight, alignment: .leading)
        .frame(width: width, height: height, alignment: .top)
        .offset(y: viewFinderTop)
        // The stack also fades while a gauge's notch is
        // open (the gauge's contents take the buttons' place
        // on the left edge). Hit testing stays live during a
        // press-drag - the drag driving the gauge is in
        // flight on its button - and only drops when a
        // gauge is pinned open, so the pinned gauge's own
        // taps (and the viewfinder's) are the way out.
        .opacity(camera.isRecordingVideo || isZoomSliderExpanded || activeGauge != nil ? 0 : 1)
        .allowsHitTesting(!camera.isRecordingVideo && !isZoomSliderExpanded && !gaugePinned)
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
            .onTapGesture {
                if gaugePinned {
                    // Select and let it show - the stream
                    // scrolls the pick to the centre, and
                    // the idle auto-close takes the gauge
                    // two seconds after the tap.
                    captureGrid = style
                    gaugeFeedback.selectionChanged()
                    gaugeFeedback.prepare()
                    settleDiscreteStream(to: style)
                    scheduleGaugeAutoClose()
                }
            }
    }

    // MARK: - Gauge plumbing

    private func openGauge(_ kind: GaugeKind, pinned: Bool) {
        if kind == .lens { gaugeLensSelection = camera.currentLensIndex }
        // Any open supersedes a close still in flight:
        // one shared sequencing token, so a stale close
        // step can never land on top of this open.
        gaugeCloseToken = UUID()
        if activeGauge != nil && activeGauge != kind {
            // A switch: any coast or scrub state from
            // the outgoing gauge dies here - the new
            // gauge starts from its own value.
            stopGaugeMomentum()
            stopDiscreteMomentum()
            gaugeMomentumValue = nil
            gaugeScrubValue = nil
        }
        // Simultaneous swap (Jared, 2026-12-21): the
        // outgoing gauge closes while the incoming one
        // opens, at the same time, each on its own side.
        // What made the original version slide across
        // the screen was the contents being ONE live
        // view whose seat flipped edges; the contents
        // now carry .id(kind) at the call site, so a
        // switch destroys the old view and creates the
        // new one at its own seat - they crossfade in
        // place and the two notches grow/shrink in
        // place, nothing travels.
        lastGaugeKind = kind
        gaugePinned = pinned
        gaugeContentsOpacity = 1
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            activeGauge = kind
        }
        scheduleGaugeAutoClose()
    }

    /// Arm the idle auto-close: two seconds from now the
    /// gauge closes, unless another interaction re-arms
    /// it first. A drag still in flight at the deadline
    /// re-arms instead of closing mid-gesture.
    private func scheduleGaugeAutoClose() {
        // Every open gauge idle-closes two seconds after
        // its last interaction, pinned or not: a scrub tick,
        // a release and a pinned pick all re-arm. (A round
        // on 2026-12-20 exempted pinned gauges entirely;
        // that wedged menus open after a hold-then-scrub,
        // because the hold had pinned them - reverted the
        // same evening. The mid-interaction disappearances
        // Jared reported were the camera-switch teardown,
        // fixed separately.)
        let token = UUID()
        gaugeCloseToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            guard gaugeCloseToken == token, activeGauge != nil else { return }
            // A captured drag defers the close only while
            // it is actually moving - a drag whose end was
            // swallowed leaves the flag set, and deferring
            // on it forever wedged the menu open (Jared,
            // 2026-12-20, landing on 5x after a long scrub).
            if gaugeDragCaptured && Date().timeIntervalSince(gaugeLastDragActivity) < 4 {
                scheduleGaugeAutoClose()
                return
            }
            closeGauge()
        }
    }

    /// Where a slider gauge's stream sits: the momentum
    /// value while a release flick is still travelling;
    /// in Auto, the A detent's position (7.2 detents below
    /// the minimum, so the A sits on the centre marker
    /// with the minimum tick 36pt above it); otherwise the
    /// live scrub value, or the camera's stored manual
    /// value.
    private func gaugeTargetValue(_ kind: GaugeKind) -> Double {
        let range = gaugeRange(kind)
        let floor = range.lowerBound - gaugePerNotch(kind) * 7.2
        let resolved: Double
        if let momentum = gaugeMomentumValue {
            resolved = momentum
        } else if let scrub = gaugeScrubValue {
            resolved = scrub
        } else if gaugeIsAuto(kind) {
            resolved = floor
        } else {
            resolved = gaugeValue(kind)
        }
        // Nothing non-finite or out of bounds ever reaches
        // the ruler: a runaway value here is what let a
        // gauge scroll "to infinity" and lag (Jared,
        // 2026-12-19).
        guard resolved.isFinite else { return gaugeValue(kind).isFinite ? gaugeValue(kind) : range.lowerBound }
        return min(range.upperBound, max(floor, resolved))
    }

    private func closeGauge() {
        gaugeCloseToken = UUID()
        gaugeDiscretePosition = nil
        gaugeDiscreteSettleToken = UUID()
        let token = gaugeCloseToken
        stopGaugeMomentum()
        stopDiscreteMomentum()
        gaugeMomentumValue = nil
        gaugeMomentumToken = UUID()
        gaugeSwitchToAuto = nil
        gaugePinned = false
        gaugeScrubValue = nil
        gaugeDragCaptured = false
        // Contents first, background second - the reverse
        // of the open. The contents fade out fast; only
        // then does activeGauge go nil, which starts the
        // notch's collapse choreography. (Before this, the
        // notch could finish closing while the ruler and
        // label were still fading - Jared's video,
        // 2026-12-19.)
        withAnimation(.easeOut(duration: 0.15)) {
            gaugeContentsOpacity = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            guard gaugeCloseToken == token else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                activeGauge = nil
            }
        }
    }

    private func beginGaugeDrag(_ kind: GaugeKind) {
        // A fresh touch cancels any release momentum
        // still travelling.
        stopGaugeMomentum()
        gaugeMomentumValue = nil
        gaugeMomentumToken = UUID()
        gaugeSwitchToAuto = nil
        gaugeDragStartGrid = captureGrid
        gaugeDragStartLens = gaugeLensSelection
        gaugeDiscreteSettleToken = UUID()
        if kind == .grid { gaugeDiscretePosition = Double(captureGrid) }
        else if kind == .lens { gaugeDiscretePosition = Double(gaugeLensSelection) }
        stopDiscreteMomentum()
        if kind == .grid || kind == .lens, let seeded = gaugeDiscretePosition {
            gaugeDiscreteSamples = [(time: Date().timeIntervalSinceReferenceDate, value: seeded)]
        }
        gaugeDragStartValue = gaugeValue(kind)
        gaugeScrubSamples = [(time: Date().timeIntervalSinceReferenceDate, value: gaugeDragStartValue)]
        gaugeAutoCrossAnchor = nil
        gaugeDragStartAuto = gaugeIsAuto(kind)
        gaugeLastNotch = notchIndex(kind, gaugeDragStartValue)
        gaugeDragCaptured = true
        gaugeLastDragActivity = Date()
        gaugeFeedback.prepare()
        gaugePopFeedback.prepare()
    }

    private func endGaugeDrag(velocityY: CGFloat = 0) {
        gaugeDragCaptured = false
        gaugeScrubValue = nil
        // Discrete pickers: the release hands the stream
        // to its own coast, like the ruler gauges - it
        // throws THROUGH the options, the selection
        // following live, with more friction than the
        // sliders so it does not fly as freely (Jared,
        // 2026-12-21).
        if let kind = activeGauge, kind == .grid || kind == .lens, gaugeDiscretePosition != nil {
            startDiscreteMomentum(velocity: Double(velocityY / gaugeDiscretePitch))
        }
        // Release is an interaction: the gauge lingers
        // for the idle window, then auto-closes.
        scheduleGaugeAutoClose()
    }

    /// The discrete stream's position for a drag: 1:1
    /// with the finger inside the options' range, and
    /// rubber-banded past either end, so an over-pull
    /// strains instead of travelling (the same tension
    /// the ruler gauges use, applied sign-symmetrically).
    private func discreteScrubPosition(start: Int, count: Int, translationHeight: CGFloat) -> Double {
        guard count > 1 else { return Double(start) }
        let raw = Double(start) + Double(translationHeight / gaugeDiscretePitch)
        let clamped = min(max(raw, 0), Double(count - 1))
        let over = raw - clamped
        guard over != 0 else { return clamped }
        let strained = Double(rubberBand(CGFloat(abs(over)) * gaugeDiscretePitch) / gaugeDiscretePitch)
        return clamped + (over > 0 ? strained : -strained)
    }

    /// Apply a discrete picker's selection - the grid
    /// style, or the lens (switched live on the camera) -
    /// with the selection haptic. One path for the scrub,
    /// the release settle and the pinned taps.
    private func applyDiscreteSelection(_ kind: GaugeKind, _ index: Int) {
        if kind == .grid {
            if index != captureGrid {
                captureGrid = index
                gaugeFeedback.selectionChanged()
                gaugeFeedback.prepare()
            }
        } else if kind == .lens {
            if index != gaugeLensSelection {
                gaugeLensSelection = index
                camera.selectLens(at: index)
                gaugeFeedback.selectionChanged()
                gaugeFeedback.prepare()
            }
        }
    }

    /// Settle the discrete stream onto an option: the
    /// position springs to it and then clears, so at
    /// rest the stream sits exactly on the selection.
    private func settleDiscreteStream(to target: Int) {
        stopDiscreteMomentum()
        let token = UUID()
        gaugeDiscreteSettleToken = token
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            gaugeDiscretePosition = Double(target)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            guard gaugeDiscreteSettleToken == token else { return }
            gaugeDiscretePosition = nil
        }
    }

    /// Where the discrete stream currently sits: the
    /// live position while dragging or settling, the
    /// selection at rest.
    private func discreteDisplayPosition(_ kind: GaugeKind) -> Double {
        if let live = gaugeDiscretePosition { return live }
        return kind == .grid ? Double(captureGrid) : Double(gaugeLensSelection)
    }

    /// The stream's end fade: full strength through the
    /// notch's heart, gone a pitch past it - the way
    /// Halide's strip dims its far icons.
    private func discreteCellFade(distance: CGFloat) -> Double {
        distance <= 96 ? 1 : max(0, 1 - Double(distance - 96) / 28)
    }

    /// Scrub the rotated lens gauge (Style 2): the
    /// vertical stream's own scrub, fed the horizontal
    /// translation - the component is rotated, not
    /// rebuilt (Jared, 2026-12-21), so the position
    /// math, the rubber band, the live selection and
    /// the settle are the notch stream's, unchanged.
    /// The row runs ascending (0.5x left, longest
    /// right - Jared, 2026-12-21), the mirror of the
    /// vertical stream's order, so the translation is
    /// fed negated: the cells still track the finger
    /// 1:1, dragging left walks toward the longer
    /// lenses, right toward the shorter.
    private func scrubHorizontalLens(translationWidth: CGFloat) {
        guard translationWidth.isFinite else { return }
        gaugeLastDragActivity = Date()
        scheduleGaugeAutoClose()
        let count = camera.lensOptionCount
        guard count > 0 else { return }
        let position = discreteScrubPosition(start: gaugeDragStartLens, count: count, translationHeight: -translationWidth)
        gaugeDiscretePosition = position
        recordDiscreteSample(position)
        applyDiscreteSelection(.lens, min(count - 1, max(0, Int(position.rounded()))))
    }

    /// Release of a horizontal lens drag: the vertical
    /// endGaugeDrag's discrete branch with the X
    /// velocity - the flick's projection picks the
    /// landing option, the stream settles centred on
    /// it, and the idle auto-close takes the gauge.
    private func endHorizontalLensDrag(velocityX: CGFloat) {
        gaugeDragCaptured = false
        gaugeScrubValue = nil
        if gaugeDiscretePosition != nil {
            // Ascending row: the position samples live
            // in index space (the scrub negates the
            // translation), so the flick's X velocity
            // converts with the same flip as the scrub.
            startDiscreteMomentum(velocity: -Double(velocityX / gaugeDiscretePitch))
        }
        scheduleGaugeAutoClose()
    }

    /// While a gauge menu is open, a vertical drag
    /// anywhere on the viewfinder scrubs that gauge:
    /// the same begin / scrub / end the notch, the stack
    /// buttons and the ruler run, so the drag carries
    /// the momentum release and the endpoint Auto flick
    /// too - and the gallery / settings swipes stand
    /// down for as long as the menu is up (Jared,
    /// 2026-12-20).
    private func routeViewfinderPanToGauge(phase: ViewfinderPanPhase, translationY: CGFloat, velocityY: CGFloat) {
        guard let kind = activeGauge else { return }
        // Style 2's lens control is the horizontal bar:
        // vertical viewfinder pans do not drive it (its
        // own button's horizontal drag does).
        if kind == .lens && controlLayout == 2 { return }
        switch phase {
        case .began, .changed:
            if !gaugeDragCaptured { beginGaugeDrag(kind) }
            scrubGauge(kind, translationHeight: translationY)
        case .ended:
            guard gaugeDragCaptured else { return }
            if kind == .grid || kind == .lens {
                endGaugeDrag(velocityY: velocityY)
            } else {
                endManualDrag(kind: kind, velocityY: velocityY, fromRuler: false)
            }
        }
    }

    /// A manual gauge's drag ended. During the drag the
    /// stream tracked the finger 1:1; from here, a fast
    /// enough release hands over to momentum (the stream
    /// keeps travelling, springs, and bounces at the
    /// ends). Either way the release re-arms the idle
    /// auto-close - the gauge goes two seconds after the
    /// release, not on it.
    private func endManualDrag(kind: GaugeKind, velocityY: CGFloat, fromRuler: Bool) {
        gaugeDragCaptured = false
        // The intentional switch (Jared, 2026-12-19): a
        // flick up that STARTED with the gauge's bottom
        // endpoint already at the marker pops over into
        // Auto. A toss that merely ENDS at the endpoint
        // does not switch - it bounces inside the gauge
        // on momentum like any other flick.
        if kind != .ev,
           !gaugeIsAuto(kind),
           gaugeDragStartValue <= gaugeRange(kind).lowerBound + gaugePerNotch(kind) * 0.5,
           velocityY < -300 {
            gaugeScrubValue = nil
            animateGaugeSwitch(kind, toAuto: true)
            scheduleGaugeAutoClose()
            return
        }
        // A strained over-pull released short of the
        // snap springs back to its rest detent instead of
        // taking momentum.
        if let scrub = gaugeScrubValue {
            let rest = gaugeIsAuto(kind)
                ? gaugeRange(kind).lowerBound - gaugePerNotch(kind) * 7.2
                : gaugeRange(kind).lowerBound
            let strained = gaugeIsAuto(kind) ? scrub > rest + 0.0001 : scrub < rest - 0.0001
            if strained {
                springBackStrain(kind)
                scheduleGaugeAutoClose()
                return
            }
        }
        if !gaugeIsAuto(kind) {
            _ = startMomentum(kind, velocityY: velocityY)
        }
        gaugeScrubValue = nil
        scheduleGaugeAutoClose()
    }

    /// Animate a mode switch. The mode itself flips now
    /// (label, A colour, camera), and the stream springs
    /// the short hop between the minimum detent and the
    /// A position, so the switch reads as travel rather
    /// than a teleport (Jared, 2026-12-19). The pop
    /// haptic marks the crossing.
    private func animateGaugeSwitch(_ kind: GaugeKind, toAuto: Bool) {
        stopGaugeMomentum()
        let range = gaugeRange(kind)
        let start = gaugeTargetValue(kind)
        if toAuto {
            gaugeSetAuto(kind, true)
        } else {
            gaugeSetAuto(kind, false)
            // Land on the value the control adopted on
            // engaging - the live lens position, the
            // live white balance - not the range
            // minimum (Jared, 2026-12-21: the gauge
            // opens where the control already is). The
            // A sits next to the minimum in the stream,
            // but the switch's destination is the value.
            gaugeApply(kind, gaugeValue(kind))
        }
        gaugePop()
        let token = UUID()
        gaugeMomentumToken = token
        gaugeSwitchToAuto = toAuto
        gaugeMomentumValue = start
        let destination = toAuto
            ? range.lowerBound - gaugePerNotch(kind) * 7.2
            : gaugeValue(kind)
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
            gaugeMomentumValue = destination
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard gaugeMomentumToken == token, activeGauge == kind else { return }
            gaugeMomentumValue = nil
            gaugeSwitchToAuto = nil
        }
    }

    /// Hand the release to physics (Jared, 2026-12-21:
    /// "throw them and maintain some velocity so they
    /// keep sliding and slow down to settle" - the old
    /// spring-to-a-projected-point version, capped at
    /// 40% of the span by the morning's jump fix, read
    /// as stopping dead). The coast is integrated per
    /// tick by tickGaugeMomentum: the value keeps the
    /// release velocity, decays exponentially
    /// (k = 2.4/s), eases to a stop on an end it reaches
    /// (never bouncing back), and settles exactly on a
    /// detent.
    /// The release velocity is measured from the drag's
    /// own last samples, not the gesture's report: a
    /// pause before lift-off must read as ~zero (the
    /// gesture's averaged velocity is what leapt 53 ->
    /// 34 in Jared's 2026-12-21 video), and the samples
    /// are the finger's actual last motion. Momentum
    /// never leaves the gauge's range and never
    /// switches modes: the deliberate endpoint flick in
    /// endManualDrag runs before this is reached.
    /// Returns false when the flick was too slow to
    /// bother - a release below the gate is a placement,
    /// and the value stays exactly where the finger
    /// left it.
    private func startMomentum(_ kind: GaugeKind, velocityY: CGFloat) -> Bool {
        guard gaugeValue(kind).isFinite else { return false }
        let perNotch = gaugePerNotch(kind)
        var velocity = Double(velocityY) * gaugeScale(kind)
        let now = Date().timeIntervalSinceReferenceDate
        let window = gaugeScrubSamples.filter { now - $0.time <= 0.12 }
        if let first = window.first, let last = window.last, last.time > first.time {
            velocity = (last.value - first.value) / (last.time - first.time)
        }
        guard velocity.isFinite else { return false }
        let decay = 2.4
        guard abs(velocity) / decay > perNotch * 2 else { return false }
        stopGaugeMomentum()
        let token = UUID()
        gaugeMomentumToken = token
        gaugeMomentumKind = kind
        gaugeMomentumVelocity = velocity
        gaugeMomentumValue = gaugeScrubValue ?? gaugeValue(kind)
        gaugeMomentumLastTick = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            tickGaugeMomentum(token: token)
        }
        RunLoop.main.add(timer, forMode: .common)
        gaugeMomentumTimer = timer
        return true
    }

    /// One tick of the throw's coast: advance the value
    /// by the decaying velocity, write it (the ruler
    /// follows gaugeMomentumValue, and its onChange
    /// applies the same value to the camera, so the two
    /// travel together frame by frame), and settle when
    /// the velocity runs out.
    private func tickGaugeMomentum(token: UUID) {
        guard gaugeMomentumToken == token, let kind = gaugeMomentumKind,
              activeGauge == kind, let current = gaugeMomentumValue else {
            stopGaugeMomentum()
            return
        }
        let now = Date()
        let dt = min(0.05, now.timeIntervalSince(gaugeMomentumLastTick))
        gaugeMomentumLastTick = now
        guard dt > 0 else { return }
        let range = gaugeRange(kind)
        let perNotch = gaugePerNotch(kind)
        var velocity = gaugeMomentumVelocity
        var value = current + velocity * dt
        velocity *= exp(-2.4 * dt)
        if value <= range.lowerBound || value >= range.upperBound {
            // No bounce-back (Jared, 2026-12-21): the
            // throw dies at the end it reached - the
            // value clamps there, the velocity zeroes,
            // and the settle below lands it on the end
            // detent, so it eases onto the stop and
            // rests instead of rebounding.
            value = min(range.upperBound, max(range.lowerBound, value))
            velocity = 0
        }
        gaugeMomentumVelocity = velocity
        if velocity == 0 || abs(velocity) < perNotch * 2 {
            // Settle exactly on the nearest detent, then
            // hand the display back to the camera's value
            // (the same detent, applied on the last tick).
            let detent = range.lowerBound + ((value - range.lowerBound) / perNotch).rounded() * perNotch
            gaugeMomentumValue = min(range.upperBound, max(range.lowerBound, detent))
            stopGaugeMomentum()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard gaugeMomentumToken == token, activeGauge == kind else { return }
                gaugeMomentumValue = nil
                gaugeScrubValue = nil
            }
            return
        }
        gaugeMomentumValue = value
    }

    /// Stop the coast driver. The momentum VALUE is the
    /// callers' business (a fresh touch clears it, the
    /// settle path clears it after a beat); this only
    /// stops the ticks.
    private func stopGaugeMomentum() {
        gaugeMomentumTimer?.invalidate()
        gaugeMomentumTimer = nil
        gaugeMomentumKind = nil
        gaugeMomentumVelocity = 0
    }

    private func discreteCount(_ kind: GaugeKind) -> Int {
        kind == .grid ? 3 : max(camera.lensOptionCount, 1)
    }

    private func recordDiscreteSample(_ position: Double) {
        let now = Date().timeIntervalSinceReferenceDate
        gaugeDiscreteSamples.append((time: now, value: position))
        gaugeDiscreteSamples = gaugeDiscreteSamples.filter { now - $0.time <= 0.2 }
    }

    /// Throw physics for the discrete streams (Jared,
    /// 2026-12-21): the lens picker (and the grid's
    /// stream, same component) coasts through its
    /// options on a throw instead of springing to a
    /// projected one - the selection follows live as
    /// each option crosses the centre, exactly as in a
    /// scrub. MORE friction than the ruler gauges on
    /// purpose: decay k = 5/s against the rulers' 2.4/s,
    /// so it does not fly as freely past the options.
    /// The ends stop it dead (no bounce, like the
    /// rulers now), and the rest is the usual spring
    /// settle onto the nearest option. Release velocity
    /// is measured from the drag's samples, like the
    /// rulers; the gesture's report is the fallback.
    private func startDiscreteMomentum(velocity: Double) {
        guard let kind = activeGauge, kind == .grid || kind == .lens,
              let position = gaugeDiscretePosition else { return }
        var v = velocity
        let now = Date().timeIntervalSinceReferenceDate
        let window = gaugeDiscreteSamples.filter { now - $0.time <= 0.12 }
        if let first = window.first, let last = window.last, last.time > first.time {
            v = (last.value - first.value) / (last.time - first.time)
        }
        let count = discreteCount(kind)
        guard v.isFinite, abs(v) / 5.0 > 0.35 else {
            let target = min(count - 1, max(0, Int(position.rounded())))
            applyDiscreteSelection(kind, target)
            settleDiscreteStream(to: target)
            return
        }
        stopDiscreteMomentum()
        gaugeDiscreteVelocity = v
        gaugeDiscreteLastTick = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            tickDiscreteMomentum()
        }
        RunLoop.main.add(timer, forMode: .common)
        gaugeDiscreteMomentumTimer = timer
    }

    private func tickDiscreteMomentum() {
        guard let kind = activeGauge, kind == .grid || kind == .lens,
              let position = gaugeDiscretePosition else {
            stopDiscreteMomentum()
            return
        }
        let now = Date()
        let dt = min(0.05, now.timeIntervalSince(gaugeDiscreteLastTick))
        gaugeDiscreteLastTick = now
        guard dt > 0 else { return }
        let count = discreteCount(kind)
        var v = gaugeDiscreteVelocity
        var next = position + v * dt
        v *= exp(-5.0 * dt)
        if next <= 0 || next >= Double(count - 1) {
            next = min(Double(count - 1), max(0, next))
            v = 0
        }
        gaugeDiscreteVelocity = v
        gaugeDiscretePosition = next
        applyDiscreteSelection(kind, min(count - 1, max(0, Int(next.rounded()))))
        if v == 0 || abs(v) < 0.8 {
            stopDiscreteMomentum()
            let target = min(count - 1, max(0, Int(next.rounded())))
            applyDiscreteSelection(kind, target)
            settleDiscreteStream(to: target)
        }
    }

    private func stopDiscreteMomentum() {
        gaugeDiscreteMomentumTimer?.invalidate()
        gaugeDiscreteMomentumTimer = nil
        gaugeDiscreteVelocity = 0
    }

    /// While momentum runs, the camera follows it clamped
    /// to the range. During an animated mode switch the
    /// camera is already set - the travelling display is
    /// purely visual, so nothing applies here.
    private func applyMomentumValue(_ kind: GaugeKind, _ value: Double) {
        guard gaugeSwitchToAuto == nil, activeGauge == kind, !gaugeIsAuto(kind) else { return }
        let range = gaugeRange(kind)
        gaugeApply(kind, min(range.upperBound, max(range.lowerBound, value)))
    }

    /// Scrub the open gauge. translationHeight is the
    /// drag's vertical travel (down positive); the slider
    /// gauges move WITH the drag (drag down = value up -
    /// the detent stream follows the finger, Jared's call
    /// 2026-12-19), with the Auto step one detent past the
    /// range minimum.
    private func scrubGauge(_ kind: GaugeKind, translationHeight: CGFloat) {
        guard translationHeight.isFinite else { return }
        gaugeLastDragActivity = Date()
        // Any scrub movement is an interaction - the
        // idle auto-close re-arms.
        scheduleGaugeAutoClose()
        // A scrub takes the stream back from any switch
        // animation still travelling - the finger wins.
        if gaugeSwitchToAuto != nil {
            gaugeSwitchToAuto = nil
            gaugeMomentumValue = nil
            gaugeMomentumToken = UUID()
        }
        if kind == .grid {
            let position = discreteScrubPosition(start: gaugeDragStartGrid, count: 3, translationHeight: translationHeight)
            gaugeDiscretePosition = position
            recordDiscreteSample(position)
            applyDiscreteSelection(.grid, min(2, max(0, Int(position.rounded()))))
            return
        }
        if kind == .lens {
            // The grid's discrete scrub, over the lens
            // options: the stream follows the finger 1:1
            // at one pitch per step, down = next lens, the
            // lens itself switching live as each option
            // crosses the centre.
            let count = camera.lensOptionCount
            guard count > 0 else { return }
            let position = discreteScrubPosition(start: gaugeDragStartLens, count: count, translationHeight: translationHeight)
            gaugeDiscretePosition = position
            recordDiscreteSample(position)
            applyDiscreteSelection(.lens, min(count - 1, max(0, Int(position.rounded()))))
            return
        }
        let dy = translationHeight
        let range = gaugeRange(kind)
        let scale = gaugeScale(kind)
        if gaugeDragStartAuto {
            if gaugeIsAuto(kind) {
                if dy > 50 {
                    // Pulled 50pt against the tension:
                    // cross over out of the A into the
                    // manual gauge (animated), then keep
                    // adjusting in the same drag, rising
                    // from the value the control adopted
                    // on engaging (the live balance /
                    // lens position), not the minimum.
                    animateGaugeSwitch(kind, toAuto: false)
                    gaugeAutoCrossAnchor = gaugeValue(kind)
                    let value = min(range.upperBound, max(range.lowerBound, (gaugeAutoCrossAnchor ?? range.lowerBound) + (dy - 50) * scale))
                    gaugeApply(kind, value)
                    gaugeScrubValue = value
                    gaugeLastNotch = notchIndex(kind, value)
                } else if dy > 0 {
                    // Straining out of Auto toward the
                    // gauge: the stream follows the finger
                    // under rubber-band tension, but the
                    // mode holds until the pull crosses.
                    gaugeScrubValue = (range.lowerBound - gaugePerNotch(kind) * 7.2) + Double(rubberBand(dy)) * scale
                } else {
                    gaugeScrubValue = nil
                }
            } else {
                // Already crossed into the gauge in this
                // drag - keep adjusting from the crossing
                // anchor (the adopted value).
                let value = min(range.upperBound, max(range.lowerBound, (gaugeAutoCrossAnchor ?? range.lowerBound) + (dy - 50) * scale))
                gaugeApply(kind, value)
                gaugeScrubValue = value
                let notch = notchIndex(kind, value)
                if notch != gaugeLastNotch {
                    gaugeLastNotch = notch
                    gaugeFeedback.selectionChanged()
                    gaugeFeedback.prepare()
                }
            }
        } else {
            let raw = gaugeDragStartValue + dy * scale
            if gaugeIsAuto(kind) {
                // Crossed into Auto earlier in this drag:
                // dragging back re-enters the gauge at
                // its minimum and keeps adjusting.
                if raw > range.lowerBound - 4 * scale {
                    gaugeSetAuto(kind, false)
                    gaugePop()
                    let value = min(range.upperBound, max(range.lowerBound, raw))
                    gaugeApply(kind, value)
                    gaugeScrubValue = value
                    gaugeLastNotch = notchIndex(kind, value)
                } else {
                    gaugeScrubValue = nil
                }
            } else if raw < range.lowerBound {
                // Past the end of the gauge: the value
                // clamps at the minimum while the stream
                // strains toward the A under rubber-band
                // tension (a scoped exception to 1:1 -
                // the tension IS the feeling of a boundary
                // about to release). At 50pt of over-pull
                // it snaps over into Auto. (EV has no
                // Auto to snap to: its over-pull only
                // strains and springs back.)
                let overPull = CGFloat(range.lowerBound - raw) / CGFloat(scale)
                if overPull >= 50 && kind != .ev {
                    animateGaugeSwitch(kind, toAuto: true)
                    gaugeScrubValue = nil
                } else {
                    gaugeApply(kind, range.lowerBound)
                    gaugeScrubValue = range.lowerBound - Double(rubberBand(overPull)) * scale
                }
            } else {
                let value = min(range.upperBound, max(range.lowerBound, raw))
                gaugeApply(kind, value)
                gaugeScrubValue = value
                let notch = notchIndex(kind, value)
                if notch != gaugeLastNotch {
                    gaugeLastNotch = notch
                    gaugeFeedback.selectionChanged()
                    gaugeFeedback.prepare()
                }
            }
        }
        // Release-velocity samples for the throw,
        // recorded at the ruler path's common exit (the
        // discrete branches returned earlier): the last
        // fraction of a second of the drag's own values.
        let sampleTime = Date().timeIntervalSinceReferenceDate
        gaugeScrubSamples.append((time: sampleTime, value: gaugeScrubValue ?? gaugeValue(kind)))
        gaugeScrubSamples = gaugeScrubSamples.filter { sampleTime - $0.time <= 0.2 }
    }

    /// Rubber-band resistance for over-pulls past a
    /// gauge boundary: the stream keeps following the
    /// finger, but with growing tension, so the boundary
    /// feels strained before it releases (Jared,
    /// 2026-12-19 - a deliberate, scoped exception to
    /// 1:1 tracking, only inside the over-pull zone).
    /// Input and output in points of stream travel.
    private func rubberBand(_ pull: CGFloat) -> CGFloat {
        let dimension: CGFloat = 100
        return (1 - 1 / (pull * 0.55 / dimension + 1)) * dimension
    }

    /// Spring the display back to its rest detent after
    /// a strained over-pull is released short of the
    /// snap - the release half of tension-and-release.
    private func springBackStrain(_ kind: GaugeKind) {
        stopGaugeMomentum()
        guard let scrub = gaugeScrubValue else { return }
        let rest = gaugeIsAuto(kind)
            ? gaugeRange(kind).lowerBound - gaugePerNotch(kind) * 7.2
            : gaugeRange(kind).lowerBound
        let token = UUID()
        gaugeMomentumToken = token
        gaugeMomentumValue = scrub
        gaugeScrubValue = nil
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
            gaugeMomentumValue = rest
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard gaugeMomentumToken == token, activeGauge == kind else { return }
            gaugeMomentumValue = nil
        }
    }

    /// The snap-over pop: fired when a scrub or a flick
    /// crosses between the Auto detent and the manual
    /// gauge, either direction. Distinct from the soft
    /// notch ticks - a mode change should feel like one.
    private func gaugePop() {
        gaugePopFeedback.impactOccurred(intensity: 0.8)
        gaugePopFeedback.prepare()
    }

    /// Value units per point of finger travel at a true
    /// 1:1: the detents sit 5pt apart, so one detent
    /// (perNotch of value) per 5pt of drag keeps the
    /// detent that started under the finger under the
    /// finger. (The old constant - the whole range over a
    /// fixed 160pt - was effectively tuned on the shutter
    /// range and made white balance run ~3.4x fast and
    /// focus ~0.6x slow; Jared's video, 2026-12-19.)
    private func gaugeScale(_ kind: GaugeKind) -> Double {
        gaugePerNotch(kind) / 5
    }

    private func notchIndex(_ kind: GaugeKind, _ value: Double) -> Int {
        Int(((value - gaugeRange(kind).lowerBound) / gaugePerNotch(kind)).rounded())
    }

    private func gaugeIsAuto(_ kind: GaugeKind) -> Bool {
        switch kind {
        case .exposure, .iso: return !camera.manualExposureEnabled
        case .ev: return false   // EV has no Auto - its neutral is 0, mid-scale
        case .focus: return !camera.manualFocusEnabled
        case .whiteBalance: return !camera.manualWBEnabled
        case .grid: return captureGrid == 0
        case .lens: return false
        }
    }

    /// The control's value in ruler units: log2 seconds
    /// for the shutter, log2 ISO for ISO, lens position
    /// for focus, Kelvin for white balance.
    private func gaugeValue(_ kind: GaugeKind) -> Double {
        switch kind {
        case .exposure: return log2(max(camera.manualShutterSeconds, 0.0001))
        case .ev: return Double(camera.exposureBias)
        case .iso: return log2(max(Double(camera.manualISO), 1))
        case .focus: return Double(camera.manualLensPosition)
        case .whiteBalance: return Double(camera.wbTemperature)
        case .grid: return Double(captureGrid)
        case .lens: return Double(gaugeLensSelection)
        }
    }

    private func gaugeRange(_ kind: GaugeKind) -> ClosedRange<Double> {
        switch kind {
        case .exposure: return log2(camera.manualShutterRange.lowerBound)...log2(camera.manualShutterRange.upperBound)
        case .ev: return max(-2.0, Double(camera.exposureBiasRange.lowerBound))...min(2.0, Double(camera.exposureBiasRange.upperBound))
        case .iso: return log2(Double(camera.manualISORange.lowerBound))...log2(Double(camera.manualISORange.upperBound))
        case .focus: return 0...1
        case .whiteBalance: return 2500...8000
        case .grid: return 0...2
        case .lens: return 0...Double(max(1, camera.lensOptionCount - 1))
        }
    }

    private func gaugePerNotch(_ kind: GaugeKind) -> Double {
        switch kind {
        case .exposure, .iso: return 1.0 / 3.0   // third-stops
        case .ev: return 1.0 / 6.0               // sixth-stops over the +/-2 range
        case .focus: return 0.025   // 40 steps: a 200pt throw, for control (Jared, 2026-12-21)
        case .whiteBalance: return 50      // Kelvin
        case .grid: return 1
        case .lens: return 1
        }
    }

    private func gaugeMajorEvery(_ kind: GaugeKind) -> Int {
        switch kind {
        case .exposure, .iso: return 3           // full stops
        case .ev: return 6                       // full stops
        case .focus: return 8                    // majors stay every 0.2 at the finer step
        case .whiteBalance: return 10      // 500K
        case .grid: return 1
        case .lens: return 1
        }
    }

    /// The side notch's spline geometry for a gauge,
    /// in one place: the matte's notch below and the
    /// ruler's length both derive from these numbers,
    /// so the two can never drift apart (Jared,
    /// 2026-12-21).
    /// Whether a gauge's contents seat on the RIGHT
    /// edge: Style 2's focus gauge, and the EV gauge
    /// when its summoning hold landed on the right
    /// half (Jared, 2026-12-21). Everything else seats
    /// left.
    private func gaugeSeatOnRight(_ kind: GaugeKind) -> Bool {
        kind == .ev ? evGaugeOnRight : (kind == .focus && controlLayout == 2)
    }

    /// The open (or last) gauge's notch side, for the
    /// matte below - the same rule as the contents'
    /// seat, keyed on the persisting kind.
    private func setNotchDepth(onRight: Bool, _ value: Bool) {
        if onRight { isGaugeRightNotchDepthExpanded = value } else { isGaugeLeftNotchDepthExpanded = value }
    }

    private func setNotchWidth(onRight: Bool, _ value: Bool) {
        if onRight { isGaugeRightNotchWidthExpanded = value } else { isGaugeLeftNotchWidthExpanded = value }
    }

    /// Whether the given side currently seats the open
    /// gauge (the Style 2 lens bar seats on neither
    /// edge).
    private func notchSeatIsActive(onRight: Bool, kind: GaugeKind?) -> Bool {
        guard let kind, !(kind == .lens && controlLayout == 2) else { return false }
        return gaugeSeatOnRight(kind) == onRight
    }

    private func gaugeNotchOuterHalf(_ kind: GaugeKind) -> CGFloat {
        kind == .grid ? 110 : 155
    }

    private func gaugeNotchInnerHalf(_ kind: GaugeKind) -> CGFloat {
        kind == .grid ? 58 : 90
    }

    /// The ruler's length, derived from the notch
    /// spline's edge distance rather than a hardcoded
    /// fraction of the screen width (Jared,
    /// 2026-12-21): the bump's flat run (2 x inner)
    /// plus the ruler's own edge fade at each end -
    /// the ticks reach full fade exactly where the
    /// spline's shoulder starts to fall away, so the
    /// gauge never spills off its background. (The
    /// hardcoded 0.78-of-width focus ruler did: 306pt
    /// of ruler against a 180pt flat run.)
    private func gaugeRulerLength(_ kind: GaugeKind) -> CGFloat {
        2 * (gaugeNotchInnerHalf(kind) + GaugeRuler.edgeFadeWidth)
    }

    private func gaugeSetAuto(_ kind: GaugeKind, _ auto: Bool) {
        switch kind {
        case .exposure, .iso: camera.setManualExposureEnabled(!auto)
        case .focus: camera.setManualFocusEnabled(!auto)
        case .whiteBalance: camera.setManualWBEnabled(!auto)
        case .grid, .lens, .ev: break
        }
    }

    private func gaugeApply(_ kind: GaugeKind, _ value: Double) {
        // The choke point: nothing non-finite and nothing
        // outside the gauge's own range ever reaches the
        // camera, whatever path produced the value.
        guard value.isFinite else { return }
        let range = gaugeRange(kind)
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        switch kind {
        case .exposure:
            camera.manualShutterSeconds = pow(2.0, clamped)
            camera.applyManualExposure()
        case .iso:
            camera.manualISO = Float(pow(2.0, clamped))
            camera.applyManualExposure()
        case .ev:
            camera.setExposureBias(Float(clamped))
        case .focus:
            camera.manualLensPosition = Float(clamped)
            camera.applyManualFocus()
        case .whiteBalance:
            camera.wbTemperature = Float((clamped / 50).rounded() * 50)
            camera.applyManualWB()
        case .grid, .lens: break
        }
    }

    private func gaugeLabel(_ kind: GaugeKind) -> String {
        switch kind {
        case .lens:
            return lensOptionLabel(gaugeLensSelection)
        case .grid:
            return captureGrid == 1 ? "Rule of thirds"
                : captureGrid == 2 ? "Golden ratio"
                : "No grid"
        case .exposure:
            return gaugeIsAuto(kind) ? "Auto" : shutterText(camera.manualShutterSeconds)
        case .ev:
            let bias = Double(camera.exposureBias)
            return abs(bias) < 0.05 ? "0" : String(format: "%+.1f", bias)
        case .iso:
            return gaugeIsAuto(kind) ? "Auto" : "\(Int(camera.manualISO.rounded()))"
        case .focus:
            return gaugeIsAuto(kind) ? "Auto" : lensText(camera.manualLensPosition)
        case .whiteBalance:
            if gaugeIsAuto(kind) { return "Auto" }
            let range = gaugeRange(kind)
            let kelvin = min(range.upperBound, max(range.lowerBound, Double(camera.wbTemperature)))
            return "\(Int(kelvin.rounded()))K"
        }
    }

    private func shutterText(_ seconds: Double) -> String {
        if !seconds.isFinite { return "Auto" }
        if seconds >= 1 { return String(format: "%.1f\"", seconds) }
        let denominator = (1.0 / seconds).rounded()
        return "1/\(Int(denominator))"
    }

    private func lensText(_ position: Float) -> String {
        // A measurement now, not a percentage (Jared,
        // 2026-12-21): the orchestrator's diopter model
        // turns the lens position into a distance, and
        // infinity is the symbol.
        camera.focusDistanceText(position, compact: false)
    }

    // A manual control's stack button, gesture-driven like
    // the grid button (a Button's press handling swallows
    // the gestures): tap or press-hold pins its gauge open
    // in the notch; press-drag scrubs it and closes on
    // release.
    @ViewBuilder
    private func gaugeButton(kind: GaugeKind, systemImage: String, lit: Bool, label: String, text: String? = nil) -> some View {
        GlassContainer(in: Circle(), level: .clear) {
            if let text {
                // A word-mark button (ISO has no SF Symbol
                // of its own): the letters ride in the same
                // glass circle at the same weight.
                Text(text)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.primary)
                    .opacity(lit ? 1 : 0.5)
                    .frame(width: 44, height: 44)
                    .rotationEffect(rotationAngle)
                    .animation(.easeInOut, value: rotationAngle)
            } else {
                Image(systemName: systemImage)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .opacity(lit ? 1 : 0.5)
                    .frame(width: 44, height: 44)
                    .rotationEffect(rotationAngle)
                    .animation(.easeInOut, value: rotationAngle)
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .onTapGesture {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.prepare()
            generator.impactOccurred()
            openGauge(kind, pinned: true)
        }
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    if activeGauge != kind { openGauge(kind, pinned: false) }
                    if !gaugeDragCaptured { beginGaugeDrag(kind) }
                    scrubGauge(kind, translationHeight: value.translation.height)
                }
                .onEnded { value in endManualDrag(kind: kind, velocityY: value.velocity.height, fromRuler: false) }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.3)
                .onEnded { _ in
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    openGauge(kind, pinned: true)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(label)
    }

    // The open gauge's contents, seated in the left-edge
    // notch (the notch itself is drawn by
    // viewFinderCutoutOverlay): for the discrete pickers
    // (grid, lens), a stream of options that scrolls with
    // the finger; for a manual control, the ruler with the
    // Auto step (an A) as a detent in its stream. The
    // selection's name, or the control's live value, rides
    // just right of the notch at the centre height - the
    // height the stream's selected option rests at.
    @ViewBuilder
    /// The lens menu's options, in order: the zoom
    /// presets' own labels on a virtual device (".5x",
    /// "1x", "2x"), the physical cameras' labels otherwise.
    private var lensOptions: [String] {
        if !camera.zoomPresets.isEmpty {
            return camera.zoomPresets.map { $0.label }
        }
        return camera.availableCameras.map { $0.label }
    }

    private func lensOptionLabel(_ index: Int) -> String {
        let options = lensOptions
        guard options.indices.contains(index) else { return zoomLabel }
        return options[index]
    }

    /// One lens option inside the lens gauge's notch: the
    /// preset's label, in the house selection orange when
    /// it is the selected lens - the grid glyph treatment,
    /// with text in place of a glyph.
    @ViewBuilder
    private func lensGaugeCell(index: Int) -> some View {
        Text(lensOptionLabel(index))
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(index == gaugeLensSelection ? Color.orange : Color.white.opacity(0.85))
            .frame(width: 44, height: 44)
            // Each lens label is text: it rotates to
            // stay upright with the device, in both the
            // vertical and horizontal streams (this cell
            // serves both). The stream's motion stays
            // exactly as it is (Jared, 2026-12-21).
            .rotationEffect(rotationAngle)
            .animation(.easeInOut, value: rotationAngle)
            .contentShape(Rectangle())
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: gaugeLensSelection)
            .onTapGesture {
                if gaugePinned {
                    // Select and let it show - the stream
                    // scrolls the pick to the centre, and
                    // the idle auto-close takes the gauge
                    // two seconds after the tap.
                    gaugeLensSelection = index
                    camera.selectLens(at: index)
                    gaugeFeedback.selectionChanged()
                    gaugeFeedback.prepare()
                    settleDiscreteStream(to: index)
                    scheduleGaugeAutoClose()
                }
            }
    }

    @ViewBuilder
    private func gaugeContents(kind: GaugeKind, width: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat) -> some View {
        let centerY = viewFinderTop + viewFinderHeight / 2
        if kind == .grid {
            // All three styles have a cell, off included
            // (its glyph is the empty outline). The cells
            // fade as they near the stream's ends.
            let position = discreteDisplayPosition(.grid)
            ZStack {
                ForEach(0..<3, id: \.self) { style in
                    let y = centerY + (CGFloat(position) - CGFloat(style)) * gaugeDiscretePitch
                    gridGaugeGlyph(style: style)
                        .position(x: 24, y: y)
                        .opacity(discreteCellFade(distance: abs(y - centerY)))
                        .allowsHitTesting(abs(y - centerY) < 100)
                }
            }
            .zIndex(6)
            .allowsHitTesting(gaugePinned)
            .opacity(gaugeContentsOpacity)
            .transition(.opacity)
        } else if kind == .lens {
            let position = discreteDisplayPosition(.lens)
            ZStack {
                ForEach(lensOptions.indices, id: \.self) { index in
                    let y = centerY + (CGFloat(position) - CGFloat(index)) * gaugeDiscretePitch
                    lensGaugeCell(index: index)
                        .position(x: 24, y: y)
                        .opacity(discreteCellFade(distance: abs(y - centerY)))
                        .allowsHitTesting(abs(y - centerY) < 100)
                }
            }
            .zIndex(6)
            .allowsHitTesting(gaugePinned)
            .opacity(gaugeContentsOpacity)
            .transition(.opacity)
        } else {
            // The A is a detent IN the stream, 36pt
            // below the slider's minimum (Jared's model,
            // 2026-12-19): it scrolls with the ruler's
            // detents while the orange marker stays fixed
            // at the column's vertical centre. In Auto the
            // stream rests with the A on the marker; at the
            // slider's minimum the A is the next tick below
            // the marker, one step from snapping in.
            let range = gaugeRange(kind)
            let perNotch = gaugePerNotch(kind)
            let displayValue = gaugeTargetValue(kind)
            // The A detent rides the stream 36pt below the
            // minimum detent: at the minimum it hangs 36pt
            // under the marker, and in Auto the stream
            // rests with it on the marker (the target value
            // accounts for both).
            let aOffset = CGFloat((displayValue - range.lowerBound) / perNotch) * 5 + 36
            // The ruler is Jared's original zoom gauge
            // rotated: its thickness the same 32, bars
            // centred on the track axis as his were. Its
            // LENGTH is not a fraction of the screen -
            // gaugeRulerLength derives it from the notch
            // spline's own geometry, so the gauge always
            // fits the bump that backs it.
            let rulerLength = gaugeRulerLength(kind)
            ZStack {
                GaugeRuler(
                    value: displayValue,
                    range: range,
                    perNotch: perNotch,
                    majorEvery: gaugeMajorEvery(kind),
                    dimmed: false,
                    autoDetentGap: kind == .ev ? nil : 7.2,   // EV has no A detent - 0 is its neutral, mid-scale
                    rotationAngle: rotationAngle,
                    isAuto: gaugeIsAuto(kind),
                    // The tint is the cast the IMAGE
                    // takes at that setting, not the
                    // colour of the light: white balance
                    // corrects reciprocally, so the tint
                    // is the Kelvin scale mirrored around
                    // neutral daylight (5500K) - the
                    // 2500K end draws blue, the 8000K end
                    // warm orange, matching what the
                    // preview does (Jared, 2026-12-19).
                    detentTint: kind == .whiteBalance ? { KelvinScale.color(5500 * 5500 / $0) } : nil
                )
                .frame(width: 32, height: rulerLength)
                // The A itself is drawn inside the ruler's
                // canvas, on the same plane as the notches;
                // this is only its tap target, tracking the
                // same offset - a hair-visible filled shape,
                // because a Color.clear view does not
                // reliably hit-test. Tapping it selects
                // Auto, the same tap-to-select the grid
                // glyphs have.
                Circle()
                    .fill(Color.white.opacity(0.001))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .offset(y: aOffset)
                    .allowsHitTesting(kind != .ev && aOffset < rulerLength / 2 - 26)
                    .onTapGesture {
                        if gaugePinned {
                            // Select Auto (the switch itself
                            // animates and pops) and let it
                            // show - the idle auto-close takes
                            // the gauge two seconds after the
                            // tap.
                            animateGaugeSwitch(kind, toAuto: true)
                            scheduleGaugeAutoClose()
                        }
                    }
            }
            .frame(width: 32, height: rulerLength)
            // While a release flick travels, the camera
            // follows the momentum value.
            .onChange(of: gaugeMomentumValue) { _, newValue in
                if let newValue { applyMomentumValue(kind, newValue) }
            }
            // Some gauges mirror to the RIGHT edge
            // (Style 2's focus gauge; the EV gauge on a
            // right-side hold - gaugeSeatOnRight): the
            // ruler itself is symmetric - centred bars,
            // centred A - so only the seat moves; the
            // scrub is vertical and unchanged.
            .position(x: gaugeSeatOnRight(kind) ? width - 24 : 24, y: centerY)
            .zIndex(6)
            .allowsHitTesting(gaugePinned)
            .opacity(gaugeContentsOpacity)
            .transition(.opacity)
            // While pinned, the ruler itself is draggable:
            // scrub, release, and the gauge closes on the
            // value.
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        if !gaugeDragCaptured { beginGaugeDrag(kind) }
                        scrubGauge(kind, translationHeight: value.translation.height)
                    }
                    .onEnded { value in
                        endManualDrag(kind: kind, velocityY: value.velocity.height, fromRuler: true)
                    }
            )
        }

        Text(gaugeLabel(kind))
            .font(.system(size: 16, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
            // The label is text: it rotates to stay
            // upright with the device, like the buttons'
            // glyphs - rotated here, on the bare text,
            // so it turns around its own centre before
            // the wide positioning frame is applied.
            // The gauge it names does not rotate
            // (Jared, 2026-12-21).
            .rotationEffect(rotationAngle)
            .animation(.easeInOut, value: rotationAngle)
            .frame(width: 180, alignment: gaugeSeatOnRight(kind) ? .trailing : .leading)
            .position(x: gaugeSeatOnRight(kind) ? width - 150 : 60 + 90, y: centerY)
            .zIndex(6)
            .allowsHitTesting(false)
            .opacity(gaugeContentsOpacity)
            .transition(.opacity)
    }

    /// Style 2's lens button (Jared, 2026-12-21):
    /// bottom centre of the viewfinder, right above the
    /// shutter - where the zoom control used to live.
    /// The stack zoom button's gestures, re-aimed
    /// horizontally: tap cycles the lenses; press and
    /// drag opens the horizontal lens bar along the
    /// viewfinder's bottom edge and scrubs it; press
    /// and hold pins the bar open for tap-to-pick. The
    /// button fades while its bar is open (the bar's
    /// centred option sits exactly where the button
    /// was) and while recording.
    @ViewBuilder
    private func style2ZoomButton(width: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat) -> some View {
        GlassContainer(in: Circle(), level: .clear) {
            Text(zoomLabel)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .rotationEffect(rotationAngle)
                .animation(.easeInOut, value: rotationAngle)
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .onTapGesture {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.prepare()
            generator.impactOccurred()
            camera.cycleLens()
        }
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    if activeGauge != .lens { openGauge(.lens, pinned: false) }
                    if !gaugeDragCaptured { beginGaugeDrag(.lens) }
                    scrubHorizontalLens(translationWidth: value.translation.width)
                }
                .onEnded { value in
                    endHorizontalLensDrag(velocityX: value.velocity.width)
                }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.3)
                .onEnded { _ in
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    openGauge(.lens, pinned: true)
                }
        )
        .position(x: width / 2, y: viewFinderTop + viewFinderHeight - 34)
        .zIndex(6)
        .opacity(camera.isRecordingVideo || activeGauge == .lens ? 0 : 1)
        .allowsHitTesting(!camera.isRecordingVideo && activeGauge != .lens)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Zoom")
    }

    /// Style 2's lens gauge contents: gaugeContents'
    /// lens branch, transposed - the component rotated
    /// to the bottom edge, not a new component (Jared,
    /// 2026-12-21). The cells ride the matte's bottom
    /// notch (24pt up from the viewfinder's bottom
    /// edge, mirroring the column's 24pt in from the
    /// left), and the stream runs through the
    /// horizontal centre ASCENDING - 0.5x on the left,
    /// the longest lens on the right (Jared,
    /// 2026-12-21) - the mirror of the vertical
    /// stream's offset, with the scrub negated to
    /// match (see scrubHorizontalLens). No readout
    /// label above the row: the cells carry their own
    /// labels (Jared, 2026-12-21).
    @ViewBuilder
    private func horizontalLensContents(width: CGFloat, viewFinderTop: CGFloat, viewFinderHeight: CGFloat) -> some View {
        let position = discreteDisplayPosition(.lens)
        let centerX = width / 2
        let rowY = viewFinderTop + viewFinderHeight - 24
        ZStack {
            ForEach(lensOptions.indices, id: \.self) { index in
                let x = centerX + (CGFloat(index) - CGFloat(position)) * gaugeDiscretePitch
                lensGaugeCell(index: index)
                    .position(x: x, y: rowY)
                    .opacity(discreteCellFade(distance: abs(x - centerX)))
                    .allowsHitTesting(abs(x - centerX) < 100)
            }
        }
        .zIndex(6)
        .allowsHitTesting(gaugePinned)
        .opacity(gaugeContentsOpacity)
        .transition(.opacity)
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
                } else {
                    // The live histogram, centred in the
                    // toolbar row (Jared, 2026-12-19) and on
                    // at all times (2026-12-20): collapsed,
                    // the histogram itself fills the round
                    // toolbar button; a tap springs it open
                    // to the full plate, a tap springs it
                    // shut. One control, two sizes - the
                    // frame and the corner radius morph
                    // together, so the bars rescale through
                    // the move. It yields the centre slot to
                    // the status pill above. Appearing
                    // enables the engine's feed; nothing
                    // disables it again.
                    Button {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            histogramExpanded.toggle()
                        }
                    } label: {
                        HistogramView(red: camera.histogramRed,
                                      green: camera.histogramGreen,
                                      blue: camera.histogramBlue,
                                      cornerRadius: histogramExpanded ? 6 : 22)
                            .frame(width: histogramExpanded ? 118 : 44,
                                   height: histogramExpanded ? 38 : 44)
                            .rotationEffect(rotationAngle)
                            .animation(.easeInOut, value: rotationAngle)
                    }
                    .buttonStyle(.plain)
                    .onAppear { camera.setHistogramEnabled(true) }
                    .accessibilityLabel(histogramExpanded ? "Live histogram - tap to collapse" : "Live histogram - tap to expand")
                }


                Spacer()

                // Layers button - the visual-layers menu
                // (focus peaking, depth map, and the
                // capture grid picker below them). One layer at
                // a time: tapping the active one turns it
                // off, tapping the other switches straight
                // over (the engine's layer mode is a single
                // value, so exclusivity is structural).
                // Settings moved to the swipe-down page
                // (2026-12-20).
                Menu {
                    Button {
                        camera.setLayerMode(camera.layerMode == .peaking ? .off : .peaking)
                    } label: {
                        Label("Focus Peaking", systemImage: camera.layerMode == .peaking ? "checkmark" : "scope")
                    }
                    Button {
                        camera.setLayerMode(camera.layerMode == .depth ? .off : .depth)
                    } label: {
                        Label("Depth Map", systemImage: camera.layerMode == .depth ? "checkmark" : "cube.transparent")
                    }
                    // Print preview (moved here from the
                    // tool stack, Jared, 2026-12-21): a
                    // check on / check off row like the
                    // layers above it.
                    Button {
                        printPreviewEnabled.toggle()
                    } label: {
                        Label("Print Preview", systemImage: printPreviewEnabled ? "checkmark" : "eye")
                    }
                    Divider()
                    // Capture grid options (moved here from
                    // the viewfinder tool stack, Jared,
                    // 2026-12-21 - in both layout styles):
                    // folded into the menu itself as three
                    // rows under a Grid header, the current
                    // style checked - not a submenu (Jared's
                    // follow-up the same day). The grid
                    // gauge and its notch stream stay in
                    // the gauge system, now unreachable -
                    // these rows are the grid's only control.
                    Section {
                        Button {
                            captureGrid = 0
                        } label: {
                            Label("Off", systemImage: captureGrid == 0 ? "checkmark" : "slash.circle")
                        }
                        Button {
                            captureGrid = 1
                        } label: {
                            Label("Rule of Thirds", systemImage: captureGrid == 1 ? "checkmark" : "square.grid.3x3")
                        }
                        Button {
                            captureGrid = 2
                        } label: {
                            Label("Golden Ratio", systemImage: captureGrid == 2 ? "checkmark" : "square.grid.3x3.fill")
                        }
                    } header: {
                        Text("Grid")
                    }
                } label: {
                    GlassContainer(in: Circle(), level: .clear) {
                        Image(systemName: "square.stack.3d.up")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .rotationEffect(rotationAngle)
                            .frame(width: 44, height: 44)
                    }
                    .frame(width: 44, height: 44)
                }
                .tint(.white)
                .opacity(camera.isRecordingVideo ? 0 : 1)
                .disabled(camera.isRecordingVideo)
                .animation(.easeInOut(duration: 0.2), value: camera.isRecordingVideo)
                .accessibilityLabel("Layers")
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
                    openRoll()
                },
                onWBButtonTap: {
                    // Style 2's white balance button:
                    // tapping with the gauge open closes
                    // it; otherwise manual white balance
                    // engages (if it was auto) and the
                    // temperature gauge pops open, pinned,
                    // on the left edge - scrub it with
                    // viewfinder drags or its own ruler,
                    // pick the A detent inside it to go
                    // back to auto (Jared, 2026-12-21).
                    if activeGauge == .whiteBalance {
                        closeGauge()
                    } else {
                        if !camera.manualWBEnabled {
                            camera.setManualWBEnabled(true)
                        }
                        openGauge(.whiteBalance, pinned: true)
                    }
                },
                onWBDoubleTap: {
                    // Double-tap: straight back to auto
                    // white balance (Jared, 2026-12-21).
                    // Through the animated switch when
                    // the gauge is open, so the stream
                    // travels to the A; a plain flip when
                    // it is already closed.
                    guard camera.manualWBEnabled else { return }
                    if activeGauge == .whiteBalance {
                        animateGaugeSwitch(.whiteBalance, toAuto: true)
                        scheduleGaugeAutoClose()
                    } else {
                        camera.setManualWBEnabled(false)
                    }
                },
                onFocusButtonTap: {
                    // Style 2's focus button: the white
                    // balance pattern mirrored - tapping
                    // with the gauge open closes it;
                    // otherwise manual focus engages (if
                    // it was auto) and the focus gauge
                    // pops open, pinned, on the RIGHT edge
                    // (gaugeContents seats it there under
                    // Style 2); the A detent inside it is
                    // the way back to autofocus (Jared,
                    // 2026-12-21).
                    if activeGauge == .focus {
                        closeGauge()
                    } else {
                        if !camera.manualFocusEnabled {
                            camera.setManualFocusEnabled(true)
                        }
                        openGauge(.focus, pinned: true)
                    }
                },
                onFocusDoubleTap: {
                    // Double-tap: straight back to
                    // autofocus (Jared, 2026-12-21) -
                    // the white balance pattern mirrored.
                    guard camera.manualFocusEnabled else { return }
                    if activeGauge == .focus {
                        animateGaugeSwitch(.focus, toAuto: true)
                        scheduleGaugeAutoClose()
                    } else {
                        camera.setManualFocusEnabled(false)
                    }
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
                .opacity(screenshotBackgroundFilename.isEmpty ? 1.0 : 0)

            // Viewfinder layers (Layers menu; sampler in
            // ViewfinderLayerSampler.swift). The depth map
            // replaces the live view inside the finder;
            // peaking lays its white mask over it. One at
            // a time - the layer mode is a single value.
            if camera.layerMode == .depth {
                ZStack {
                    Color.black
                    if let depthImage = camera.depthImage {
                        Image(depthImage, scale: 1, orientation: .up, label: Text("Depth map"))
                            .resizable()
                            .scaledToFill()
                    } else {
                        Text("Depth isn't available on this lens")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .frame(width: width, height: viewFinderHeight)
                .clipped()
                .position(x: width / 2, y: viewFinderTop + viewFinderHeight / 2)
                .allowsHitTesting(false)
                .zIndex(0.06)
            }
            if camera.layerMode == .peaking, let peakingImage = camera.peakingImage {
                Image(peakingImage, scale: 1, orientation: .up, label: Text("Focus peaking"))
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: viewFinderHeight)
                    .clipped()
                    .position(x: width / 2, y: viewFinderTop + viewFinderHeight / 2)
                    .allowsHitTesting(false)
                    .zIndex(0.06)
            }

            // Screenshot background image/video — fits within the viewfinder cutout
            if !screenshotBackgroundFilename.isEmpty,
               let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(screenshotBackgroundFilename) {
                if screenshotBackgroundFilename.hasSuffix(".mp4") {
                    LoopingVideoView(url: url)
                        .frame(width: width, height: viewFinderHeight)
                        .clipped()
                        .position(x: width / 2, y: viewFinderTop + viewFinderHeight / 2)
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
                notchDepth: isGaugeBottomNotchDepthExpanded ? 48 : (isZoomNotchDepthExpanded ? 36 : 0),
                notchWidthFraction: 0.80,
                outerHalfWidth: (isGaugeBottomNotchWidthExpanded || isZoomNotchWidthExpanded) ? 155 : 20,
                innerHalfWidth: (isGaugeBottomNotchWidthExpanded || isZoomNotchWidthExpanded) ? 90 : 5,
                leftNotchDepth: isGaugeLeftNotchDepthExpanded ? 48 : 0,
                leftOuterHalfHeight: isGaugeLeftNotchWidthExpanded ? gaugeNotchOuterHalf(gaugeLeftNotchKind) : 20,
                leftInnerHalfHeight: isGaugeLeftNotchWidthExpanded ? gaugeNotchInnerHalf(gaugeLeftNotchKind) : 5,
                rightNotchDepth: isGaugeRightNotchDepthExpanded ? 48 : 0,
                rightOuterHalfHeight: isGaugeRightNotchWidthExpanded ? gaugeNotchOuterHalf(gaugeRightNotchKind) : 20,
                rightInnerHalfHeight: isGaugeRightNotchWidthExpanded ? gaugeNotchInnerHalf(gaugeRightNotchKind) : 5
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
            if !rollPresented && !settingsPresented {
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

            // The open gauge's contents, seated in the
            // left-edge notch - except under Style 2,
            // where the lens gauge runs horizontally
            // along the viewfinder's bottom edge and the
            // focus gauge seats in the right-edge notch.
            if let kind = activeGauge {
                if kind == .lens && controlLayout == 2 {
                    horizontalLensContents(width: width, viewFinderTop: viewFinderTop, viewFinderHeight: viewFinderHeight)
                } else {
                    gaugeContents(kind: kind, width: width, viewFinderTop: viewFinderTop, viewFinderHeight: viewFinderHeight)
                        // One identity per kind: a switch
                        // recreates the contents at the new
                        // seat instead of animating the old
                        // view across the screen to it.
                        .id(kind)
                }
            }

            // Style 2's lens button: bottom centre of
            // the viewfinder, right above the shutter
            // (where the zoom control used to live).
            if controlLayout == 2 {
                style2ZoomButton(width: width, viewFinderTop: viewFinderTop, viewFinderHeight: viewFinderHeight)
            }


            previewControlsOverlay(
                width: width,
                height: height,
                viewFinderTop: viewFinderTop,
                viewFinderHeight: viewFinderHeight
            )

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

            ZStack {
                cameraContent(width: width, height: height, safeAreaTop: safeTop, bottomSafeInset: bottomSafe)
                    .offset(y: (rollPresented ? rollOffset - rollScreenHeight : 0)
                        + (settingsPresented ? rollScreenHeight - settingsOffset : 0))

                if rollPresented {
                    FilmRollView(pullOffset: $rollOffset, requestClose: closeRoll)
                        .offset(y: rollOffset)
                        .ignoresSafeArea()
                }

                if settingsPresented {
                    SettingsSheetView(dismissProgress: .constant(1), onClose: closeSettings)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(white: 0.06))
                        // Parked one screen above, sliding
                        // down to 0 as settingsOffset falls:
                        // the offset is -settingsOffset (the
                        // first cut used settingsOffset -
                        // height, which started the page at
                        // its open position and slid it UP
                        // off the top - Jared, 2026-12-20).
                        .offset(y: -settingsOffset)
                        .ignoresSafeArea()
                        // Swipe up on the page brings the
                        // camera back - the reverse of the
                        // swipe down that opened it. A flick
                        // only: slow drags still scroll the
                        // list, and the page's Close button
                        // always works too.
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 24)
                                .onEnded { value in
                                    if value.translation.height < -50 && value.predictedEndTranslation.height < -120 {
                                        closeSettings()
                                    }
                                }
                        )
                }
            }
            .onAppear { rollScreenHeight = height }
            .onChangeCompat(of: height) { rollScreenHeight = $0 }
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
            guard !settingsPresented else { return }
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

