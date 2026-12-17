//
//  GrainField.swift
//  Film simulation engine — procedural grain field for the cloud viewer
//
//  The engine never materialises individual crystals: per pixel-layer it
//  draws ONE Poisson sample (the activated-crystal count) from a splitmix
//  stream seeded by the pixel's global coordinates, the layer index and
//  the per-photo seed, and folds that count straight into density. The
//  grain cloud viewer (GrainCloudView) wants the opposite — discrete
//  grains it can fly through — so this file re-runs the same statistics
//  in the opposite direction:
//
//    * For every pixel-layer in a requested region of the PRINT, the
//      layer density is recovered (approximately) from the developed
//      print itself — see PrintDensitySampler, which inverts the
//      printThrough kernel.
//    * Density is inverted through the layer's H&D curve back to an
//      activated fraction f, giving the Poisson mean n·f the engine
//      would have used (n = crystals per pixel).
//    * The count is drawn from the SAME splitmix discipline as
//      FilmKernels.metal: the stream starts at pixelSeed(x, y, layer,
//      seed) and the Poisson draw is the stream's first consumer,
//      exactly as in the kernel's layerDensity().
//
//  Placement from truth (2026-12-16 rebuild): the first build placed
//  each pixel's grains uniformly at random inside the pixel. The
//  aggregate was statistically similar to the print's grain but not
//  THIS print's grain — during the print -> particle crossfade the
//  two textures visibly disagreed, because the particle clumps sat
//  in different places than the print's clumps. Now, at stride 1,
//  each developed grain's position is chosen by rejection sampling
//  against the shot's own recovered activation field, sampled
//  bilinearly at sub-pixel positions inside the layer's diffusion
//  neighbourhood: grains migrate onto the print's actual density
//  peaks, so the particle layer's intensity field IS the print's
//  field, clumps included. Counts per pixel are unchanged (the
//  budget math is untouched); only the within-neighbourhood
//  placement is density-weighted. Sprite diameters come from
//  GrainScaleCalibration (the shot's measured clump scale), and on
//  monochrome stocks each developed grain carries the print's own
//  local colour (see the `tint` on FilmGrain).
//
//  Because the draws are seeded per pixel-layer, the field is fully
//  deterministic: the same region always enumerates the same grains, at
//  any zoom, without storing anything.
//
//  Two honest approximations, both consequences of what the app keeps:
//    1. The engine seeds its streams in full-sensor space and the print
//       is a centre crop of that frame; the crop offset is not stored
//       on the shot. The viewer therefore re-simulates in PRINT space
//       with the same seed and discipline — statistically identical
//       grain, not a bit-exact replay of the sensor-space streams.
//    2. The recovered densities come from inverting the finished print,
//       so they are the post-diffusion densities the printer saw, and
//       the inversion is approximate where the print clipped. The
//       resulting counts are right in distribution, which is all the
//       cloud needs. (The stored CMY separations triptych was
//       considered as the density source instead — it is a genuine
//       per-layer density record, but its panels are slimmed to
//       <=1600 px, composed with labels burned in, rendered in
//       full-frame (pre-crop) space, and not guaranteed to exist;
//       the print inversion is full-resolution and registered to
//       the base texture by construction. See GRAINCLOUD-NOTES.md.)
//

import Foundation
import CoreGraphics
import ImageIO
import simd

/// Layer densities at one print pixel: components are layers 0, 1, 2
/// (blue-, green-, red-sensitive) in engine density units.
public typealias LayerDensitySampler = (_ x: Int, _ y: Int) -> SIMD3<Float>

// MARK: - Splitmix stream (mirror of FilmKernels.metal)

/// A word-for-word Swift port of the RNG in FilmKernels.metal
/// (rngNext / randUniform / randGaussian / pixelSeed / poissonSample).
/// All arithmetic is UInt32 wrapping, exactly as in Metal's uint math,
/// so a stream seeded the same way produces the same sequence.
public struct SplitMixStream {
    public var state: UInt32

    public init(state: UInt32) { self.state = state }

    public mutating func next() -> UInt32 {
        state &+= 0x9E3779B9
        var z = state
        z = (z ^ (z >> 16)) &* 0x85EBCA6B
        z = (z ^ (z >> 13)) &* 0xC2B2AE3D
        return z ^ (z >> 16)
    }

    /// Uniform in [0, 1): top 24 bits of the next word.
    public mutating func uniform() -> Float {
        Float(next() >> 8) * (1.0 / 16777216.0)
    }

    /// Standard normal via Box-Muller, as in the kernel.
    public mutating func gaussian() -> Float {
        let u1 = max(uniform(), Float(1e-7))
        let u2 = uniform()
        return sqrt(-2.0 * log(u1)) * cos(Float(6.28318530718) * u2)
    }

    /// The per-pixel-layer stream seed, identical to the kernel's
    /// pixelSeed(): a multiply-xorshift hash of the photo seed and the
    /// pixel's GLOBAL coordinates and layer.
    public static func pixelSeed(x: UInt32, y: UInt32, layer: UInt32, seed: UInt32) -> UInt32 {
        var h = seed ^ (x &* 0x9E3779B1) ^ (y &* 0x85EBCA77) ^ (layer &* 0x27D4EB2F)
        h ^= h >> 15
        h &*= 0x2C1B3C6D
        h ^= h >> 12
        h &*= 0x297A2D39
        h ^= h >> 15
        return h
    }

    /// Poisson draw, mirroring the kernel's poissonSample(): exact
    /// Knuth sampler below lambda 30, normal approximation above. The
    /// kernel returns a float count; the normal branch is rounded here
    /// because the viewer needs a whole number of grains.
    public static func poisson(lambda: Float, stream: inout SplitMixStream) -> Int {
        if lambda <= 0 { return 0 }
        if lambda < 30 {
            let L = exp(-lambda)
            var p: Float = 1
            var k = 0
            repeat {
                k += 1
                p *= stream.uniform()
            } while p > L && k < 200
            return k - 1
        }
        let g = stream.gaussian()
        return max(Int((lambda + sqrt(lambda) * g).rounded()), 0)
    }
}

// MARK: - Grain

/// One discrete grain in the emulsion slab, in print-pixel space.
public struct FilmGrain {
    /// Sub-pixel position in print pixels (x right, y down, as in the
    /// print file).
    public var x: Float
    public var y: Float
    /// Depth inside the slab, in stratum units (see
    /// GrainField.stratumThickness): layer 0 occupies [0, T), layer 1
    /// [T, 2T), layer 2 [2T, 3T). Zero is the emulsion's top surface
    /// (the blue-sensitive layer, as in real colour film).
    public var z: Float
    /// Sprite diameter in print pixels (the dye cloud's size, not the
    /// bare crystal's, for developed grains).
    public var size: Float
    /// Emulsion layer, 0 (blue-sensitive) ... 2 (red-sensitive).
    public var layer: Int
    /// True for a developed crystal (a dye cloud carrying image
    /// density); false for a latent, never-activated crystal, rendered
    /// faint for depth.
    public var developed: Bool
    /// The print's own sRGB colour at this grain's position (0...1
    /// per channel), sampled from the print at enumeration time.
    /// Only meaningful for developed grains on monochrome stocks,
    /// where the single silver absorber's colour IS the print's
    /// local colour (sepia prints grow sepia grains); (1, 1, 1) —
    /// untinted — elsewhere. See GrainCloudView.makeInstances.
    public var tint: SIMD3<Float>

    public init(x: Float, y: Float, z: Float, size: Float, layer: Int, developed: Bool,
                tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
        self.x = x
        self.y = y
        self.z = z
        self.size = size
        self.layer = layer
        self.developed = developed
        self.tint = tint
    }
}

// MARK: - Grain field

public struct GrainField {

    /// Thickness of one layer's stratum in the slab, in depth units
    /// (treated as print-pixel equivalents by the renderer, so the
    /// whole emulsion is 3 * 6 = 18 units thick against a 2688x4032
    /// print — thin, like real film).
    public static let stratumThickness: Float = 6

    public let seed: UInt32
    public let stock: FilmStock

    /// Developed-grain sprite diameter per layer, in print pixels:
    /// the size of the dye cloud as it appears IN THE PRINT. Seeded
    /// from the stock's nominal (crystalSize x dyeSpread x 0.7, the
    /// pre-rebuild formula) and replaced by the shot's measured
    /// clump scale when GrainScaleCalibration has run (the viewer
    /// measures once per shot at load). The plan's coverage model in
    /// the viewer reads the same values, so enumeration and
    /// compositing never disagree about sprite area.
    public let cloudDiameter: SIMD3<Float>

    public init(seed: UInt32, stock: FilmStock, cloudDiameter: SIMD3<Float>? = nil) {
        self.seed = seed
        self.stock = stock
        self.cloudDiameter = cloudDiameter ?? Self.nominalCloudDiameter(stock: stock)
    }

    /// The stock-only sprite diameter per layer (pre-calibration):
    /// crystal diameter grown by the dye-diffusion radius, x0.7 —
    /// the formula the first build shipped with.
    public static func nominalCloudDiameter(stock: FilmStock) -> SIMD3<Float> {
        SIMD3<Float>(
            stock.layers[0].crystalSize * max(stock.layers[0].dyeSpread, 1) * 0.7,
            stock.layers[1].crystalSize * max(stock.layers[1].dyeSpread, 1) * 0.7,
            stock.layers[2].crystalSize * max(stock.layers[2].dyeSpread, 1) * 0.7)
    }

    /// The result of one enumeration pass.
    public struct Enumeration {
        public var grains: [FilmGrain]
        /// True when maxGrains stopped the pass early (the region's
        /// remaining pixels were not enumerated).
        public var truncated: Bool
        public var pixelStride: Int
        public var representation: Float
    }

    /// Recover the activated-crystal fraction f for one layer from its
    /// density, by inverting the H&D curve and then the activation
    /// curve p = 1 - exp(-E * speed) — the exact inverses of the
    /// kernel's layerDensity() steps 4 and 2.
    public static func activationFraction(density: Float, layer: FilmStock.Layer) -> Float {
        let span = max(layer.dMax - layer.dMin, Float(1e-4))
        let normalised = min(max((density - layer.dMin) / span, 0), 1)
        // D = dMin + span * t^gamma  ->  t = normalised^(1/gamma)
        let t = pow(normalised, Float(1) / layer.gamma)
        let logE = layer.toe + t * (layer.shoulder - layer.toe)
        let effectiveExposure = pow(Float(10), logE)
        let f = 1 - exp(-effectiveExposure * layer.speed)
        return min(max(f, 0), Float(0.9999))
    }

    /// Expected rendered grains per print pixel (all layers, developed
    /// + latent) for a pixel with the given layer densities. The viewer
    /// averages this over a sample grid to pick a representation
    /// fraction that respects its instance cap.
    public static func expectedGrainsPerPixel(density: SIMD3<Float>, stock: FilmStock,
                                              latentFraction: Float) -> Float {
        var total: Float = 0
        for layer in 0..<3 {
            let params = stock.layers[layer]
            let n = params.crystalsPerPixel
            let f = activationFraction(density: density[layer], layer: params)
            total += n * f                    // developed
            total += (n - n * f) * latentFraction // latent
        }
        return total
    }

    /// Enumerate the grains for one region of the print.
    ///
    /// - Parameters:
    ///   - region: the region in print pixels (may extend past the
    ///     image; it is clamped).
    ///   - pixelStride: enumerate every `pixelStride`-th pixel and let
    ///     each sampled pixel stand for a pixelStride x pixelStride
    ///     block: its Poisson mean is scaled by the block area and its
    ///     grains are spread over the block. Stride 1 is the engine's
    ///     own per-pixel discipline; larger strides cut CPU work at
    ///     wide views, where `representation` does the real capping.
    ///   - representation: fraction of the activated population to
    ///     materialise (0 < r <= 1). Below 1 the per-pixel mean is
    ///     scaled by r before the draw (so the stream discipline is
    ///     unchanged, only the mean), and grain sizes grow by
    ///     1/sqrt(r) to keep some of the cloud's coverage — but the
    ///     growth is capped at 1.75x (see sizeCompensation below):
    ///     beyond that the sprites stop reading as grains and start
    ///     reading as blobs, and the coverage shortfall is the
    ///     viewer's problem to solve (it keeps the print underneath
    ///     until the fraction is high enough to take over).
    ///   - latentFraction: fraction of the UNactivated population to
    ///     also materialise as faint latent grains (0 disables). They
    ///     come from a separate stream (seeded with layer + 11) so
    ///     toggling them never moves a developed grain.
    ///   - density: per-pixel layer densities (PrintDensitySampler).
    ///   - colorSampler: the print's own sRGB colour at a pixel
    ///     (PrintDensitySampler.colorSampler). Developed grains on
    ///     monochrome stocks are tinted with it; pass nil for
    ///     colour stocks, whose grains keep their dye colours.
    ///   - maxGrains: hard stop; the pass ends early and reports
    ///     `truncated` rather than exceeding the budget.
    ///
    /// Two placement paths, same counts and budget either way:
    ///   * Stride 1 (the coordinator picks stride 1 once the region
    ///     is under its ~160k-pixel sampling budget — the whole
    ///     hand-off range and everything deeper): the tiled path.
    ///     The explicit area bound below is a backstop; in practice
    ///     the stride condition is the binding one, so the path
    ///     switch coincides with the existing stride/tier
    ///     transition rather than adding a new seam.
    ///     The region's activation field is materialised once (plus
    ///     a diffusion-radius border), and each developed grain's
    ///     position is rejection-sampled against that field inside
    ///     its home pixel's diffusion neighbourhood, so clusters
    ///     land on the print's real clumps (see the file header).
    ///   * Anything wider (stride > 1, grains barely faded in and
    ///     the print carrying the texture): the original per-pixel
    ///     path, uniform placement inside each stride block.
    public func enumerate(region: CGRect,
                          imageWidth: Int, imageHeight: Int,
                          pixelStride: Int,
                          representation: Float,
                          latentFraction: Float,
                          density: LayerDensitySampler,
                          colorSampler: ((Int, Int) -> SIMD3<Float>)? = nil,
                          maxGrains: Int) -> Enumeration {
        let stride = max(1, pixelStride)
        let rep = min(max(representation, 0.0001), 1)
        // Coverage compensation for sub-sampling, deliberately
        // small: the first build capped this at 8x, and at moderate
        // magnification (where rep collapses to ~0.001-0.01 because
        // the viewport still holds ~1e8 real grains) that produced
        // 17-28 print-pixel sprites - screen-filling blobs whose
        // stacks saturated to the top layer's colour (device test,
        // 2026-12-15). Grain size must stay tied to the physical
        // crystal/cloud size; 1.75x is a modest nod to coverage.
        let sizeCompensation = rep < 1 ? min(1 / sqrt(rep), 1.75) : 1
        let blockArea = Float(stride * stride)

        let x0 = max(0, Int(region.minX.rounded(.down)))
        let y0 = max(0, Int(region.minY.rounded(.down)))
        let x1 = min(imageWidth, Int(region.maxX.rounded(.up)))
        let y1 = min(imageHeight, Int(region.maxY.rounded(.up)))
        guard x1 > x0, y1 > y0, maxGrains > 0 else {
            return Enumeration(grains: [], truncated: false,
                               pixelStride: stride, representation: rep)
        }

        // Tiled placement path (see the doc comment above). The
        // tile build costs one density inversion per region texel
        // (plus border) — the same count the legacy path spends on
        // the region's pixels — and replaces every per-grain
        // density call with a bilinear tile read.
        if stride == 1, (x1 - x0) * (y1 - y0) <= 262_144,
           imageWidth >= 8, imageHeight >= 8 {
            return enumerateTiled(x0: x0, y0: y0, x1: x1, y1: y1,
                                  imageWidth: imageWidth, imageHeight: imageHeight,
                                  representation: rep,
                                  sizeCompensation: sizeCompensation,
                                  latentFraction: latentFraction,
                                  density: density,
                                  colorSampler: colorSampler,
                                  maxGrains: maxGrains)
        }

        var grains: [FilmGrain] = []
        // Rough reservation only; the cap is the real bound.
        grains.reserveCapacity(min(maxGrains, 65_536))
        var truncated = false

        // The stride lattice is anchored to the IMAGE grid, not to
        // the region: the walk starts at the first multiple of
        // `stride` at or below the region's clamped origin, so the
        // sampled pixels are the same set of image pixels whatever
        // region a regeneration happens to cover. Region-anchored,
        // a one-pixel pan flipped the lattice's parity at stride 2
        // and the whole sampled field changed phase on the settle
        // regeneration (device test, 2026-12-16).
        let latticeX = (x0 / stride) * stride
        let latticeY = (y0 / stride) * stride

        outer: for gy in Swift.stride(from: latticeY, to: y1, by: stride) {
            for gx in Swift.stride(from: latticeX, to: x1, by: stride) {
                let densities = density(gx, gy)
                for layer in 0..<3 {
                    let params = stock.layers[layer]
                    let n = params.crystalsPerPixel
                    let f = Self.activationFraction(density: densities[layer], layer: params)
                    let zBase = Float(layer) * Self.stratumThickness

                    // Developed grains: the count is the FIRST draw
                    // from the pixel-layer stream, exactly as the
                    // kernel draws it; positions follow in the stream.
                    let developedMean = n * f * blockArea * rep
                    if developedMean > 0 {
                        var stream = SplitMixStream(state: SplitMixStream.pixelSeed(
                            x: UInt32(gx), y: UInt32(gy), layer: UInt32(layer), seed: seed))
                        let count = SplitMixStream.poisson(lambda: developedMean, stream: &stream)
                        let cloudSize = cloudDiameter[layer] * sizeCompensation
                        for _ in 0..<count {
                            let u = stream.uniform()
                            let v = stream.uniform()
                            let w = stream.uniform()
                            let jitter = 0.8 + 0.4 * stream.uniform()
                            let px = Float(gx) + u * Float(stride)
                            let py = Float(gy) + v * Float(stride)
                            grains.append(FilmGrain(
                                x: px,
                                y: py,
                                z: zBase + w * Self.stratumThickness,
                                size: cloudSize * jitter,
                                layer: layer,
                                developed: true,
                                tint: colorSampler?(Int(px), Int(py))
                                    ?? SIMD3<Float>(1, 1, 1)))
                            if grains.count >= maxGrains { truncated = true; break outer }
                        }
                    }

                    // Latent grains: the crystals that never saw a
                    // photon. Decorative depth at a fraction of their
                    // true (huge) population, from their own stream.
                    if latentFraction > 0 {
                        let latentMean = (n - n * f) * latentFraction * blockArea * rep
                        if latentMean > 0 {
                            var stream = SplitMixStream(state: SplitMixStream.pixelSeed(
                                x: UInt32(gx), y: UInt32(gy), layer: UInt32(layer + 11), seed: seed))
                            let count = SplitMixStream.poisson(lambda: latentMean, stream: &stream)
                            let crystalSize = params.crystalSize * 0.9 * sizeCompensation
                            for _ in 0..<count {
                                let u = stream.uniform()
                                let v = stream.uniform()
                                let w = stream.uniform()
                                let jitter = 0.8 + 0.4 * stream.uniform()
                                grains.append(FilmGrain(
                                    x: Float(gx) + u * Float(stride),
                                    y: Float(gy) + v * Float(stride),
                                    z: zBase + w * Self.stratumThickness,
                                    size: crystalSize * jitter,
                                    layer: layer,
                                    developed: false))
                                if grains.count >= maxGrains { truncated = true; break outer }
                            }
                        }
                    }
                }
            }
        }

        return Enumeration(grains: grains, truncated: truncated,
                           pixelStride: stride, representation: rep)
    }

    /// The stride-1 placement path: positions sampled from the
    /// shot's own recovered activation field.
    ///
    /// The region (plus a border of the widest layer's diffusion
    /// radius + 1) is inverted ONCE into an activation-fraction
    /// tile — one density inversion per tile texel, the same count
    /// the legacy path would spend on the region's pixels — and
    /// every later sample is a bilinear read of that tile. Per
    /// pixel-layer the Poisson count still comes first from the
    /// pixel's own stream (identical discipline and budget to the
    /// legacy path); what changes is where each grain lands: up to
    /// four candidate positions are drawn uniformly from the
    /// diffusion window around the pixel (radius = the layer's
    /// dyeSpread, the distance this pixel's dye actually travels
    /// in the print) and accepted with probability
    /// f(candidate)/fMax(window), falling back to the densest
    /// candidate. The resulting point process has intensity
    /// proportional to the print's own activation field sampled
    /// continuously — the particle layer and the print are two
    /// renderings of the same field, which is what makes the
    /// crossfade between them seamless. Latent grains keep the
    /// legacy uniform placement: unexposed crystals really are
    /// uniformly distributed; only activation has structure.
    private func enumerateTiled(x0: Int, y0: Int, x1: Int, y1: Int,
                                imageWidth: Int, imageHeight: Int,
                                representation rep: Float,
                                sizeCompensation: Float,
                                latentFraction: Float,
                                density: LayerDensitySampler,
                                colorSampler: ((Int, Int) -> SIMD3<Float>)?,
                                maxGrains: Int) -> Enumeration {
        // --- Build the activation tile ---
        let maxSpread = stock.layers.map(\.dyeSpread).max() ?? 1
        let border = Int(maxSpread.rounded(.up)) + 1
        let tx0 = max(0, x0 - border)
        let ty0 = max(0, y0 - border)
        let tx1 = min(imageWidth, x1 + border)
        let ty1 = min(imageHeight, y1 + border)
        let tw = tx1 - tx0
        let th = ty1 - ty0
        var tile = [SIMD3<Float>](repeating: .zero, count: tw * th)
        for ty in 0..<th {
            for tx in 0..<tw {
                let d = density(tx0 + tx, ty0 + ty)
                tile[ty * tw + tx] = SIMD3<Float>(
                    Self.activationFraction(density: d.x, layer: stock.layers[0]),
                    Self.activationFraction(density: d.y, layer: stock.layers[1]),
                    Self.activationFraction(density: d.z, layer: stock.layers[2]))
            }
        }

        /// Activation fraction of one layer at a continuous image
        /// position, bilinear over texel (pixel) centres.
        func fieldAt(_ layer: Int, _ fx: Float, _ fy: Float) -> Float {
            let gx = min(max(fx - 0.5 - Float(tx0), 0), Float(tw) - 1.001)
            let gy = min(max(fy - 0.5 - Float(ty0), 0), Float(th) - 1.001)
            let ix = Int(gx)
            let iy = Int(gy)
            let fxr = gx - Float(ix)
            let fyr = gy - Float(iy)
            let i00 = tile[iy * tw + ix][layer]
            let i10 = tile[iy * tw + ix + 1][layer]
            let i01 = tile[(iy + 1) * tw + ix][layer]
            let i11 = tile[(iy + 1) * tw + ix + 1][layer]
            return (i00 * (1 - fxr) + i10 * fxr) * (1 - fyr)
                 + (i01 * (1 - fxr) + i11 * fxr) * fyr
        }

        // Per-layer sliding-window maxima of the tile, each with
        // its layer's own diffusion radius — the rejection
        // sampler's normaliser, precomputed ONCE per layer with a
        // separable deque sliding maximum (O(1) amortised per
        // texel per pass). The first version of this path scanned
        // the whole (2r+1)^2 window for every pixel-layer of the
        // region: at hand-off magnifications, where the region is
        // ~10^5 pixels, that was ~10^7-10^8 texel reads per
        // regeneration, a settle regen could take seconds, and
        // its completion was then discarded for arriving after
        // the next gesture — the viewer rode a stale wide-view
        // plan deep into a dive (device test, 2026-12-16). The
        // values are identical to the scan's: for every in-region
        // pixel the window lies fully inside the tile (the border
        // is the widest radius + 1), and at the tile's own edge
        // both clip the window the same way.
        let maxTile: [[Float]] = (0..<3).map { layer in
            let radius = max(1, Int(stock.layers[layer].dyeSpread.rounded(.up)))
            return Self.slidingWindowMax(tile: tile, layer: layer,
                                         width: tw, height: th, radius: radius)
        }

        /// Densest activation in the diffusion window around a
        /// pixel — the rejection sampler's normaliser. A single
        /// read of the precomputed max tile (the window radius is
        /// the layer's, baked in at build time; the `radius`
        /// argument is the caller's copy of it, kept for clarity).
        func fieldMax(_ layer: Int, _ cx: Int, _ cy: Int, radius: Int) -> Float {
            let ix = min(max(cx - tx0, 0), tw - 1)
            let iy = min(max(cy - ty0, 0), th - 1)
            return maxTile[layer][iy * tw + ix]
        }

        var grains: [FilmGrain] = []
        grains.reserveCapacity(min(maxGrains, 65_536))
        var truncated = false

        outer: for gy in y0..<y1 {
            for gx in x0..<x1 {
                let home = tile[(gy - ty0) * tw + (gx - tx0)]
                for layer in 0..<3 {
                    let params = stock.layers[layer]
                    let n = params.crystalsPerPixel
                    let f = home[layer]
                    let zBase = Float(layer) * Self.stratumThickness

                    // Developed grains: count first from the
                    // pixel-layer stream, as ever; positions by
                    // rejection sampling against the field.
                    let developedMean = n * f * rep
                    if developedMean > 0 {
                        var stream = SplitMixStream(state: SplitMixStream.pixelSeed(
                            x: UInt32(gx), y: UInt32(gy), layer: UInt32(layer), seed: seed))
                        let count = SplitMixStream.poisson(lambda: developedMean, stream: &stream)
                        if count > 0 {
                            let radius = max(params.dyeSpread, 1)
                            let aMax = fieldMax(layer, gx, gy,
                                                radius: Int(radius.rounded(.up)))
                            let cloudSize = cloudDiameter[layer] * sizeCompensation
                            let centreX = Float(gx) + 0.5
                            let centreY = Float(gy) + 0.5
                            for _ in 0..<count {
                                var bestX = centreX
                                var bestY = centreY
                                var bestF: Float = -1
                                var placedX: Float?
                                var placedY: Float = 0
                                for _ in 0..<4 {
                                    let cx = min(max(centreX + (stream.uniform() * 2 - 1) * radius, 0),
                                                 Float(imageWidth) - 0.001)
                                    let cy = min(max(centreY + (stream.uniform() * 2 - 1) * radius, 0),
                                                 Float(imageHeight) - 0.001)
                                    let cf = fieldAt(layer, cx, cy)
                                    if cf > bestF { bestF = cf; bestX = cx; bestY = cy }
                                    if aMax <= 1e-6 || stream.uniform() * aMax <= cf {
                                        placedX = cx
                                        placedY = cy
                                        break
                                    }
                                }
                                let px = placedX ?? bestX
                                let py = placedX != nil ? placedY : bestY
                                let w = stream.uniform()
                                let jitter = 0.8 + 0.4 * stream.uniform()
                                grains.append(FilmGrain(
                                    x: px,
                                    y: py,
                                    z: zBase + w * Self.stratumThickness,
                                    size: cloudSize * jitter,
                                    layer: layer,
                                    developed: true,
                                    tint: colorSampler?(Int(px), Int(py))
                                        ?? SIMD3<Float>(1, 1, 1)))
                                if grains.count >= maxGrains { truncated = true; break outer }
                            }
                        }
                    }

                    // Latent grains: uniform in the pixel, from
                    // their own stream — unchanged from the legacy
                    // path (unexposed crystals have no structure
                    // to inherit).
                    if latentFraction > 0 {
                        let latentMean = (n - n * f) * latentFraction * rep
                        if latentMean > 0 {
                            var stream = SplitMixStream(state: SplitMixStream.pixelSeed(
                                x: UInt32(gx), y: UInt32(gy), layer: UInt32(layer + 11), seed: seed))
                            let count = SplitMixStream.poisson(lambda: latentMean, stream: &stream)
                            let crystalSize = params.crystalSize * 0.9 * sizeCompensation
                            for _ in 0..<count {
                                let u = stream.uniform()
                                let v = stream.uniform()
                                let w = stream.uniform()
                                let jitter = 0.8 + 0.4 * stream.uniform()
                                grains.append(FilmGrain(
                                    x: Float(gx) + u,
                                    y: Float(gy) + v,
                                    z: zBase + w * Self.stratumThickness,
                                    size: crystalSize * jitter,
                                    layer: layer,
                                    developed: false))
                                if grains.count >= maxGrains { truncated = true; break outer }
                            }
                        }
                    }
                }
            }
        }

        return Enumeration(grains: grains, truncated: truncated,
                           pixelStride: 1, representation: rep)
    }

    /// Separable sliding-window maximum of one layer of an
    /// activation tile: a horizontal deque pass followed by a
    /// vertical one, giving for every texel the maximum over the
    /// (2r+1) x (2r+1) window centred on it, clipped at the tile
    /// edges — exactly the window the rejection sampler's
    /// normaliser used to scan per pixel, at O(1) amortised cost
    /// per texel instead of O(r^2).
    private static func slidingWindowMax(tile: [SIMD3<Float>], layer: Int,
                                         width: Int, height: Int,
                                         radius: Int) -> [Float] {
        guard width > 0, height > 0 else { return [] }
        let r = max(0, radius)

        /// 1D sliding-window maximum, window clipped at the ends.
        func slidingMax1D(_ a: [Float]) -> [Float] {
            let n = a.count
            guard n > 0 else { return [] }
            var out = [Float](repeating: 0, count: n)
            // Indices with strictly decreasing values; the front
            // is the maximum of the current window. `head` avoids
            // O(n) removeFirst; total appends are O(n).
            var deque: [Int] = []
            deque.reserveCapacity(n)
            var head = 0
            for x in 0..<(n + r) {
                if x < n {
                    while deque.count > head, a[deque[deque.count - 1]] <= a[x] {
                        deque.removeLast()
                    }
                    deque.append(x)
                }
                let c = x - r
                if c >= 0 {
                    while deque[head] < c - r { head += 1 }
                    out[c] = a[deque[head]]
                }
            }
            return out
        }

        var values = [Float](repeating: 0, count: width * height)
        for i in 0..<(width * height) { values[i] = tile[i][layer] }
        // Horizontal pass, row by row.
        for y in 0..<height {
            let row = slidingMax1D(Array(values[(y * width)..<((y + 1) * width)]))
            values.replaceSubrange((y * width)..<((y + 1) * width), with: row)
        }
        // Vertical pass, column by column.
        for x in 0..<width {
            var column = [Float](repeating: 0, count: height)
            for y in 0..<height { column[y] = values[y * width + x] }
            column = slidingMax1D(column)
            for y in 0..<height { values[y * width + x] = column[y] }
        }
        return values
    }
}

// MARK: - Print density sampler

/// Vends per-pixel layer densities recovered from a developed print by
/// inverting the printThrough kernel (see FilmKernels.metal):
///
///   encoded = ((lift + (1 - lift) * 10^(-P))^(1/gamma),
///   P = DMin + (DMax - DMin) * S,
///   S = 0.5 * (1 + tanh(steepness * (log10(pe) - centre))),
///   pe = 10^(-toe(eff) * C) * balance
///
/// (print stage v3's paper H&D curve), where toe(e) = e^2 / (e +
/// printToe) is the stock's paper toe (identity when printToe is 0),
/// inverted channel by channel - every step is closed form,
/// including the tanh (via atanh). The dye mapping follows the
/// kernel: the print's RED channel is governed by cyan dye =
/// layer 2, GREEN by magenta = layer 1, BLUE by yellow = layer 0.
/// For monochrome stocks the kernel prints all channels from the
/// middle layer's density, so the green channel is inverted and
/// used for all three layers.
///
/// Error bounds (v3): inside S in [0.02, 0.98] the inversion is
/// the kernel's own algebra run backwards - exact to float
/// precision. Outside it the paper has saturated (crushed shadows,
/// shoulder highlights): the print value carries no further
/// density information, S is clamped to [0.002, 0.998], and the
/// recovered eff is the boundary value at the clamp - the true
/// eff beyond it is unbounded, in pixels that are the print's
/// near-uniform blacks and whites, where the grain field's job
/// is texture rather than measurement. The 8-bit JPEG's
/// quantisation near the black floor is the other error source
/// (one code value at display ~0.07 spans ~0.15 density), again
/// only inside already-crushed shadows.
///
/// The JPEG is decoded once into an sRGB RGBA byte buffer (top row
/// first). The same buffer backs the cloud viewer's print texture, so
/// the flat print and the grain field can never disagree about layout.
/// Densities are clamped to each layer's [dMin, dMax]; where the print
/// clipped (pure black / blown highlights) the inversion saturates,
/// which is the documented approximation.
public final class PrintDensitySampler: Sendable {

    public let imageWidth: Int
    public let imageHeight: Int

    /// The decoded print, RGBA8 sRGB, row 0 = top row of the print.
    /// Alpha bytes are unused (the source decode skips alpha).
    public let rgbaData: Data
    public let bytesPerRow: Int

    private let stock: FilmStock

    public init?(imageURL: URL, stock: FilmStock) {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress,
                                          width: width, height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow,
                                          space: colorSpace,
                                          bitmapInfo: bitmapInfo) else { return false }
            // No flip. A hand-made bitmap context's memory is laid
            // out top-row-first for the image as drawn: Quartz draws
            // a CGImage upright in user space, and the backing store's
            // first row is the drawn image's top row (the round trip
            // through CGBitmapContextCreateImage is the identity).
            // The translate/scale flip that used to be here is a
            // recipe for UIKit graphics contexts, whose CTM is already
            // flipped; applied to a raw bitmap context it mirrored
            // the buffer, so memory row 0 was the image's BOTTOM row
            // and both the print texture and the density field came
            // out upside down (device test, 2026-12-15).
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }

        self.imageWidth = width
        self.imageHeight = height
        self.bytesPerRow = bytesPerRow
        self.rgbaData = Data(bytes)
        self.stock = stock
    }

    /// Layer densities (layers 0, 1, 2) at a print pixel. Coordinates
    /// are clamped to the image.
    public func densities(x: Int, y: Int) -> SIMD3<Float> {
        let cx = min(max(x, 0), imageWidth - 1)
        let cy = min(max(y, 0), imageHeight - 1)
        let base = cy * bytesPerRow + cx * 4
        let r = Float(rgbaData[base]) / 255
        let g = Float(rgbaData[base + 1]) / 255
        let b = Float(rgbaData[base + 2]) / 255
        return Self.invertPrint(r: r, g: g, b: b, stock: stock)
    }

    /// The print's own sRGB colour at a pixel (0...1 per channel,
    /// nearest texel, coordinates clamped) — the same decoded bytes
    /// the densities invert and the base texture uploads, so a
    /// grain tinted with it is registered to the print exactly.
    public func colorAt(x: Int, y: Int) -> SIMD3<Float> {
        let cx = min(max(x, 0), imageWidth - 1)
        let cy = min(max(y, 0), imageHeight - 1)
        let base = cy * bytesPerRow + cx * 4
        return SIMD3<Float>(Float(rgbaData[base]) / 255,
                            Float(rgbaData[base + 1]) / 255,
                            Float(rgbaData[base + 2]) / 255)
    }

    /// The colour sampler as a closure for GrainField.enumerate.
    public var colorSampler: (Int, Int) -> SIMD3<Float> {
        { [self] x, y in colorAt(x: x, y: y) }
    }

    /// The sampler as a closure for GrainField.enumerate.
    public var densitySampler: LayerDensitySampler {
        { [self] x, y in densities(x: x, y: y) }
    }

    /// Invert printThrough for one display-encoded pixel.
    static func invertPrint(r: Float, g: Float, b: Float, stock: FilmStock) -> SIMD3<Float> {
        let gamma = stock.displayGamma
        let lift = stock.printLift
        let contrast = stock.paperContrast
        let balance = stock.printBalance

        // Undo the display gamma and the lift blend:
        //   v = (encoded^gamma - lift) / (1 - lift) = 10^(-P)
        // then the paper density P = -log10(v), the H&D fraction
        // S = (P - DMin) / (DMax - DMin) (clamped to the range
        // where the paper still resolves density - see the class
        // comment for the error bounds), and the paper exposure
        // log10(pe) = centre + atanh(2S - 1) / steepness.
        func paperExposure(_ encoded: Float) -> Float {
            let v = (pow(encoded, gamma) - lift) / max(1 - lift, Float(1e-4))
            let p = -log10(max(v, Float(1e-6)))
            let s = min(max((p - stock.paperDMin) / max(stock.paperDMax - stock.paperDMin, Float(1e-4)),
                            Float(0.002)), Float(0.998))
            let logPe = stock.paperCenter + atanh(2 * s - 1) / max(stock.paperSteepness, Float(0.01))
            return pow(Float(10), logPe)
        }
        func density(_ encoded: Float, _ channelBalance: Float, layer: Int) -> Float {
            let params = stock.layers[layer]
            // pe = 10^(-toe(eff) * contrast) * balance, so the
            // recovered exponent is toe(eff) = -log10(pe / balance)
            // / contrast, floored at 0 (a print value brighter
            // than the channel's eff == 0 point carries no
            // negative density); invert the toe in closed form:
            // y = e^2 / (e + t)  ->  e = (y + sqrt(y^2 + 4*y*t)) / 2.
            let pe = paperExposure(encoded)
            let y = max(-log10(max(pe / max(channelBalance, Float(1e-5)), Float(1e-6)))
                        / max(contrast, Float(0.01)), 0)
            let toe = stock.printToe
            let eff = toe > 1e-4
                ? (y + sqrt(y * y + 4 * y * toe)) / 2
                : y
            let d = params.dMin + eff
            return min(max(d, params.dMin), params.dMax)
        }

        if stock.monochrome {
            // The kernel prints every channel from the middle layer's
            // density; invert the green channel (balance.y).
            let d = density(g, balance.y, layer: 1)
            return SIMD3<Float>(d, d, d)
        }
        return SIMD3<Float>(
            density(b, balance.z, layer: 0), // blue print <- yellow dye
            density(g, balance.y, layer: 1), // green print <- magenta dye
            density(r, balance.x, layer: 2)) // red print <- cyan dye
    }
}

// MARK: - Grain scale calibration

/// Measures the print's own grain scale, per layer, so the cloud's
/// sprites are the size of the dye clouds THIS print actually has —
/// the continuity condition at the print -> particle hand-off. (The
/// stock's nominal diameter is only a prior: JPEG compression, the
/// paper grade and the shot's own exposure all move the effective
/// clump scale.)
///
/// Method: the layer's activation field f(x, y) (the same recovered
/// field the enumerator samples) is a diffused point process, so
/// its spatial autocorrelation decays over the clump scale. Anchor
/// points are drawn deterministically across the print interior;
/// for lags of 2...16 px (lag 1 skipped — it is the most
/// JPEG-contaminated) the Pearson correlation between f at an
/// anchor and f at anchor + lag is accumulated over both axes. The
/// lag where the correlation falls through 0.5, interpolated, is
/// the field's correlation length; for a Gaussian diffusion kernel
/// the visible cloud diameter (the kernel's FWHM) is ~1.41x that
/// lag. The result is clamped to [0.6x, 2.2x] the stock nominal and
/// [0.9, 9] px absolute, so a flat or pathological field (blown
/// sky, crushed shadows — correlation there is quantisation noise)
/// degrades to near-nominal rather than to nonsense.
///
/// Cost: ~60k density inversions, once per shot at viewer load, on
/// a background queue. Monochrome stocks measure the middle layer
/// only (the sampler returns the same density for all three) and
/// broadcast it.
public enum GrainScaleCalibration {

    public static func measure(sampler: PrintDensitySampler,
                               stock: FilmStock,
                               seed: UInt32) -> SIMD3<Float> {
        let nominal = GrainField.nominalCloudDiameter(stock: stock)
        let w = sampler.imageWidth
        let h = sampler.imageHeight
        guard w > 64, h > 64 else { return nominal }

        let lags = [2, 3, 4, 6, 8, 12, 16]
        let anchorCount = 4000
        let perAnchor = 1 + lags.count * 2
        var rng = SplitMixStream(state: seed ^ 0x5CA11B)

        func activationAt(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let d = sampler.densities(x: x, y: y)
            return SIMD3<Float>(
                GrainField.activationFraction(density: d.x, layer: stock.layers[0]),
                GrainField.activationFraction(density: d.y, layer: stock.layers[1]),
                GrainField.activationFraction(density: d.z, layer: stock.layers[2]))
        }

        // Point set: per anchor, the anchor itself followed by its
        // +lag partners in x then y for each lag, in `lags` order.
        var field = [SIMD3<Float>]()
        field.reserveCapacity(anchorCount * perAnchor)
        for _ in 0..<anchorCount {
            let ax = 32 + Int(rng.uniform() * Float(w - 64))
            let ay = 32 + Int(rng.uniform() * Float(h - 64))
            field.append(activationAt(ax, ay))
            for lag in lags {
                field.append(activationAt(ax + lag, ay))
                field.append(activationAt(ax, ay + lag))
            }
        }

        var result = nominal
        let layersToMeasure = stock.monochrome ? [1] : [0, 1, 2]
        for layer in layersToMeasure {
            var lag50: Float?
            var prevLag: Float = 0
            var prevCorr: Float = 1
            for (lagIndex, lag) in lags.enumerated() {
                var n: Double = 0
                var sa: Double = 0, sb: Double = 0
                var saa: Double = 0, sbb: Double = 0, sab: Double = 0
                for anchor in 0..<anchorCount {
                    let base = anchor * perAnchor
                    let va = Double(field[base][layer])
                    for dir in 0..<2 {
                        let vb = Double(field[base + 1 + lagIndex * 2 + dir][layer])
                        n += 1
                        sa += va; sb += vb
                        saa += va * va; sbb += vb * vb; sab += va * vb
                    }
                }
                let cov = sab - sa * sb / n
                let varA = saa - sa * sa / n
                let varB = sbb - sb * sb / n
                let corr = (varA > 1e-12 && varB > 1e-12)
                    ? Float(cov / sqrt(varA * varB)) : 0
                if corr < 0.5 {
                    let t = (prevCorr - 0.5) / max(prevCorr - corr, 1e-6)
                    lag50 = prevLag + t * (Float(lag) - prevLag)
                    break
                }
                prevLag = Float(lag)
                prevCorr = corr
            }
            let measured = 1.41 * (lag50 ?? Float(lags[lags.count - 1]))
            let clamped = min(max(measured, nominal[layer] * 0.6),
                              nominal[layer] * 2.2)
            result[layer] = min(max(clamped, 0.9), 9)
        }
        if stock.monochrome {
            result = SIMD3<Float>(repeating: result[1])
        }
        return result
    }
}
