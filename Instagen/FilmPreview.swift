//
//  FilmPreview.swift
//  InstagenFilm
//
//  The print preview: a real-time, read-only approximation of the
//  developed print, rendered into the viewfinder for the loaded
//  stock with the current global Lab Controls applied. Jared's
//  ask (2026-12-16): the stocks' differences read smaller through
//  the viewfinder than he expected, partly because the auto-print
//  solver normalises every stock toward the same envelope - so
//  the preview must include the solver's effect, or it would lie.
//  This file is that preview: same negative math in pointwise
//  (clean-develop) form, same paper H&D, same solver structure,
//  running on the camera's processed preview feed instead of the
//  ProRAW negative. Development never reads anything from here.
//
//  Pipeline (per frame, one command buffer, <= 720 px long edge):
//    previewLinearize   the processed feed (sRGB) decoded to linear
//    previewHalationExtract + blurH/blurV   the halation map
//    previewNegative    pointwise clean-develop density
//    previewPrint       the real paper H&D (preview grain off, below)
//    previewDisplay     aspect-fill presentation into the drawable
//  Every ~200 ms a previewStats pass (64x64 grid samples of the
//  feed) feeds the CPU solver below: preview metering (the
//  engine's formula and target, solved from the feed) and a port
//  of measureAutoPrint (same key, spread target, shadow cap,
//  highlight guard, cast aim, adaptive balance strength, same
//  clamps), temporally smoothed so the preview does not pump.
//
//  What the preview can and cannot promise is written down in
//  PREVIEW-NOTES.md (workspace/instagen-film/). The short version:
//  colour, contrast, key and cast track the print closely;
//  highlight headroom does not exist in the processed feed.
//  The preview carries NO grain (Jared, 2026-12-21): the old
//  per-frame Gaussian mood texture read as digital crunch -
//  it re-drew every frame and speckled the colour - while the
//  print's grain is a fixed crystal pattern no pointwise
//  preview can reproduce anyway. The preview's job is colour,
//  contrast and key; grain belongs to the print.
//

import Foundation
import SwiftUI
import UIKit
import Combine
import AVFoundation
import Metal
import MetalKit
import CoreVideo
import QuartzCore
import simd

// MARK: - Solver (a port of FilmEngine.measureAutoPrint)

/// The preview lab's print factors: one exposure multiplier, a
/// per-print-channel balance, and a contrast multiplier on the
/// stock's paper contrast - the same triple AutoPrintResult
/// carries, folded into a stock the same way
/// (FilmStock.applyingAutoPrint).
public struct PreviewPrintFactors: Equatable {
    public var exposure: Float = 1
    public var balance = SIMD3<Float>(1, 1, 1)
    public var contrast: Float = 1

    public init() {}
    public init(exposure: Float, balance: SIMD3<Float>, contrast: Float) {
        self.exposure = exposure
        self.balance = balance
        self.contrast = contrast
    }
}

/// Distribution summary of one preview negative (the 64x64
/// statistics grid), in the same terms FilmEngine's
/// DensityStatistics uses: luminance-eff percentiles, per-layer
/// median eff, and the brightest-quartile per-layer medians the
/// balance solve anchors on.
public struct PreviewDensityStats {
    public var effP10: Float
    public var effP50: Float
    public var effP92: Float
    /// Median eff per layer, in layer order (0, 1, 2).
    public var layerMedian: SIMD3<Float>
    /// Median eff per layer among the grid's brightest pixels
    /// (luminance eff in the top quartile); nil when too few
    /// bright samples were collected.
    public var brightLayerMedian: SIMD3<Float>?
}

public enum PreviewSolver {

    /// Summarise 64x64 density samples (raw density, layer order)
    /// into the statistics the solve consumes. Mirrors
    /// FilmEngine.densityStatistics: eff = density - dMin,
    /// print-weighted luminance eff (the middle layer alone for
    /// monochrome), exact sorted percentiles with linear
    /// interpolation, bright anchor = per-layer medians over the
    /// top luminance quartile (needs >= 50 samples; the grid
    /// yields ~1024).
    public static func densityStats(densitySamples: [SIMD3<Float>],
                                    layers: [FilmStock.Layer],
                                    monochrome: Bool) -> PreviewDensityStats? {
        guard !densitySamples.isEmpty, layers.count == 3 else { return nil }
        let dMin = SIMD3<Float>(layers[0].dMin, layers[1].dMin, layers[2].dMin)
        var lumSamples: [Float] = []
        var layerSamples: [[Float]] = [[], [], []]
        lumSamples.reserveCapacity(densitySamples.count)
        for i in 0..<3 { layerSamples[i].reserveCapacity(densitySamples.count) }
        for d in densitySamples {
            let eff = SIMD3<Float>(max(d.x - dMin.x, 0),
                                   max(d.y - dMin.y, 0),
                                   max(d.z - dMin.z, 0))
            let lum = monochrome
                ? eff.y
                : 0.2126 * eff.z + 0.7152 * eff.y + 0.0722 * eff.x
            lumSamples.append(lum)
            layerSamples[0].append(eff.x)
            layerSamples[1].append(eff.y)
            layerSamples[2].append(eff.z)
        }
        func percentile(of values: [Float], _ q: Double) -> Float {
            let sorted = values.sorted()
            let pos = q * Double(sorted.count - 1)
            let lo = Int(pos.rounded(.down))
            let hi = min(lo + 1, sorted.count - 1)
            let frac = Float(pos - Double(lo))
            return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
        }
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
        return PreviewDensityStats(
            effP10: percentile(of: lumSamples, 0.10),
            effP50: percentile(of: lumSamples, 0.50),
            effP92: percentile(of: lumSamples, 0.92),
            layerMedian: SIMD3<Float>(percentile(of: layerSamples[0], 0.5),
                                      percentile(of: layerSamples[1], 0.5),
                                      percentile(of: layerSamples[2], 0.5)),
            brightLayerMedian: brightLayerMedian)
    }

    /// The preview's negative metering: the engine's formula and
    /// target (FilmEngine.negMeterTargetLayerExposure, clamp
    /// [0.02, 8]) over the statistics grid's linear samples -
    /// p92 of the largest per-layer exposure the emulsion would
    /// see, stock exposureScale (user trim already folded into
    /// the effective stock) included. 1 when unmeasurable.
    public static func meteringFactor(linearSamples: [SIMD3<Float>],
                                      layers: [FilmStock.Layer],
                                      exposureScale: Float) -> Float {
        guard !linearSamples.isEmpty, layers.count == 3 else { return 1 }
        var layerMaxes: [Float] = []
        layerMaxes.reserveCapacity(linearSamples.count)
        for rgb in linearSamples {
            var layerMax: Float = 0
            for layer in layers {
                let e = (rgb.x * layer.sensitivity.x
                         + rgb.y * layer.sensitivity.y
                         + rgb.z * layer.sensitivity.z) * exposureScale
                if e > layerMax { layerMax = e }
            }
            layerMaxes.append(layerMax)
        }
        let sorted = layerMaxes.sorted()
        let p92 = sorted[min(Int(0.92 * Double(sorted.count - 1)), sorted.count - 1)]
        guard p92 > 1e-6 else { return 1 }
        let raw = FilmEngine.negMeterTargetLayerExposure / p92
        return min(max(raw, 0.02), 8.0)
    }

    /// The solver-lite: measureAutoPrint's solve, ported line for
    /// line in structure - the same paperDisplay mirror of
    /// printThrough, the same spread objective (target 0.65)
    /// under the same priority-ordered caps (key cap, then the
    /// 0.08 shadow cap), the same median-key exposure with the
    /// 0.93 highlight guard, the same cast-aimed balance at the
    /// same adaptive strength, the same clamps ([0.8, 2.0] grade,
    /// [0.2, 5] exposure, [0.6, 1.7] balance), and the same
    /// abstention when the user set the contrast. The differences
    /// are the input (64x64 feed statistics instead of ~192x192
    /// density samples) and the caller (results are smoothed and
    /// shown, not persisted). If the engine's solver changes,
    /// this port must change with it - the preview's promise is
    /// that it shows what the printer WILL do.
    public static func solve(stats: PreviewDensityStats,
                             stock: FilmStock,
                             userSetContrast: Bool) -> PreviewPrintFactors {
        let stockContrast = max(stock.paperContrast, 0.01)
        let gamma = max(stock.displayGamma, 0.01)
        let lift = min(max(stock.printLift, 0), 0.95)
        let bal = stock.printBalance
        let toe = stock.printToe
        // The solver's mirror of printThrough (paper H&D), exactly
        // as the engine's copy computes it. NOTE the direction:
        // gain multiplies paper EXPOSURE, so a larger exposure
        // factor makes a DARKER print.
        func paperDisplay(_ eff: Float, atContrast c: Float, gain: Float) -> Float {
            let e = toe > 1e-4 ? eff * eff / (eff + toe) : eff
            let pe = max(pow(Float(10), -e * c) * gain, Float(1e-6))
            let s = 0.5 * (1 + tanh(stock.paperSteepness * (log10(pe) - stock.paperCenter)))
            let p = stock.paperDMin + (stock.paperDMax - stock.paperDMin) * s
            let v = pow(Float(10), -p)
            return pow(lift + (1 - lift) * v, Float(1) / gamma)
        }

        let contrastMin: Float = 0.8
        let contrastMax: Float = 2.0
        let spreadTarget: Float = 0.65
        let shadowCap: Float = 0.08
        let keyTarget: Float = stock.printKey
        var contrastFactor: Float = 1
        let effP10 = stats.effP10
        let effP50 = stats.effP50
        let effP92 = stats.effP92
        let balLum = stock.monochrome
            ? bal.y
            : 0.2126 * bal.x + 0.7152 * bal.y + 0.0722 * bal.z
        func displayValue(_ eff: Float, atContrast c: Float, exposure e: Float) -> Float {
            paperDisplay(eff, atContrast: c, gain: balLum * e)
        }
        func medianExposureRaw(atContrast c: Float) -> Float {
            guard balLum > 1e-6 else { return 1 }
            if displayValue(effP50, atContrast: c, exposure: 0.02) < keyTarget { return 0.02 }
            if displayValue(effP50, atContrast: c, exposure: 50) > keyTarget { return 50 }
            var lo = log10(Float(0.02))
            var hi = log10(Float(50))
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
            // The key cap: the grade where the unclamped median
            // exposure crosses the 5.0 ceiling.
            var capK = contrastMax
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
            }
            if displaySpread(atK: capK) < spreadTarget {
                contrastFactor = capK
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
            // The shadow cap: p10 must not display above 0.08.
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
                    } else {
                        contrastFactor = capK
                    }
                }
            }
        }
        let contrast = stockContrast * contrastFactor

        // Exposure: the median term keys p50 at the stock's
        // printKey; the highlight guard (p92 -> 0.93) can only
        // push the factor UP (darker) from there; clamp [0.2, 5].
        var exposure: Float = 1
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
                if guardTerm > medianTerm { applied = guardTerm }
            }
            exposure = min(max(applied, 0.2), 5)
        }

        // Balance: cast-aimed, anchor = frame medians blended
        // with the brightest-quartile medians (0.4), each
        // channel's full correction bisected in display space,
        // applied at the adaptive strength (0.40 -> 0.15 as the
        // implied cast grows), clamped per channel to [0.6, 1.7].
        var balance = SIMD3<Float>(1, 1, 1)
        if !stock.monochrome {
            let brightWeight: Float = 0.4
            func anchor(_ median: Float, _ bright: Float?) -> Float {
                guard let bright else { return median }
                return (1 - brightWeight) * median + brightWeight * bright
            }
            let anchors = SIMD3<Float>(
                anchor(stats.layerMedian.z, stats.brightLayerMedian?.z),
                anchor(stats.layerMedian.y, stats.brightLayerMedian?.y),
                anchor(stats.layerMedian.x, stats.brightLayerMedian?.x))
            let castT = stock.printCastTarget
            let base = SIMD3<Float>(
                paperDisplay(anchors.x, atContrast: contrast, gain: bal.x * exposure),
                paperDisplay(anchors.y, atContrast: contrast, gain: bal.y * exposure),
                paperDisplay(anchors.z, atContrast: contrast, gain: bal.z * exposure))
            if base.x > 1e-4, base.y > 1e-4, base.z > 1e-4 {
                let geo = pow(base.x * base.y * base.z, Float(1) / Float(3))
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
                    fullCorrection(anchors.x, bal.x, geo * castT.x),
                    fullCorrection(anchors.y, bal.y, geo * castT.y),
                    fullCorrection(anchors.z, bal.z, geo * castT.z))
                let cast = max(abs(log(full.x)), abs(log(full.y)), abs(log(full.z)))
                let ramp = min(max((cast - 0.15) / (0.60 - 0.15), 0), 1)
                let strength = 0.40 - (0.40 - 0.15) * ramp
                func channel(_ k: Float) -> Float {
                    min(max(pow(k, strength), 0.6), 1.7)
                }
                balance = SIMD3<Float>(channel(full.x), channel(full.y), channel(full.z))
            }
        }
        return PreviewPrintFactors(exposure: exposure, balance: balance,
                                   contrast: contrastFactor)
    }
}

// MARK: - GPU renderer

/// Uniform block for the preview kernels. MUST match
/// PreviewUniforms in FilmKernels.metal field for field; every
/// field is a float4/uint4 so the layout is unambiguous.
private struct PreviewUniforms {
    var sens0 = SIMD4<Float>(repeating: 0)
    var sens1 = SIMD4<Float>(repeating: 0)
    var sens2 = SIMD4<Float>(repeating: 0)
    var hdA0 = SIMD4<Float>(repeating: 0)
    var hdA1 = SIMD4<Float>(repeating: 0)
    var hdA2 = SIMD4<Float>(repeating: 0)
    var hdB0 = SIMD4<Float>(repeating: 0)
    var hdB1 = SIMD4<Float>(repeating: 0)
    var hdB2 = SIMD4<Float>(repeating: 0)
    var halation = SIMD4<Float>(repeating: 0)
    var halationTint = SIMD4<Float>(repeating: 0)
    var halationWeights = SIMD4<Float>(repeating: 0)
    var print = SIMD4<Float>(repeating: 0)
    var print2 = SIMD4<Float>(repeating: 0)
    var paper = SIMD4<Float>(repeating: 0)
    var misc = SIMD4<Float>(repeating: 0)
    var grain = SIMD4<Float>(repeating: 0)
    var frame = SIMD4<UInt32>(repeating: 0)
}

/// The blur passes' uniform block, shared with the engine's
/// kernels (BlurUniforms in FilmKernels.metal is the same single
/// float4, so the preview reuses blurH/blurV unchanged).
private struct PreviewBlurUniforms {
    var radii = SIMD4<Float>(repeating: 0)
}

/// Owns the preview's Metal state: its own device/queue (never
/// the development engine's - FilmEngine instances are serialised
/// for develop() and the preview must never contend with them),
/// the pipelines compiled from the same FilmKernels source, and
/// the scratch textures. All rendering happens on the MTKView's
/// draw callback; the statistics readback happens on the
/// controller's solver queue after the command buffer completes.
private final class PreviewGPURenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    let textureCache: CVMetalTextureCache

    private let linearizePipeline: MTLComputePipelineState
    private let halationExtractPipeline: MTLComputePipelineState
    private let blurHPipeline: MTLComputePipelineState
    private let blurVPipeline: MTLComputePipelineState
    private let negativePipeline: MTLComputePipelineState
    private let printPipeline: MTLComputePipelineState
    private let statsPipeline: MTLComputePipelineState
    private let displayPipeline: MTLComputePipelineState

    // Scratch textures, (re)allocated when the feed size changes.
    private var linearTex: MTLTexture?
    private var densityTex: MTLTexture?
    private var printTex: MTLTexture?
    private var halationA: MTLTexture?
    private var halationB: MTLTexture?
    private var scratchForInput: (width: Int, height: Int) = (0, 0)

    /// The statistics grid the solver reads back: 64x64 density
    /// and linear samples, shared storage for the CPU read.
    private(set) var statsDensityTex: MTLTexture?
    private(set) var statsLinearTex: MTLTexture?
    static let statsSize = 64

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let textureCache = cache else { return nil }
        self.textureCache = textureCache

        // The kernels ship in the same asset-catalog data asset
        // the engine loads (see FilmEngine's convenience init).
        var source: String?
        #if canImport(UIKit)
        if let data = NSDataAsset(name: "FilmKernels")?.data,
           let text = String(data: data, encoding: .utf8) {
            source = text
        }
        #endif
        if source == nil {
            for bundle in [Bundle.main, Bundle(for: FilmEngine.self)] {
                if let url = bundle.url(forResource: "FilmKernels", withExtension: "metal"),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    source = text
                    break
                }
            }
        }
        guard let metalSource = source,
              let library = try? device.makeLibrary(source: metalSource, options: nil)
        else { return nil }

        func makePipeline(_ name: String) -> MTLComputePipelineState? {
            guard let function = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: function)
        }
        guard let linearize = makePipeline("previewLinearize"),
              let halationExtract = makePipeline("previewHalationExtract"),
              let blurH = makePipeline("blurH"),
              let blurV = makePipeline("blurV"),
              let negative = makePipeline("previewNegative"),
              let print = makePipeline("previewPrint"),
              let stats = makePipeline("previewStats"),
              let display = makePipeline("previewDisplay") else { return nil }
        self.linearizePipeline = linearize
        self.halationExtractPipeline = halationExtract
        self.blurHPipeline = blurH
        self.blurVPipeline = blurV
        self.negativePipeline = negative
        self.printPipeline = print
        self.statsPipeline = stats
        self.displayPipeline = display

        statsDensityTex = makeTexture(width: Self.statsSize, height: Self.statsSize,
                                      storage: .shared)
        statsLinearTex = makeTexture(width: Self.statsSize, height: Self.statsSize,
                                     storage: .shared)
        guard statsDensityTex != nil, statsLinearTex != nil else { return nil }
    }

    /// Preview processing size for a feed frame: the feed's own
    /// size scaled so the long edge is at most 720 px (was 960
    /// until 2026-12-21 - the smaller buffer roughly halves the
    /// per-frame GPU work, and the display pass upsamples it
    /// smoothly; Jared's frame-rate ask).
    static func previewSize(inputWidth: Int, inputHeight: Int) -> (width: Int, height: Int) {
        let longEdge = max(inputWidth, inputHeight)
        guard longEdge > 720 else { return (inputWidth, inputHeight) }
        let scale = 720.0 / Double(longEdge)
        return (max(2, Int((Double(inputWidth) * scale).rounded())),
                max(2, Int((Double(inputHeight) * scale).rounded())))
    }

    private func makeTexture(width: Int, height: Int,
                             storage: MTLStorageMode = .private) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = storage
        return device.makeTexture(descriptor: descriptor)
    }

    private func ensureScratch(inputWidth: Int, inputHeight: Int) -> Bool {
        if scratchForInput.width == inputWidth, scratchForInput.height == inputHeight,
           linearTex != nil {
            return true
        }
        let size = Self.previewSize(inputWidth: inputWidth, inputHeight: inputHeight)
        linearTex = makeTexture(width: size.width, height: size.height)
        densityTex = makeTexture(width: size.width, height: size.height)
        printTex = makeTexture(width: size.width, height: size.height)
        let halWidth = max(1, (size.width + 3) / 4)
        let halHeight = max(1, (size.height + 3) / 4)
        halationA = makeTexture(width: halWidth, height: halHeight)
        halationB = makeTexture(width: halWidth, height: halHeight)
        scratchForInput = (inputWidth, inputHeight)
        return linearTex != nil && densityTex != nil && printTex != nil
            && halationA != nil && halationB != nil
    }

    /// Encode one preview frame: linearize -> halation extract +
    /// spread -> negative -> print -> display into the drawable,
    /// plus the statistics pass when `includeStats` is set. The
    /// completion handler fires when the GPU is done with
    /// everything (the solver readback depends on it).
    func render(drawable: CAMetalDrawable,
                input: MTLTexture,
                uniforms: PreviewUniforms,
                halationBlurRadius: Float,
                includeStats: Bool,
                completion: @escaping () -> Void) {
        guard ensureScratch(inputWidth: input.width, inputHeight: input.height),
              let linear = linearTex, let density = densityTex,
              let print = printTex, let halA = halationA, let halB = halationB,
              let buffer = queue.makeCommandBuffer() else {
            completion()
            return
        }
        var u = uniforms

        func encode(_ pipeline: MTLComputePipelineState,
                    _ bind: (MTLComputeCommandEncoder) -> Void,
                    width: Int, height: Int) {
            guard let encoder = buffer.makeComputeCommandEncoder() else { return }
            encoder.setComputePipelineState(pipeline)
            bind(encoder)
            dispatch(encoder, pipeline: pipeline, width: width, height: height)
            encoder.endEncoding()
        }

        // 1. Linearize the processed feed at preview resolution.
        encode(linearizePipeline, { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(linear, index: 1)
        }, width: linear.width, height: linear.height)

        // 2. Halation: extract at quarter preview resolution,
        // spread wide with the shared separable blurs (red
        // channel only, as in the engine).
        encode(halationExtractPipeline, { encoder in
            encoder.setTexture(linear, index: 0)
            encoder.setTexture(halA, index: 1)
            encoder.setBytes(&u, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
        }, width: halA.width, height: halA.height)
        var blur = PreviewBlurUniforms()
        blur.radii = SIMD4<Float>(halationBlurRadius, 0, 0, 0)
        encode(blurHPipeline, { encoder in
            encoder.setTexture(halA, index: 0)
            encoder.setTexture(halB, index: 1)
            encoder.setBytes(&blur, length: MemoryLayout<PreviewBlurUniforms>.stride, index: 0)
        }, width: halA.width, height: halA.height)
        encode(blurVPipeline, { encoder in
            encoder.setTexture(halB, index: 0)
            encoder.setTexture(halA, index: 1)
            encoder.setBytes(&blur, length: MemoryLayout<PreviewBlurUniforms>.stride, index: 0)
        }, width: halA.width, height: halA.height)

        // 3. The negative (pointwise clean develop).
        encode(negativePipeline, { encoder in
            encoder.setTexture(linear, index: 0)
            encoder.setTexture(halA, index: 1)
            encoder.setTexture(density, index: 2)
            encoder.setBytes(&u, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
        }, width: density.width, height: density.height)

        // 4. The print (paper H&D + preview grain).
        encode(printPipeline, { encoder in
            encoder.setTexture(density, index: 0)
            encoder.setTexture(print, index: 1)
            encoder.setBytes(&u, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
        }, width: print.width, height: print.height)

        // 5. Present: aspect-fill into the drawable, matching the
        // raw preview layer's framing.
        encode(displayPipeline, { encoder in
            encoder.setTexture(print, index: 0)
            encoder.setTexture(drawable.texture, index: 1)
        }, width: drawable.texture.width, height: drawable.texture.height)

        // 6. Statistics for the solver (throttled by the caller):
        // grid-sample the raw feed against the halation map this
        // frame actually used.
        if includeStats, let statsDensity = statsDensityTex, let statsLinear = statsLinearTex {
            encode(statsPipeline, { encoder in
                encoder.setTexture(input, index: 0)
                encoder.setTexture(halA, index: 1)
                encoder.setTexture(statsDensity, index: 2)
                encoder.setTexture(statsLinear, index: 3)
                encoder.setBytes(&u, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
            }, width: statsDensity.width, height: statsDensity.height)
        }

        buffer.present(drawable)
        buffer.addCompletedHandler { _ in completion() }
        buffer.commit()
    }

    /// Dispatch a full 2D grid, with the threadgroup shape the
    /// engine uses (see FilmEngine.dispatch).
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

// MARK: - Controller

/// One feed frame, retained until the GPU is done with it: the
/// Metal texture, the CVMetalTexture that backs it, and the
/// pixel buffer itself.
private final class PreviewFrame {
    let texture: MTLTexture
    let cvTexture: CVMetalTexture
    let pixelBuffer: CVPixelBuffer

    init(texture: MTLTexture, cvTexture: CVMetalTexture, pixelBuffer: CVPixelBuffer) {
        self.texture = texture
        self.cvTexture = cvTexture
        self.pixelBuffer = pixelBuffer
    }
}

/// The preview's conductor: owns the video data output's
/// delegate, the MTKView's draw loop, the solver cadence and the
/// smoothed print factors. SwiftUI (CameraScreen) drives it:
/// setEnabled / update(stock:overrides:) / setGrainEnabled /
/// setPaused / refreshConnection. All mutable state is behind
/// `stateLock`; the GPU work itself is stateless per frame.
public final class FilmPreviewController: NSObject, ObservableObject, MTKViewDelegate,
                                          AVCaptureVideoDataOutputSampleBufferDelegate {

    private let renderer: PreviewGPURenderer?
    private let frameQueue = DispatchQueue(label: "film.preview.frames")
    private let solverQueue = DispatchQueue(label: "film.preview.solver")

    private let stateLock = NSLock()
    private var effectiveStock: FilmStock = .tungsten800T
    private var userSetContrast = false
    private var factors = PreviewPrintFactors()
    private var meteringFactor: Float = 1
    private var grainEnabled = false
    private var previewEnabled = false
    private var previewPaused = false
    private var solveInFlight = false
    private var lastSolveTime: CFTimeInterval = 0
    private var frameIndex: UInt32 = 0
    private var latestFrame: PreviewFrame?

    private weak var view: MTKView?
    private var session: AVCaptureSession?
    private var videoOutput: AVCaptureVideoDataOutput?

    public override init() {
        renderer = PreviewGPURenderer()
        super.init()
        if renderer == nil {
            AppLogger.shared.log(.warn, "Camera", "print preview: renderer unavailable (Metal or kernel compile failed)")
        }
    }

    /// True when the preview can run at all (Metal + kernels OK).
    /// The session-side requirement (a video data output) is
    /// checked at enable time.
    public var isAvailable: Bool { renderer != nil }

    // MARK: SwiftUI-facing controls

    /// Attach or detach the frame feed. The video data output
    /// itself is part of the session from configuration (see
    /// CameraEngine); only its delegate is attached here, so a
    /// disabled preview costs the session nothing.
    public func setEnabled(_ on: Bool, session: AVCaptureSession) {
        self.session = session
        if on {
            guard renderer != nil else { return }
            guard let output = session.outputs
                .compactMap({ $0 as? AVCaptureVideoDataOutput }).first else {
                AppLogger.shared.log(.warn, "Camera", "print preview: no video data output in the session - preview unavailable")
                return
            }
            videoOutput = output
            output.setSampleBufferDelegate(self, queue: frameQueue)
            refreshConnection()
            stateLock.lock(); previewEnabled = true; stateLock.unlock()
            AppLogger.shared.log(.info, "Camera", "print preview: on")
        } else {
            videoOutput?.setSampleBufferDelegate(nil, queue: nil)
            videoOutput = nil
            stateLock.lock()
            previewEnabled = false
            latestFrame = nil
            stateLock.unlock()
            AppLogger.shared.log(.info, "Camera", "print preview: off")
        }
        updateViewRunState()
    }

    /// The loaded stock + the current global Lab Controls, exactly
    /// as a capture would snapshot them: the effective stock is
    /// `overrides.applied(to: stock)`, and an explicit contrast
    /// override makes the solver abstain - the same rules the
    /// development queue applies (FilmRoll.swift).
    public func update(stock: FilmStock, overrides: FilmOverrides?) {
        let effective = overrides?.applied(to: stock) ?? stock
        stateLock.lock()
        effectiveStock = effective
        userSetContrast = overrides?.paperContrast != nil
        stateLock.unlock()
    }

    public func setGrainEnabled(_ on: Bool) {
        stateLock.lock(); grainEnabled = on; stateLock.unlock()
    }

    /// Pause rendering (roll sheet open, app backgrounded): the
    /// view stops drawing and incoming frames are dropped.
    public func setPaused(_ paused: Bool) {
        stateLock.lock(); previewPaused = paused; stateLock.unlock()
        updateViewRunState()
    }

    /// (Re)point the feed connection at the session's current
    /// camera: portrait rotation, mirrored for the front camera -
    /// the orientation the raw preview layer shows. Called on
    /// enable and whenever the active camera changes.
    public func refreshConnection() {
        guard let output = videoOutput,
              let connection = output.connection(with: .video) else { return }
        let position = (session?.inputs.first as? AVCaptureDeviceInput)?.device.position ?? .back
        let isFront = position == .front
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = isFront
        if #available(iOS 17.0, *) {
            connection.videoRotationAngle = isFront ? 270 : 90
        } else {
            connection.videoOrientation = .portrait
        }
    }

    // MARK: View attach

    public func attach(view: MTKView) {
        self.view = view
        view.device = renderer?.device
        view.delegate = self
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = false
        view.backgroundColor = .black
        view.isOpaque = true
        updateViewRunState()
    }

    public func detach(view: MTKView) {
        if self.view === view { self.view = nil }
        view.delegate = nil
    }

    private func updateViewRunState() {
        stateLock.lock()
        let running = previewEnabled && !previewPaused && renderer != nil
        stateLock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.view?.isPaused = !running
        }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate

    public func captureOutput(_ output: AVCaptureOutput,
                              didOutput sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        stateLock.lock()
        let active = previewEnabled && !previewPaused
        stateLock.unlock()
        guard active, let renderer,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, renderer.textureCache, pixelBuffer, nil,
            .bgra8Unorm,
            CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer),
            0, &cvTexture)
        guard status == kCVReturnSuccess, let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else { return }
        let frame = PreviewFrame(texture: texture, cvTexture: cvTexture,
                                 pixelBuffer: pixelBuffer)
        stateLock.lock()
        latestFrame = frame
        stateLock.unlock()
    }

    // MARK: MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard let renderer, let drawable = view.currentDrawable else { return }
        stateLock.lock()
        let frame = latestFrame
        let stock = effectiveStock
        let usc = userSetContrast
        let currentFactors = factors
        let metering = meteringFactor
        let grain = grainEnabled
        let active = previewEnabled && !previewPaused
        stateLock.unlock()
        guard active, let frame else { return }

        frameIndex &+= 1
        let layers = stock.monochrome
            ? Array(repeating: stock.layers[0], count: 3)
            : stock.layers
        // The effective print stock: the lab's factors folded
        // into the (already override-applied) stock, the same
        // fold development makes before printing.
        let printStock = stock.applyingAutoPrint(exposure: currentFactors.exposure,
                                                 balance: currentFactors.balance,
                                                 contrast: currentFactors.contrast)
        let uniforms = Self.makeUniforms(effectiveStock: stock,
                                         printStock: printStock,
                                         layers: layers,
                                         meteringFactor: metering,
                                         grainStrength: grain ? 0.55 : 0,
                                         frameIndex: frameIndex)
        // The halation spread in halation-map pixels: the stock's
        // radius is in full-resolution pixels and the map sits at
        // a quarter of the preview resolution.
        let preview = PreviewGPURenderer.previewSize(inputWidth: frame.texture.width,
                                                     inputHeight: frame.texture.height)
        let halationBlurRadius = frame.texture.width > 0
            ? stock.halationRadius * Float(max(1, preview.width / 4)) / Float(frame.texture.width)
            : 0

        // Solver cadence: a statistics pass every ~200 ms, never
        // overlapping a solve still reading the last one back.
        let now = CACurrentMediaTime()
        var includeStats = false
        stateLock.lock()
        if !solveInFlight, now - lastSolveTime >= 0.2 {
            includeStats = true
            solveInFlight = true
            lastSolveTime = now
        }
        stateLock.unlock()

        renderer.render(drawable: drawable, input: frame.texture,
                        uniforms: uniforms,
                        halationBlurRadius: halationBlurRadius,
                        includeStats: includeStats) { [weak self] in
            guard let self, includeStats else { return }
            self.solverQueue.async { self.runSolve() }
        }
    }

    // MARK: Solver loop

    /// Read the statistics textures back and advance the lab:
    /// metering first (it describes the density the statistics
    /// were made from), then the print solve. Both are smoothed
    /// toward their targets (geometric lerp 0.25 for the
    /// multiplicative factors, linear for the grade) so a
    /// swinging scene settles over ~a second instead of pumping
    /// frame to frame.
    private func runSolve() {
        defer {
            stateLock.lock(); solveInFlight = false; stateLock.unlock()
        }
        guard let renderer,
              let densityTex = renderer.statsDensityTex,
              let linearTex = renderer.statsLinearTex else { return }
        let densitySamples = Self.readSamples(densityTex)
        let linearSamples = Self.readSamples(linearTex)
        guard !densitySamples.isEmpty else { return }

        stateLock.lock()
        let stock = effectiveStock
        let usc = userSetContrast
        stateLock.unlock()
        let layers = stock.monochrome
            ? Array(repeating: stock.layers[0], count: 3)
            : stock.layers

        if !linearSamples.isEmpty {
            let target = PreviewSolver.meteringFactor(linearSamples: linearSamples,
                                                      layers: layers,
                                                      exposureScale: stock.exposureScale)
            stateLock.lock()
            meteringFactor = Self.geometricLerp(meteringFactor, target, 0.25)
            stateLock.unlock()
        }
        guard let stats = PreviewSolver.densityStats(densitySamples: densitySamples,
                                                     layers: layers,
                                                     monochrome: stock.monochrome)
        else { return }
        let target = PreviewSolver.solve(stats: stats, stock: stock,
                                         userSetContrast: usc)
        stateLock.lock()
        factors = PreviewPrintFactors(
            exposure: Self.geometricLerp(factors.exposure, target.exposure, 0.25),
            balance: SIMD3<Float>(
                Self.geometricLerp(factors.balance.x, target.balance.x, 0.25),
                Self.geometricLerp(factors.balance.y, target.balance.y, 0.25),
                Self.geometricLerp(factors.balance.z, target.balance.z, 0.25)),
            contrast: factors.contrast + (target.contrast - factors.contrast) * 0.25)
        stateLock.unlock()
    }

    /// Read a shared-storage rgba16Float texture back as RGB
    /// sample triples (the statistics textures are 64x64).
    private static func readSamples(_ texture: MTLTexture) -> [SIMD3<Float>] {
        let width = texture.width
        let height = texture.height
        var raw = [UInt16](repeating: 0, count: width * height * 4)
        raw.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: width * 8,
                             from: MTLRegionMake2D(0, 0, width, height),
                             mipmapLevel: 0)
        }
        var samples: [SIMD3<Float>] = []
        samples.reserveCapacity(width * height)
        for i in 0..<(width * height) {
            samples.append(SIMD3<Float>(halfToFloat(raw[i * 4]),
                                        halfToFloat(raw[i * 4 + 1]),
                                        halfToFloat(raw[i * 4 + 2])))
        }
        return samples
    }

    /// IEEE 754 half -> float, by hand (same implementation as
    /// FilmEngine's CPU sampler, kept local so the preview does
    /// not reach into the engine's privates).
    private static func halfToFloat(_ bits: UInt16) -> Float {
        let sign: Float = (bits & 0x8000) != 0 ? -1 : 1
        let exponent = Int((bits >> 10) & 0x1F)
        let fraction = Float(bits & 0x3FF) / 1024
        switch exponent {
        case 0:
            return sign * fraction * Float(0.00006103515625)
        case 31:
            return fraction == 0 ? sign * .infinity : .nan
        default:
            return sign * (1 + fraction) * pow(Float(2), Float(exponent - 15))
        }
    }

    /// Multiplicative smoothing: move `current` toward `target`
    /// by the fraction `t` in log space, so equal steps mean
    /// equal ratios and the preview never pumps linearly.
    private static func geometricLerp(_ current: Float, _ target: Float, _ t: Float) -> Float {
        guard current > 1e-6, target > 1e-6 else {
            return current + (target - current) * t
        }
        return current * pow(target / current, t)
    }

    /// Build the preview uniforms from the effective stock (the
    /// negative's parameters) and the effective print stock (the
    /// same stock with the lab factors folded in) - the split
    /// mirrors FilmEngine's expose/print uniform construction.
    private static func makeUniforms(effectiveStock: FilmStock,
                                     printStock: FilmStock,
                                     layers: [FilmStock.Layer],
                                     meteringFactor: Float,
                                     grainStrength: Float,
                                     frameIndex: UInt32) -> PreviewUniforms {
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
        var u = PreviewUniforms()
        u.sens0 = sens(layers[0]); u.sens1 = sens(layers[1]); u.sens2 = sens(layers[2])
        u.hdA0 = hdA(layers[0]);   u.hdA1 = hdA(layers[1]);   u.hdA2 = hdA(layers[2])
        u.hdB0 = hdB(layers[0]);   u.hdB1 = hdB(layers[1]);   u.hdB2 = hdB(layers[2])
        u.halation = SIMD4<Float>(effectiveStock.halationStrength,
                                  effectiveStock.halationThreshold, 0, 0)
        u.halationTint = SIMD4<Float>(effectiveStock.halationTint.x,
                                      effectiveStock.halationTint.y,
                                      effectiveStock.halationTint.z, 0)
        u.halationWeights = SIMD4<Float>(effectiveStock.halationLayerWeights.x,
                                         effectiveStock.halationLayerWeights.y,
                                         effectiveStock.halationLayerWeights.z, 0)
        u.print = SIMD4<Float>(printStock.printBalance.x, printStock.printBalance.y,
                               printStock.printBalance.z, printStock.paperContrast)
        u.print2 = SIMD4<Float>(1.0 / max(printStock.displayGamma, 0.01),
                                printStock.printLift, printStock.printToe, 0)
        u.paper = SIMD4<Float>(printStock.paperDMin, printStock.paperDMax,
                               printStock.paperCenter, printStock.paperSteepness)
        // misc.x is the ONE exposure scale the emulsion receives:
        // the stock's exposureScale (user trim folded in) times
        // the preview metering factor - the engine's arrangement.
        u.misc = SIMD4<Float>(effectiveStock.exposureScale * meteringFactor,
                              effectiveStock.monochrome ? 1 : 0, 0, 0)
        u.grain = SIMD4<Float>(grainStrength, 0, 0, 0)
        u.frame = SIMD4<UInt32>(frameIndex, 0, 0, 0)
        return u
    }
}

// MARK: - SwiftUI view

/// The preview surface: an MTKView the controller drives. It
/// never takes touches (`.allowsHitTesting(false)` at the call
/// site as well) - the raw preview layer underneath keeps its
/// tap-to-focus and swipe gestures; this view only replaces what
/// the viewfinder SHOWS.
public struct FilmPreviewView: UIViewRepresentable {
    public let controller: FilmPreviewController

    public init(controller: FilmPreviewController) {
        self.controller = controller
    }

    public func makeCoordinator() -> FilmPreviewController { controller }

    public func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        controller.attach(view: view)
        return view
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {}

    public static func dismantleUIView(_ uiView: MTKView,
                                       coordinator: FilmPreviewController) {
        coordinator.detach(view: uiView)
    }
}
