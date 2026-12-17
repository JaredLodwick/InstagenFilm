//
//  FilmEngine.swift
//  Film simulation engine — Metal orchestration
//
//  Owns a Metal device, command queue and the compute pipelines from
//  FilmKernels.metal (the five pipeline stages plus the three debug
//  stage-render kernels), and "develops" one linear CVPixelBuffer
//  through a FilmStock. Modeled on the bloom post-process pattern used elsewhere in
//  the app (makeDefaultLibrary -> makeFunction -> makeComputePipelineState,
//  threadgroups derived from threadExecutionWidth), but standalone: this
//  class owns its device/queue and compiles the .metal source at runtime
//  so the module is self-contained and can be exercised from a Mac-side
//  test harness without the app target.
//
//  Dependencies: Foundation, Metal, CoreVideo. Nothing else.
//
//  Threading: an engine instance is NOT safe for concurrent develop()
//  calls (scratch textures are shared). Serialize calls externally, or
//  create one engine per concurrent job.
//

import Foundation
import Metal
import CoreVideo
#if canImport(UIKit)
import UIKit // NSDataAsset (the kernels ship as an asset-catalog data asset)
#endif

/// The lab's per-shot printer settings, measured from the developed
/// density by the auto-print stage (see FilmEngine.develop). `exposure`
/// is a single multiplier on the whole print balance; `balance` is a
/// per-print-channel (R, G, B) multiplier; `contrast` is a multiplier
/// on the stock's paper contrast (the printer's paper grade). Folded
/// into a stock via `FilmStock.applyingAutoPrint(exposure:balance:contrast:)`.
/// Print stage v3 note: the print balance multiplies the PAPER
/// EXPOSURE in the H&D print curve, so a larger `exposure` factor
/// makes a DARKER print (more light on the paper) - the opposite
/// direction from the v1/v2 power-law prints. Factors persisted
/// on shots before v3 keep their old meaning in the roll record;
/// they are never re-interpreted, only re-solved on re-develop.
public struct AutoPrintResult {
    public let exposure: Float
    public let balance: SIMD3<Float>
    /// Auto-print contrast multiplier on the stock's paperContrast,
    /// solved from the density's shadow-to-highlight spread (see
    /// measureAutoPrint). 1 when the solve abstained - including
    /// when the shot carries an explicit Lab Controls contrast
    /// override, which always wins over the lab's grade.
    public let contrast: Float
    /// The balance strength the lab actually applied (print stage
    /// v2: adaptive - full base strength for near-neutral scenes,
    /// damped toward a floor as the implied cast grows and is more
    /// likely scene content than illuminant). 0 for monochrome
    /// stocks and when the balance step abstained. Diagnostics
    /// only: the applied `balance` already contains it, and the
    /// grain cloud never needs it (it inverts with the factors,
    /// not the solve).
    public let balanceStrength: Float
    /// The stock's paper toe the print was made with (density
    /// units). Diagnostics only, for the same reason: the toe
    /// rides on the stock itself (`FilmStock.printToe`), so
    /// `FilmShot.effectiveStock` already carries it to the grain
    /// cloud's inversion.
    public let printToe: Float
    /// Luminance-eff p92 - p50 of the developed density these
    /// factors were measured from (nil when measurement failed and
    /// the identity factors are in use). A healthy negative has
    /// real spread; a near-zero value means the density that
    /// reached the printer was nearly uniform - the Dec 16 fog
    /// regression (see AUTOPRINT-NOTES.md, "Regression + fix").
    /// Tripwire only: it labels the failure, it does not fix it.
    public let densitySpread: Float?
    /// Display spread the solved print actually achieves: display
    /// value at luminance-eff p92 minus at p10, through the print
    /// curve at the final factors (print stage v2.1 - the contrast
    /// solve's objective is this number; see measureAutoPrint).
    /// 0 when density measurement failed. Diagnostics only.
    public let displaySpread: Float
    /// Which constraint capped the contrast solve, when one
    /// did: "clamp" (the [0.8, 2.0] grade range), "key" (the
    /// exposure-ceiling key cap, print stage v3), "shadow" (the
    /// p10 shadow cap pushed the grade above the spread
    /// solution) or "highlight" (the exposure guard pulled the
    /// achieved spread below target). Nil when the solve landed
    /// interior, and under a user contrast (the solve abstained).
    /// Diagnostics only.
    public let spreadCap: String?
    /// The stock's declared rendering cast the balance solve
    /// aimed at (print stage v3; `FilmStock.printCastTarget`,
    /// display space, geometric mean 1). Diagnostics only: the
    /// applied `balance` already contains the aim, and the grain
    /// cloud inverts with the factors, not the target.
    public let castTarget: SIMD3<Float>
    /// The stock's median key the solve aimed at
    /// (`FilmStock.printKey`; 0.34 for the lineup generally,
    /// 0.27 for Vesper 640T). Diagnostics only, like the cast
    /// target: the applied `exposure` already contains it.
    public let printKey: Float

    /// True when the measured density spread is implausibly small
    /// for any real scene - the signature of density being crushed
    /// toward uniform somewhere between development and printing.
    public var spreadWarning: Bool {
        guard let densitySpread else { return false }
        return densitySpread < 0.05
    }

    /// Negative-metering factor the engine applied to the scene
    /// exposure before the emulsion saw it (1 when input metering
    /// was unavailable). See the negative-metering stage in
    /// develop() and docs/film-pipeline.md bug #6.
    public let negExposureFactor: Float
    /// Distribution of the decoded linear input the engine
    /// received, measured on the CPU before any GPU stage ran
    /// (nil when the input could not be sampled).
    public let inputStatistics: InputStatistics?
    /// Distribution of the developed density eff these factors
    /// were measured from (nil when density measurement failed).
    public let densityPercentiles: DensityPercentiles?
    /// Full per-layer + luminance histograms of the developed
    /// density eff, preformatted as the `hist ...` diagnostics
    /// block (dev-data pass 2): 64 equal bins over eff in
    /// [0, 2.5], counts normalised to sum 1000, one line per
    /// layer plus luminance. Percentiles alone forced proxy
    /// distributions in the offline solver replays; the
    /// histograms make a replay exact. Nil when density
    /// measurement failed. Diagnostics only.
    public let densityHistogramBlock: String?
    /// HDR gain pass anchor: the print toe applied to the
    /// frame's luminance-eff median - the keyed reference the
    /// ratio-anchored gain in printGainMap measures highlight
    /// exposure against. 0 when density measurement failed,
    /// which disables the HDR pass for the shot (the SDR print
    /// is unaffected).
    public let hdrKeyEffToe: Float

    public init(exposure: Float, balance: SIMD3<Float>,
                contrast: Float = 1,
                balanceStrength: Float = 0,
                printToe: Float = 0,
                densitySpread: Float? = nil,
                displaySpread: Float = 0,
                spreadCap: String? = nil,
                castTarget: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
                printKey: Float = 0.34,
                negExposureFactor: Float = 1,
                inputStatistics: InputStatistics? = nil,
                densityPercentiles: DensityPercentiles? = nil,
                densityHistogramBlock: String? = nil,
                hdrKeyEffToe: Float = 0) {
        self.exposure = exposure
        self.balance = balance
        self.contrast = contrast
        self.balanceStrength = balanceStrength
        self.printToe = printToe
        self.densitySpread = densitySpread
        self.displaySpread = displaySpread
        self.spreadCap = spreadCap
        self.castTarget = castTarget
        self.printKey = printKey
        self.negExposureFactor = negExposureFactor
        self.inputStatistics = inputStatistics
        self.densityPercentiles = densityPercentiles
        self.densityHistogramBlock = densityHistogramBlock
        self.hdrKeyEffToe = hdrKeyEffToe
    }

    /// No correction: what the lab reports when measurement fails.
    public static let identity = AutoPrintResult(exposure: 1, balance: SIMD3<Float>(1, 1, 1))
}

/// The HDR master develop() emits alongside the print when the
/// caller passes an `onHDRMaster` handler: a full-frame float16
/// buffer holding the per-pixel EDR gain (1.0 = SDR, up to the
/// gain cap in the highlights), plus the sampled measurements
/// the shot's diagnostics report. `gainBuffer` is nil when HDR
/// was unavailable for the shot - `note` says why - and the SDR
/// print is complete either way: HDR failure never fails a
/// develop. The handler is called synchronously during
/// develop() and must consume or copy the buffer before
/// returning.
public struct HDRMasterResult {
    /// Full-frame kCVPixelFormatType_64RGBAHalf buffer, gain in
    /// every channel (the map is luminance-only), same size as
    /// the returned print buffer.
    public let gainBuffer: CVPixelBuffer?
    /// Sampled peak extended luminance: max over the sample grid
    /// of linear reflectance x gain (1.0 = SDR white).
    public let peakEDR: Float
    /// Fraction of sampled pixels whose extended luminance
    /// exceeds 1.0.
    public let fractionAboveSDR: Float
    /// Sampled peak gain actually applied.
    public let peakGain: Float
    /// Why HDR is unavailable, when it is. Nil on success.
    public let note: String?

    public init(gainBuffer: CVPixelBuffer?, peakEDR: Float,
                fractionAboveSDR: Float, peakGain: Float,
                note: String?) {
        self.gainBuffer = gainBuffer
        self.peakEDR = peakEDR
        self.fractionAboveSDR = fractionAboveSDR
        self.peakGain = peakGain
        self.note = note
    }
}

/// A debug stage render develop() emits alongside the print when
/// the caller passes an `onDebugRender` handler (dev-data pass 2).
/// Side renders for tuning only: development results are identical
/// whether or not they are produced. Each render is a full-frame
/// (halation mask: quarter-frame) 64RGBAHalf buffer whose values
/// are display-ready; the handler is called synchronously during
/// develop() and must consume or copy the buffer before returning.
public enum FilmDebugRenderKind: Equatable {
    /// The developed negative as film on a lightbox: inverted,
    /// orange-masked on colour stocks (negativeView kernel).
    case negative
    /// One emulsion layer's effective density as grayscale
    /// (layerView kernel). Layer order is the engine's:
    /// 0 = blue-sensitive (yellow dye), 1 = green (magenta),
    /// 2 = red (cyan).
    case layer(index: Int)
    /// The grain-free develop: expected crystal activation (no
    /// Poisson draw) printed with the shot's own auto-print
    /// factors - the print's tonality and colour with zero grain.
    case clean
    /// The halation extraction mask the negative stage consumed
    /// (halationView kernel), at its native quarter resolution.
    case halationMask
}

/// Four percentiles of one measured distribution, in the measured
/// quantity's own units (linear light for input stats, density
/// eff for density stats).
public struct FilmPercentiles {
    public let p10: Float
    public let p50: Float
    public let p92: Float
    public let p99: Float

    public init(p10: Float, p50: Float, p92: Float, p99: Float) {
        self.p10 = p10
        self.p50 = p50
        self.p92 = p92
        self.p99 = p99
    }
}

/// Distribution of the decoded linear input buffer, sampled on a
/// coarse CPU grid before development. This is the data the
/// negative-metering stage sets exposure from, and the first
/// place to look when a print's densities land somewhere strange:
/// it shows where the scene actually sat relative to the
/// emulsion's operating range.
public struct InputStatistics {
    public let red: FilmPercentiles
    public let green: FilmPercentiles
    public let blue: FilmPercentiles
    public let luminance: FilmPercentiles
    /// p92 of the largest per-layer exposure the emulsion would
    /// see before negative metering: max over layers of
    /// dot(sceneRGB, layer.sensitivity) * stock.exposureScale.
    /// This - not luminance - is what saturates crystal
    /// activation, so it is the statistic the metering factor is
    /// solved from.
    public let layerExposureP92: Float

    public init(red: FilmPercentiles, green: FilmPercentiles,
                blue: FilmPercentiles, luminance: FilmPercentiles,
                layerExposureP92: Float) {
        self.red = red
        self.green = green
        self.blue = blue
        self.luminance = luminance
        self.layerExposureP92 = layerExposureP92
    }
}

/// Distribution of the developed density (eff = density - dMin)
/// the auto-print stage measured: one percentile set per emulsion
/// layer (layer order 0, 1, 2) plus the print-channel-weighted
/// luminance eff.
public struct DensityPercentiles {
    public let layers: [FilmPercentiles]
    public let luminance: FilmPercentiles

    public init(layers: [FilmPercentiles], luminance: FilmPercentiles) {
        self.layers = layers
        self.luminance = luminance
    }
}

public final class FilmEngine {

    // MARK: Uniform blocks (must mirror FilmKernels.metal exactly)

    private struct FilmUniforms {
        var sens0 = SIMD4<Float>(repeating: 0)
        var sens1 = SIMD4<Float>(repeating: 0)
        var sens2 = SIMD4<Float>(repeating: 0)
        var hdA0 = SIMD4<Float>(repeating: 0)
        var hdA1 = SIMD4<Float>(repeating: 0)
        var hdA2 = SIMD4<Float>(repeating: 0)
        var hdB0 = SIMD4<Float>(repeating: 0)
        var hdB1 = SIMD4<Float>(repeating: 0)
        var hdB2 = SIMD4<Float>(repeating: 0)
        var dyeRadius = SIMD4<Float>(repeating: 0)
        var halation = SIMD4<Float>(repeating: 0)
        var halationTint = SIMD4<Float>(repeating: 0)
        var print = SIMD4<Float>(repeating: 0)
        var print2 = SIMD4<Float>(repeating: 0)
        var misc = SIMD4<Float>(repeating: 0)
        var tile = SIMD4<Int32>(repeating: 0)
        var seedVec = SIMD4<UInt32>(repeating: 0)
        var filmBase = SIMD4<Float>(repeating: 0)
        var debug = SIMD4<Float>(repeating: 0)
        var paper = SIMD4<Float>(repeating: 0)
        var halationWeights = SIMD4<Float>(repeating: 0)
        // HDR gain pass only (printGainMap): hdr.x = toe-applied
        // key eff, .y = ratio floor, .z = gain slope, .w = gain
        // cap; hdr2.x = halation boost, .yz = image size. Appended
        // at the END on both sides: existing offsets unchanged.
        var hdr = SIMD4<Float>(repeating: 0)
        var hdr2 = SIMD4<Float>(repeating: 0)
    }

    private struct BlurUniforms {
        var radii = SIMD4<Float>(repeating: 0)
    }

    // MARK: Metal state

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let textureCache: CVMetalTextureCache

    private let halationExtractPipeline: MTLComputePipelineState
    private let blurHPipeline: MTLComputePipelineState
    private let blurVPipeline: MTLComputePipelineState
    private let exposePipeline: MTLComputePipelineState
    private let printPipeline: MTLComputePipelineState
    /// HDR gain pass pipeline. Optional on purpose: a failure to
    /// build it must cost HDR, never the develop itself.
    private let gainPipeline: MTLComputePipelineState?
    // Debug stage renders (dev-data pass 2) - side outputs only.
    private let negativeViewPipeline: MTLComputePipelineState
    private let layerViewPipeline: MTLComputePipelineState
    private let halationViewPipeline: MTLComputePipelineState

    /// 1x1 zero texture sampled when a stock has no halation, so
    /// exposeActivate never needs a nil texture binding.
    private let dummyHalation: MTLTexture

    // Scratch textures, (re)allocated when the job size changes.
    // densityA is the dye-diffusion partner: each tile is exposed
    // into its own texture, diffused tile -> densityA -> tile.
    private var densityA: MTLTexture?
    private var halationA: MTLTexture?
    private var halationB: MTLTexture?

    private let progressQueue = DispatchQueue(label: "filmengine.progress")

    /// Rows of image per tile. Intermediates are tile-sized (plus halo),
    /// so peak memory stays bounded at full sensor resolution.
    private let tileRows = 256

    // MARK: Negative metering
    //
    // The emulsion has a narrow usable operating band, and it is
    // NOT the H&D toe-to-shoulder span (-1.2 ... -0.1 in log10 E
    // since the Part B density pass) it first looks like.
    // Crystal activation saturates long
    // before the shoulder: a crystal activates with probability
    // p = 1 - exp(-E * speed), the activated fraction f is
    // recovered from a Poisson draw over ~125 crystals per pixel,
    // and f is clamped to 0.9999 - so the recovered exposure
    // eEff = -ln(1 - f) / speed can never exceed ln(10000)/speed
    // (for 800T's speed 9: eEff <= 1.023, log10 eEff <= 0.010, no
    // matter how bright the scene). Worse, once E * speed >> 1 the
    // estimator's noise (std of f ~ sqrt(p / n)) dwarfs 1 - p, so
    // recovered exposures in that regime are mostly noise pinned
    // at the clamp - and after dye diffusion averages the noise,
    // the density is a smooth, nearly uniform field at the clamp's
    // density: fog (bug #6). The estimator only carries real
    // signal while 1 - p stays comfortably above its noise, i.e.
    // layer exposures up to roughly E ~ 0.3 for 800T.
    //
    // A camera + film chain solved this with metering: the
    // exposure was chosen so the scene landed on the film's
    // straight-line portion. The engine now does the same, per
    // shot, before the emulsion sees the scene: it measures the
    // decoded input on the CPU, finds the p92 of the largest
    // per-layer exposure, and scales the whole scene so that
    // percentile lands at the target below. The factor is a pure
    // function of the input + stock, composes multiplicatively
    // with the stock's exposureScale and the user's exposure
    // override (both already folded into the stock the engine is
    // handed), and is reported on AutoPrintResult and in the
    // shot's diagnostics.

    /// Per-layer exposure the p92 of the scene's largest layer
    /// exposure is metered to: log10(0.30) = -0.52, which sits at
    /// t = 0.62 of the stocks' H&D segment (eff ~1.2-1.3 at p92
    /// since the Part B density pass widened the mapping around
    /// this band) - high on the segment, below the activation
    /// clamp's dead zone, with the scene median (typically 3-5x
    /// lower) landing mid-curve where the estimator is quiet.
    /// The target itself is unchanged by Part B: the estimator's
    /// noise depends on E * speed and the crystal count only,
    /// never on the H&D mapping, so the density could be widened
    /// without moving the band this target defends.
    public static let negMeterTargetLayerExposure: Float = 0.30

    /// Clamp for the negative-metering factor. The low end covers
    /// the brightest plausible RAW decode (p92 layer exposure
    /// ~15); the high end lets a genuinely dark frame be metered
    /// up into the band without turning shadow noise into the
    /// whole picture.
    private static let negMeterClamp: ClosedRange<Float> = 0.02...8.0

    /// The metering factor for one input: target / p92 layer
    /// exposure, clamped. 1 when the input could not be measured.
    private static func negativeExposureFactor(for stats: InputStatistics?) -> Float {
        guard let stats, stats.layerExposureP92 > 1e-6 else { return 1 }
        let raw = negMeterTargetLayerExposure / stats.layerExposureP92
        return min(max(raw, negMeterClamp.lowerBound), negMeterClamp.upperBound)
    }

    // MARK: Diagnostics line formatting
    //
    // One formatting source for the instrumentation lines, used by
    // the engine's own log and by DevelopmentQueue when it writes
    // the lines into the shot's diagnostics record.

    private static func formatValue(_ v: Float) -> String {
        String(format: "%.3f", Double(v))
    }

    private static func formatPercentiles(_ p: FilmPercentiles) -> String {
        "(p10 \(formatValue(p.p10)), p50 \(formatValue(p.p50)), p92 \(formatValue(p.p92)), p99 \(formatValue(p.p99)))"
    }

    /// `input: lum (...) R (...) G (...) B (...) layerE p92 <v>`
    public static func inputDiagnosticsLine(_ stats: InputStatistics) -> String {
        "input: lum \(formatPercentiles(stats.luminance)) R \(formatPercentiles(stats.red)) G \(formatPercentiles(stats.green)) B \(formatPercentiles(stats.blue)) layerE p92 \(formatValue(stats.layerExposureP92))"
    }

    /// `negExposure: x<f> (p92 layerE <v> -> target <t>; p92 lum <v>)`
    public static func negExposureDiagnosticsLine(factor: Float, stats: InputStatistics) -> String {
        "negExposure: x\(formatValue(factor)) (p92 layerE \(formatValue(stats.layerExposureP92)) -> target \(formatValue(negMeterTargetLayerExposure)); p92 lum \(formatValue(stats.luminance.p92))"
    }

    /// `density eff: L0 (...) L1 (...) L2 (...) lum (...)`
    public static func densityDiagnosticsLine(_ density: DensityPercentiles) -> String {
        var parts = ["density eff:"]
        for (index, layer) in density.layers.enumerated() {
            parts.append("L\(index) \(formatPercentiles(layer))")
        }
        parts.append("lum \(formatPercentiles(density.luminance))")
        return parts.joined(separator: " ")
    }

    // MARK: Input measurement

    /// Sample the decoded input buffer on a coarse grid (~160 x
    /// ~160 points) and summarise its distribution: per-channel
    /// and luminance percentiles of the linear values (sRGB-decoded
    /// first when the caller flagged the input as sRGB, matching
    /// what the kernels will read), plus the p92 of the largest
    /// per-layer exposure (sensitivities dotted with the scene,
    /// stock exposureScale folded in - the exposure the emulsion
    /// would see before negative metering). Supports the buffer
    /// formats develop() accepts: 64RGBAHalf (the RAW path) and
    /// 32BGRA / 32RGBA (the companion fallback). Returns nil for
    /// anything else or an unreadable buffer.
    private static func sampleInputStatistics(pixelBuffer: CVPixelBuffer,
                                              layers: [FilmStock.Layer],
                                              exposureScale: Float,
                                              inputIsSRGB: Bool) -> InputStatistics? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, layers.count == 3 else { return nil }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_64RGBAHalf
                || format == kCVPixelFormatType_32BGRA
                || format == kCVPixelFormatType_32RGBA else { return nil }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let isHalf = format == kCVPixelFormatType_64RGBAHalf

        let strideX = max(1, width / 160)
        let strideY = max(1, height / 160)
        var reds: [Float] = []
        var greens: [Float] = []
        var blues: [Float] = []
        var lums: [Float] = []
        var layerMaxes: [Float] = []
        reds.reserveCapacity(26000); greens.reserveCapacity(26000)
        blues.reserveCapacity(26000); lums.reserveCapacity(26000)
        layerMaxes.reserveCapacity(26000)

        var y = 0
        while y < height {
            let rowBase = base.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                let r: Float, g: Float, b: Float
                if isHalf {
                    let p = rowBase.advanced(by: x * 8).assumingMemoryBound(to: UInt16.self)
                    r = halfToFloat(p[0]); g = halfToFloat(p[1]); b = halfToFloat(p[2])
                } else {
                    let p = rowBase.advanced(by: x * 4).assumingMemoryBound(to: UInt8.self)
                    if format == kCVPixelFormatType_32BGRA {
                        b = Float(p[0]) / 255; g = Float(p[1]) / 255; r = Float(p[2]) / 255
                    } else {
                        r = Float(p[0]) / 255; g = Float(p[1]) / 255; b = Float(p[2]) / 255
                    }
                }
                x += strideX
                guard r.isFinite, g.isFinite, b.isFinite else { continue }
                var rgb = SIMD3<Float>(r, g, b)
                if inputIsSRGB { rgb = decodeSRGB(rgb) }
                reds.append(rgb.x); greens.append(rgb.y); blues.append(rgb.z)
                lums.append(0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z)
                var layerMax: Float = 0
                for layer in layers {
                    let e = (rgb.x * layer.sensitivity.x
                             + rgb.y * layer.sensitivity.y
                             + rgb.z * layer.sensitivity.z) * exposureScale
                    if e > layerMax { layerMax = e }
                }
                layerMaxes.append(layerMax)
            }
            y += strideY
        }
        guard !lums.isEmpty else { return nil }
        func percentiles(_ values: [Float]) -> FilmPercentiles {
            let sorted = values.sorted()
            func p(_ q: Double) -> Float {
                let pos = q * Double(sorted.count - 1)
                let lo = Int(pos.rounded(.down))
                let hi = min(lo + 1, sorted.count - 1)
                let frac = Float(pos - Double(lo))
                return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
            }
            return FilmPercentiles(p10: p(0.10), p50: p(0.50),
                                   p92: p(0.92), p99: p(0.99))
        }
        let layerSorted = layerMaxes.sorted()
        let p92Index = min(Int(0.92 * Double(layerSorted.count - 1)), layerSorted.count - 1)
        return InputStatistics(red: percentiles(reds),
                               green: percentiles(greens),
                               blue: percentiles(blues),
                               luminance: percentiles(lums),
                               layerExposureP92: layerSorted[p92Index])
    }

    /// Scalar port of the kernel's sRGB decode, for measuring an
    /// sRGB-flagged input in the same linear terms the kernels
    /// will read it in.
    private static func decodeSRGB(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func channel(_ v: Float) -> Float {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return SIMD3<Float>(channel(c.x), channel(c.y), channel(c.z))
    }

    // MARK: Init

    /// Designated initializer: compile the kernels from Metal source text.
    /// Returns nil if the device, library, any pipeline, or the texture
    /// cache cannot be created — the caller should treat a nil engine as
    /// "film development unavailable" and fall back gracefully.
    public init?(metalSource: String) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let textureCache = cache else { return nil }
        self.textureCache = textureCache

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: metalSource, options: nil)
        } catch {
            return nil
        }

        func makePipeline(_ name: String) -> MTLComputePipelineState? {
            guard let function = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: function)
        }
        guard let halationExtract = makePipeline("halationExtract"),
              let blurH = makePipeline("blurH"),
              let blurV = makePipeline("blurV"),
              let expose = makePipeline("exposeActivate"),
              let print = makePipeline("printThrough"),
              let negativeView = makePipeline("negativeView"),
              let layerView = makePipeline("layerView"),
              let halationView = makePipeline("halationView") else { return nil }
        self.halationExtractPipeline = halationExtract
        self.blurHPipeline = blurH
        self.blurVPipeline = blurV
        self.exposePipeline = expose
        self.printPipeline = print
        self.gainPipeline = makePipeline("printGainMap")
        self.negativeViewPipeline = negativeView
        self.layerViewPipeline = layerView
        self.halationViewPipeline = halationView

        // Dummy halation map: 1x1, shared storage so we can zero it once
        // from the CPU.
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let dummy = device.makeTexture(descriptor: desc) else { return nil }
        var zeros = [UInt16](repeating: 0, count: 4)
        dummy.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                      withBytes: &zeros, bytesPerRow: 8)
        self.dummyHalation = dummy
    }

    /// Convenience initializer: load the FilmKernels source and compile it.
    /// The source ships inside the asset catalog as the "FilmKernels" data
    /// asset (Assets.xcassets/FilmKernels.dataset) - a loose .metal resource
    /// makes Xcode schedule a second MetalLink for default.metallib, so the
    /// file must NOT be a bundle resource or a compiled source. A plain
    /// bundle-resource copy is still honored as a fallback; tests can use
    /// init(metalSource:) with the file's contents.
    public convenience init?() {
        var source: String?
        #if canImport(UIKit)
        if let data = NSDataAsset(name: "FilmKernels")?.data,
           let text = String(data: data, encoding: .utf8) {
            source = text
        }
        #endif
        if source == nil {
            let bundles = [Bundle.main, Bundle(for: FilmEngine.self)]
            for bundle in bundles {
                if let url = bundle.url(forResource: "FilmKernels", withExtension: "metal"),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    source = text
                    break
                }
            }
        }
        guard let metalSource = source else { return nil }
        self.init(metalSource: metalSource)
    }

    // MARK: Develop

    /// Develop one photo.
    ///
    /// Development runs in two GPU passes with a CPU measurement
    /// between them - the minilab workflow. Before either pass, a
    /// CPU metering stage measures the decoded input and sets the
    /// negative exposure (see the Negative metering section: the
    /// emulsion's usable band is far narrower than the scene's
    /// range, and an unmetered bright scene saturates crystal
    /// activation into fog - bug #6). Pass A exposes and
    /// diffuses every tile into its own density texture (the
    /// negative). The lab then measures that density and sets the
    /// printer (auto-print: per-shot print exposure + gray-world
    /// balance, a pure function of the density, so development stays
    /// deterministic). Pass B prints from the measured density with
    /// the corrected print balance.
    ///
    /// - Parameters:
    ///   - pixelBuffer: linear image data. Accepted pixel formats:
    ///     32BGRA, 32RGBA, 64RGBAHalf. Values are treated as linear
    ///     unless `inputIsSRGB` is set, in which case an sRGB decode is
    ///     applied as the kernels read them.
    ///   - stock: the film stock parameter set.
    ///   - seed: per-photo seed; the same seed + stock + input always
    ///     develops identically (the grain pattern is reproducible).
    ///   - userSetContrast: true when the stock's paperContrast is
    ///     the user's own Lab Controls value (already folded into
    ///     `stock` by the caller) rather than the preset's. The
    ///     auto-print stage then abstains from its contrast solve -
    ///     an explicit contrast is a deliberate darkroom choice and
    ///     the lab does not re-grade over it. Exposure and balance
    ///     are still solved, against the user's contrast.
    ///   - onAutoPrint: called once, before printing, with the
    ///     auto-print factors the lab measured and applied. The caller
    ///     persists them on the shot so the print can be inverted
    ///     later (grain cloud viewer) with the same values.
    ///   - onDebugRender: when non-nil, develop() also produces the
    ///     dev-data pass 2 stage renders (negative view, CMY layer
    ///     views, halation mask, clean develop) and hands each to
    ///     this handler synchronously as it is rendered. Side
    ///     renders only: the returned print is identical either way.
    ///   - onHDRMaster: when non-nil, develop() also runs the HDR
    ///     gain pass (printGainMap) over the developed tiles and
    ///     hands the caller the full-frame gain buffer plus the
    ///     sampled EDR measurements, for encoding as an ISO HDR
    ///     gain map beside the SDR print. Side output only: the
    ///     returned print is identical either way, and an HDR
    ///     failure reports a nil-buffer result, never a failed
    ///     develop.
    ///   - progress: called with 0...1 as stages complete. Called on an
    ///     internal serial queue, in order, ending at exactly 1.0 on
    ///     success.
    /// - Returns: a new kCVPixelFormatType_64RGBAHalf pixel buffer with
    ///   the developed positive (display-gamma encoded), or nil on any
    ///   failure (unsupported format, GPU error, allocation failure).
    public func develop(pixelBuffer: CVPixelBuffer,
                        stock: FilmStock,
                        seed: UInt32,
                        inputIsSRGB: Bool = false,
                        userSetContrast: Bool = false,
                        onAutoPrint: ((AutoPrintResult) -> Void)? = nil,
                        onDebugRender: ((FilmDebugRenderKind, CVPixelBuffer) -> Void)? = nil,
                        onHDRMaster: ((HDRMasterResult) -> Void)? = nil,
                        progress: @escaping (Double) -> Void) async -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        AppLogger.shared.log(.info, "FilmLab", "engine develop: input \(width)x\(height) fmt=0x\(String(CVPixelBufferGetPixelFormatType(pixelBuffer), radix: 16)) bpr=\(CVPixelBufferGetBytesPerRow(pixelBuffer)) inputIsSRGB=\(inputIsSRGB) seed=\(seed)")
        guard width > 0, height > 0,
              let inputFormat = Self.metalFormat(for: CVPixelBufferGetPixelFormatType(pixelBuffer)),
              let inputTexture = makeTexture(from: pixelBuffer, format: inputFormat),
              let outputBuffer = makeOutputBuffer(width: width, height: height),
              let outputTexture = makeTexture(from: outputBuffer, format: .rgba16Float)
        else { return nil }

        // Monochrome stocks collapse to a single layer: the engine feeds
        // the stock's one silver layer into all three slots, and the
        // print kernel takes the neutral path.
        let layers = stock.monochrome
            ? Array(repeating: stock.layers[0], count: 3)
            : stock.layers
        let maxDyeRadius = layers.map(\.dyeSpread).max() ?? 0
        let halo = min(32, Int(ceil(maxDyeRadius)))

        // --- Stage 0: negative metering (CPU, before any GPU
        // work). Measure the decoded input and set the exposure
        // the emulsion will receive, so the scene lands on the
        // operating band described in the Negative metering
        // section above. The factor folds into the exposure scale
        // uniform alongside the stock's exposureScale and the
        // user's exposure override (both already in `stock`), and
        // is reported with the auto-print result so the shot's
        // diagnostics carry it. ---
        let inputStats = Self.sampleInputStatistics(pixelBuffer: pixelBuffer,
                                                    layers: layers,
                                                    exposureScale: stock.exposureScale,
                                                    inputIsSRGB: inputIsSRGB)
        let negFactor = Self.negativeExposureFactor(for: inputStats)
        if let inputStats {
            AppLogger.shared.log(.info, "FilmLab", "engine \(Self.inputDiagnosticsLine(inputStats))")
            AppLogger.shared.log(.info, "FilmLab", "engine \(Self.negExposureDiagnosticsLine(factor: negFactor, stats: inputStats))")
        } else {
            AppLogger.shared.log(.warn, "FilmLab", "engine input: metering unavailable (unsupported format or unreadable buffer) - negExposure x1.000")
        }

        guard ensureScratch(width: width, tileHeight: tileRows + 2 * halo,
                            imageHeight: height) else { return nil }
        // (ensureScratch guarantees the diffusion scratch exists;
        // exposePass re-checks it where it is used.)

        var uniforms = makeUniforms(stock: stock, layers: layers, seed: seed,
                                    inputIsSRGB: inputIsSRGB,
                                    exposureFactor: negFactor)

        var passA: [MTLCommandBuffer] = []

        // --- Stage 1: halation map (quarter resolution, full frame) ---
        var halationTexture = dummyHalation
        // Debug: the halation mask render target, filled by an extra
        // dispatch in the stage 1 buffer (after the spread, so it
        // shows the map exposeActivate will actually read) and
        // handed to onDebugRender once pass A completes.
        var halationMaskBuffer: CVPixelBuffer? = nil
        if stock.halationStrength > 0.001, stock.halationRadius > 0,
           let halA = halationA, let halB = halationB,
           let buffer = queue.makeCommandBuffer(),
           let encoder = buffer.makeComputeCommandEncoder() {
            encoder.setComputePipelineState(halationExtractPipeline)
            encoder.setTexture(inputTexture, index: 0)
            encoder.setTexture(halA, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<FilmUniforms>.stride, index: 0)
            dispatch(encoder, pipeline: halationExtractPipeline,
                     width: halA.width, height: halA.height)
            encoder.endEncoding()

            // Wide separable spread, reusing the dye-diffusion kernels
            // with a large radius on the red channel only.
            var blur = BlurUniforms()
            blur.radii = SIMD4<Float>(Float(stock.halationRadius) * 0.25, 0, 0, 0)
            if let blurEncoder = buffer.makeComputeCommandEncoder() {
                blurEncoder.setComputePipelineState(blurHPipeline)
                blurEncoder.setTexture(halA, index: 0)
                blurEncoder.setTexture(halB, index: 1)
                blurEncoder.setBytes(&blur, length: MemoryLayout<BlurUniforms>.stride, index: 0)
                dispatch(blurEncoder, pipeline: blurHPipeline,
                         width: halA.width, height: halA.height)
                blurEncoder.endEncoding()
            }
            if let blurEncoder = buffer.makeComputeCommandEncoder() {
                blurEncoder.setComputePipelineState(blurVPipeline)
                blurEncoder.setTexture(halB, index: 0)
                blurEncoder.setTexture(halA, index: 1)
                blurEncoder.setBytes(&blur, length: MemoryLayout<BlurUniforms>.stride, index: 0)
                dispatch(blurEncoder, pipeline: blurVPipeline,
                         width: halA.width, height: halA.height)
                blurEncoder.endEncoding()
            }
            if onDebugRender != nil,
               let maskBuffer = makeOutputBuffer(width: halA.width, height: halA.height),
               let maskTexture = makeTexture(from: maskBuffer, format: .rgba16Float),
               let maskEncoder = buffer.makeComputeCommandEncoder() {
                maskEncoder.setComputePipelineState(halationViewPipeline)
                maskEncoder.setTexture(halA, index: 0)
                maskEncoder.setTexture(maskTexture, index: 1)
                dispatch(maskEncoder, pipeline: halationViewPipeline,
                         width: halA.width, height: halA.height)
                maskEncoder.endEncoding()
                halationMaskBuffer = maskBuffer
            }
            passA.append(buffer)
            halationTexture = halA
        }

        // --- Stage 2 (loop 1): develop each tile into its OWN
        // density texture and keep the tiles alive until they have
        // been printed. The print waits: the lab has to see the
        // whole negative before it can set the printer (auto-print).
        //
        // Each tile runs the exact pre-auto-print sequence - expose,
        // diffuse (tile -> scratch -> tile) - in tile-local
        // coordinates, and loop 2 prints from the same tile texture
        // with the same halo offsets the single-pass engine used.
        // There is deliberately no full-frame density texture and no
        // blit: the first auto-print build routed every tile through
        // a shared frame texture (blit in, CPU sample, print reads
        // at frame offsets) and shipped prints that were flat grey
        // fog even though every offset in it re-reads as correct -
        // see AUTOPRINT-NOTES.md, "Regression + fix". The frame
        // round trip is gone rather than re-debugged blind; with
        // per-tile textures there is no copy step whose offsets can
        // drift, and the diffuse kernels sample exactly the
        // neighbourhood they sampled before auto-print existed. ---
        var dyeBlur = BlurUniforms()
        dyeBlur.radii = SIMD4<Float>(layers[0].dyeSpread, layers[1].dyeSpread,
                                     layers[2].dyeSpread, 0)

        guard let exposed = exposePass(inputTexture: inputTexture,
                                       halationTexture: halationTexture,
                                       uniforms: uniforms, dyeBlur: dyeBlur,
                                       width: width, height: height,
                                       halo: halo) else { return nil }
        passA += exposed.buffers
        let developedTiles = exposed.tiles

        guard !passA.isEmpty else { return nil }

        // --- Run pass A, reporting progress over its share of the job ---
        progressQueue.async { progress(0) }
        guard await runAndWait(passA, progressFrom: 0, progressTo: 0.7,
                               progress: progress) else { return nil }

        // --- Debug stage renders from the developed negative
        // (dev-data pass 2): the halation mask (rendered inside
        // stage 1's buffer, ready now), the negative view and the
        // three dye-layer views, all read from the same tiles the
        // printer is about to use. Side renders only - the tiles
        // are read, never written, and nothing here feeds the
        // print. The clean develop runs after printing, below. ---
        if let onDebugRender {
            if let halationMaskBuffer {
                onDebugRender(.halationMask, halationMaskBuffer)
            }
            if let negative = await renderTileView(pipeline: negativeViewPipeline,
                                                   tiles: developedTiles,
                                                   uniforms: uniforms,
                                                   width: width, height: height,
                                                   halo: halo) {
                onDebugRender(.negative, negative)
            }
            // C, M, Y dye order: cyan = layer 2, magenta = layer 1,
            // yellow = layer 0.
            for layer in [2, 1, 0] {
                var layerUniforms = uniforms
                layerUniforms.debug.y = Float(layer)
                if let view = await renderTileView(pipeline: layerViewPipeline,
                                                   tiles: developedTiles,
                                                   uniforms: layerUniforms,
                                                   width: width, height: height,
                                                   halo: halo) {
                    onDebugRender(.layer(index: layer), view)
                }
            }
        }

        // --- Auto-print: measure the developed density (sampled
        // from the per-tile textures) and set the printer. A pure
        // function of the density + stock, so the same negative
        // always prints the same way. ---
        let factors = measureAutoPrint(tiles: developedTiles, halo: halo,
                                       imageWidth: width, imageHeight: height,
                                       stock: stock, layers: layers,
                                       negExposureFactor: negFactor,
                                       inputStatistics: inputStats,
                                       userSetContrast: userSetContrast)
        AppLogger.shared.log(.info, "FilmLab", "engine autoPrint: exp x\(factors.exposure) contrast x\(factors.contrast) balance (\(factors.balance.x), \(factors.balance.y), \(factors.balance.z)) toe=\(factors.printToe) balanceStr=\(factors.balanceStrength) spread=\(factors.displaySpread)\(factors.spreadCap.map { " spreadCapped=\($0)" } ?? "") cast=(\(factors.castTarget.x), \(factors.castTarget.y), \(factors.castTarget.z)) key=\(factors.printKey)")
        if let density = factors.densityPercentiles {
            AppLogger.shared.log(.info, "FilmLab", "engine \(Self.densityDiagnosticsLine(density))")
        }
        onAutoPrint?(factors)
        let printStock = stock.applyingAutoPrint(exposure: factors.exposure,
                                                 balance: factors.balance,
                                                 contrast: factors.contrast)
        var printUniforms = makeUniforms(stock: printStock, layers: layers,
                                         seed: seed, inputIsSRGB: inputIsSRGB,
                                         exposureFactor: negFactor)

        // --- Stage 3 (loop 2): print-through, one tile texture at
        // a time, with the original single-pass offsets: the kernel
        // reads density rows at gid.y + tile.z (the halo) and writes
        // at gid.y + tile.y (the tile's first image row). ---
        guard let passB = printPass(tiles: developedTiles,
                                    printUniforms: printUniforms,
                                    outputTexture: outputTexture,
                                    halo: halo, width: width) else { return nil }

        guard await runAndWait(passB, progressFrom: 0.7, progressTo: 1.0,
                               progress: progress) else { return nil }

        // --- HDR gain pass (optional side output): ratio-
        // anchored EDR gain over the same tiles the printer just
        // consumed, into a full-frame float buffer the caller
        // encodes as an ISO gain map. Runs after the print is
        // final; any failure degrades to a nil-buffer result
        // inside hdrMaster and never fails the develop. ---
        if let onHDRMaster {
            onHDRMaster(await hdrMaster(tiles: developedTiles,
                                        printUniforms: printUniforms,
                                        halationTexture: halationTexture,
                                        halo: halo, width: width,
                                        height: height,
                                        keyEffToe: factors.hdrKeyEffToe,
                                        printBuffer: outputBuffer,
                                        gamma: printStock.displayGamma,
                                        lift: printStock.printLift))
        }

        // --- Debug: the clean develop (dev-data pass 2). A second
        // expose pass with the clean flag set (the kernel takes
        // the EXPECTED activated count instead of a Poisson draw),
        // printed with the SAME print uniforms the real print just
        // used - same metering (a pure function of the input),
        // same auto-print factors, same paper. The result is this
        // print's tonality and colour with the grain removed, so a
        // tuning argument about colour never has to shout over
        // the noise. Failure here loses only the render, never
        // the print. ---
        if let onDebugRender {
            var cleanUniforms = uniforms
            cleanUniforms.debug.x = 1
            if let cleanExposed = exposePass(inputTexture: inputTexture,
                                             halationTexture: halationTexture,
                                             uniforms: cleanUniforms,
                                             dyeBlur: dyeBlur,
                                             width: width, height: height,
                                             halo: halo),
               await runAndWait(cleanExposed.buffers, progressFrom: 0, progressTo: 0,
                                progress: { _ in }),
               let cleanBuffer = makeOutputBuffer(width: width, height: height),
               let cleanTexture = makeTexture(from: cleanBuffer, format: .rgba16Float),
               let cleanPrint = printPass(tiles: cleanExposed.tiles,
                                          printUniforms: printUniforms,
                                          outputTexture: cleanTexture,
                                          halo: halo, width: width),
               await runAndWait(cleanPrint, progressFrom: 0, progressTo: 0,
                                progress: { _ in }) {
                onDebugRender(.clean, cleanBuffer)
            }
        }
        return outputBuffer
    }

    // MARK: Tile passes

    /// One expose + dye-diffusion pass over all tiles: each tile is
    /// exposed into its own density texture (tile-local
    /// coordinates) and diffused tile -> scratch -> tile, exactly
    /// the sequence develop() has always run. Returns the command
    /// buffers (not yet committed) and the tiles, or nil on any
    /// allocation failure. Used for the real develop and, with the
    /// clean flag set in the uniforms, for the debug clean develop.
    private func exposePass(inputTexture: MTLTexture,
                            halationTexture: MTLTexture,
                            uniforms: FilmUniforms,
                            dyeBlur: BlurUniforms,
                            width: Int, height: Int, halo: Int)
        -> (buffers: [MTLCommandBuffer],
            tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)])? {
        guard let densityA = densityA else { return nil }
        var uniforms = uniforms
        var dyeBlur = dyeBlur
        var buffers: [MTLCommandBuffer] = []
        var tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)] = []
        var tileStart = 0
        while tileStart < height {
            let rows = min(tileRows, height - tileStart)
            let tileTexHeight = rows + 2 * halo
            guard let tileTexture = makeTileDensityTexture(width: width,
                                                           height: tileTexHeight),
                  let buffer = queue.makeCommandBuffer() else { return nil }

            uniforms.tile = SIMD4<Int32>(Int32(tileStart - halo), Int32(tileStart),
                                         Int32(halo), 0)

            // Expose + activate into the tile's own texture
            // (tile-local coordinates).
            if let encoder = buffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(exposePipeline)
                encoder.setTexture(inputTexture, index: 0)
                encoder.setTexture(halationTexture, index: 1)
                encoder.setTexture(tileTexture, index: 2)
                encoder.setBytes(&uniforms, length: MemoryLayout<FilmUniforms>.stride, index: 0)
                dispatch(encoder, pipeline: exposePipeline,
                         width: width, height: tileTexHeight)
                encoder.endEncoding()
            }
            // Dye-cloud diffusion: tile -> scratch -> tile.
            if let encoder = buffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(blurHPipeline)
                encoder.setTexture(tileTexture, index: 0)
                encoder.setTexture(densityA, index: 1)
                encoder.setBytes(&dyeBlur, length: MemoryLayout<BlurUniforms>.stride, index: 0)
                dispatch(encoder, pipeline: blurHPipeline,
                         width: width, height: tileTexHeight)
                encoder.endEncoding()
            }
            if let encoder = buffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(blurVPipeline)
                encoder.setTexture(densityA, index: 0)
                encoder.setTexture(tileTexture, index: 1)
                encoder.setBytes(&dyeBlur, length: MemoryLayout<BlurUniforms>.stride, index: 0)
                dispatch(encoder, pipeline: blurVPipeline,
                         width: width, height: tileTexHeight)
                encoder.endEncoding()
            }
            buffers.append(buffer)
            tiles.append((texture: tileTexture, tileStart: tileStart, rows: rows))
            tileStart += rows
        }
        return (buffers, tiles)
    }

    /// One print-through pass over developed tiles into an output
    /// texture, with the single-pass offsets: the kernel reads
    /// density rows at gid.y + tile.z (the halo) and writes at
    /// gid.y + tile.y (the tile's first image row). Returns the
    /// command buffers (not yet committed), or nil on failure.
    private func printPass(tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)],
                           printUniforms: FilmUniforms,
                           outputTexture: MTLTexture,
                           halo: Int, width: Int) -> [MTLCommandBuffer]? {
        var buffers: [MTLCommandBuffer] = []
        var uniforms = printUniforms
        for tile in tiles {
            guard let buffer = queue.makeCommandBuffer() else { return nil }
            uniforms.tile = SIMD4<Int32>(Int32(tile.tileStart - halo),
                                         Int32(tile.tileStart),
                                         Int32(halo), 0)
            if let encoder = buffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(printPipeline)
                encoder.setTexture(tile.texture, index: 0)
                encoder.setTexture(outputTexture, index: 1)
                encoder.setBytes(&uniforms, length: MemoryLayout<FilmUniforms>.stride, index: 0)
                dispatch(encoder, pipeline: printPipeline,
                         width: width, height: tile.rows)
                encoder.endEncoding()
            }
            buffers.append(buffer)
        }
        return buffers
    }

    // MARK: HDR gain pass

    /// HDR gain curve constants, calibrated offline in
    /// replay-work/hdr_pass.py (8 archived scenes + shot
    /// D477CA11 exact): the ratio floor keeps ordinary print
    /// highlights at gain 1, the slope and the halation boost
    /// carry a specular glare core to the cap, and the cap is
    /// the ISO gain map's declared maximum (log2(4) = 2 stops).
    private static let hdrRatioFloor: Float = 2.6
    private static let hdrRatioSlope: Float = 1.6
    private static let hdrHalationBoost: Float = 2.0
    private static let hdrMaxGain: Float = 4.0

    /// One HDR gain pass over the developed tiles into a
    /// full-frame gain texture - printPass's twin: same tiles,
    /// same single-pass offsets, plus the halation map bound at
    /// index 2. Returns the command buffers (not yet committed),
    /// or nil on failure.
    private func gainPass(tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)],
                          uniforms: FilmUniforms,
                          gainTexture: MTLTexture,
                          halationTexture: MTLTexture,
                          halo: Int, width: Int) -> [MTLCommandBuffer]? {
        guard let gainPipeline else { return nil }
        var buffers: [MTLCommandBuffer] = []
        var uniforms = uniforms
        for tile in tiles {
            guard let buffer = queue.makeCommandBuffer() else { return nil }
            uniforms.tile = SIMD4<Int32>(Int32(tile.tileStart - halo),
                                         Int32(tile.tileStart),
                                         Int32(halo), 0)
            if let encoder = buffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(gainPipeline)
                encoder.setTexture(tile.texture, index: 0)
                encoder.setTexture(gainTexture, index: 1)
                encoder.setTexture(halationTexture, index: 2)
                encoder.setBytes(&uniforms, length: MemoryLayout<FilmUniforms>.stride, index: 0)
                dispatch(encoder, pipeline: gainPipeline,
                         width: width, height: tile.rows)
                encoder.endEncoding()
            }
            buffers.append(buffer)
        }
        return buffers
    }

    /// Run the HDR gain pass over the developed tiles and measure
    /// the extended master against the finished print. Always
    /// returns a result: on any failure the gain buffer is nil
    /// and `note` says why, so the caller can record the fallback
    /// in the shot's diagnostics. Never throws, never fails the
    /// develop.
    private func hdrMaster(tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)],
                           printUniforms: FilmUniforms,
                           halationTexture: MTLTexture,
                           halo: Int, width: Int, height: Int,
                           keyEffToe: Float,
                           printBuffer: CVPixelBuffer,
                           gamma: Float, lift: Float) async -> HDRMasterResult {
        func unavailable(_ note: String) -> HDRMasterResult {
            HDRMasterResult(gainBuffer: nil, peakEDR: 0,
                            fractionAboveSDR: 0, peakGain: 0, note: note)
        }
        guard gainPipeline != nil else { return unavailable("gain kernel unavailable") }
        guard keyEffToe > 0 else { return unavailable("density measurement unavailable") }
        guard let gainBuffer = makeOutputBuffer(width: width, height: height),
              let gainTexture = makeTexture(from: gainBuffer, format: .rgba16Float)
        else { return unavailable("gain buffer allocation failed") }
        var uniforms = printUniforms
        uniforms.hdr = SIMD4<Float>(keyEffToe, Self.hdrRatioFloor,
                                    Self.hdrRatioSlope, Self.hdrMaxGain)
        uniforms.hdr2 = SIMD4<Float>(Self.hdrHalationBoost,
                                     Float(width), Float(height), 0)
        guard let buffers = gainPass(tiles: tiles, uniforms: uniforms,
                                     gainTexture: gainTexture,
                                     halationTexture: halationTexture,
                                     halo: halo, width: width),
              await runAndWait(buffers, progressFrom: 0, progressTo: 0,
                               progress: { _ in })
        else { return unavailable("gain pass failed") }
        let stats = Self.sampleHDR(printBuffer: printBuffer,
                                   gainBuffer: gainBuffer,
                                   gamma: gamma, lift: lift)
        AppLogger.shared.log(.info, "FilmLab", "engine hdr: peakEDR \(stats.peak) fracAbove \(stats.fraction) peakGain \(stats.peakGain)")
        return HDRMasterResult(gainBuffer: gainBuffer,
                               peakEDR: stats.peak,
                               fractionAboveSDR: stats.fraction,
                               peakGain: stats.peakGain, note: nil)
    }

    /// Sample the finished print and the gain buffer on a grid
    /// (~256 x ~256) and measure the extended master: per sample,
    /// linear reflectance = (display^gamma - lift) / (1 - lift)
    /// per channel (the exact inverse of printThrough's lift +
    /// gamma), luminance-weighted, times the pixel's gain.
    private static func sampleHDR(printBuffer: CVPixelBuffer,
                                  gainBuffer: CVPixelBuffer,
                                  gamma: Float, lift: Float)
        -> (peak: Float, fraction: Float, peakGain: Float) {
        CVPixelBufferLockBaseAddress(printBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(gainBuffer, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(printBuffer, .readOnly)
            CVPixelBufferUnlockBaseAddress(gainBuffer, .readOnly)
        }
        guard let printBase = CVPixelBufferGetBaseAddress(printBuffer),
              let gainBase = CVPixelBufferGetBaseAddress(gainBuffer)
        else { return (0, 0, 0) }
        let width = CVPixelBufferGetWidth(printBuffer)
        let height = CVPixelBufferGetHeight(printBuffer)
        let printRow = CVPixelBufferGetBytesPerRow(printBuffer)
        let gainRow = CVPixelBufferGetBytesPerRow(gainBuffer)
        let stepX = max(1, width / 256)
        let stepY = max(1, height / 256)
        func reflectance(_ v: Float) -> Float {
            (pow(max(v, 0), gamma) - lift) / (1 - lift)
        }
        var peak: Float = 0
        var peakGain: Float = 0
        var above = 0
        var total = 0
        var y = 0
        while y < height {
            let printRowPtr = printBase.advanced(by: y * printRow)
                .assumingMemoryBound(to: UInt16.self)
            let gainRowPtr = gainBase.advanced(by: y * gainRow)
                .assumingMemoryBound(to: UInt16.self)
            var x = 0
            while x < width {
                let gain = halfToFloat(gainRowPtr[x * 4])
                peakGain = max(peakGain, gain)
                let lum = 0.2126 * reflectance(halfToFloat(printRowPtr[x * 4]))
                    + 0.7152 * reflectance(halfToFloat(printRowPtr[x * 4 + 1]))
                    + 0.0722 * reflectance(halfToFloat(printRowPtr[x * 4 + 2]))
                let ext = lum * gain
                peak = max(peak, ext)
                if ext > 1 { above += 1 }
                total += 1
                x += stepX
            }
            y += stepY
        }
        return (peak, total > 0 ? Float(above) / Float(total) : 0, peakGain)
    }

    /// Render one tile-based debug view (the negativeView or
    /// layerView kernel) over the developed tiles into a fresh
    /// full-frame buffer, run it to completion, and return the
    /// buffer (nil on any failure - a lost debug render never
    /// fails a development).
    private func renderTileView(pipeline: MTLComputePipelineState,
                                tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)],
                                uniforms: FilmUniforms,
                                width: Int, height: Int, halo: Int) async -> CVPixelBuffer? {
        guard let buffer = makeOutputBuffer(width: width, height: height),
              let outTexture = makeTexture(from: buffer, format: .rgba16Float)
        else { return nil }
        var uniforms = uniforms
        var buffers: [MTLCommandBuffer] = []
        for tile in tiles {
            guard let commandBuffer = queue.makeCommandBuffer(),
                  let encoder = commandBuffer.makeComputeCommandEncoder()
            else { return nil }
            uniforms.tile = SIMD4<Int32>(Int32(tile.tileStart - halo),
                                         Int32(tile.tileStart),
                                         Int32(halo), 0)
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(tile.texture, index: 0)
            encoder.setTexture(outTexture, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<FilmUniforms>.stride, index: 0)
            dispatch(encoder, pipeline: pipeline, width: width, height: tile.rows)
            encoder.endEncoding()
            buffers.append(commandBuffer)
        }
        guard await runAndWait(buffers, progressFrom: 0, progressTo: 0,
                               progress: { _ in }) else { return nil }
        return buffer
    }

    /// Commit a batch of command buffers and await all of them,
    /// mapping their completion onto a slice of the overall progress
    /// range. Returns false if any buffer completed with an error.
    private func runAndWait(_ buffers: [MTLCommandBuffer],
                            progressFrom: Double, progressTo: Double,
                            progress: @escaping (Double) -> Void) async -> Bool {
        guard !buffers.isEmpty else { return true }
        return await withCheckedContinuation { continuation in
            var completed = 0
            var failed = false
            let lock = NSLock()
            let total = buffers.count
            for buffer in buffers {
                buffer.addCompletedHandler { finished in
                    lock.lock()
                    completed += 1
                    if finished.error != nil { failed = true }
                    let doneCount = completed
                    let didFail = failed
                    lock.unlock()
                    let fraction = progressFrom
                        + (progressTo - progressFrom) * Double(doneCount) / Double(total)
                    self.progressQueue.async { progress(fraction) }
                    if doneCount == total {
                        continuation.resume(returning: !didFail)
                    }
                }
                buffer.commit()
            }
        }
    }

    // MARK: Auto-print measurement
    //
    // The minilab stage. A real lab never printed a negative at a
    // fixed exposure: the printer metered the frame and set exposure
    // and colour balance per shot. The engine does the same, from the
    // developed density itself (never the scene, never the JPEG).
    // The design record lives in AUTOPRINT-NOTES.md (v1 two-factor
    // solve, v2 reality tuning, v2.1 spread objective + the
    // abstention-leak fix) and PRINTV3-NOTES.md (the current pass).
    //
    // Print stage v3 (2026-12-16) keeps the v2.1 solve STRUCTURE -
    // spread objective, priority-ordered caps, user-contrast
    // abstention, spread/spreadCapped reporting - and replaces the
    // paper it solves against: printThrough is now a paper H&D
    // curve (see FilmStock's paper fields and the kernel), because
    // the power law was the ceiling on every prior pass (no
    // shoulder, no true toe; p10 stuck at 0.23-0.34 at any sane
    // grade). The re-aim, against AaronFilm's measured reference
    // print (0.00/0.24/0.74, spread 0.74) and Apple's rendering of
    // the same scene (0.11/0.37/0.73):
    //
    //   * Exposure - one factor for the whole print, scaling the
    //     PAPER EXPOSURE (direction flipped from v1/v2: larger =
    //     darker). From the distribution of luminance eff (=
    //     density - dMin, weighted across layers in print-channel
    //     order), the median term puts the MEDIAN at the stock's key (display 0.34 unless the stock declares a darker one)
    //     (v2.1 keyed at 0.44 - the bright, beige middle Jared's
    //     side-by-sides kept landing in); the highlight guard
    //     (p92 -> 0.93) can only raise the factor from there, so
    //     the applied value is the max of the two, clamped to
    //     [0.2, 5].
    //   * Contrast - the paper grade: a multiplier on the stock's
    //     paperContrast, solved against the DISPLAY SPREAD: the
    //     multiplier that makes display(p92) - display(p10) -
    //     both through the actual H&D curve, toe included, at
    //     the exposure the median anchor implies for that grade -
    //     reach 0.65. Constraints, in the lab's standing priority
    //     order: (1) the median key is never traded away - the
    //     solve range is capped at the grade where the median
    //     exposure would rise to the 5.0 ceiling (the KEY CAP);
    //     (2) the shadow cap: p10 must not display above 0.08 -
    //     a real priority on this paper, whose tanh toe can
    //     actually meet it (replay: 0.08-0.10 on all eight
    //     archived scenes); (3) the highlight guard in the
    //     exposure step. Search range [0.8, 2.0]. The achieved
    //     spread is reported (`spread=`, with `spreadCapped=`
    //     naming the binding constraint). When the shot carries
    //     an explicit Lab Controls contrast override the solve
    //     abstains entirely (multiplier 1): the user's grade is
    //     absolute.
    //   * Balance - cast preservation (v3). The anchor blends
    //     the per-layer MEDIAN eff with the per-layer median eff
    //     of the BRIGHTEST quartile of pixels (weight 0.4, v2's
    //     blend: bright regions are the closest thing a frame
    //     has to a neutral reference). Each channel's full
    //     correction is bisected in DISPLAY space so its anchor
    //     display lands at the geometric mean of the three
    //     anchor displays TIMES the stock's printCastTarget -
    //     the solver corrects deviation from the stock's cast,
    //     not toward neutral (v2's neutral aim is why the
    //     prints measured red-leaning: B/R 0.88 against the
    //     reference's 1.28). Applied at v2's ADAPTIVE strength:
    //     base 0.40 when the implied cast is small, ramping to
    //     0.15 as it grows to 0.60 (a cast that large is the
    //     scene's own content and is mostly left alone). Clamped
    //     per channel to [0.6, 1.7]. The applied strength is
    //     reported (`balanceStr=`), the target as `cast=`.
    //   * The paper toe (FilmStock.printToe) is part of the
    //     curve every solve replays: paperDisplay() below runs
    //     eff through the same eff^2 / (eff + toe)
    //     re-referencing the kernel applies.
    //   * Monochrome stocks get exposure and contrast (the
    //     kernel prints them from the middle layer, so luminance
    //     eff is that layer's eff), but no balance.
    //
    // The measurement runs between two loops over per-tile density
    // textures (develop all tiles, meter, print all tiles) - the
    // structure the Dec 16 regression forced; see develop()'s stage
    // 2 comment. It also carries a tripwire: if the luminance-eff
    // p92 - p50 spread is under 0.05, the density being metered is
    // nearly uniform and the print would be fog, so the result is
    // flagged (AutoPrintResult.spreadWarning) and the shot's
    // diagnostics say so in plain words.

    /// Distribution summary of one developed negative (all tiles).
    private struct DensityStatistics {
        /// Percentiles of luminance eff (print-channel-weighted layer
        /// effs; the middle layer's eff alone for monochrome).
        var luminanceP50: Float
        var luminanceP92: Float
        /// Median eff per layer, in layer order (0, 1, 2).
        var layerMedian: SIMD3<Float>
        /// Median eff per layer among the frame's brightest pixels
        /// (luminance eff in the top quartile) - the balance solve's
        /// bright anchor. Nil when too few bright samples were
        /// collected to mean anything; the balance then anchors on
        /// the plain medians alone.
        var brightLayerMedian: SIMD3<Float>?
        /// Full percentile sets, for the shot diagnostics: per
        /// layer (layer order) and for luminance eff.
        var layerPercentiles: [FilmPercentiles]
        var luminancePercentiles: FilmPercentiles
        /// The `hist ...` diagnostics block: full histograms of
        /// the same samples (dev-data pass 2), preformatted for
        /// the shot record. See densityStatistics.
        var histogramBlock: String
    }

    private func measureAutoPrint(tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)],
                                  halo: Int,
                                  imageWidth: Int,
                                  imageHeight: Int,
                                  stock: FilmStock,
                                  layers: [FilmStock.Layer],
                                  negExposureFactor: Float,
                                  inputStatistics: InputStatistics?,
                                  userSetContrast: Bool) -> AutoPrintResult {
        guard let stats = densityStatistics(fromTiles: tiles, halo: halo,
                                            imageWidth: imageWidth,
                                            imageHeight: imageHeight,
                                            layers: layers,
                                            monochrome: stock.monochrome) else {
            // Measurement failed: identity print factors, but the
            // negative metering DID happen upstream, so carry its
            // factor and the input stats into the diagnostics
            // rather than reporting a metering that never ran.
            return AutoPrintResult(exposure: 1, balance: SIMD3<Float>(1, 1, 1),
                                   printToe: stock.printToe,
                                   castTarget: stock.printCastTarget,
                                   printKey: stock.printKey,
                                   negExposureFactor: negExposureFactor,
                                   inputStatistics: inputStatistics)
        }
        let densityPercentiles = DensityPercentiles(
            layers: stats.layerPercentiles,
            luminance: stats.luminancePercentiles)
        // Regression tripwire: a developed negative of any real
        // scene has luminance-eff spread. If p92 - p50 comes back
        // near zero, the density being metered (and about to be
        // printed) is nearly uniform - the Dec 16 fog failure -
        // whatever the cause. Say so loudly, here and in the shot's
        // diagnostics (via AutoPrintResult.spreadWarning), instead
        // of printing silent grey.
        let spread = stats.luminanceP92 - stats.luminanceP50
        if spread < 0.05 {
            AppLogger.shared.log(.warn, "FilmLab", "autoPrint: WARNING density spread implausibly small (luminance eff p92-p50 = \(spread))")
        }
        let stockContrast = max(stock.paperContrast, 0.01)
        let gamma = max(stock.displayGamma, 0.01)
        let lift = min(max(stock.printLift, 0), 0.95)
        let bal = stock.printBalance

        // The solver's mirror of printThrough (print stage v3):
        // the paper H&D curve, exactly as the kernel computes it.
        //   eff' = eff^2 / (eff + toe)          (paper toe)
        //   pe   = 10^(-eff' * C) * gain        (paper exposure)
        //   S    = 0.5 * (1 + tanh(steepness * (log10(pe) - centre)))
        //   P    = DMin + (DMax - DMin) * S     (paper density)
        //   out  = (lift + (1 - lift) * 10^(-P))^(1/gamma)
        // gain is the channel's effective print balance times the
        // print exposure factor. NOTE the direction, flipped from
        // the v1/v2 power law: gain multiplies paper EXPOSURE, so
        // a larger exposure factor makes a DARKER print. Every
        // solve below replays this curve - the same math the
        // kernel runs, so the factors describe the print actually
        // made (the discipline every pass since v1 has kept).
        let toe = stock.printToe
        func paperDisplay(_ eff: Float, atContrast c: Float, gain: Float) -> Float {
            let e = toe > 1e-4 ? eff * eff / (eff + toe) : eff
            let pe = max(pow(Float(10), -e * c) * gain, Float(1e-6))
            let s = 0.5 * (1 + tanh(stock.paperSteepness * (log10(pe) - stock.paperCenter)))
            let p = stock.paperDMin + (stock.paperDMax - stock.paperDMin) * s
            let v = pow(Float(10), -p)
            return pow(lift + (1 - lift) * v, Float(1) / gamma)
        }

        // --- Contrast (the paper grade) - the spread objective,
        // re-aimed for the H&D paper (print stage v3) ---
        // The multiplier is chosen so the DISPLAY spread -
        // display(p92) minus display(p10) through the actual
        // paper curve, at the exposure the median anchor implies
        // for that grade - reaches the target 0.65, with the
        // median keyed at the stock's printKey (0.34 unless declared). (v2.1 aimed at spread 0.80 around
        // a 0.44 key on the power-law paper, where the caps bound
        // on every real negative and p10 never went below 0.23;
        // on the H&D paper 0.65 of spread WITH a crushed p10 is
        // the AaronFilm shape the brief for this pass measured:
        // 0.00/0.24/0.74 on his print, 0.11/0.37/0.73 on Apple's.)
        // The spread grows monotonically with the grade on these
        // negatives (verified in the offline replay), so
        // bisection finds the root. Constraints, in the lab's
        // standing priority order:
        //   1. The key. The solve range is capped at the KEY CAP:
        //      the grade where the unclamped median exposure
        //      rises to the 5.0 ceiling. Past it the ceiling
        //      seizes the exposure and the median escapes
        //      downward (too dark) - the lab would be trading
        //      its first priority for spread. (If the ceiling
        //      already binds at the minimum grade, the negative
        //      is simply thin and there is no key left for
        //      contrast to protect: no key cap.)
        //   2. The shadow cap: p10 must not display above 0.08.
        //      If the spread solution leaves it lighter, the
        //      grade rises until it complies or a cap binds. On
        //      the H&D paper this is a REAL priority now, not
        //      the v2.1 reported shortfall: the tanh toe darkens
        //      the shadow leg without grade, and the replay puts
        //      p10 at 0.08-0.10 on all eight archived scenes
        //      (the path/car scene lands exactly at 0.10, its
        //      0.130-density shadow leg the binding constraint -
        //      the negative's width, not the printer's).
        //   3. Highlights: the exposure step's guard (p92 ->
        //      0.93) runs after; the paper's shoulder keeps p92
        //      soft even when the shadow priority stretches it
        //      (two replay scenes land at 0.87-0.89, unclipped -
        //      reported in PRINTV3-NOTES.md, not chased).
        // The grade range stays [0.8, 2.0]: the highest grade
        // with device evidence, and on the H&D paper the
        // shoulder absorbs what the power law clipped. An
        // explicit user contrast abstains, as always: the
        // multiplier stays 1 and the stock's paperContrast -
        // the user's absolute value - is used exactly as given.
        let contrastMin: Float = 0.8
        let contrastMax: Float = 2.0
        let spreadTarget: Float = 0.65
        let shadowCap: Float = 0.08
        // The median key is the stock's (FilmStock.printKey):
        // 0.34 across the lineup, 0.27 for Vesper 640T, whose
        // identity is a darker print. Everything below that
        // mentions "the key" means this value.
        let keyTarget: Float = stock.printKey
        var contrastFactor: Float = 1
        var spreadCap: String? = nil
        let effP10 = stats.luminancePercentiles.p10
        let effP50 = stats.luminanceP50
        let effP92 = stats.luminanceP92
        // balLum is computed here (it used to live in the exposure
        // step) because the spread objective needs it: every
        // candidate grade is evaluated at its implied exposure.
        // The luminance channel's gain is the Rec.709-weighted
        // print balance (bal.y alone for monochrome, whose
        // luminance eff is the middle layer's eff).
        let balLum = stock.monochrome
            ? bal.y
            : 0.2126 * bal.x + 0.7152 * bal.y + 0.0722 * bal.z
        // Display value of a luminance eff at a given effective
        // contrast and print exposure factor - the solver's
        // model of printThrough for the luminance channel.
        func displayValue(_ eff: Float, atContrast c: Float, exposure e: Float) -> Float {
            paperDisplay(eff, atContrast: c, gain: balLum * e)
        }
        // The exposure the median anchor alone implies at a
        // candidate contrast, UNCLAMPED: bisected on log10 E
        // (display falls as E rises - more paper exposure, a
        // darker print), searched over [0.02, 50] and returned
        // at the boundary when the key is out of reach.
        func medianExposureRaw(atContrast c: Float) -> Float {
            guard balLum > 1e-6 else { return 1 }
            let lo0 = log10(Float(0.02))
            let hi0 = log10(Float(50))
            if displayValue(effP50, atContrast: c, exposure: 0.02) < keyTarget { return 0.02 }
            if displayValue(effP50, atContrast: c, exposure: 50) > keyTarget { return 50 }
            var lo = lo0
            var hi = hi0
            for _ in 0..<50 {
                let mid = (lo + hi) / 2
                if displayValue(effP50, atContrast: c, exposure: pow(Float(10), mid)) > keyTarget {
                    lo = mid
                } else {
                    hi = mid
                }
            }
            return pow(Float(10), (lo + hi) / 2)
        }
        // The same, with the lab's [0.2, 5] clamp applied - the
        // pivot the spread is measured around.
        func medianExposure(atContrast c: Float) -> Float {
            min(max(medianExposureRaw(atContrast: c), 0.2), 5)
        }
        func displaySpread(atK k: Float) -> Float {
            let c = stockContrast * k
            let e = medianExposure(atContrast: c)
            return displayValue(effP92, atContrast: c, exposure: e)
                 - displayValue(effP10, atContrast: c, exposure: e)
        }
        if !userSetContrast, balLum > 1e-6, effP92 > effP10 {
            // The key cap: the grade where the UNCLAMPED median
            // exposure crosses the 5.0 ceiling (it rises as the
            // grade rises, because a steeper density slope needs
            // more paper exposure to hold the same key). Only
            // applies when the crossing is inside the range.
            var capK = contrastMax
            var capIsKey = false
            let eAtMin = medianExposureRaw(atContrast: stockContrast * contrastMin)
            let eAtMax = medianExposureRaw(atContrast: stockContrast * contrastMax)
            if eAtMin < 5, eAtMax > 5 {
                var lo = contrastMin
                var hi = contrastMax
                for _ in 0..<40 {
                    let mid = (lo + hi) / 2
                    if medianExposureRaw(atContrast: stockContrast * mid) < 5 {
                        lo = mid
                    } else {
                        hi = mid
                    }
                }
                capK = (lo + hi) / 2
                capIsKey = true
            }
            if displaySpread(atK: capK) < spreadTarget {
                contrastFactor = capK
                spreadCap = capIsKey ? "key" : "clamp"
            } else if displaySpread(atK: contrastMin) > spreadTarget {
                contrastFactor = contrastMin
            } else {
                var lo = contrastMin
                var hi = capK
                for _ in 0..<40 {
                    let mid = (lo + hi) / 2
                    if displaySpread(atK: mid) < spreadTarget { lo = mid } else { hi = mid }
                }
                contrastFactor = (lo + hi) / 2
            }
            // The shadow cap: if p10 still displays above 0.08 at
            // the spread solution, raise the grade toward it.
            // The comparison carries a small tolerance: at the
            // exact root the display value can land a float ulp
            // above the cap, and a strict comparison would dump
            // the grade at the clamp for nothing (found in the
            // offline replay, PRINTV3-NOTES.md).
            if contrastFactor < capK {
                let cNow = stockContrast * contrastFactor
                if displayValue(effP10, atContrast: cNow,
                                exposure: medianExposure(atContrast: cNow)) > shadowCap {
                    var lo = contrastFactor
                    var hi = capK
                    for _ in 0..<40 {
                        let mid = (lo + hi) / 2
                        let c = stockContrast * mid
                        if displayValue(effP10, atContrast: c,
                                        exposure: medianExposure(atContrast: c)) > shadowCap {
                            lo = mid
                        } else {
                            hi = mid
                        }
                    }
                    let kShadow = (lo + hi) / 2
                    let cShadow = stockContrast * kShadow
                    if displayValue(effP10, atContrast: cShadow,
                                    exposure: medianExposure(atContrast: cShadow)) <= shadowCap + 0.002 {
                        contrastFactor = kShadow
                        if spreadCap == nil { spreadCap = "shadow" }
                    } else {
                        contrastFactor = capK
                        spreadCap = capIsKey ? "key" : "clamp"
                    }
                }
            }
        }
        let contrast = stockContrast * contrastFactor

        // --- Exposure (pivots on the median, at the solved
        // contrast) ---
        // The median term puts p50 at the stock's key. The highlight
        // guard then asks for the SMALLEST exposure that brings
        // p92 down to 0.93 - and because the factor now scales
        // paper exposure (up = darker), the guard can only push
        // the exposure UP from the median term, so the applied
        // factor is the MAX of the two, clamped to [0.2, 5].
        // (The power-law solver took the min of two closed forms;
        // the direction flip is the v3 curve's, recorded here so
        // the next reader does not "fix" it back.)
        var exposure: Float = 1
        var guardBound = false
        if balLum > 1e-6 {
            let medianTerm = medianExposureRaw(atContrast: contrast)
            var applied = medianTerm
            if displayValue(effP92, atContrast: contrast, exposure: medianTerm) > 0.93,
               displayValue(effP92, atContrast: contrast, exposure: 50) <= 0.93 {
                var lo = log10(max(medianTerm, Float(0.02)))
                var hi = log10(Float(50))
                for _ in 0..<50 {
                    let mid = (lo + hi) / 2
                    if displayValue(effP92, atContrast: contrast,
                                    exposure: pow(Float(10), mid)) > 0.93 {
                        lo = mid
                    } else {
                        hi = mid
                    }
                }
                let guardTerm = pow(Float(10), (lo + hi) / 2)
                if guardTerm > medianTerm {
                    applied = guardTerm
                    guardBound = true
                }
            }
            exposure = min(max(applied, 0.2), 5)
        }

        // The achieved display spread at the final factors - the
        // number the contrast solve was aiming at, reported
        // whether it hit the target or a cap intervened (and also
        // under a user contrast, where it describes the user's
        // print). The highlight guard is the one post-solve step
        // that can pull the spread back below target; when it
        // does, it is the cap that gets the credit.
        var displaySpreadAchieved: Float = 0
        if balLum > 1e-6 {
            displaySpreadAchieved = displayValue(effP92, atContrast: contrast, exposure: exposure)
                                  - displayValue(effP10, atContrast: contrast, exposure: exposure)
            if spreadCap == nil, !userSetContrast, guardBound,
               displaySpreadAchieved < spreadTarget - 0.005 {
                spreadCap = "highlight"
            }
        }

        // --- Balance (colour stocks only; solved in DISPLAY
        // space at the solved contrast and exposure, so the
        // correction describes the print actually being made) ---
        // Print stage v3: the aim is the stock's cast, not
        // neutral. The anchor per layer blends the frame median
        // eff with the brightest-quartile median eff (weight 0.4
        // on the bright anchor, v2's blend). Each channel's full
        // correction is the balance multiplier that puts its
        // anchor DISPLAY at geometric-mean(anchor displays) x
        // printCastTarget - found by bisection, because on the
        // H&D paper the multiplier acts through log paper
        // exposure and no closed-form ratio exists. A neutral
        // scene therefore lands ON the stock's declared cast
        // (800T: a clear cool lean) instead of being neutralised
        // away from it - v2's gray world aimed at (1, 1, 1) and
        // its prints measured red-leaning against the reference
        // (means B/R 0.88 vs AaronFilm's 1.28). The correction
        // is applied at v2's adaptive strength (0.40 when the
        // implied cast is small - plausibly illuminant error -
        // ramping to 0.15 as it grows and is more likely the
        // scene itself), in multiplier space, clamped per
        // channel to [0.6, 1.7]. If any channel's anchor display
        // is ~0, half that channel sits at the paper's floor and
        // a ratio is meaningless - leave balance alone.
        var balance = SIMD3<Float>(1, 1, 1)
        var balanceStrength: Float = 0
        if !stock.monochrome {
            // Print channels read layers crosswise: R <- layer 2,
            // G <- layer 1, B <- layer 0.
            let brightWeight: Float = 0.4
            func anchor(_ median: Float, _ bright: Float?) -> Float {
                guard let bright else { return median }
                return (1 - brightWeight) * median + brightWeight * bright
            }
            let anchors = SIMD3<Float>(
                anchor(stats.layerMedian.z, stats.brightLayerMedian?.z),
                anchor(stats.layerMedian.y, stats.brightLayerMedian?.y),
                anchor(stats.layerMedian.x, stats.brightLayerMedian?.x))
            let anchorBal = SIMD3<Float>(bal.x, bal.y, bal.z)
            let castT = stock.printCastTarget
            let base = SIMD3<Float>(
                paperDisplay(anchors.x, atContrast: contrast, gain: anchorBal.x * exposure),
                paperDisplay(anchors.y, atContrast: contrast, gain: anchorBal.y * exposure),
                paperDisplay(anchors.z, atContrast: contrast, gain: anchorBal.z * exposure))
            if base.x > 1e-4, base.y > 1e-4, base.z > 1e-4 {
                let geo = pow(base.x * base.y * base.z, Float(1) / Float(3))
                // The multiplier that moves one channel's anchor
                // display to its cast-aimed target. Display falls
                // as the multiplier rises (more paper exposure);
                // the search saturates at [0.25, 4] when the
                // target is outside the paper's reach for that
                // channel, and the strength/clamp below keeps the
                // applied value inside [0.6, 1.7] regardless.
                func fullCorrection(_ anchorEff: Float, _ channelBal: Float,
                                    _ target: Float) -> Float {
                    func disp(_ m: Float) -> Float {
                        paperDisplay(anchorEff, atContrast: contrast,
                                     gain: channelBal * exposure * m)
                    }
                    if disp(0.25) <= target { return 0.25 }
                    if disp(4) >= target { return 4 }
                    var lo = log10(Float(0.25))
                    var hi = log10(Float(4))
                    for _ in 0..<50 {
                        let mid = (lo + hi) / 2
                        if disp(pow(Float(10), mid)) > target { lo = mid } else { hi = mid }
                    }
                    return pow(Float(10), (lo + hi) / 2)
                }
                let full = SIMD3<Float>(
                    fullCorrection(anchors.x, anchorBal.x, geo * castT.x),
                    fullCorrection(anchors.y, anchorBal.y, geo * castT.y),
                    fullCorrection(anchors.z, anchorBal.z, geo * castT.z))
                // The cast the correction implies, in log terms:
                // the largest per-channel multiplier it wants.
                let cast = max(abs(log(full.x)), abs(log(full.y)), abs(log(full.z)))
                let ramp = min(max((cast - 0.15) / (0.60 - 0.15), 0), 1)
                let strength = 0.40 - (0.40 - 0.15) * ramp
                balanceStrength = strength
                func channel(_ k: Float) -> Float {
                    min(max(pow(k, strength), 0.6), 1.7)
                }
                balance = SIMD3<Float>(channel(full.x),
                                       channel(full.y),
                                       channel(full.z))
            }
        }
        // HDR anchor: the toe the printer applies, applied to
        // the frame's median luminance eff. The toe is monotone,
        // so toe(median) is the median of the toe-applied field
        // the gain kernel ratios against.
        let keyEff = stats.luminanceP50
        let keyEffToe = toe > 1e-4
            ? (keyEff * keyEff) / (keyEff + toe) : keyEff
        return AutoPrintResult(exposure: exposure, balance: balance,
                               contrast: contrastFactor,
                               balanceStrength: balanceStrength,
                               printToe: toe,
                               densitySpread: spread,
                               displaySpread: displaySpreadAchieved,
                               spreadCap: spreadCap,
                               castTarget: stock.printCastTarget,
                               printKey: stock.printKey,
                               negExposureFactor: negExposureFactor,
                               inputStatistics: inputStatistics,
                               densityPercentiles: densityPercentiles,
                               densityHistogramBlock: stats.histogramBlock,
                               hdrKeyEffToe: keyEffToe)
    }

    /// Sample the developed tiles on a grid (~192 x ~192 points
    /// over the whole frame, print stage v2 - v1 sampled ~128 x
    /// ~128 into 0.005-wide histograms, and that quantisation was
    /// part of the auto-print stage's noise floor) and summarise
    /// the eff distribution per layer plus luminance eff. Only
    /// each tile's VALID rows are sampled (halo rows duplicate the
    /// neighbouring tile's rows and would double-count them), on a
    /// global grid: global rows and columns that are multiples of
    /// the stride. Samples are collected and percentiles computed
    /// exactly (sorted, linearly interpolated - the same method
    /// the input sampler uses), and the pass also derives the
    /// balance solve's bright anchor: per-layer median eff among
    /// the samples whose luminance eff sits in the top quartile.
    private func densityStatistics(fromTiles tiles: [(texture: MTLTexture, tileStart: Int, rows: Int)],
                                   halo: Int,
                                   imageWidth: Int,
                                   imageHeight: Int,
                                   layers: [FilmStock.Layer],
                                   monochrome: Bool) -> DensityStatistics? {
        let width = imageWidth
        let height = imageHeight
        guard width > 0, height > 0, layers.count == 3, !tiles.isEmpty else { return nil }
        let dMin = SIMD3<Float>(layers[0].dMin, layers[1].dMin, layers[2].dMin)
        var lumSamples: [Float] = []
        var layerSamples: [[Float]] = [[], [], []]
        lumSamples.reserveCapacity(40000)
        for i in 0..<3 { layerSamples[i].reserveCapacity(40000) }
        let strideX = max(1, width / 192)
        let strideY = max(1, height / 192)
        var row = [UInt16](repeating: 0, count: width * 4)
        for tile in tiles {
            for r in 0..<tile.rows {
                let globalY = tile.tileStart + r
                guard globalY % strideY == 0 else { continue }
                let localY = halo + r
                row.withUnsafeMutableBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    tile.texture.getBytes(base, bytesPerRow: width * 8,
                                          from: MTLRegionMake2D(0, localY, width, 1),
                                          mipmapLevel: 0)
                }
                for x in Swift.stride(from: 0, to: width, by: strideX) {
                    let base = x * 4
                    let d = SIMD3<Float>(Self.halfToFloat(row[base]),
                                         Self.halfToFloat(row[base + 1]),
                                         Self.halfToFloat(row[base + 2]))
                    let eff = SIMD3<Float>(max(d.x - dMin.x, 0),
                                           max(d.y - dMin.y, 0),
                                           max(d.z - dMin.z, 0))
                    // Print luminance: R is driven by layer 2, G by
                    // layer 1, B by layer 0 (the dye mapping).
                    let lum = monochrome
                        ? eff.y
                        : 0.2126 * eff.z + 0.7152 * eff.y + 0.0722 * eff.x
                    lumSamples.append(lum)
                    layerSamples[0].append(eff.x)
                    layerSamples[1].append(eff.y)
                    layerSamples[2].append(eff.z)
                }
            }
        }
        guard !lumSamples.isEmpty else { return nil }
        func percentile(of values: [Float], _ q: Double) -> Float {
            let sorted = values.sorted()
            let pos = q * Double(sorted.count - 1)
            let lo = Int(pos.rounded(.down))
            let hi = min(lo + 1, sorted.count - 1)
            let frac = Float(pos - Double(lo))
            return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
        }
        func percentiles(of values: [Float]) -> FilmPercentiles {
            FilmPercentiles(p10: percentile(of: values, 0.10),
                            p50: percentile(of: values, 0.50),
                            p92: percentile(of: values, 0.92),
                            p99: percentile(of: values, 0.99))
        }
        // Bright anchor: per-layer medians over the samples in the
        // top luminance quartile. Too few bright samples (a nearly
        // black frame) and the anchor is meaningless - report nil
        // and let the balance fall back to the plain medians.
        var brightLayerMedian: SIMD3<Float>?
        let lumP75 = percentile(of: lumSamples, 0.75)
        var bright: [[Float]] = [[], [], []]
        for i in lumSamples.indices where lumSamples[i] >= lumP75 {
            for layer in 0..<3 { bright[layer].append(layerSamples[layer][i]) }
        }
        if bright[0].count >= 50 {
            brightLayerMedian = SIMD3<Float>(percentile(of: bright[0], 0.5),
                                             percentile(of: bright[1], 0.5),
                                             percentile(of: bright[2], 0.5))
        }
        // Full histograms of the same samples, for the shot's
        // diagnostics record (dev-data pass 2): 64 equal bins over
        // eff in [0, 2.5] - the top of every stock's eff range
        // (dMax - dMin <= 2.47 since the Part B density pass) -
        // with counts normalised to sum
        // exactly 1000 (the rounding residual lands on the peak
        // bin), one line per layer plus luminance. Percentiles
        // alone forced the v2 solver replays to proxy the
        // distribution from four points per layer; with the
        // histograms an offline replay is exact. Values outside
        // the range clamp into the end bins.
        func histogramLine(_ label: String, _ values: [Float]) -> String {
            var bins = [Int](repeating: 0, count: 64)
            for v in values {
                let index = min(max(Int(v / 2.5 * 64), 0), 63)
                bins[index] += 1
            }
            let total = max(values.count, 1)
            var scaled = bins.map { Int((Double($0) * 1000 / Double(total)).rounded()) }
            let residual = 1000 - scaled.reduce(0, +)
            if residual != 0,
               let peak = scaled.indices.max(by: { scaled[$0] < scaled[$1] }) {
                scaled[peak] += residual
            }
            return "hist \(label): " + scaled.map(String.init).joined(separator: ",")
        }
        let histogramBlock = [histogramLine("L0", layerSamples[0]),
                              histogramLine("L1", layerSamples[1]),
                              histogramLine("L2", layerSamples[2]),
                              histogramLine("lum", lumSamples)].joined(separator: "\n")
        return DensityStatistics(
            luminanceP50: percentile(of: lumSamples, 0.50),
            luminanceP92: percentile(of: lumSamples, 0.92),
            layerMedian: SIMD3<Float>(percentile(of: layerSamples[0], 0.5),
                                      percentile(of: layerSamples[1], 0.5),
                                      percentile(of: layerSamples[2], 0.5)),
            brightLayerMedian: brightLayerMedian,
            layerPercentiles: [percentiles(of: layerSamples[0]),
                               percentiles(of: layerSamples[1]),
                               percentiles(of: layerSamples[2])],
            luminancePercentiles: percentiles(of: lumSamples),
            histogramBlock: histogramBlock)
    }

    /// IEEE 754 half -> float, by hand: the density textures are
    /// rgba16Float and the CPU sampler should not depend on Float16
    /// availability in the toolchain.
    private static func halfToFloat(_ bits: UInt16) -> Float {
        let sign: Float = (bits & 0x8000) != 0 ? -1 : 1
        let exponent = Int((bits >> 10) & 0x1F)
        let fraction = Float(bits & 0x3FF) / 1024
        switch exponent {
        case 0:
            // Zero / subnormal: value = mantissa * 2^-24.
            return sign * fraction * Float(0.00006103515625) // 2^-14 * (mantissa/1024)
        case 31:
            return fraction == 0 ? sign * .infinity : .nan
        default:
            return sign * (1 + fraction) * pow(Float(2), Float(exponent - 15))
        }
    }

    // MARK: Uniform construction

    private func makeUniforms(stock: FilmStock, layers: [FilmStock.Layer],
                              seed: UInt32, inputIsSRGB: Bool,
                              exposureFactor: Float = 1) -> FilmUniforms {
        func sens(_ layer: FilmStock.Layer) -> SIMD4<Float> {
            SIMD4<Float>(layer.sensitivity.x, layer.sensitivity.y,
                         layer.sensitivity.z, layer.speed)
        }
        func hdA(_ layer: FilmStock.Layer) -> SIMD4<Float> {
            SIMD4<Float>(layer.gamma, layer.toe, layer.shoulder, layer.dMin)
        }
        func hdB(_ layer: FilmStock.Layer) -> SIMD4<Float> {
            SIMD4<Float>(layer.dMax, layer.crystalsPerPixel, 0, 0)
        }
        var u = FilmUniforms()
        u.sens0 = sens(layers[0]); u.sens1 = sens(layers[1]); u.sens2 = sens(layers[2])
        u.hdA0 = hdA(layers[0]);   u.hdA1 = hdA(layers[1]);   u.hdA2 = hdA(layers[2])
        u.hdB0 = hdB(layers[0]);   u.hdB1 = hdB(layers[1]);   u.hdB2 = hdB(layers[2])
        u.dyeRadius = SIMD4<Float>(layers[0].dyeSpread, layers[1].dyeSpread,
                                   layers[2].dyeSpread, 0)
        u.halation = SIMD4<Float>(stock.halationStrength, stock.halationThreshold, 0, 0)
        u.halationTint = SIMD4<Float>(stock.halationTint.x, stock.halationTint.y,
                                      stock.halationTint.z, 0)
        u.print = SIMD4<Float>(stock.printBalance.x, stock.printBalance.y,
                               stock.printBalance.z, stock.paperContrast)
        u.print2 = SIMD4<Float>(1.0 / max(stock.displayGamma, 0.01), stock.printLift,
                                stock.printToe, 0)
        // misc.x is the ONE exposure scale the emulsion receives:
        // stock exposureScale (with the user's override already
        // folded in by the queue) times the negative-metering
        // factor. The kernel also scales halation by it - halation
        // is scene light and must meter with the scene (bug #6).
        u.misc = SIMD4<Float>(stock.exposureScale * exposureFactor,
                              stock.monochrome ? 1 : 0,
                              inputIsSRGB ? 1 : 0,
                              0)
        u.seedVec = SIMD4<UInt32>(seed, 0, 0, 0)
        // Debug stage renders only: the negative view's base tint,
        // and the debug flags (clean-develop / layer index), always
        // zeroed for the real passes - renderTileView and the clean
        // pass set the fields they need on their own copies.
        u.filmBase = SIMD4<Float>(stock.filmBase.x, stock.filmBase.y,
                                  stock.filmBase.z, 0)
        u.debug = SIMD4<Float>(0, 0, 0, 0)
        // Print paper H&D (print stage v3): DMin, DMax, centre,
        // steepness - see FilmStock and FilmKernels.metal.
        u.paper = SIMD4<Float>(stock.paperDMin, stock.paperDMax,
                               stock.paperCenter, stock.paperSteepness)
        // Per-layer halation weights (differentiation pass):
        // xyz in layer order [blue, green, red]-sensitive,
        // appended at the END of the uniform block so every
        // pre-existing field offset is unchanged.
        u.halationWeights = SIMD4<Float>(stock.halationLayerWeights.x,
                                         stock.halationLayerWeights.y,
                                         stock.halationLayerWeights.z, 0)
        return u
    }

    // MARK: Texture plumbing

    private static func metalFormat(for pixelFormat: OSType) -> MTLPixelFormat? {
        switch pixelFormat {
        case kCVPixelFormatType_32BGRA: return .bgra8Unorm
        case kCVPixelFormatType_32RGBA: return .rgba8Unorm
        case kCVPixelFormatType_64RGBAHalf: return .rgba16Float
        default: return nil
        }
    }

    private func makeTexture(from pixelBuffer: CVPixelBuffer,
                             format: MTLPixelFormat) -> MTLTexture? {
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, format,
            CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer),
            0, &cvTexture)
        guard status == kCVReturnSuccess, let cvTexture = cvTexture else { return nil }
        return CVMetalTextureGetTexture(cvTexture)
    }

    private func makeOutputBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_64RGBAHalf,
                                         attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess else { return nil }
        return buffer
    }

    private func ensureScratch(width: Int, tileHeight: Int, imageHeight: Int) -> Bool {
        if densityA == nil || densityA!.width != width || densityA!.height != tileHeight {
            densityA = makeScratchTexture(width: width, height: tileHeight)
        }
        let halWidth = max(1, (width + 3) / 4)
        let halHeight = max(1, (imageHeight + 3) / 4)
        if halationA == nil || halationA!.width != halWidth || halationA!.height != halHeight {
            halationA = makeScratchTexture(width: halWidth, height: halHeight)
            halationB = makeScratchTexture(width: halWidth, height: halHeight)
        }
        return densityA != nil && halationA != nil && halationB != nil
    }

    /// One tile's developed density, kept alive between the develop
    /// and print loops. Shared storage (unified memory) so the
    /// auto-print stage can sample it on the CPU between the loops;
    /// the GPU reads/writes it exactly like the private scratch
    /// textures. Per-tile on purpose: no shared frame, no blit - see
    /// the stage 2 comment in develop().
    private func makeTileDensityTexture(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }

    private func makeScratchTexture(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    /// Dispatch a full 2D grid, with the threadgroup shape the app's bloom
    /// code uses: width from threadExecutionWidth, height filling the
    /// pipeline's max total threads.
    private func dispatch(_ encoder: MTLComputeCommandEncoder,
                          pipeline: MTLComputePipelineState,
                          width: Int, height: Int) {
        let threadWidth = pipeline.threadExecutionWidth
        let threadHeight = max(1, pipeline.maxTotalThreadsPerThreadgroup / threadWidth)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1))
    }
}
