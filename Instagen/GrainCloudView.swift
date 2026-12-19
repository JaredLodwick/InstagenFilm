//
//  GrainCloudView.swift
//  InstagenFilm
//
//  The 3D grain-cloud viewer: the developed print as a thin emulsion
//  slab, filled with the discrete crystals the simulation is made of.
//
//  How it works (see docs/film-pipeline.md, "Grain cloud viewer"):
//
//    * Nothing about the grains is stored. The shot's seed + stock
//      plus a PrintDensitySampler (the print, inverted back to layer
//      densities) regenerate any region's grains procedurally via
//      GrainField, using the same splitmix stream discipline as the
//      develop kernels — so the field is identical at every zoom and
//      on every visit.
//    * Placement, colour and scale come from this shot's print, not
//      from the stock's statistics (2026-12-16 rebuild): at stride
//      1 each grain's position is rejection-sampled against the
//      recovered activation field, so clusters sit where the
//      print's own dye clumps are; sprite diameters are the shot's
//      measured clump scale (GrainScaleCalibration); and on
//      monochrome stocks each grain is tinted with the print's
//      local colour, so a sepia print's grains are sepia. See
//      GRAINCLOUD-NOTES.md, "Truth rebuild".
//    * At fit zoom the slab shows the flat print texture. Pinching in
//      crossfades to discrete grains for the currently visible region
//      only; the region is regenerated (debounced, on a background
//      queue) when the view moves materially. The whole image is
//      never enumerated at full depth.
//    * Grains are billboarded soft sprites, instanced (cap 250k).
//      With ~125-450 crystals per pixel in the real emulsion, a
//      representation fraction below 1 materialises a statistically
//      identical subset at wide views (sizes grow to compensate);
//      at deep zoom the fraction reaches 1 and every activated
//      crystal in view is really there — down to a single grain.
//
//  v1 rendering approximations: sprites are painter-sorted by depth
//  once per regeneration and drawn with normal alpha blending and
//  no depth buffer; the alternative (additive blending) needs no
//  sorting but blows dense areas out to white. Billboard sprites
//  always face the camera — real dye clouds are blobs, so this
//  reads correctly.
//
//  Deep-zoom compositing (2026-12-16, device test 3): a fixed
//  per-sprite alpha cannot survive deep zoom — each screen point
//  sits under ~10^3 sprite discs (hundreds of grains per print
//  pixel x ~7 px^2 per dye cloud), so every layer's stack went
//  opaque and the last-drawn layer (yellow) blanketed the view,
//  while the fragment cost grew with magnification^2. The plan now
//  carries a coverage model: a stable-hash draw thinning keeps the
//  expected number of sprites covering any screen point near a
//  constant at ANY zoom, and per-layer sprite alphas are solved
//  from the drawn overlap counts so the three dye layers contribute
//  equally to the composite instead of the top layer winning.
//  Sprites that grow past the screen fade (near fade), off-screen
//  sprites collapse in the vertex shader, and the fragment shader
//  draws procedural crystal facets, so a grain has internal
//  structure at any magnification instead of a smooth gradient.
//  See GRAINCLOUD-NOTES.md, "Deep-zoom fix pass".
//
//  Grain shape (2026-12-16, device test 6): the facet cells were
//  square floor() plateaus inside a perfect disc, and at deep
//  zoom the particles read as square pixels, not grains. Each
//  sprite is now an irregular oval: shape parameters (aspect
//  0.55-1, rotation, rim-erosion amplitudes/phases, radius
//  jitter) are derived in the vertex shader from the instance's
//  stable hash - no layout changes - and passed as varyings; the
//  fragment shader tests an ellipse whose rim is eroded by the
//  2- and 3-lobed harmonics of its own angle, and fills it with
//  smooth value noise instead of square cells. The vertex shader
//  scales each sprite's alpha by the inverse of the ellipse's
//  area fraction, so the coverage model's solved composite is
//  unchanged. See GRAINCLOUD-NOTES.md, "Grain shape pass".
//
//  Conditional depth tilt (2026-12-16): the camera is strictly
//  top-down at ordinary zoom (the flat behaviour approved on
//  device), but past ~x60 a zoom-driven pitch eases in - full by
//  ~x400, ~11 degrees, top edge away - the layer separation is
//  exaggerated, and device-motion parallax joins in. All of it is
//  view-only uniforms: the painter sort by z stays a good
//  approximation at these angles (<= ~16 degrees total), and no
//  tilt state ever triggers a field regeneration. See
//  GRAINCLOUD-NOTES.md, "Conditional depth tilt".
//

import SwiftUI
import UIKit
import Metal
import MetalKit
import CoreMotion

// MARK: - Model

/// Everything the cloud needs about one shot: its seed, its effective
/// stock (FilmShot.effectiveStock: preset + the shot's stored
/// auto-print factors + its Lab Controls overrides), the density
/// sampler built from its print, and the procedural field.
final class GrainCloudModel {
    let seed: UInt32
    let stock: FilmStock
    let sampler: PrintDensitySampler
    let field: GrainField
    /// The shot's measured per-layer dye-cloud diameter (print px),
    /// from GrainScaleCalibration — the field is built with it and
    /// the coordinator's coverage model reads it back off the field.
    let cloudDiameter: SIMD3<Float>

    init(seed: UInt32, stock: FilmStock, sampler: PrintDensitySampler,
         cloudDiameter: SIMD3<Float>) {
        self.seed = seed
        self.stock = stock
        self.sampler = sampler
        self.cloudDiameter = cloudDiameter
        self.field = GrainField(seed: seed, stock: stock,
                                cloudDiameter: cloudDiameter)
    }
}

// MARK: - Background preparation

/// A grain cloud is expensive to prepare - decoding the print
/// into a density sampler, then the grain-scale calibration's
/// ~60k density inversions - so preparation is shared and
/// started early. The shot viewer warms it the moment a shot
/// opens, at utility priority where it cannot disturb the
/// open, and both the embedded cloud and the full-screen
/// cloud await the same in-flight build instead of starting
/// their own. Finished models are kept for the last few
/// shots (each holds its print's decoded density buffer).
enum GrainCloudPreparer {
    private static let lock = NSLock()
    private static var inFlight: [URL: Task<GrainCloudModel?, Never>] = [:]
    private static let cache: NSCache<NSURL, GrainCloudModel> = {
        let cache = NSCache<NSURL, GrainCloudModel>()
        cache.countLimit = 3
        return cache
    }()

    /// The prepared model for a print, building it first if
    /// needed - or joining the build already running for it.
    static func model(imageURL: URL, seed: UInt32, stock: FilmStock) async -> GrainCloudModel? {
        if let cached = cache.object(forKey: imageURL as NSURL) { return cached }
        let task: Task<GrainCloudModel?, Never>
        lock.lock()
        if let existing = inFlight[imageURL] {
            task = existing
        } else {
            let created = Task.detached(priority: .utility) { () -> GrainCloudModel? in
                guard let sampler = PrintDensitySampler(imageURL: imageURL, stock: stock)
                else { return nil }
                let diameter = GrainScaleCalibration.measure(
                    sampler: sampler, stock: stock, seed: seed)
                return GrainCloudModel(seed: seed, stock: stock,
                                       sampler: sampler, cloudDiameter: diameter)
            }
            inFlight[imageURL] = created
            task = created
        }
        lock.unlock()
        let result = await task.value
        lock.lock()
        inFlight[imageURL] = nil
        lock.unlock()
        if let result {
            cache.setObject(result, forKey: imageURL as NSURL,
                            cost: result.sampler.imageWidth * result.sampler.imageHeight * 4)
        }
        return result
    }
}

// MARK: - SwiftUI view

struct GrainCloudView: View {
    let seed: UInt32
    let stock: FilmStock
    let imageURL: URL

    @Environment(\.dismiss) private var dismiss
    @State private var model: GrainCloudModel?
    @State private var loadFailed = false
    @State private var magnification: Double = 1
    @State private var resetToken = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let model {
                GrainMetalView(model: model, resetToken: resetToken) { mag in
                    magnification = mag
                }
                .ignoresSafeArea()
            } else if loadFailed {
                ContentUnavailableView {
                    Label("Print unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("The developed print could not be read, so there is nothing to build the grain cloud from.")
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                    Text("Preparing the emulsion...")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            hud
        }
        .background(Color.black)
        .task {
            guard model == nil, !loadFailed else { return }
            // Shared preparation: when the shot viewer already
            // warmed this print's cloud, this returns at once.
            if let loaded = await GrainCloudPreparer.model(
                imageURL: imageURL, seed: seed, stock: stock) {
                model = loaded
            } else {
                loadFailed = true
            }
        }
    }

    private var magnificationText: String {
        if magnification < 10 { return String(format: "×%.1f", magnification) }
        if magnification < 1000 { return String(format: "×%.0f", magnification) }
        return String(format: "×%.1fk", magnification / 1000)
    }

    private var hud: some View {
        VStack {
            HStack(alignment: .top, spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
                Spacer()
                VStack(spacing: 2) {
                    Text(stock.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(magnificationText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { resetToken += 1 } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
            }

            Spacer()

            VStack(spacing: 6) {
                legend
                Text("Pinch to dive · drag to pan · double-tap to reset — past ×60 the slab tilts; tilt your phone to feel the layers")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var legend: some View {
        if stock.monochrome {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(red: 0.80, green: 0.74, blue: 0.64))
                    .frame(width: 8, height: 8)
                Text("Silver grains, in the print's own tone")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
            }
        } else {
            HStack(spacing: 10) {
                legendDot(color: Color(red: 0.98, green: 0.82, blue: 0.10), label: "Yellow")
                legendDot(color: Color(red: 0.92, green: 0.16, blue: 0.55), label: "Magenta")
                legendDot(color: Color(red: 0.08, green: 0.62, blue: 0.92), label: "Cyan")
                Text("top to base")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))
        }
    }
}

// MARK: - Metal view bridge

private struct GrainMetalView: UIViewRepresentable {
    let model: GrainCloudModel
    let resetToken: Int
    var onMagnificationChange: (Double) -> Void

    func makeCoordinator() -> GrainCloudCoordinator { GrainCloudCoordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.backgroundColor = .black
        context.coordinator.attach(to: view, model: model,
                                   onMagnificationChange: onMagnificationChange)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.applyResetIfNeeded(resetToken)
    }

    func dismantleUIView(_ view: MTKView, coordinator: GrainCloudCoordinator) {
        // Stop the display link and motion updates with the view.
        coordinator.detach()
    }
}

// MARK: - Embedded cloud (stage-driven)

/// The cloud as a passive layer inside the shot viewer: the
/// stage owns the gestures and reports its camera, and this
/// view renders the cloud at exactly that framing, so the
/// dive crosses over on a crossfade between two renderings
/// of the same framing - never a handoff between two cameras
/// that could disagree. It takes no touches (the stage keeps
/// the gesture stream throughout); the page also turns hit
/// testing off.
struct GrainCloudEmbeddedView: UIViewRepresentable {
    let model: GrainCloudModel
    let focusFraction: CGPoint
    let magnification: Double
    /// The stage's viewport size. The view's own frame can be
    /// TALLER than the stage's (the page extends it to the
    /// window's bottom edge - see stageBox in FilmShotViewer),
    /// but the camera must stay the stage's: fit scale, focus
    /// and the visible region are all computed against this
    /// size, and the projection shifts by the centre offset
    /// between the two frames, so the framing stays locked
    /// 1:1 with the stage's print at every height.
    let viewportSize: CGSize

    func makeCoordinator() -> GrainCloudCoordinator { GrainCloudCoordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        context.coordinator.attachEmbedded(to: view, model: model,
                                           viewportSize: viewportSize)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.setViewportSize(viewportSize)
        context.coordinator.driveCamera(focusFraction: focusFraction,
                                         magnification: magnification)
    }

    func dismantleUIView(_ view: MTKView, coordinator: GrainCloudCoordinator) {
        coordinator.detach()
    }
}

// MARK: - Coordinator (camera, gestures, region regeneration)

final class GrainCloudCoordinator: NSObject, UIGestureRecognizerDelegate {

    // Magnification range and dive thresholds (magnification =
    // scale relative to the fit-the-whole-photo scale). The
    // print -> grains handoff is gated on BOTH magnification (grains
    // are only resolvable once a dye cloud spans several points)
    // and the current plan's representation fraction (grains only
    // take over once the instance budget lets them actually cover
    // the view) - see pushUniforms.
    static let minMagnification = 0.9
    static let maxMagnification = 3000.0
    static let diveStart = 10.0
    static let diveEnd = 26.0
    /// Representation at which the grain field is trusted to cover
    /// the view on its own and the print can finish fading out.
    static let fullCoverageRepresentation: Float = 0.3
    /// Fraction of the unactivated crystal population materialised as
    /// faint latent grains (depth cueing in the shadows).
    static let latentFraction: Float = 0.02
    /// Density-estimation budget: at most this many pixel streams are
    /// walked per regeneration (stride grows to fit).
    static let maxSampledPixels = 160_000.0

    // Conditional depth tilt (2026-12-16). The engagement is a
    // smoothstep on log10(magnification) between these bounds: flat
    // (the approved Dec 15 behaviour) below the first, full tilt by
    // the second - the regime where individual grains and the three
    // strata separate on screen.
    // Amplified 2026-12-18 (Jared's device test): the original
    // band (x60-x400, 11 degrees, gyro capped at +-4 degrees)
    // was imperceptible in real use - at x82, where he actually
    // dives, engagement was ~7%: under a degree of pitch and a
    // third of a degree of gyro. The regime now starts as the
    // grains take over (x20), is full by x150, pitches to 20
    // degrees with a 5-degree base yaw, and the gyro sweeps
    // +-16 degrees - and the slab itself is far deeper (see
    // depthScale in pushUniforms), so the parallax is the
    // projection's own, not a nudge.
    static let tiltStartMagnification = 20.0
    static let tiltFullMagnification = 150.0
    /// Full-engagement pitch, top edge away, plus a base yaw so
    /// the strata separate diagonally, not just vertically.
    static let maxTiltPitch = 20.0 * Double.pi / 180
    static let maxBaseYaw = 5.0 * Double.pi / 180
    /// Micro-sway while tilted, so depth reads even when the user
    /// holds still: +-2 degrees of pitch, +-1.5 of yaw at a
    /// slightly different rate, 12 s period, scaled by engagement.
    static let swayAmplitude = 2.0 * Double.pi / 180
    static let swayYawAmplitude = 1.5 * Double.pi / 180
    static let swayPeriod = 12.0
    /// Layer-separation exaggeration at full engagement: strata
    /// spread to x3.5 (within-stratum jitter grows less, in the
    /// shader), so layers read as layers.
    static let maxDepthBoost = 3.5
    // Gyro parallax: device attitude relative to the pose captured
    // when the tilt regime engaged, clamped to +-0.5 rad (~29
    // degrees of device tilt) and gained to +-16 degrees of extra
    // view rotation - enough that tilting the phone visibly
    // swings the strata against each other.
    static let gyroMaxOffset = 16.0 * Double.pi / 180
    static let gyroDeviceClamp = 0.5
    /// Instance budget the representation fraction aims at. Below
    /// the renderer's 250k hard cap on purpose: the plan's grain
    /// estimate is a 12x12 sample, and if enumeration ever hits the
    /// hard cap it stops row-major, which would bias the field to
    /// the region's top-left. ~25% headroom makes truncation a
    /// practical impossibility while holding the on-screen grain
    /// count (and so screen-space density) roughly constant across
    /// the whole capped zoom range.
    static let targetInstances = 190_000.0
    /// Coverage budget for the deep-zoom compositing model: the
    /// vertex shader's stable-hash thinning keeps the expected
    /// number of drawn sprites covering any screen point near this
    /// value at any magnification, which bounds the fragment cost
    /// (blended pixels per frame ~ screen area x this x ~1.3)
    /// independently of zoom. Per-layer sprite alphas are then
    /// solved from the drawn overlap counts in makePlan.
    static let targetDrawnOverlaps = 16.0

    private weak var view: MTKView?
    private var model: GrainCloudModel?
    private var renderer: GrainRenderer?
    private var onMagnificationChange: ((Double) -> Void)?

    // Camera state: focus is the image point (print pixels) at the
    // centre of the screen; magnification is relative to fit.
    private var focusX: Double = 0
    private var focusY: Double = 0
    private var magnification: Double = 1

    /// Embedded mode only: the host stage's viewport size, when
    /// it differs from this view's own bounds. The embedded view
    /// is extended past the page's bottom edge to the window's
    /// (the Metal layer cannot spill the way the stage's image
    /// view does - device QA, 2026-12-19), but its camera is
    /// the stage's: fit scale, focus clamping and the visible
    /// region all measure against this size, and pushUniforms
    /// shifts the projection by the centre offset between the
    /// two frames. Nil in the standalone cloud, where the view
    /// IS the viewport and everything below reduces to the
    /// view's own bounds.
    private var embeddedViewportSize: CGSize?

    /// The size the camera maths measures against: the host
    /// stage's viewport when embedded, the view's own bounds
    /// otherwise.
    private var cameraViewportSize: CGSize {
        embeddedViewportSize ?? view?.bounds.size ?? .zero
    }

    /// The host's viewport size, updated as the stage's height
    /// morphs (fixed <-> details). A change moves the
    /// projection's centre offset, so the uniforms go out again
    /// even when the camera itself has not moved.
    func setViewportSize(_ size: CGSize) {
        guard embeddedViewportSize != size else { return }
        embeddedViewportSize = size
        pushUniforms()
    }

    // Gesture bookkeeping.
    private var pinchStartMagnification: Double = 1
    private var pinchAnchorImagePoint = CGPoint.zero
    private var panStartFocus = CGPoint.zero
    /// The pan recognizer, kept so the pinch handler can re-baseline
    /// it at ownership transfers (see pinchActive).
    private weak var panRecognizer: UIPanGestureRecognizer?
    /// True while a pinch is tracking. The pinch and the pan write
    /// the same camera from two different models - the pinch holds
    /// an anchored image point under the centroid; the pan subtracts
    /// a cumulative translation from the focus captured at ITS
    /// .began - and both recognizers track simultaneously, so
    /// without arbitration whichever recognizer delivered last owned
    /// the frame. The models diverge during every compound gesture
    /// (the pinch's anchor math moves the focus; the pan's baseline
    /// never hears about it, and its translation teleports when a
    /// finger lifts and the centroid jumps to the remaining finger).
    /// The divergence then committed in a single frame the moment
    /// the fingers lifted: the release step of device test
    /// 2026-12-16, at both pinch and pan release. The rule now:
    /// exactly one recognizer owns the camera at a time, and at
    /// every ownership transfer the incoming recognizer's baseline
    /// is reset to the committed camera, so its first .changed
    /// continues from exactly the frame on screen. Neither .ended
    /// handler writes the camera at all.
    private var pinchActive = false
    /// Number of gesture recognizers currently tracking. While any
    /// gesture is active no regeneration starts (settle-then-regen):
    /// mid-gesture regens were pure churn - the debounce reset on
    /// every event, the IoU skip fails under zoom by construction,
    /// and each completion re-uploaded ~9 MB and re-sorted the
    /// field while the user was still pinching.
    private var activeGestureCount = 0

    // Regeneration bookkeeping.
    private var regenWorkItem: DispatchWorkItem?
    private var generation = 0
    /// The newest generation actually installed on screen. A
    /// completed enumeration installs whenever it is newer than
    /// this, even if a fresher regeneration has since started -
    /// see the completion in regenerateIfNeeded.
    private var installedGeneration = 0
    private var lastPlan: RegenPlan?
    private var lastResetToken = 0

    // Conditional-tilt animation state. A display link runs only
    // while the tilt regime is engaged or settling (the flat regime
    // keeps the old on-demand, zero-idle-cost drawing); each tick
    // eases the engagement, advances the sway, smooths the gyro
    // offsets, and calls pushUniforms - uniforms only, never a
    // regeneration.
    private var displayLink: CADisplayLink?
    private var lastTickTime: CFTimeInterval = 0
    private var easedEngagement: Double = 0
    private var swayPhase: Double = 0
    private var swayPhaseYaw: Double = 0
    private var currentPitch: Double = 0
    private var currentYaw: Double = 0

    // Gyro parallax state (tilt regime only). The handler stores
    // the latest gained/clamped offsets; the tick low-passes them,
    // so the filter is frame-rate based, not sample based.
    private let motionManager = CMMotionManager()
    private var gyroActive = false
    private var gyroUnavailable = false
    private var gyroReference: CMAttitude?
    private var gyroRawPitch: Double = 0
    private var gyroRawYaw: Double = 0
    private var gyroPitch: Double = 0
    private var gyroYaw: Double = 0

    private struct RegenPlan {
        var rect: CGRect
        var representation: Float
        var pixelStride: Int
        /// Coarse fidelity tier (representation band); crossing tiers
        /// forces a regeneration even if the rect barely moved.
        var tier: Int
        /// Coverage model for this plan (deep-zoom pass): per-layer
        /// per-sprite alpha solved from the drawn overlap counts,
        /// the latent grains' alpha, and the stable-hash draw
        /// thinning fraction. Zoom-invariant (the overlaps are an
        /// image-space quantity), so they are computed once per plan
        /// and merely copied into the uniforms.
        var layerAlpha: SIMD3<Float> = SIMD3(0.55, 0.55, 0.55)
        var latentAlpha: Float = 0.16
        var thinFraction: Float = 1
    }

    func attach(to view: MTKView, model: GrainCloudModel,
                onMagnificationChange: @escaping (Double) -> Void) {
        self.view = view
        self.model = model
        self.onMagnificationChange = onMagnificationChange
        focusX = Double(model.sampler.imageWidth) / 2
        focusY = Double(model.sampler.imageHeight) / 2

        let renderer = GrainRenderer(view: view)
        self.renderer = renderer
        if let renderer {
            renderer.installPrintTexture(sampler: model.sampler)
            renderer.onResize = { [weak self] in self?.pushUniforms() }
        } else {
            AppLogger.shared.log(.info, "GrainCloud", "Metal renderer unavailable; grain cloud disabled")
        }

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        view.addGestureRecognizer(pinch)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        panRecognizer = pan

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)

        pushUniforms()
    }

    /// Embedded attach: the same renderer and print texture as
    /// the full-screen cloud, but no gesture recognizers - the
    /// host owns the camera and drives it via driveCamera.
    func attachEmbedded(to view: MTKView, model: GrainCloudModel,
                        viewportSize: CGSize) {
        self.view = view
        self.model = model
        embeddedViewportSize = viewportSize
        focusX = Double(model.sampler.imageWidth) / 2
        focusY = Double(model.sampler.imageHeight) / 2

        let renderer = GrainRenderer(view: view)
        self.renderer = renderer
        if let renderer {
            renderer.installPrintTexture(sampler: model.sampler)
            renderer.onResize = { [weak self] in self?.pushUniforms() }
        } else {
            AppLogger.shared.log(.info, "GrainCloud", "Metal renderer unavailable; grain cloud disabled")
        }
        pushUniforms()
    }

    /// Drive the camera from the host stage's reported state:
    /// focus as a fraction of the image, magnification relative
    /// to fit - the same two numbers the stage's camera is made
    /// of, so the framings coincide by construction. Uniforms
    /// update immediately; regeneration follows the existing
    /// settle-then-regen debounce, exactly as after a gesture.
    func driveCamera(focusFraction: CGPoint, magnification newMagnification: Double) {
        guard let model else { return }
        focusX = Double(focusFraction.x) * Double(model.sampler.imageWidth)
        focusY = Double(focusFraction.y) * Double(model.sampler.imageHeight)
        magnification = min(max(newMagnification, Self.minMagnification),
                            Self.maxMagnification)
        clampFocus()
        pushUniforms()
        scheduleRegen()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: Camera maths

    private var fitScale: Double {
        guard let model else { return 1 }
        let vp = cameraViewportSize
        guard vp.width > 0, vp.height > 0 else { return 1 }
        return min(Double(vp.width) / Double(model.sampler.imageWidth),
                   Double(vp.height) / Double(model.sampler.imageHeight))
    }

    /// View points per print pixel at the slab's front plane.
    private var scale: Double { magnification * fitScale }

    private func screenOffset(of point: CGPoint, in view: UIView) -> CGPoint {
        CGPoint(x: point.x - view.bounds.midX, y: point.y - view.bounds.midY)
    }

    private func clampFocus() {
        guard let model else { return }
        let vp = cameraViewportSize
        let marginX = Double(vp.width) / scale * 0.6
        let marginY = Double(vp.height) / scale * 0.6
        focusX = min(max(focusX, -marginX), Double(model.sampler.imageWidth) + marginX)
        focusY = min(max(focusY, -marginY), Double(model.sampler.imageHeight) + marginY)
    }

    private func resetView() {
        guard let model else { return }
        magnification = 1
        focusX = Double(model.sampler.imageWidth) / 2
        focusY = Double(model.sampler.imageHeight) / 2
        // Re-centre the gyro reference: whatever pose the device is
        // in now becomes neutral (the next motion sample re-captures
        // it). Reset also leaves the tilt regime, which stops motion
        // updates via pushUniforms below.
        gyroReference = nil
        pushUniforms()
        onMagnificationChange?(magnification)
    }

    func applyResetIfNeeded(_ token: Int) {
        guard token != lastResetToken else { return }
        lastResetToken = token
        resetView()
    }

    /// The view is going away: stop the display link, the motion
    /// updates, and any pending regeneration.
    func detach() {
        displayLink?.invalidate()
        displayLink = nil
        if gyroActive {
            motionManager.stopDeviceMotionUpdates()
            gyroActive = false
            gyroReference = nil
        }
        regenWorkItem?.cancel()
    }

    // MARK: Gestures

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let view else { return }
        switch gesture.state {
        case .began:
            activeGestureCount += 1
            pinchActive = true
            pinchStartMagnification = magnification
            let offset = screenOffset(of: gesture.location(in: view), in: view)
            pinchAnchorImagePoint = CGPoint(x: focusX + Double(offset.x) / scale,
                                            y: focusY + Double(offset.y) / scale)
            // The pinch takes ownership of the camera from this
            // frame (its anchor is derived from the committed
            // camera, so the transfer is seamless). The pan
            // recognizer is tracking the same touches from a
            // pre-pinch baseline: re-baseline it now and keep it
            // muted until the pinch ends (see handlePan).
            rebaselinePan(in: view)
        case .changed:
            magnification = min(max(pinchStartMagnification * Double(gesture.scale),
                                    Self.minMagnification), Self.maxMagnification)
            // Keep the image point that was under the pinch centroid
            // under the (possibly moved) centroid.
            let offset = screenOffset(of: gesture.location(in: view), in: view)
            focusX = Double(pinchAnchorImagePoint.x) - Double(offset.x) / scale
            focusY = Double(pinchAnchorImagePoint.y) - Double(offset.y) / scale
            clampFocus()
            pushUniforms()
            onMagnificationChange?(magnification)
            // No regeneration while a gesture is active: the camera
            // uniforms carry the view, and the field regenerates
            // once when the gesture settles (see .ended).
        case .ended, .cancelled, .failed:
            activeGestureCount = max(0, activeGestureCount - 1)
            pinchActive = false
            // Hand the camera back to the pan recognizer FROM the
            // committed state: if a finger is still down, its next
            // .changed must continue from exactly the frame on
            // screen, not from the pan's pre-pinch model. This
            // handler itself writes nothing to the camera - the
            // last frame under the fingers is the first frame
            // after release. (.failed is included defensively: it
            // is not a documented transition out of .began for a
            // continuous recognizer, but if it ever arrived,
            // pinchActive must not stay set and mute the pan
            // forever; rebaselinePan is camera-preserving at any
            // moment, so the cleanup is safe unconditionally.)
            rebaselinePan(in: view)
            scheduleRegen()
        default:
            break
        }
    }

    /// Reset the pan recognizer's model to the camera as currently
    /// committed: its start focus becomes the current focus and its
    /// accumulated translation is zeroed, so its next .changed
    /// continues from the rendered frame. Called at every pinch
    /// ownership transfer and for every pan event that arrives
    /// while a pinch owns the camera - in particular the .changed
    /// UIKit fires when a finger lifts mid-pinch and the pan's
    /// centroid (and therefore its translation) teleports to the
    /// remaining finger, which must be discarded, never applied.
    private func rebaselinePan(in view: UIView) {
        panStartFocus = CGPoint(x: focusX, y: focusY)
        panRecognizer?.setTranslation(.zero, in: view)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let view else { return }
        switch gesture.state {
        case .began:
            activeGestureCount += 1
            panStartFocus = CGPoint(x: focusX, y: focusY)
        case .changed:
            if pinchActive {
                // The pinch owns the camera; this event carries a
                // translation from the pan's own (stale) model -
                // including the teleport when a lifting finger
                // moves the centroid. Discard it by re-baselining
                // rather than applying it.
                rebaselinePan(in: view)
                return
            }
            let translation = gesture.translation(in: view)
            focusX = Double(panStartFocus.x) - Double(translation.x) / scale
            focusY = Double(panStartFocus.y) - Double(translation.y) / scale
            clampFocus()
            pushUniforms()
            // Settle-then-regen, as in the pinch handler.
        case .ended, .cancelled:
            // No camera write on release: the frame the finger left
            // is the frame that stays (the settle regeneration below
            // never touches focus or scale either).
            activeGestureCount = max(0, activeGestureCount - 1)
            scheduleRegen()
        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        resetView()
    }

    // MARK: Uniforms

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func pushUniforms() {
        guard let view, let model, let renderer else { return }
        let bounds = view.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let s = scale
        var uniforms = GrainUniforms()
        uniforms.focus = SIMD2(Float(focusX), Float(focusY))
        uniforms.viewSize = SIMD2(Float(bounds.width), Float(bounds.height))
        // Embedded in a view taller than the stage's viewport,
        // the projection shifts so the stage's centre - not the
        // view's own centre - is where the focus lands (see
        // viewportOffsetY in the shader). Zero whenever the view
        // IS the viewport, which includes the standalone cloud.
        uniforms.viewportOffsetY =
            Float((bounds.height - cameraViewportSize.height) / 2)
        uniforms.imageSize = SIMD2(Float(model.sampler.imageWidth), Float(model.sampler.imageHeight))
        uniforms.scale = Float(s)
        // The slab's screen depth: 30 points at fit, growing with
        // the square root of magnification (x150: ~370 pt, x3000:
        // ~1650 pt). The old formula divided the depth away as
        // magnification grew (24/(24+mag)), which cancelled
        // exactly the growth real parallax has - a fixed world
        // thickness swung by a fixed angle moves MORE on screen
        // the deeper you look. sqrt keeps the deepest dives
        // coherent (the back strata swing wide but stay in the
        // scene) while the effect still grows with depth, which
        // is the behaviour Jared asked for on 2026-12-18.
        uniforms.depthScale = Float(30.0 * sqrt(magnification) / 18.0)
        uniforms.camDist = 1200
        // Conditional depth tilt, all view-only: the eased pitch
        // (base tilt + sway) plus the smoothed gyro offsets, the
        // depth exaggeration, and the depth-cueing strength. In the
        // flat regime these are exactly the identity values
        // (0, 0, 1, 0) and the projection is the Dec 15 one.
        uniforms.tiltX = Float(currentPitch + gyroPitch)
        uniforms.tiltY = Float(currentYaw + gyroYaw)
        uniforms.zBoost = Float(1 + (Self.maxDepthBoost - 1) * easedEngagement)
        uniforms.depthCue = Float(easedEngagement)
        // Deep-zoom coverage model from the current plan (defaults
        // reproduce the pre-pass behaviour before the first plan).
        uniforms.layerAlpha = lastPlan?.layerAlpha ?? SIMD3(0.55, 0.55, 0.55)
        uniforms.latentAlpha = lastPlan?.latentAlpha ?? 0.16
        uniforms.thinFraction = lastPlan?.thinFraction ?? 1
        // Print -> grains handoff. The first build crossfaded on
        // magnification alone (grains in x5-x12, print out x9-x20),
        // but at those magnifications the viewport still holds
        // ~1e8 real grains, so the representation fraction is
        // ~0.001 and the grain layer cannot actually cover the
        // view: the print vanished from under a sparse, oversized
        // sprite stack and the enumerated region's edge showed as
        // a hard rectangle (device test, 2026-12-15). Now the
        // handoff is the product of a magnification gate (a dye
        // cloud only becomes resolvable around x10-x26) and a
        // coverage gate (the current plan's representation
        // fraction): the print stays underneath until the grains
        // demonstrably cover the view, which in dense areas is
        // around x100+ and at x3000 is total.
        let magGate = Self.smoothstep(Self.diveStart, Self.diveEnd, magnification)
        let repGate = min(1, Double(lastPlan?.representation ?? 0) / Double(Self.fullCoverageRepresentation))
        let handoff = Float(magGate * repGate)
        uniforms.grainAlpha = handoff
        uniforms.printAlpha = 1 - handoff
        renderer.uniforms = uniforms
        view.setNeedsDisplay()
        updateAnimationLink()
    }

    // MARK: Conditional tilt animation + gyro parallax

    /// Zoom-driven tilt engagement, 0 (flat) to 1 (full tilt):
    /// a smoothstep across log-magnification, so the tilt grows
    /// through the same decades the user pinches through.
    private var tiltEngagementTarget: Double {
        Self.smoothstep(log10(Self.tiltStartMagnification),
                        log10(Self.tiltFullMagnification),
                        log10(max(magnification, 1)))
    }

    /// Keep the display link alive exactly while the tilt regime is
    /// engaged or settling, and the gyro sampling exactly while the
    /// regime is engaged. Called from pushUniforms, which every
    /// camera change and every tick funnels through.
    private func updateAnimationLink() {
        let wantLink = tiltEngagementTarget > 0 || easedEngagement > 0.001
            || abs(gyroPitch) > 0.0005 || abs(gyroYaw) > 0.0005
        if wantLink, displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFramesPerSecond = 60
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastTickTime = 0
        } else if !wantLink, let link = displayLink {
            link.invalidate()
            displayLink = nil
        }

        // Gyro parallax lives only inside the regime, and never
        // under Reduce Motion. Stopping sampling does not snap the
        // view: the tick decays the smoothed offsets to zero.
        let wantGyro = tiltEngagementTarget > 0
            && !UIAccessibility.isReduceMotionEnabled && !gyroUnavailable
        if wantGyro, !gyroActive {
            startGyro()
        } else if !wantGyro, gyroActive {
            motionManager.stopDeviceMotionUpdates()
            gyroActive = false
            gyroReference = nil
        }
    }

    private func startGyro() {
        guard motionManager.isDeviceMotionAvailable else {
            gyroUnavailable = true
            return
        }
        // The reference attitude is captured from the first sample
        // after the regime engages (and after any reset): the pose
        // the user is holding when the tilt arrives is neutral.
        gyroReference = nil
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical,
                                               to: .main) { [weak self] motion, _ in
            guard let self, let attitude = motion?.attitude else { return }
            guard let relative = attitude.copy() as? CMAttitude else { return }
            guard let reference = self.gyroReference else {
                self.gyroReference = relative
                return
            }
            relative.multiply(byInverseOf: reference)
            // Window metaphor: the slab is world-fixed and the
            // phone is a window into it, so the view counter-rotates
            // against the device - pitch keeps the attitude's sign,
            // roll flips it into yaw. Gains/clamps per the constants
            // above; the tick does the smoothing.
            let gain = Self.gyroMaxOffset / Self.gyroDeviceClamp
            self.gyroRawPitch = min(max(relative.pitch, -Self.gyroDeviceClamp),
                                    Self.gyroDeviceClamp) * gain
            self.gyroRawYaw = -min(max(relative.roll, -Self.gyroDeviceClamp),
                                   Self.gyroDeviceClamp) * gain
        }
        gyroActive = true
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTickTime > 0 ? min(now - lastTickTime, 0.1) : 1.0 / 30.0
        lastTickTime = now

        // Ease the engagement toward its zoom-driven target (~0.3 s
        // time constant): crossing the engagement band in either
        // direction is a glide, never a snap.
        let k = 1 - exp(-dt / 0.3)
        easedEngagement += (tiltEngagementTarget - easedEngagement) * k
        if abs(tiltEngagementTarget - easedEngagement) < 0.0005 {
            easedEngagement = tiltEngagementTarget
        }

        // Micro-sway while tilted (frozen under Reduce Motion: the
        // phase simply stops advancing).
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if easedEngagement > 0, !reduceMotion {
            swayPhase += dt
            swayPhaseYaw += dt * 0.83
        }
        let sway = reduceMotion ? 0
            : sin(swayPhase * 2 * Double.pi / Self.swayPeriod)
                * Self.swayAmplitude * easedEngagement
        currentPitch = easedEngagement * Self.maxTiltPitch + sway
        let swayYaw = reduceMotion ? 0
            : sin(swayPhaseYaw * 2 * Double.pi / Self.swayPeriod + 1.7)
                * Self.swayYawAmplitude * easedEngagement
        currentYaw = easedEngagement * Self.maxBaseYaw + swayYaw

        // Gyro offsets, low-passed at ~150 ms so the slab feels
        // weighted rather than jittery; they decay to zero once
        // sampling stops, so leaving the regime settles flat.
        let gk = 1 - exp(-dt / 0.15)
        gyroPitch += ((gyroActive ? gyroRawPitch : 0) - gyroPitch) * gk
        gyroYaw += ((gyroActive ? gyroRawYaw : 0) - gyroYaw) * gk
        if !gyroActive, abs(gyroPitch) < 0.0005 { gyroPitch = 0 }
        if !gyroActive, abs(gyroYaw) < 0.0005 { gyroYaw = 0 }

        pushUniforms()
    }

    // MARK: Region regeneration

    /// The visible region in print pixels, inflated by 55% so small
    /// pans don't immediately run off the generated edge. The rect
    /// is the front-plane footprint; in the tilted regime the slab's
    /// back plane projects a little wider, and the margin absorbs
    /// that shift (a few print pixels at engagement zooms) with
    /// room to spare. The margin is also the region-edge FEATHER:
    /// the vertex shader fades grains out across the outer 20% of
    /// the region (a smootherstep), which at this margin is
    /// essentially the whole margin band — the fade reaches full
    /// strength right about where the screen edge sits, so the
    /// transition between "grains generated" and "not yet" happens
    /// off-screen or as a long shallow gradient, never as the hard
    /// rectangle the 15%-of-35% feather produced (device test,
    /// 2026-12-16). The cost is a ~1.3x larger region at the same
    /// budget — the representation fraction absorbs it, and the
    /// print stays underneath until coverage is real.
    private func visibleImageRect() -> CGRect {
        let vp = cameraViewportSize
        guard vp.width > 0, vp.height > 0 else { return .zero }
        let s = scale
        let width = Double(vp.width) / s
        let height = Double(vp.height) / s
        let rect = CGRect(x: focusX - width / 2, y: focusY - height / 2,
                          width: width, height: height)
        // The margin also covers the tilted slab: at full
        // engagement the back plane's footprint shifts by a good
        // fraction of the view, so the region grows with the
        // engagement target (a function of magnification only -
        // stable during a dwell, so it cannot churn regens).
        let margin = 0.55 + 0.75 * tiltEngagementTarget
        return rect.insetBy(dx: -rect.width * margin, dy: -rect.height * margin)
    }

    private func scheduleRegen() {
        regenWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.regenerateIfNeeded() }
        regenWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: item)
    }

    /// Per-layer mean grains per print pixel over a coarse grid —
    /// developed and latent separately. The sums are what the
    /// representation fraction is budgeted from; the per-layer
    /// split feeds the coverage model in makePlan.
    private func estimateLayerMeans(rect: CGRect, model: GrainCloudModel)
        -> (developed: SIMD3<Double>, latent: SIMD3<Double>) {
        let steps = 12
        var developed = SIMD3<Double>(repeating: 0)
        var latent = SIMD3<Double>(repeating: 0)
        var samples = 0
        for i in 0..<steps {
            for j in 0..<steps {
                let fx = rect.minX + rect.width * (CGFloat(i) + 0.5) / CGFloat(steps)
                let fy = rect.minY + rect.height * (CGFloat(j) + 0.5) / CGFloat(steps)
                let density = model.sampler.densities(x: Int(fx), y: Int(fy))
                for layer in 0..<3 {
                    let params = model.stock.layers[layer]
                    let n = Double(params.crystalsPerPixel)
                    let f = Double(GrainField.activationFraction(
                        density: density[layer], layer: params))
                    developed[layer] += n * f
                    latent[layer] += (n - n * f) * Double(Self.latentFraction)
                }
                samples += 1
            }
        }
        guard samples > 0 else { return (developed, latent) }
        return (developed / Double(samples), latent / Double(samples))
    }

    private func makePlan(rect: CGRect, model: GrainCloudModel) -> RegenPlan {
        let means = estimateLayerMeans(rect: rect, model: model)
        let mean = means.developed.x + means.developed.y + means.developed.z
            + means.latent.x + means.latent.y + means.latent.z
        let area = Double(rect.width * rect.height)
        // Aim at targetInstances rather than the hard cap (see the
        // constant): as zoom deepens the region shrinks with the
        // view, so an over-populated region thins by the seeded
        // representation fraction - deterministic, the same grains
        // on every regen - and the on-screen count holds near the
        // target until the region's true population falls below it,
        // deep in the dive, where every grain is real anyway.
        var representation = 1.0
        if area * mean > Self.targetInstances {
            representation = Self.targetInstances / max(area * mean, 1)
        }
        representation = max(representation, 0.0005)
        var pixelStride = 1
        while area / Double(pixelStride * pixelStride) > Self.maxSampledPixels, pixelStride < 64 {
            pixelStride *= 2
        }
        let tier = representation >= 1 ? 2 : (representation >= 0.25 ? 1 : 0)

        // Coverage model (deep-zoom pass, 2026-12-16). A screen
        // point is covered by every sprite whose centre lies within
        // one sprite radius of the image point under it, so the
        // expected overlaps per point are an IMAGE-space quantity -
        // per-layer grain density x mean sprite area - independent
        // of magnification. With the old fixed alpha 0.55 and
        // ~10^3 overlaps at deep zoom, each layer's stack composited
        // to opaque and the painter order (yellow drawn last) made
        // the whole view yellow. Now:
        //   * a stable-hash thinning in the vertex shader keeps the
        //     DRAWN overlaps near targetDrawnOverlaps at any zoom,
        //     which bounds the fragment cost and keeps individual
        //     particles individually visible;
        //   * each layer's per-sprite alpha is solved from its
        //     drawn overlap count so the layer's stack reaches a
        //     target coverage, with the targets compensated for
        //     painter order (cyan drawn first needs the highest
        //     coverage for an equal final contribution).
        // Sprite areas use the enumeration's own sizes: developed
        // grains are the field's (calibrated) cloud diameters,
        // latent grains the bare-crystal size — both x the same
        // sizeCompensation, jitter 0.8-1.2 with E[j^2] ~ 1.013.
        let sizeCompensation = representation < 1 ? min(1 / sqrt(representation), 1.75) : 1
        var overlaps = SIMD3<Double>(repeating: 0)
        for layer in 0..<3 {
            let params = model.stock.layers[layer]
            let devSize = Double(model.field.cloudDiameter[layer]) * sizeCompensation
            let latSize = Double(params.crystalSize) * 0.9 * sizeCompensation
            let devArea = 0.7854 * devSize * devSize * 1.013
            let latArea = 0.7854 * latSize * latSize * 1.013
            overlaps[layer] = (means.developed[layer] * devArea
                               + means.latent[layer] * latArea) * representation
        }
        let totalOverlaps = overlaps.x + overlaps.y + overlaps.z
        let thin = totalOverlaps > 0 ? min(1, Self.targetDrawnOverlaps / totalOverlaps) : 1
        let drawn = overlaps * thin
        let drawnTotal = totalOverlaps * thin

        /// Per-sprite alpha for a stack of n overlapping sprites to
        /// reach the given total coverage: 1 - (1-a)^n = coverage.
        func spriteAlpha(coverage: Double, overlaps n: Double) -> Float {
            guard n > 0.001 else { return 0.5 }
            let a = n >= 1 ? 1 - pow(1 - coverage, 1 / n)
                           : coverage / max(n, 0.05)
            return Float(min(max(a, 0.02), 0.85))
        }
        let layerAlpha: SIMD3<Float>
        if model.stock.monochrome {
            // One silver stack, however many layers carry it.
            let a = spriteAlpha(coverage: 0.85, overlaps: drawnTotal)
            layerAlpha = SIMD3(a, a, a)
        } else {
            // Equal final contributions (0.28 each) from the three
            // dye layers. Yellow (layer 0) is drawn last, so its
            // coverage IS its contribution; magenta must cover 0.28
            // of what yellow leaves; cyan 0.28 of what both leave.
            let e = 0.28
            let covYellow = e
            let covMagenta = e / (1 - covYellow)
            let covCyan = e / ((1 - covYellow) * (1 - covMagenta))
            layerAlpha = SIMD3(
                spriteAlpha(coverage: covYellow, overlaps: drawn.x),
                spriteAlpha(coverage: covMagenta, overlaps: drawn.y),
                spriteAlpha(coverage: covCyan, overlaps: drawn.z))
        }
        // Latent grains stay faint as a population, not just per
        // sprite: their alpha also deflates with the drawn overlap
        // count so a shadow region can't stack them into a sheet.
        let latentAlpha: Float = drawnTotal >= 1
            ? Float(min(0.16, max(0.03, 0.5 / drawnTotal)))
            : 0.16
        return RegenPlan(rect: rect, representation: Float(representation),
                         pixelStride: pixelStride, tier: tier,
                         layerAlpha: layerAlpha, latentAlpha: latentAlpha,
                         thinFraction: Float(thin))
    }

    private func regenerateIfNeeded() {
        guard let model, magnification >= Self.diveStart else { return }
        // Settle-then-regen: a debounced item can still land while
        // a follow-up gesture is already tracking (pinch ends, pan
        // begins inside the debounce window). Defer to its end.
        guard activeGestureCount == 0 else { scheduleRegen(); return }
        let plan = makePlan(rect: visibleImageRect(), model: model)

        if let last = lastPlan {
            // Skip when the new region is mostly the region we already
            // have, at the same stride and fidelity tier.
            let intersection = plan.rect.intersection(last.rect)
            let unionArea = plan.rect.width * plan.rect.height
                + last.rect.width * last.rect.height
                - intersection.width * intersection.height
            let iou = unionArea > 0 ? (intersection.width * intersection.height) / unionArea : 0
            if iou > 0.7, plan.pixelStride == last.pixelStride, plan.tier == last.tier {
                return
            }
        }

        generation += 1
        let gen = generation
        let field = model.field
        let sampler = model.sampler
        let stock = model.stock
        // Monochrome grains are tinted with the print's own colour
        // at enumeration time; colour stocks pass nil (pure dyes).
        let tintSampler = stock.monochrome ? sampler.colorSampler : nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = field.enumerate(
                region: plan.rect,
                imageWidth: sampler.imageWidth,
                imageHeight: sampler.imageHeight,
                pixelStride: plan.pixelStride,
                representation: plan.representation,
                latentFraction: Self.latentFraction,
                density: sampler.densitySampler,
                colorSampler: tintSampler,
                maxGrains: GrainRenderer.instanceCap)
            let instances = Self.makeInstances(from: result.grains, monochrome: stock.monochrome)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Install-if-newer, NOT install-only-if-latest: the
                // old guard (gen == generation) threw away every
                // enumeration that finished after the next gesture
                // had settled a fresher one. Enumerations at
                // hand-off magnifications take a second or more, so
                // during an active dive the completions were
                // discarded in cascade and the viewer rode a stale
                // wide-view plan - its low representation kept the
                // print up and the grain layer effectively absent
                // through whole plateaus at x341-x1100 (device
                // test, 2026-12-16). A completed plan that is newer
                // than the one on screen is always an improvement;
                // the fresher in-flight plan still replaces it when
                // it lands, because its generation is higher.
                guard gen > self.installedGeneration else { return }
                self.installedGeneration = gen
                self.renderer?.uploadGrains(instances, region: plan.rect)
                self.lastPlan = plan
                // The new plan's representation feeds the handoff
                // gates, so refresh the uniforms (this also requests
                // the redraw).
                self.pushUniforms()
            }
        }
    }

    /// Convert field grains to GPU instances: painter-sorted far to
    /// near (base layer first) because blending is order-dependent and
    /// there is no depth buffer in v1, and coloured by dye. The
    /// instance alpha slot carries 1: the real per-sprite alpha is
    /// computed in the vertex shader from `meta` (layer, developed)
    /// and the plan's coverage uniforms (layerAlpha / latentAlpha),
    /// because the right alpha depends on how many sprites overlap
    /// each point, which only the plan knows.
    private static func makeInstances(from grains: [FilmGrain], monochrome: Bool) -> [GrainInstanceData] {
        grains.sorted { $0.z > $1.z }.map { grain in
            GrainInstanceData(
                posSize: SIMD4(grain.x, grain.y, grain.z, grain.size),
                color: dyeColor(grain: grain, monochrome: monochrome),
                meta: SIMD4(Float(grain.layer), grain.developed ? 1 : 0,
                            instanceHash(grain), 0))
        }
    }

    /// Stable per-grain hash in [0, 1). The field is deterministic -
    /// the same grain has the same position, depth, size and layer
    /// on every regeneration - so the vertex shader's draw thinning
    /// (thinFraction) keeps a stable subset of grains with no
    /// shimmer or swimming between regens or across zooms.
    private static func instanceHash(_ grain: FilmGrain) -> Float {
        var h = grain.x.bitPattern
            ^ (grain.y.bitPattern &* 0x9E3779B1)
            ^ (grain.z.bitPattern &* 0x85EBCA77)
            ^ (UInt32(grain.layer) &* 0x27D4EB2F)
            ^ (grain.developed ? 0x165667B1 : 0x0B5297A7)
        h ^= h >> 15
        h &*= 0x2C1B3C6D
        h ^= h >> 12
        h &*= 0x297A2D39
        h ^= h >> 15
        return Float(h >> 8) * (1.0 / 16777216.0)
    }

    private static func dyeColor(grain: FilmGrain, monochrome: Bool) -> SIMD4<Float> {
        let layer = grain.layer
        if !grain.developed {
            // Latent crystal: pale blue-grey, barely there. (Alpha
            // is shader-side now; the fourth component is unused.)
            // Unexposed halide has no image colour to inherit, on
            // any stock — this one stays neutral on purpose.
            return SIMD4(0.45, 0.50, 0.62, 1)
        }
        let rgb: SIMD3<Float>
        if monochrome {
            // Colour from truth: a mono print has ONE absorber, so
            // the print's local colour IS the silver's colour —
            // the grain carries the tint sampled from the print at
            // its own position during enumeration. A sepia print
            // (Umber, or a warm-cast Carbon) grows warm grains; the
            // old fixed neutral silver (0.78, 0.78, 0.82) rendered
            // every mono shot's emulsion blue-grey whatever the
            // print looked like (device test, 2026-12-16). With
            // the coverage model solving the stack to ~0.85, the
            // deep-zoom composite lands near the print's own local
            // colour — continuous with the print at the hand-off.
            rgb = grain.tint
        } else {
            // Colour stocks keep the pure dye hues: the print's
            // local colour must EMERGE from the three stacks'
            // overlap, exactly as it does in the print. Tinting a
            // dye by the composite colour would double-apply the
            // other two layers' absorption. (Documented asymmetry:
            // mono has no other layers, so there is nothing to
            // double-apply.)
            switch layer {
            case 0: rgb = SIMD3(0.98, 0.82, 0.10)  // yellow dye
            case 1: rgb = SIMD3(0.92, 0.16, 0.55)  // magenta dye
            default: rgb = SIMD3(0.08, 0.62, 0.92) // cyan dye
            }
        }
        // Deeper layers sit further from the light: dim them slightly.
        let dimmed = rgb * (1 - Float(0.14) * Float(layer))
        return SIMD4(dimmed.x, dimmed.y, dimmed.z, 1)
    }
}

// MARK: - Renderer

/// Must match the Metal struct in grainShaderSource field for field.
private struct GrainUniforms {
    var focus: SIMD2<Float> = .zero      // image point at screen centre (print px)
    var viewSize: SIMD2<Float> = .zero   // view size in points
    var imageSize: SIMD2<Float> = .zero  // print size in pixels
    var scale: Float = 1                 // points per print pixel (front plane)
    var depthScale: Float = 1            // points per depth unit (compressed)
    var camDist: Float = 1200            // camera distance in points
    var grainAlpha: Float = 0
    var printAlpha: Float = 1
    var tiltX: Float = 0                 // pitch about the horizontal axis, rad (0 = flat)
    var tiltY: Float = 0                 // yaw, rad
    var zBoost: Float = 1                // layer-separation exaggeration (1 = physical)
    var depthCue: Float = 0              // 0..1: far layer renders softer/fainter
    var regionOrigin: SIMD2<Float> = .zero // enumerated region, print px
    var regionSize: SIMD2<Float> = .zero
    // Deep-zoom coverage model (appended at the end; the Metal
    // struct matches field for field): per-sprite alpha for layers
    // 0, 1, 2, the latent grains' alpha, and the stable-hash draw
    // thinning fraction, all from the current plan.
    var layerAlpha: SIMD3<Float> = SIMD3(0.55, 0.55, 0.55)
    var latentAlpha: Float = 0.16
    var thinFraction: Float = 1
    // Embedded mode only: the stage viewport's centre offset
    // inside a taller view, in points (0 = the view IS the
    // viewport). Appended at the end; the Metal struct matches.
    var viewportOffsetY: Float = 0
}

/// Must match the Metal struct in grainShaderSource field for field.
private struct GrainInstanceData {
    var posSize: SIMD4<Float> // x, y (print px), z (depth units), size (print px)
    var color: SIMD4<Float>   // rgb (alpha computed in the vertex shader)
    var meta: SIMD4<Float>    // layer, developed (1/0), stable hash, reserved
}

private final class GrainRenderer: NSObject, MTKViewDelegate {

    /// Live-instance budget. 250k sprites x 48 bytes = 12 MB of buffer.
    static let instanceCap = 250_000

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private var grainPipeline: MTLRenderPipelineState?
    private var printPipeline: MTLRenderPipelineState?
    private var printTexture: MTLTexture?
    private var instanceBuffer: MTLBuffer?
    private var instanceCount = 0
    /// The region the current instances were enumerated for; the
    /// grain vertex shader fades sprites out near its edge.
    private var regionRect: CGRect = .zero
    private var failed = false
    /// Frame backpressure: at most one command buffer in flight.
    /// The view draws on demand, but the tilt regime's display link
    /// requests 30 draws/s and gestures request more; when the GPU
    /// is behind (deep zoom), queuing every request just buries it
    /// deeper and the app stops answering touches. A draw that
    /// finds a frame still in flight is simply dropped - the next
    /// request redraws with fresher uniforms anyway.
    private let frameSemaphore = DispatchSemaphore(value: 1)

    var uniforms = GrainUniforms()
    var onResize: (() -> Void)?

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = queue
        super.init()

        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid // painter-sorted; no depth buffer in v1
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = self

        do {
            let library = try device.makeLibrary(source: grainShaderSource, options: nil)
            grainPipeline = try Self.makePipeline(device: device, vertex: "grainVertex", fragment: "grainFragment",
                                                  library: library, pixelFormat: view.colorPixelFormat)
            printPipeline = try Self.makePipeline(device: device, vertex: "printVertex", fragment: "printFragment",
                                                  library: library, pixelFormat: view.colorPixelFormat)
        } catch {
            failed = true
            AppLogger.shared.log(.info, "GrainCloud", "Shader setup failed: \(error.localizedDescription)")
        }
        instanceBuffer = device.makeBuffer(
            length: Self.instanceCap * MemoryLayout<GrainInstanceData>.stride,
            options: .storageModeShared)
        if instanceBuffer == nil { failed = true }
    }

    private static func makePipeline(device: MTLDevice, vertex: String, fragment: String,
                                     library: MTLLibrary,
                                     pixelFormat: MTLPixelFormat) throws -> MTLRenderPipelineState {
        guard let vertexFunction = library.makeFunction(name: vertex),
              let fragmentFunction = library.makeFunction(name: fragment) else {
            throw NSError(domain: "GrainCloud", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Missing shader function \(vertex)/\(fragment)"])
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        guard let attachment = descriptor.colorAttachments[0] else {
            throw NSError(domain: "GrainCloud", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "No color attachment on pipeline descriptor"])
        }
        attachment.pixelFormat = pixelFormat
        // Normal alpha blending; grains are painter-sorted at
        // regeneration time, so draw order does the depth work.
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Upload the print texture from the sampler's decoded bytes — the
    /// same buffer the densities come from, so the flat print and the
    /// grain field share one layout by construction.
    func installPrintTexture(sampler: PrintDensitySampler) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: sampler.imageWidth, height: sampler.imageHeight,
            mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            failed = true
            return
        }
        sampler.rgbaData.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, sampler.imageWidth, sampler.imageHeight),
                                mipmapLevel: 0, withBytes: base,
                                bytesPerRow: sampler.bytesPerRow)
            }
        }
        printTexture = texture
    }

    func uploadGrains(_ instances: [GrainInstanceData], region: CGRect) {
        guard let instanceBuffer else { return }
        let count = min(instances.count, Self.instanceCap)
        if count > 0 {
            instances.withUnsafeBufferPointer { pointer in
                if let base = pointer.baseAddress {
                    instanceBuffer.contents().copyMemory(
                        from: UnsafeRawPointer(base),
                        byteCount: count * MemoryLayout<GrainInstanceData>.stride)
                }
            }
        }
        instanceCount = count
        regionRect = region
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        onResize?()
    }

    func draw(in view: MTKView) {
        guard !failed,
              let passDescriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        // Drop this draw if the previous frame is still on the GPU
        // (see frameSemaphore). The completion handler always runs,
        // so committing even an empty buffer below is safe.
        guard frameSemaphore.wait(timeout: .now()) == .success else { return }
        commandBuffer.addCompletedHandler { [frameSemaphore] _ in
            frameSemaphore.signal()
        }
        passDescriptor.colorAttachments[0].clearColor =
            MTLClearColor(red: 0.015, green: 0.015, blue: 0.02, alpha: 1)
        guard let drawable = view.currentDrawable,
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            commandBuffer.commit()
            return
        }

        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: Double(view.drawableSize.width),
                                        height: Double(view.drawableSize.height),
                                        znear: 0, zfar: 1))
        var u = uniforms
        u.regionOrigin = SIMD2(Float(regionRect.minX), Float(regionRect.minY))
        u.regionSize = SIMD2(Float(regionRect.width), Float(regionRect.height))
        let uniformsLength = MemoryLayout<GrainUniforms>.stride

        if u.printAlpha > 0.003, let printTexture, let printPipeline {
            encoder.setRenderPipelineState(printPipeline)
            encoder.setVertexBytes(&u, length: uniformsLength, index: 1)
            encoder.setFragmentTexture(printTexture, index: 0)
            encoder.setFragmentBytes(&u, length: uniformsLength, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        if u.grainAlpha > 0.003, instanceCount > 0, let instanceBuffer, let grainPipeline {
            encoder.setRenderPipelineState(grainPipeline)
            encoder.setVertexBuffer(instanceBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: uniformsLength, index: 1)
            encoder.setFragmentBytes(&u, length: uniformsLength, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0,
                                   vertexCount: 4, instanceCount: instanceCount)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

// MARK: - Shaders

/// Compiled at runtime: the project's other .metal files are bundled
/// through the asset catalog / build rules, and a loose second library
/// would need project surgery. These shaders are small and stable, so
/// a source string keeps the feature self-contained.
private let grainShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct GrainUniforms {
    float2 focus;
    float2 viewSize;
    float2 imageSize;
    float scale;
    float depthScale;
    float camDist;
    float grainAlpha;
    float printAlpha;
    float tiltX;
    float tiltY;
    float zBoost;
    float depthCue;
    float2 regionOrigin;
    float2 regionSize;
    float3 layerAlpha;
    float latentAlpha;
    float thinFraction;
    float viewportOffsetY;
};

struct GrainInstance {
    float4 posSize;
    float4 color;
    float4 meta;
};

static float4x4 perspectiveMatrix(float fovY, float aspect, float nearZ, float farZ) {
    float ys = 1.0 / tan(fovY * 0.5);
    float xs = ys / aspect;
    float zs = farZ / (nearZ - farZ);
    return float4x4(float4(xs, 0, 0, 0), float4(0, ys, 0, 0),
                    float4(0, 0, zs, -1), float4(0, 0, nearZ * zs, 0));
}

// Shared camera: image point -> world (points, y up, focus at origin,
// slab receding into -z) -> camera at camDist -> perspective. The fov
// is chosen so that at z = 0 the frustum is exactly the view size,
// i.e. `scale` is points-per-pixel on the front plane by
// construction.
//
// Conditional depth tilt: two view-only transforms, both exactly the
// identity in the flat regime (tiltX = tiltY = 0, zBoost = 1), so
// the flat projection is unchanged there.
//   * Depth exaggeration: the strata spread apart by zBoost while
//     the within-stratum jitter grows by less (mix factor 0.4), so
//     at depth the three layers read as layers, not one cloud. The
//     6.0 stratum thickness must match GrainField.stratumThickness,
//     and z = 0 (the print plane) stays anchored at 0.
//   * Pitch about the horizontal axis through the slab's centre
//     depth (positive = top edge away), then a small yaw.
static float4 projectPoint(float3 imagePoint, constant GrainUniforms &u) {
    float z = imagePoint.z;
    float stratum = floor(clamp(z, 0.0, 17.999) / 6.0);
    float jitterScale = mix(1.0, u.zBoost, 0.4);
    float boostedZ = stratum * 6.0 * u.zBoost
                   + (z - stratum * 6.0) * jitterScale;
    float3 view = float3((imagePoint.x - u.focus.x) * u.scale,
                         -(imagePoint.y - u.focus.y) * u.scale,
                         -boostedZ * u.depthScale);
    // The rotation pivot is the print surface itself (z = 0):
    // the camera is anchored to the surface it is looking at,
    // so the focus never drifts when the slab tilts - the
    // strata swing around the surface point under the camera.
    // (The first build pivoted at the slab's centre depth,
    // which was fine at 11 degrees over a thin slab; with the
    // amplified slab it would have walked the framed content
    // hundreds of points as the tilt engaged.)
    float pivotZ = 0.0;
    view.z -= pivotZ;
    float cp = cos(u.tiltX), sp = sin(u.tiltX);
    view = float3(view.x,
                  view.y * cp + view.z * sp,
                  -view.y * sp + view.z * cp);
    float cy = cos(u.tiltY), sy = sin(u.tiltY);
    view = float3(view.x * cy + view.z * sy,
                  view.y,
                  -view.x * sy + view.z * cy);
    view.z += pivotZ;
    // Embedded viewport offset: applied in camera space, after
    // the tilt rotations, so the whole scene shifts by exactly
    // this many points at the front plane - the stage's centre
    // stays the screen centre of the framing even though the
    // view's own centre sits lower. Zero in the standalone
    // cloud and whenever the view is the stage's viewport.
    view.y += u.viewportOffsetY;
    view.z -= u.camDist;
    float fovY = 2.0 * atan((u.viewSize.y * 0.5) / u.camDist);
    float4x4 proj = perspectiveMatrix(fovY, u.viewSize.x / max(u.viewSize.y, 1.0),
                                      u.camDist * 0.05, u.camDist * 8.0);
    return proj * float4(view, 1.0);
}

// Small stable 2D hash for the shaders' procedural detail
// (the inputs are small integer cell coordinates or seed-derived
// values, so precision is ample on device floats).
static float grainHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

// Per-grain sprite shape, derived from the instance's stable
// hash (meta.z) in the vertex shader and passed to the fragment
// shader as varyings - the instance layout is untouched, and a
// grain keeps its shape across frames and regenerations because
// its hash does. Real developed grains and dye clouds are
// irregular rounded blobs, never discs and never squares: the
// silhouette is an ellipse (aspect = minor/major) whose rim is
// eroded by two harmonics, at a jittered radius.
struct GrainShape {
    float aspect;  // minor / major axis ratio, 0.55..1
    float rot;     // silhouette rotation, radians
    float e2;      // rim erosion amplitude, 2-lobed, 0..0.14
    float e3;      // rim erosion amplitude, 3-lobed, 0..0.10
    float ph2;     // rim erosion phases, radians
    float ph3;
    float rj;      // silhouette radius jitter, 0.85..1
};

static float shapeHash(float seed, float salt) {
    return grainHash(float2(seed * 613.7 + salt * 271.9,
                            seed * 389.3 - salt * 149.1));
}

static GrainShape grainShape(float seed) {
    float h1 = shapeHash(seed, 1.0);
    float h2 = shapeHash(seed, 2.0);
    float h3 = shapeHash(seed, 3.0);
    float h4 = shapeHash(seed, 4.0);
    GrainShape s;
    s.aspect = mix(0.55, 1.0, h1);
    s.rot = fract(h1 * 7.31) * 6.2831853;
    s.e2 = 0.14 * h2;
    s.ph2 = fract(h2 * 5.77) * 6.2831853;
    s.e3 = 0.10 * h3;
    s.ph3 = fract(h3 * 9.13) * 6.2831853;
    s.rj = mix(0.85, 1.0, h4);
    return s;
}

struct GrainVertexOut {
    float4 position [[position]];
    float4 color;
    float2 local;
    // The fragment's own position in image space (grain centre +
    // billboard offset, un-projected): the clipping mask tests it
    // against the image rect, and `soften` carries the depth cue.
    float2 imagePos;
    float soften;
    // The instance's stable hash: interior-noise offset in the
    // fragment shader (and the thinning key in the vertex shader).
    float seed;
    // The sprite's screen diameter as a fraction of the view
    // height: the fragment shader flattens its interior
    // modulation as this passes ~1 (a screen-sized sprite's
    // detail otherwise grows into visible structure of its own).
    float sizeRatio;
    // The grain's shape (see GrainShape): aspect, rotation,
    // erosion amplitudes in shape1; erosion phases and radius
    // jitter in shape2. Constant across the sprite.
    float4 shape1;
    float3 shape2;
};

// A collapsed instance: clipped away, no fragments, no cost beyond
// the vertex itself. Used by the draw thinning and the frustum
// cull in grainVertex.
static GrainVertexOut collapsedGrain() {
    GrainVertexOut out;
    out.position = float4(0.0, 0.0, 2.0, 1.0);
    out.color = float4(0.0);
    out.local = float2(0.0);
    out.imagePos = float2(0.0);
    out.soften = 0.0;
    out.seed = 0.0;
    out.sizeRatio = 0.0;
    out.shape1 = float4(0.0);
    out.shape2 = float3(0.0);
    return out;
}

vertex GrainVertexOut grainVertex(uint vid [[vertex_id]],
                                  uint iid [[instance_id]],
                                  const device GrainInstance *instances [[buffer(0)]],
                                  constant GrainUniforms &u [[buffer(1)]]) {
    GrainInstance g = instances[iid];
    // Draw thinning (deep-zoom pass): the plan's thinFraction
    // keeps the expected number of sprites covering any screen
    // point near a constant at any magnification. The key is the
    // instance's stable hash, so the kept subset is the same on
    // every frame and every regeneration - no shimmer. Collapsed
    // instances cost one vertex and no fragments.
    if (g.meta.z > u.thinFraction) {
        return collapsedGrain();
    }
    float2 corner = float2(((vid & 1u) != 0u) ? 1.0 : -1.0,
                           ((vid & 2u) != 0u) ? 1.0 : -1.0);
    GrainVertexOut out;
    out.position = projectPoint(g.posSize.xyz, u);
    // Billboard: the offset is applied in clip space at the front
    // plane's size - at the front plane 1 image pixel == `scale`
    // points, and the sprite is a front-plane-sized disc. The radius
    // is the grain's physical size (print pixels) x the current
    // scale, nothing else: magnification enters exactly once, here.
    // (The first build also multiplied sizes by up to 8x inside the
    // enumeration's coverage compensation, which is what produced
    // screen-filling blobs at x8; that compensation is now capped
    // at 1.75x in GrainField.) The 8192 clamp is only a sanity bound
    // for pathological inputs - at x3000 a single dye cloud
    // legitimately spans the whole screen.
    float radiusPoints = min(g.posSize.w * u.scale * 0.5, 8192.0)
        * (u.camDist / max(out.position.w, 1.0));
    // (The camDist/w factor is true perspective size: a grain
    // deeper in the slab is farther from the camera and draws
    // smaller - at the front plane w == camDist and the factor
    // is exactly 1, so front grains are unchanged. Billboards
    // were front-plane-sized in v1, when the slab was too thin
    // for the difference to read; at the amplified depth it is
    // half the depth cue.)
    // Frustum culling: a sprite whose disc cannot reach the
    // viewport is collapsed before it can cost fragments. The
    // instance buffer holds the visible region plus a 55% margin,
    // so a large share of any draw is off-screen without this.
    if (out.position.w <= 0.0) {
        return collapsedGrain();
    }
    float2 ndc = out.position.xy / out.position.w;
    float2 radiusNdc = radiusPoints / (u.viewSize * 0.5);
    if (any(abs(ndc) > 1.0 + radiusNdc)) {
        return collapsedGrain();
    }
    float2 ndcOffset = corner * radiusPoints / (u.viewSize * 0.5);
    out.position.xy += ndcOffset * out.position.w;
    // Fade grains out near the enumerated region's edge so the
    // boundary between "grains generated" and "not yet" is never
    // a hard line in the viewport. The fade is a smootherstep
    // (zero first AND second derivatives at both ends — the least
    // visible ramp there is) across the outer 20% of the region;
    // with the region inflated 55% beyond the viewport, that band
    // is essentially the whole margin, so the ramp runs from the
    // region's edge to about the screen's edge. (The first build
    // used a smoothstep over the outer 15% of a 35%-margined
    // region: a short, steep ramp well inside the viewport, and
    // the enumerated rectangle showed through it.)
    float2 rel = (g.posSize.xy - u.regionOrigin) / max(u.regionSize, float2(1.0));
    float2 edgeDist = min(rel, 1.0 - rel);
    float edgeT = clamp(min(edgeDist.x, edgeDist.y) / 0.20, 0.0, 1.0);
    float edgeFade = edgeT * edgeT * edgeT * (edgeT * (edgeT * 6.0 - 15.0) + 10.0);
    // Depth cueing for the tilted regime: the far side of the slab
    // renders fainter and softer, which sells the layer separation
    // and hides the far layer's density. depthCue is 0 when flat,
    // so the flat regime renders exactly as before. zn runs over
    // the physical slab (18 units, GrainField.stratumThickness x3).
    // The alpha floor is 0.7 (was 0.45): the plan's per-layer
    // alphas are solved for equal layer contributions, and a
    // stronger cue would hand the composite back to the near
    // (yellow) layer in the tilted regime; the softening in the
    // fragment shader still carries the depth read.
    float zn = clamp(g.posSize.z / 18.0, 0.0, 1.0);
    float cue = u.depthCue * zn;
    // Per-sprite alpha from the plan's coverage model: developed
    // grains take their layer's solved alpha, latent grains the
    // latent alpha. This replaces the old fixed 0.55 in the
    // instance colour (whose fourth component is now unused).
    int layer = int(g.meta.x + 0.5);
    float baseAlpha = g.meta.y > 0.5
        ? (layer == 0 ? u.layerAlpha.x
           : (layer == 1 ? u.layerAlpha.y : u.layerAlpha.z))
        : u.latentAlpha;
    // Near fade: a sprite whose diameter grows past the screen is
    // one the camera is effectively inside; fade it so the dive
    // passes THROUGH the near stratum and the layers behind it
    // show, instead of one giant soft disc carpeting the view.
    // The fade now runs to 2.6x the view height and leaves only
    // 12%: at x800+ a screen-filling sprite carries no readable
    // structure (its interior is all the fragment shader can
    // show), and a stack of them at the old 20% floor tiled the
    // view with their facet cells (device test, 2026-12-16). A
    // lone giant sprite still reads - as the smooth cloud the
    // fragment shader now gives it (see the facet flattening
    // there) - just faintly.
    float diameter = g.posSize.w * u.scale;
    float sizeRatio = diameter / max(u.viewSize.y, 1.0);
    float nearFade = smoothstep(0.8, 2.6, sizeRatio);
    // Shape compensation: the fragment shader draws the grain as
    // an eroded ellipse inscribed in this sprite's disc (see
    // grainShape), and the ellipse's area is only a fraction of
    // the disc the plan's coverage model solved the alphas for -
    // aspect x mean-rim^2 x radius-jitter^2 of it (the rim's mean
    // is 1 - (e2 + e3)/2, as the erosion lobes average to a half).
    // Scale the sprite's alpha by the inverse fraction so the
    // composite coverage - and with it the deep-zoom landing
    // colour the truth rebuild solved for - is unchanged; thin
    // grains simply render denser, as a real dye cloud of the
    // same crystal mass spread over less area would. The clamp
    // keeps a sparse field's larger solved alphas in range.
    GrainShape shape = grainShape(g.meta.z);
    float rimMean = 1.0 - 0.5 * (shape.e2 + shape.e3);
    float shapeArea = shape.aspect * rimMean * rimMean
                    * shape.rj * shape.rj;
    float alpha = min(baseAlpha / max(shapeArea, 0.30), 1.0)
                * edgeFade * mix(1.0, 0.7, cue)
                * (1.0 - 0.88 * nearFade);
    out.color = float4(g.color.rgb, alpha);
    out.shape1 = float4(shape.aspect, shape.rot, shape.e2, shape.e3);
    out.shape2 = float3(shape.ph2, shape.ph3, shape.rj);
    out.sizeRatio = sizeRatio;
    out.soften = cue;
    out.local = corner;
    out.seed = g.meta.z;
    // The fragment's image-space position for the clipping mask:
    // the same radius the billboard was drawn with, un-scaled back
    // to print pixels, so the mask follows the sprite as drawn.
    float radiusPx = min(g.posSize.w * 0.5, 8192.0 / max(u.scale, 1e-4));
    out.imagePos = g.posSize.xy + corner * radiusPx;
    return out;
}

// Smooth value noise: bilinear interpolation of grainHash over
// the integer lattice, with the standard smoothstep weighting.
// One octave of this is the grain interior's density variation -
// cloudy patches with no hard cell boundaries anywhere (the old
// interior sampled floor()ed hash cells directly, and their
// square plateaus were the "pixels" of device test 6).
static float grainNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    float a = grainHash(i);
    float b = grainHash(i + float2(1.0, 0.0));
    float c = grainHash(i + float2(0.0, 1.0));
    float d = grainHash(i + float2(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fragment float4 grainFragment(GrainVertexOut in [[stage_in]],
                              constant GrainUniforms &u [[buffer(1)]]) {
    // Hard clipping mask: the image rect is the boundary of the
    // world - no grain renders outside it, however large its disc.
    // (Generation is also clamped to the rect in GrainField; this
    // discard is what cuts sprite discs that straddle the edge,
    // and it is in image space, so it stays glued to the print
    // plane's edge at any tilt.) The region-edge fade above is a
    // separate, softer thing and lives inside this mask.
    if (any(in.imagePos < float2(0.0)) || any(in.imagePos > u.imageSize)) {
        discard_fragment();
    }
    // Cheap outer bound first: the silhouette (an eroded ellipse,
    // below) is inscribed in the unit disc, so anything outside
    // the disc is outside the grain whatever its shape.
    float r = length(in.local);
    if (r > 1.0) {
        discard_fragment();
    }
    // Grain shape (device test 6, 2026-12-16): the sprite used to
    // be a plain disc filled with floor()ed hash cells - square
    // plateaus inside a perfect circle - and at deep zoom the
    // particles read as square pixels, not grains. Now the local
    // frame is rotated by the grain's own angle and squashed into
    // an ellipse (shape1.x = minor/major, 0.55..1); the rim is
    // then eroded by the 2- and 3-lobed harmonics of the
    // elliptical angle, computed polynomially from the unit
    // vector (cos/sin of 2t and 3t are polynomials in it - no
    // atan), with per-grain amplitudes and phases, so the outline
    // wobbles irregularly like a real crystal / dye cloud instead
    // of tracing a geometric ellipse. rr is the fragment's radius
    // in units of the eroded rim: the silhouette sits at rr == 1.
    float ca = cos(in.shape1.y), sa = sin(in.shape1.y);
    float2 rp = float2(in.local.x * ca - in.local.y * sa,
                       in.local.x * sa + in.local.y * ca);
    float2 ep = float2(rp.x, rp.y / in.shape1.x);
    float re = length(ep);
    float2 eu = ep / max(re, 1e-4);
    float c2 = eu.x * eu.x - eu.y * eu.y;
    float s2 = 2.0 * eu.x * eu.y;
    float c3 = eu.x * eu.x * eu.x - 3.0 * eu.x * eu.y * eu.y;
    float s3 = 3.0 * eu.x * eu.x * eu.y - eu.y * eu.y * eu.y;
    float w2 = 0.5 - 0.5 * (c2 * cos(in.shape2.x)
                            - s2 * sin(in.shape2.x));
    float w3 = 0.5 - 0.5 * (c3 * cos(in.shape2.y)
                            - s3 * sin(in.shape2.y));
    float rim = 1.0 - in.shape1.z * w2 - in.shape1.w * w3;
    float rr = re / (rim * in.shape2.z);
    if (rr > 1.0) {
        discard_fragment();
    }
    // Interior: one octave of smooth value noise over the
    // rotated frame (sampled pre-squash, so the cloudy patches
    // stretch with the grain) gives a soft density variation
    // with no cell boundaries - the cloudy interior of a dye
    // cloud. It lives strictly inside the silhouette (it only
    // modulates brightness and alpha under the rim falloff), and
    // it flattens as the sprite approaches screen size
    // (facetMix, carried over from the facet pass): a cloud that
    // big is a smooth cloud, and its interior should be one.
    float cloud = grainNoise(rp * 2.3
                             + float2(in.seed * 37.0, in.seed * 91.0));
    float facetMix = 1.0 - smoothstep(0.35, 1.2, in.sizeRatio);
    float detail = mix(1.0, 0.86 + 0.28 * cloud, facetMix);
    float falloff = 1.0 - smoothstep(0.5 - 0.25 * in.soften, 1.0, rr);
    float core = 0.75 + 0.25 * (1.0 - smoothstep(0.0, 1.0, rr));
    float alpha = in.color.a * falloff
                * mix(1.0, 0.84 + 0.32 * cloud, facetMix);
    return float4(in.color.rgb * core * detail, alpha * u.grainAlpha);
}

struct PrintVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex PrintVertexOut printVertex(uint vid [[vertex_id]],
                                  constant GrainUniforms &u [[buffer(1)]]) {
    float2 c01 = float2(((vid & 1u) != 0u) ? 1.0 : 0.0,
                        ((vid & 2u) != 0u) ? 1.0 : 0.0);
    float2 imagePoint = c01 * u.imageSize;
    PrintVertexOut out;
    out.position = projectPoint(float3(imagePoint, 0.0), u);
    out.uv = c01;
    return out;
}

fragment float4 printFragment(PrintVertexOut in [[stage_in]],
                              texture2d<float> tex [[texture(0)]],
                              constant GrainUniforms &u [[buffer(1)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float4 c = tex.sample(s, in.uv);
    // The texture's alpha byte is unused (the decode skipped alpha);
    // the plane's opacity is entirely the crossfade uniform.
    return float4(c.rgb, u.printAlpha);
}
"""
