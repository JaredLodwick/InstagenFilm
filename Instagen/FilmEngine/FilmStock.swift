//
//  FilmStock.swift
//  Film simulation engine — stock definitions
//
//  A FilmStock is a pure parameter set: it describes an emulsion (three
//  light-sensitive layers), how that emulsion halates, and how the resulting
//  negative is printed back to a positive. No code path in the engine branches
//  on a stock's identity — the "impossible" stock below is the proof: it is
//  the 800T-style stock with two layers' sensitivities swapped, nothing else.
//
//  All numeric values in the presets are FIRST APPROXIMATIONS chosen to be
//  physically plausible, not measured from real film. They are tuning
//  starting points; expect to iterate against the grain microscope and real
//  captures. See README.md for what each knob does perceptually.
//
//  Layer order everywhere in the engine is: [blue-sensitive, green-sensitive,
//  red-sensitive]. In the developed negative those layers carry yellow,
//  magenta and cyan dye respectively.
//

import Foundation
import simd

public struct FilmStock {

    /// One emulsion layer: a population of silver halide crystals with a
    /// spectral sensitivity, a characteristic (H&D) response curve, and a
    /// dye-cloud behaviour after development.
    public struct Layer {
        /// Spectral sensitivity as a 3-component multiplier against the
        /// scene's linear (R, G, B) light. Real emulsion layers respond to a
        /// band of wavelengths, not a single channel, so cross terms are
        /// normal and expected. Layer exposure E = dot(sceneRGB, sensitivity).
        public var sensitivity: SIMD3<Float>

        /// Photon "speed" of the layer: expected photon hits per crystal =
        /// E * speed, and a crystal's activation probability is
        /// p = 1 - exp(-hits). Higher speed = faster stock = more grain for
        /// the same exposure, because fewer photons carry the image.
        public var speed: Float

        /// Crystal population density, in crystals per pixel for a crystal
        /// of unit size (see `crystalSize`). Combined with size this sets
        /// how many independent crystals average into one output pixel,
        /// which is what controls grain *amount*: fewer crystals per pixel
        /// means the Poisson statistics of activation show through as noise.
        public var crystalDensity: Float

        /// Relative crystal diameter. Crystals per pixel =
        /// crystalDensity / crystalSize^2, so doubling the size quarters the
        /// population and roughly doubles grain contrast. Fast stocks have
        /// physically larger crystals — that is why they are grainier.
        public var crystalSize: Float

        /// H&D curve: gamma is the exponent of the curve segment between the
        /// toe and shoulder points (a v1 power-segment stand-in for the true
        /// S-curve; higher is contrastier, with the slope concentrated
        /// toward the shoulder). Density D = dMin + (dMax - dMin) * t^gamma
        /// where t = clamp((log10(E) - toe) / (shoulder - toe)). The
        /// presets run gamma 1.3 over a narrow window (toe -1.2, shoulder
        /// -0.1) since the negative-density pass (2026-12-16, Part B):
        /// the window is fitted to the metered ProRAW band, not to a
        /// real scene's 3+ decades - see NEGDENSITY-NOTES.md.
        public var gamma: Float

        /// log10 exposure at the toe: exposures at or below this develop to
        /// base density (dMin) — the shadow floor of the stock.
        public var toe: Float

        /// log10 exposure at the shoulder: exposures at or above this
        /// saturate at dMax — the highlight ceiling.
        public var shoulder: Float

        /// Base + fog density: the density of unexposed, developed film.
        /// On colour negative stocks this differs per layer because of the
        /// orange integral mask (highest in the blue-sensitive layer); the
        /// print-through step subtracts it back out per layer.
        public var dMin: Float

        /// Maximum density the layer can reach when fully exposed.
        public var dMax: Float

        /// Dye cloud spread radius, in full-resolution pixels. Developed
        /// crystals oxidise developer and form dye clouds larger than the
        /// crystal itself; deeper layers spread wider, which is one reason
        /// film softness and colour fringing look the way they do. Used as
        /// the radius of the separable diffusion pass for this layer.
        public var dyeSpread: Float

        /// Independent crystals averaged into one output pixel.
        public var crystalsPerPixel: Float {
            crystalDensity / max(crystalSize * crystalSize, 0.0001)
        }

        public init(sensitivity: SIMD3<Float>, speed: Float,
                    crystalDensity: Float, crystalSize: Float,
                    gamma: Float, toe: Float, shoulder: Float,
                    dMin: Float, dMax: Float, dyeSpread: Float) {
            self.sensitivity = sensitivity
            self.speed = speed
            self.crystalDensity = crystalDensity
            self.crystalSize = crystalSize
            self.gamma = gamma
            self.toe = toe
            self.shoulder = shoulder
            self.dMin = dMin
            self.dMax = dMax
            self.dyeSpread = dyeSpread
        }
    }

    /// Display name, for the stock picker.
    public var name: String

    /// The three emulsion layers, in [blue, green, red] sensitive order.
    /// A monochrome stock stores its single silver layer in all three slots
    /// (the engine also collapses layers itself when `monochrome` is set).
    public var layers: [Layer]

    /// Halation: light that passes through the emulsion, reflects off the
    /// film base, and re-exposes the emulsion from behind — mostly the
    /// red-sensitive layer, because the light has been filtered by two
    /// passes through the emulsion. Strength scales how much of the
    /// over-threshold light comes back as extra exposure.
    public var halationStrength: Float

    /// Luminance (linear, 0...1+) above which halation starts. Highlights
    /// only: halation is a bright-source phenomenon.
    public var halationThreshold: Float

    /// Halation blur radius in full-resolution pixels. The reflected light
    /// spreads widely, so this is much larger than any dye spread.
    public var halationRadius: Float

    /// Colour of the returning halation light as linear (R, G, B). Strongly
    /// red/orange on real stocks. Each layer picks up halation exposure in
    /// proportion to dot(tint, layer.sensitivity).
    public var halationTint: SIMD3<Float>

    /// Per-layer halation weights, in layer order [blue, green,
    /// red]-sensitive: multipliers on each layer's tint-distributed
    /// halation exposure (differentiation pass, 2026-12-16). The
    /// tint alone distributes halation (0.43, 0.62, 1.10) across
    /// the layers - red-first but with a broad green share, so two
    /// stocks sharing the tint bloom near-identically. Physically,
    /// halation light has been filtered by two passes through the
    /// emulsion and arrives at the emulsion's back side, where the
    /// RED-sensitive layer sits: a stock whose rem-jet is removed
    /// (Tungsten 800T) takes that exposure overwhelmingly in the
    /// red layer, and its weights say so - (0.25, 0.45, 1.85),
    /// an effective per-layer distribution of (0.11, 0.28, 2.04).
    /// (1, 1, 1) is the legacy distribution; every other stock
    /// keeps it, so their negatives are bit-identical.
    public var halationLayerWeights: SIMD3<Float>

    /// Print-through: per-channel exposure balance of the "printer". The
    /// positive's channel values scale with 10^((density - dMin) *
    /// paperContrast) * printBalance, so this is where a stock's overall
    /// colour cast is corrected (or deliberately kept).
    public var printBalance: SIMD3<Float>

    /// Contrast of the print stage (the paper's gamma). Higher = punchier
    /// print with deeper blacks and brighter highlights.
    public var paperContrast: Float

    /// Shadow lift applied at print time, 0...1: output black is raised to
    /// this fraction. Colour negative printed generously has lifted,
    /// low-contrast shadows; 800T-style stocks lean on this.
    public var printLift: Float

    /// Paper toe, in density units: printThrough re-references the
    /// negative's density through eff' = eff^2 / (eff + printToe)
    /// before the paper curve - a smooth subtraction that tends to
    /// (eff - printToe) for dense pixels and compresses the bottom
    /// of the shadow leg quadratically into paper black. It exists
    /// because every negative this app develops comes from a ProRAW
    /// decode whose shadow floor is lifted (~0.2-0.35 linear): the
    /// negative's lowest densities carry that offset rather than
    /// scene information, and without a toe the print's shadows
    /// float at display 0.15+ with nothing reaching true black
    /// (print stage v2, 2026-12-16 - see AUTOPRINT-NOTES.md).
    /// 0 disables it (the curve reduces to plain eff).
    public var printToe: Float

    /// Print paper characteristic curve (print stage v3, 2026-12-16):
    /// the paper is modelled as a real H&D emulsion instead of the
    /// old (10^(eff*C) - 1) power law. Light through the negative
    /// (10^(-eff' * paperContrast), eff' after the paper toe above)
    /// times the effective print balance is the paper exposure pe;
    /// the paper's density response is
    ///   P = paperDMin + (paperDMax - paperDMin) * S,
    ///   S = 0.5 * (1 + tanh(paperSteepness * (log10(pe) - paperCenter)))
    /// and the print value is the reflectance 10^(-P). The tanh
    /// gives the paper a crushing toe (shadows approach
    /// (10^-paperDMax)^(1/gamma), true black), a straight-line
    /// midband around paperCenter, and a soft shoulder
    /// (highlights approach (10^-paperDMin)^(1/gamma), never a
    /// hard clip). See PRINTV3-NOTES.md for the design and the
    /// eight-scene replay these values were tuned on.
    /// Minimum paper density: the highlight ceiling (paper white
    /// is never perfectly clear).
    public var paperDMin: Float
    /// Maximum paper density: the black floor.
    public var paperDMax: Float
    /// log10 paper exposure at the curve's centre (its
    /// straight-line midpoint) - the paper's speed point.
    public var paperCenter: Float
    /// Steepness of the H&D transition (the tanh slope): how
    /// abruptly the paper moves between its toe and shoulder.
    /// Higher = harder paper.
    public var paperSteepness: Float

    /// The stock's intended rendering cast, in DISPLAY space, as
    /// per-print-channel (R, G, B) relative gains with geometric
    /// mean 1 (so it can never act as exposure): the balance the
    /// auto-print solver aims at for a neutral scene, instead of
    /// neutral itself (print stage v3). Tungsten 800T keeps a
    /// magenta-leaning cool cast in daylight - (0.90, 0.96,
    /// 1.16): blue still leads, but the red leg stands nearly
    /// level with green instead of trimmed below it (the v3
    /// target (0.82, 0.97, 1.26) ran B/R 1.30-1.39 on interior
    /// scenes and read as the same blue as Vesper 640T; the
    /// trim lands B/R 1.25-1.30 with the red fringe below -
    /// differentiation pass, 2026-12-16, STOCKS-NOTES.md). The
    /// solver corrects a scene's deviation FROM this cast, at
    /// its usual adaptive strength. Monochrome stocks
    /// declare (1, 1, 1) and skip the balance solve entirely.
    public var printCastTarget: SIMD3<Float>

    /// The auto-print solver's median key: the display value the
    /// print's median density is keyed to (FilmEngine
    /// .measureAutoPrint). 0.34 for the lineup generally - the
    /// dark end of the plausible band the v3 replay measured
    /// (AaronFilm's reference print keys at 0.24, Apple's normal
    /// rendering at 0.37). A stock whose identity is a dark,
    /// night-time rendering declares a lower key (Vesper 640T:
    /// 0.27) and the solver keys every one of its prints there;
    /// the highlight guard can still pull a print below its key,
    /// as it does on any stock. Diagnostics only in effect: the
    /// solved exposure factor already contains the key, and the
    /// grain cloud inverts with the factors, not the target.
    public var printKey: Float

    /// Display gamma the print is encoded with (2.2 for sRGB-ish output).
    public var displayGamma: Float

    /// Transmittance of the unexposed, developed film base - the
    /// integral orange mask plus base fog - as linear (R, G, B)
    /// multipliers: what light through a blank frame of this stock
    /// looks like on a lightbox. Colour negative stocks wear an
    /// orange mask whose dyes absorb blue strongly and green
    /// partly, so blank film transmits most red, roughly half the
    /// green and little blue. Read ONLY by the debug negative view
    /// (the developed film rendered as film: display =
    /// filmBase * 10^-eff per print channel, display-gamma
    /// encoded - see FilmKernels.metal, negativeView). The print
    /// stage never reads it: the print's black point comes from
    /// subtracting dMin, which already carries the mask in density
    /// terms, so holding the mask here as a display tint does not
    /// double-count it.
    public var filmBase: SIMD3<Float>

    /// Global exposure multiplier applied to the linear scene before the
    /// emulsion sees it — the stock's effective ISO trim.
    public var exposureScale: Float

    /// True for a single-layer silver stock: layers are collapsed to one
    /// density and the print is neutral grey.
    public var monochrome: Bool

    public init(name: String, layers: [Layer],
                halationStrength: Float, halationThreshold: Float,
                halationRadius: Float, halationTint: SIMD3<Float>,
                halationLayerWeights: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
                printBalance: SIMD3<Float>, paperContrast: Float,
                printLift: Float, printToe: Float = 0, displayGamma: Float,
                paperDMin: Float = 0.05, paperDMax: Float = 2.8,
                paperCenter: Float = -2.0, paperSteepness: Float = 3.2,
                printCastTarget: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
                printKey: Float = 0.34,
                filmBase: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
                exposureScale: Float, monochrome: Bool) {
        precondition(layers.count == 3, "FilmStock needs exactly 3 layers (blue, green, red sensitive)")
        self.name = name
        self.layers = layers
        self.halationStrength = halationStrength
        self.halationThreshold = halationThreshold
        self.halationRadius = halationRadius
        self.halationTint = halationTint
        self.halationLayerWeights = halationLayerWeights
        self.printBalance = printBalance
        self.paperContrast = paperContrast
        self.printLift = printLift
        self.printToe = printToe
        self.displayGamma = displayGamma
        self.paperDMin = paperDMin
        self.paperDMax = paperDMax
        self.paperCenter = paperCenter
        self.paperSteepness = paperSteepness
        self.printCastTarget = printCastTarget
        self.printKey = printKey
        self.filmBase = filmBase
        self.exposureScale = exposureScale
        self.monochrome = monochrome
    }
}

// MARK: - Auto-print

extension FilmStock {

    /// A copy of this stock with the lab's auto-print factors folded
    /// in: the exposure factor scales the whole print balance, the
    /// balance triplet scales each channel, and the contrast factor
    /// scales the paper contrast (the printer's paper grade, solved
    /// per shot alongside exposure - see FilmEngine.measureAutoPrint).
    /// This is the ONE place auto-print is applied to a stock - the
    /// develop path (FilmEngine) and the grain cloud's print inversion
    /// (FilmShot.effectiveStock) both go through it, so the values
    /// that made a print and the values that invert it can never
    /// drift apart. See docs/film-pipeline.md, "Auto-print".
    public func applyingAutoPrint(exposure: Float, balance: SIMD3<Float>,
                                  contrast: Float = 1) -> FilmStock {
        var s = self
        s.printBalance.x *= exposure * balance.x
        s.printBalance.y *= exposure * balance.y
        s.printBalance.z *= exposure * balance.z
        s.paperContrast *= contrast
        return s
    }
}

// MARK: - Presets

extension FilmStock {

    /// True Color 160: the neutral reference stock - colour as
    /// close to the scene as the simulation honestly gets,
    /// with the full grain simulation untouched. Ported from
    /// the GrainEngine desktop calibration (2026-12-17), which
    /// was built on Vesper 640T's tuned system with the colour
    /// steering neutralised: the layer speeds are grey-balanced
    /// (inversely proportional to each layer's neutral
    /// sensitivity sum, the blue layer anchored at 8.0), so a
    /// neutral scene records equal effective density in all
    /// three layers, and the cast target is the calibrated
    /// (0.65, 1.0, 0.85) that printed the still-life's backdrop
    /// truly blue and its green bottle green. Halation is a
    /// whisper (0.15) - present, not a look. The app's default
    /// stock (Jared, 2026-12-19). Honest limit carried over
    /// from the desktop calibration: the print model and the
    /// median solver cap fidelity, so greens can still lean a
    /// touch warm.
    ///
    /// App retune (same day, first device tests): the desktop
    /// print numbers (key 0.30, paperContrast 1.1, paperDMax
    /// 3.1) ran far too dark and contrasty under the app
    /// solver on a dim red-lit interior - the shadow cap drove
    /// the solved grade to x1.70 and the achieved spread to
    /// 0.89 against the 0.65 target, posterising the frame
    /// (shot 52CA7B9A's diagnostics). The print side softens
    /// to the lineup's norms (key 0.36 at the time - it
    /// drops to 0.24 later the same evening, see the printKey
    /// note below - contrast 1.0, DMax
    /// 2.9); the emulsion side (speeds, sensitivities, gamma)
    /// is untouched, so the colour calibration carries over.
    ///
    /// Gamma correction (same evening, after the A/B): the
    /// desktop gamma (1.45, Vesper's night slope) starves
    /// this emulsion's shadow and midtone densities in warm
    /// light - its pure sensitivities already gather less
    /// red-heavy light in the blue and green layers than the
    /// lineup's cross-talky ones, and at t < 1 the steep
    /// gamma shrinks what density remains (t^1.45 << t^1.3).
    /// On the identical capture (seed-matched re-develops,
    /// shots 602B1291 / 9B77CEF3) Tungsten's negative carried
    /// lum eff 0.110 / 0.404 / 1.158 and solved at grade
    /// x1.24, while True Color's carried 0.072 / 0.264 /
    /// 0.929 and hit the x2.00 grade clamp, crushing the
    /// median to ~0.05 display. Gamma drops to 1.22
    /// (Glacier's slope) to lift the foot of the curve; the
    /// sensitivities, speeds and cast target - the colour
    /// calibration - are unchanged. Jared's brief for the
    /// stock (2026-12-19): the same colour space as the
    /// scene, or very close to it, just filmic - the
    /// delta-vs-normal line in the diagnostics is the
    /// tuning signal for the colour trim that follows.
    public static var trueColor160: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, speed: Float, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: speed,
                  crystalDensity: 729,
                  crystalSize: 1.35,         // ~400 crystals per pixel - the finest
                                            // population in the library. At the old
                                            // 152/px the grain read as coarse colour
                                            // confetti (Jared, 2026-12-20: "too
                                            // grainy"); True Color's brief is a clean,
                                            // true image, so its grain sits well
                                            // under the other stocks'. Population
                                            // only: the expected density is analytic,
                                            // so the colour calibration is untouched.
                                            // Size matches the library-wide 1.35
                                            // standard (Jared, 2026-12-20, after
                                            // Ember/Verdant); density carries the
                                            // population at that size.
                  gamma: 1.22, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.65,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "True Color 160",
            layers: [
                layer(SIMD3<Float>(0.14, 0.26, 1.00), speed: 8.0, dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.16, 1.00, 0.10), speed: 8.89, dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.18, 0.06), speed: 9.03, dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.15,
            halationThreshold: 0.92,
            halationRadius: 40,
            halationTint: SIMD3<Float>(1.0, 0.32, 0.1),
            printBalance: SIMD3<Float>(0.064, 0.060, 0.044),
            paperContrast: 1.0,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            // Paper DMin 0.08, not the lineup's 0.05 (same
            // evening): at DMin 0.05 the paper's highlight
            // ceiling is (10^-0.05)^(1/2.2) = 0.949 - a hair
            // ABOVE the solver's 0.93 highlight guard. On this
            // stock's hot highlights the guard therefore fired
            // on every shot and, the ceiling being nearly
            // exposure-insensitive, it had to triple the print
            // exposure to shave 0.02 off the highlights -
            // dragging the median from its 0.36 key to 0.06
            // (58% of shot 752EAE93's frame printed below
            // 0.08). At DMin 0.08 the ceiling is 0.920, below
            // the guard's reach on any negative: the guard
            // never fires, the median prints at its key, and
            // the near-black share of that frame falls to
            // ~7% (offline replay of its density histogram
            // through the solved curve). Paper white at 0.92
            // is also simply what photographic paper does.
            paperDMin: 0.08, paperDMax: 2.9,
            paperCenter: -2.0, paperSteepness: 3.4,
            printCastTarget: SIMD3<Float>(0.65, 1.0, 0.85),
            // Print key 0.24, not the lineup's 0.34-0.36
            // (2026-12-19 evening, after shots 752EAE93 /
            // 07826085): Jared's brief for this stock is to
            // track the normal photo's rendering, just filmic.
            // Apple's renderings of these dim interiors key
            // their medians at 0.12-0.17 display; a 0.36 key
            // printed them at 0.32-0.35 with grades of
            // 1.4-1.8 (the shadow cap steepens the grade to
            // span the brighter anchor) and the bright
            // backgrounds slammed the paper ceiling - "even
            // worse, really bright". At 0.24 the offline
            // replays put the medians at 0.22-0.23, grades at
            // 1.06-1.35, shadows unchanged (cap-anchored).
            // Highlights stay brighter than Apple's - their
            // local tone mapping compresses them to ~0.36,
            // which no global print curve can follow; that
            // presence is the filmic part.
            printKey: 0.24,
            filmBase: SIMD3<Float>(0.95, 0.55, 0.28),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// CineStill 800T-style tungsten colour negative. The look that started
    /// this project: the anti-halation rem-jet layer is removed from the
    /// motion-picture stock this is based on, so halation is strong and
    /// red. Coarse grain (fast stock, big crystals). The print balance
    /// below is DAYLIGHT-balanced (an 85B-filter equivalent baked in,
    /// Jared's call 2026-12-16): uncorrected tungsten stock in daylight
    /// prints deep blue, which is physically true but not the default
    /// anyone wants. Dial the Lab Controls balance back toward
    /// (R 0.63, G 0.87, B 1.82) to recover the raw tungsten cast.
    public static var tungsten800T: FilmStock {
        // Shared H&D shape for the three layers; dMin differs per layer
        // because of the orange integral mask (blue layer highest).
        // Negative-density pass (2026-12-16, Part B): the window was
        // toe -2.6 / shoulder 0.6 / gamma 2.0 / dMax 2.3, and the
        // metered scene band (recovered logE ~-1.1...-0.55) landed at
        // t ~0.46-0.64 where the slope is ~0.75 density/decade -
        // negatives came out thin (eff ~0.43/0.64/0.82) and every
        // print pass since v1 has been stretching that narrow band.
        // The window is now fitted to the band the metering actually
        // delivers (toe -1.2, shoulder -0.1 - just past the recovered-
        // exposure clamp at log10 E' = 0.01, so pinned highlights
        // reach dMax exactly), gamma 1.3 spreads the slope evenly
        // across the band instead of concentrating it at the
        // shoulder, and dMax 2.65 widens the span to 2.20-2.47.
        // Metering target, speed and crystal population are
        // UNCHANGED: the estimator's noise is a function of
        // E * speed and n only, so remapping the density cannot
        // re-open bug #6 (full arithmetic: NEGDENSITY-NOTES.md).
        // Eight-scene combined replay (widened negative + v3
        // paper): density ~0.06-0.57 / 0.60-1.11 / 1.18-1.74,
        // display p10 0.05-0.08, medians 0.31-0.34, spreads
        // 0.75-0.87.
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 9.0,               // fast stock
                  crystalDensity: 228,
                  crystalSize: 1.35,        // big crystals -> ~125 per pixel
                  gamma: 1.3, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.65,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Tungsten 800T",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            // Halation discipline (print stage v2): the threshold is
            // read against the RAW decoded scene, and ProRAW decodes
            // put ordinary bright midtones at luminance 0.5-0.7 - the
            // old 0.55 threshold sat at the scene median, so halation
            // fired on midtones and veiled whole frames (the
            // "dreamlike" glow). 0.85 sits near the p92-p99 of a
            // typical ProRAW decode: only genuinely strong highlights
            // (window light, speculars) bloom. Strength trimmed
            // 0.85 -> 0.70 because the extraction knee ((lum - thr) /
            // (1 - thr)) saturates much faster above a high threshold,
            // so per-highlight bloom energy rises as the threshold does.
            halationStrength: 0.70,
            halationThreshold: 0.85,
            halationRadius: 90,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            // Red halation (differentiation pass, 2026-12-16):
            // with the rem-jet gone, the returning light exposes
            // the emulsion from behind and lands overwhelmingly
            // in the red-sensitive layer - CineStill's signature
            // red halos. The weights move the tint's distribution
            // from (0.43, 0.62, 1.10) to (0.11, 0.28, 2.04): the
            // red layer's halation exposure roughly doubles, the
            // green layer's halves, the blue layer's quarters.
            // Eight-scene replay: fringe red channel +0.02-0.06
            // display vs neutral weights at the same strength,
            // green/blue slightly down; frame means move < 0.01
            // (the mask covers a few percent of the frame).
            halationLayerWeights: SIMD3<Float>(0.25, 0.45, 1.85),
            // Print balance: blue channel boosted to print through the
            // orange mask, then the whole triplet re-scaled by the 85B
            // daylight correction (R x1.60, G x1.15, B x0.55) so daylight
            // scenes print neutral instead of tungsten blue.
            printBalance: SIMD3<Float>(0.064, 0.060, 0.044),
            paperContrast: 1.00,
            printLift: 0.0,
            // Paper toe: the observed ProRAW negatives carry their
            // shadow legs at eff p10 0.42-0.57 - roughly 0.15 density
            // of that is the decode's lifted floor, not scene. A toe
            // of 0.15 re-references that band into paper black.
            printToe: 0.15,
            displayGamma: 2.2,
            // Paper H&D (print stage v3): the eight-scene replay's
            // chosen paper - deep DMax for crushed blacks, steep
            // transition for the narrow ProRAW density bands.
            paperDMin: 0.05, paperDMax: 3.0,
            paperCenter: -2.0, paperSteepness: 3.4,
            // The stock's daylight cast, kept on purpose (v3;
            // trimmed magenta-ward in the differentiation pass,
            // 2026-12-16): the balance above is the solver's
            // neutral reference, and this target is the lean the
            // lab adds back - blue still lifted, but red no
            // longer trimmed below green, so the cast reads
            // magenta-blue where Vesper's reads cyan-teal. The
            // eight-scene replay lands interior B/R at
            // 1.25-1.30 (was 1.30-1.39) with R/G at or above
            // Vesper's on every interior scene.
            printCastTarget: SIMD3<Float>(0.90, 0.96, 1.16),
            // Blank-frame base: the orange mask passes red almost
            // whole, absorbs about half the green and most of the
            // blue - the classic colour-negative lightbox orange.
            filmBase: SIMD3<Float>(0.95, 0.55, 0.28),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Vesper 640T: our 640-speed tungsten night stock, designed
    /// against the measured AaronFilm reference print (the chaise
    /// corner, 2026-12-16: display 0.00/0.24/0.74, spread 0.74,
    /// channel means 0.29/0.33/0.37 - a DARK print that keeps its
    /// tungsten cast). Where Tungsten 800T is the generalist, this
    /// is the same emulsion family turned toward night: finer
    /// grain, a darker key, a deeper paper, and the strongest
    /// halation in the lineup - the glow is the signature.
    /// Derivations (full record: STOCKS-NOTES.md):
    /// - Crystals: the 640-speed geometry the Impossible preset
    ///   already establishes (speed 8.0, 320 crystals at size 1.45
    ///   = ~152 per pixel, vs 800T's ~125): one speed step down
    ///   from 800T buys ~20% more crystals per pixel, and the
    ///   estimator noise at the metered p92 falls from 0.21 to
    ///   ~0.15 decades - finer grain, same fog-safe metering.
    /// - H&D: the shared fitted window (toe -1.2, shoulder -0.1 -
    ///   it belongs to the metering, not the stock), but gamma
    ///   1.45: the slope concentrates toward the shoulder and the
    ///   shadow leg compresses toward dMin, so shadows go deep
    ///   and stay separated only near the top - a moodier
    ///   negative for the printer's toe to crush.
    /// - Halation 0.85 at the v2-discipline threshold (0.85): the
    ///   pre-trim 800T strength, restored on the stock whose
    ///   whole point is the bloom. Radius and tint shared with
    ///   800T (same base, same rem-jet story).
    /// - Print: balance shared with 800T (the tungsten family's
    ///   daylight reference); the differences are the cast target
    ///   (0.90, 1.00, 1.11 - teal: green rides at red's level,
    ///   blue ~1.23x over red at the anchor, landing B/R ~1.2-1.3
    ///   on ordinary scenes, gentler than 800T's 1.45-1.5), the
    ///   nominal grade (paperContrast 1.10, the lineup's highest),
    ///   a deeper paper (DMax 3.1), and the key: printKey 0.27,
    ///   between the lab standard 0.34 and Aaron's measured 0.24.
    public static var vesper640T: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 8.0,               // one step down from 800T
                  crystalDensity: 277,
                  crystalSize: 1.35,        // ~152 crystals per pixel
                  gamma: 1.45, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.65,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Vesper 640T",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.85,
            halationThreshold: 0.85,
            halationRadius: 90,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            printBalance: SIMD3<Float>(0.064, 0.060, 0.044),
            paperContrast: 1.10,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            // Deeper paper black than 800T's (DMax 3.1 vs 3.0);
            // steepness shared with 800T (3.4) - at 3.6 the
            // highlight guard's tax on the densest-highlight
            // archived scene dragged its median to 0.15, well
            // under the key (offline replay, STOCKS-NOTES.md).
            paperDMin: 0.05, paperDMax: 3.1,
            paperCenter: -2.0, paperSteepness: 3.4,
            printCastTarget: SIMD3<Float>(0.90, 1.00, 1.11),
            printKey: 0.27,
            filmBase: SIMD3<Float>(0.95, 0.55, 0.28),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Solstice 400D: the daylight accuracy stock - the lineup's
    /// true-to-life reference. Every other stock in the picker
    /// has a look it imposes; this one's job is to disappear:
    /// prints should read as the scene itself, with grain and
    /// film response as the only tells. Design (STOCKS-NOTES.md):
    /// - Crystals: a 400-speed population (speed 6.5, 380 at size
    ///   1.30 = ~225 per pixel, near Technoir's fine 248): the
    ///   estimator noise at the metered p92 is ~0.10 decades,
    ///   half of 800T's - clean highlights are an accuracy
    ///   feature, not just an aesthetic one.
    /// - H&D gamma 1.15 over the shared window: the flattest
    ///   slope distribution in the lineup (slope varies ~0.81-
    ///   1.05 across the metered band, vs 800T's 0.65-1.09) - no
    ///   tonal region is exaggerated at the negative stage.
    /// - Halation a whisper (0.15, threshold 0.90): a daylight
    ///   emulsion keeps its anti-halation backing; only the
    ///   strongest sources bloom, faintly. Radius 60: what
    ///   little returns stays close to its source.
    /// - Print balance: the same daylight reference the tungsten
    ///   stocks reach through their 85B bake (0.064, 0.060,
    ///   0.044). A daylight emulsion declares it natively - no
    ///   bake, and nothing added back: the cast target is a hair
    ///   warm of neutral (1.06, 1.00, 0.94), calibrated so the
    ///   solver's landing on ordinary scenes is B/R ~1.0-1.1
    ///   instead of the cool drift the shared balance chain has
    ///   on its own. (The mask-only un-bake (0.040, 0.052, 0.080)
    ///   was tried first in the replay and rejected: under the
    ///   v3 paper-exposure semantics it sits outside the balance
    ///   solver's correction budget and prints red - see
    ///   STOCKS-NOTES.md.)
    /// - Paper: the softest in the lineup (steepness 2.6, DMax
    ///   2.8) and the lowest nominal grade (paperContrast 0.85);
    ///   key is the lab standard 0.34.
    public static var solstice400D: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 6.5,               // 400-speed photon budget
                  crystalDensity: 410,
                  crystalSize: 1.35,        // ~225 crystals per pixel
                  gamma: 1.15, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.60,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Solstice 400D",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.15,
            halationThreshold: 0.90,
            halationRadius: 60,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            printBalance: SIMD3<Float>(0.064, 0.060, 0.044),
            paperContrast: 0.85,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.05, paperDMax: 2.8,
            paperCenter: -2.0, paperSteepness: 2.6,
            printCastTarget: SIMD3<Float>(1.06, 1.00, 0.94),
            // Same colour-negative mask family as the Impossible
            // stock: a slightly lighter orange than the tungsten
            // stocks' batch.
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Verity 640: the truthful one - a stock baked from a look
    /// Jared dialed in BY HAND on Vesper 640T (shot 756E972C,
    /// 2026-12-16) while chasing "color match the world as
    /// closely as possible, but it still looks like film". Every
    /// parameter below is his override set folded into the stock
    /// with FilmOverrides.applied(to:) semantics, so the stock
    /// develops his print with NO overrides (full fold math and
    /// replay tables: STOCKS-NOTES.md, Verity section):
    /// - exposureScale 0.76485145: his exposure multiplier,
    ///   verbatim (the metering re-normalises around it exactly
    ///   as it did around his override).
    /// - Crystals: Vesper's population at crystalSize x0.5 -
    ///   his grain x0.5. 320 at size 0.725 = ~609 crystals per
    ///   pixel; the estimator noise at the metered p92 falls to
    ///   ~0.08 decades, the finest in the lineup. The film
    ///   signature is carried by response and halation, not by
    ///   grain size.
    /// - Halation 1.35775583 = Vesper's 0.85 x his 1.5973598:
    ///   the strongest bloom in the lineup, deliberately - he
    ///   pushed it UP while neutralising everything else.
    ///   Threshold/radius/tint/weights stay Vesper's.
    /// - printBalance = Vesper's x his balance triplet
    ///   (1.1113862, 1.3055922, 1.5925742): the warm correction
    ///   that tamed Vesper's teal, carried in the print chain
    ///   itself (folding it into the cast target instead would
    ///   double-count it - the solver composes its aim on top
    ///   of the chain; see the notes).
    /// - paperContrast 0.87355606: his absolute grade was
    ///   0.69884485 (contrast overrides are ABSOLUTE in
    ///   applied(to:)). A stock declaring 0.69884485 natively
    ///   would NOT reproduce his print: his develop ran with
    ///   the solver's contrast solve ABSTAINED (explicit user
    ///   contrast), while a native stock gets the full solve,
    ///   which re-grades toward the 0.65 spread target and
    ///   lands at C 0.611, spread 0.650 against his 0.703
    ///   (replay). The declared value is his grade divided by
    ///   the solver's floor multiplier (0.69884485 / 0.8): the
    ///   solver's range [0.8, 2.0] then bottoms out exactly at
    ///   his grade, so the lab can grade this stock UP from
    ///   his contrast but never below it - the same
    ///   floor-running behaviour Vesper itself shows (k 0.80
    ///   on all eight archived scenes). On the reference shot
    ///   the no-override develop reproduces his print to
    ///   |dMeans| <= 0.002, spread identical.
    /// - displayGamma 2.0960395: his absolute gamma, verbatim
    ///   (a touch under the lineup's 2.2 - brighter midtones).
    /// - printCastTarget (0.90, 0.98, 1.13): the effective cast
    ///   of his print measured against its own Apple normal
    ///   photo - print means (0.385, 0.368, 0.410) over normal
    ///   means (0.525, 0.461, 0.449), geometric-mean normalised
    ///   = (0.904, 0.984, 1.125), rounded to the lineup's
    ///   precision. His print sat essentially ON Vesper's cast
    ///   relative to Apple; what his balance changed was the
    ///   print chain underneath it, which the fold above
    ///   carries.
    /// - printKey 0.27, paper, toe, lift, filmBase: Vesper's.
    ///   His key was Vesper's key; nothing in his overrides
    ///   asked it to move.
    public static var verity640: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 8.0,               // Vesper's 640-speed budget
                  crystalDensity: 1110,
                  crystalSize: 1.35,       // Vesper's 1.45 x his grain 0.5 -> ~609 per pixel
                  gamma: 1.45, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.65,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Verity 640",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 1.35775583,   // 0.85 x 1.5973598
            halationThreshold: 0.85,
            halationRadius: 90,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            printBalance: SIMD3<Float>(0.07112872, 0.07833553, 0.07007326),
            paperContrast: 0.87355606,      // his 0.69884485 / 0.8 (see above)
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.0960395,
            paperDMin: 0.05, paperDMax: 3.1,
            paperCenter: -2.0, paperSteepness: 3.4,
            printCastTarget: SIMD3<Float>(0.90, 0.98, 1.13),
            printKey: 0.27,
            filmBase: SIMD3<Float>(0.95, 0.55, 0.28),
            exposureScale: 0.76485145,
            monochrome: false)
    }

    /// Black & white silver stock ("Technoir" in AaronFilm's naming).
    /// Single panchromatic layer, no dye clouds — density comes straight
    /// from silver, so dye spread is minimal. Contrasty curve, fine grain.
    public static var technoirBW: FilmStock {
        let silver = Layer(
            sensitivity: SIMD3<Float>(0.30, 0.55, 0.15), // panchromatic, red-shy like classic B&W film
            speed: 7.0,
            crystalDensity: 453,
                  crystalSize: 1.35,                          // ~248 crystals per pixel
            // Same widened H&D window as the colour stocks
            // (negative-density pass, Part B): the logE axis is
            // recovered exposure and the metering is stock-blind,
            // so the window placement carries over; dMax 2.55
            // keeps the span at 2.43. Unreplayed (no mono density
            // stats archived) - first mono device shot is the check.
            gamma: 1.3, toe: -1.2, shoulder: -0.1,
            dMin: 0.12, dMax: 2.55,
            dyeSpread: 1.2)                             // silver image: almost no cloud spread
        return FilmStock(
            name: "Technoir B&W",
            layers: [silver, silver, silver],
            halationStrength: 0.25,                     // B&W stocks keep their anti-halation backing
            halationThreshold: 0.60,
            halationRadius: 40,
            halationTint: SIMD3<Float>(1.00, 0.90, 0.80),
            printBalance: SIMD3<Float>(0.050, 0.050, 0.050),
            paperContrast: 1.05,
            printLift: 0.01,
            printToe: 0.08,   // smaller than 800T: the lift already floors this stock's blacks
            displayGamma: 2.2,
            // Paper H&D (print stage v3): a slightly softer paper
            // than the 800T's; the lift floor (0.123 display) still
            // bounds this stock's blacks from below. No cast
            // target - monochrome skips the balance solve.
            paperDMin: 0.06, paperDMax: 2.6,
            paperCenter: -2.0, paperSteepness: 3.0,
            printCastTarget: SIMD3<Float>(1, 1, 1),
            // B&W film base is near-clear: a whisper of neutral
            // base fog, no mask tint.
            filmBase: SIMD3<Float>(0.95, 0.95, 0.95),
            exposureScale: 1.0,
            monochrome: true)
    }

    /// The "impossible" stock: what if blue wavelengths were the long ones?
    /// Identical emulsion to a 640-speed colour stock except the blue- and
    /// red-sensitive layers swap spectral sensitivities. Skies expose the
    /// "red" layer, skin tones go strange, and halation (which follows the
    /// sensitivities) shifts colour with it. Pure parameter play — the
    /// engine runs exactly the same code as for any other stock.
    public static var impossible640T: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 8.0,
                  crystalDensity: 277,
                  crystalSize: 1.35,        // ~152 crystals per pixel
                  // Same widened H&D window as the other stocks
                  // (negative-density pass, Part B); dMax 2.60
                  // gives spans of 2.20-2.44 across the layers.
                  gamma: 1.3, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.60,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Impossible 640T",
            layers: [
                // Blue-sensitive layer wearing the red layer's sensitivity,
                // and vice versa. The green layer is untouched.
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.40, dyeSpread: 2.0),
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.28, dyeSpread: 2.6),
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.16, dyeSpread: 3.2),
            ],
            halationStrength: 0.40,
            halationThreshold: 0.55,
            halationRadius: 70,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            printBalance: SIMD3<Float>(0.048, 0.052, 0.070),
            paperContrast: 0.95,
            printLift: 0.02,
            printToe: 0.12,
            displayGamma: 2.2,
            // Paper H&D (print stage v3). No cast target: this
            // stock's character is its swapped emulsion, not a
            // rendering cast, so the solver aims at neutral.
            paperDMin: 0.05, paperDMax: 2.8,
            paperCenter: -2.0, paperSteepness: 3.2,
            printCastTarget: SIMD3<Float>(1, 1, 1),
            // Same colour-negative family as the 800T: orange mask.
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    // MARK: Library pass (2026-12-16)
    //
    // Ten stocks designed as a set and replay-verified with the
    // house port (library_pass.py) against the archived eight
    // scenes: every pair separates on the interior signature
    // (channel means / spread / saturation proxy - full table in
    // STOCKS-NOTES.md, LIBRARY section), and Marquee's split
    // tone separates in the zone test. Two lessons from the pass
    // are baked into the sets below: a hue lean the balance
    // solve would otherwise neutralise is carried in
    // printBalance (the Verity fold), not only in the cast
    // target, which the solver applies at adaptive strength;
    // and a declared paperContrast well under the solver's
    // spread target acts as a ceiling on the grade, not a
    // target it must reach (Blush, Keepsake).

    /// Verdant 400D: the green/yellow stock. The green-sensitive
    /// layer's red sensitivity rises (0.28 -> 0.34) and the
    /// red-sensitive layer's green rises with it (0.30 -> 0.36),
    /// so foliage hues separate in the negative itself instead
    /// of surviving as one green mass; the print chain leans
    /// green-gold (G paper gain down, B up in printBalance, the
    /// cast aimed the same way) so the balance solve cannot
    /// neutralise the lean back out. Medium contrast, fine
    /// grain, a whisper of warm halation. Daylight. Replay:
    /// the only stock whose G channel leads its means
    /// (0.37/0.41/0.37, R/G 0.91).
    public static var verdant400D: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 6.5,
                  crystalDensity: 388,
                  crystalSize: 1.35,        // ~213 crystals per pixel
                  gamma: 1.25, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.60,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Verdant 400D",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.34, 1.00, 0.20), dMin: 0.30, dyeSpread: 2.6), // green-sensitive, red-lifted
                layer(SIMD3<Float>(1.00, 0.36, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive, green-lifted
            ],
            halationStrength: 0.30,
            halationThreshold: 0.88,
            halationRadius: 70,
            halationTint: SIMD3<Float>(0.90, 0.55, 0.12),
            printBalance: SIMD3<Float>(0.064, 0.0528, 0.0537),
            paperContrast: 0.95,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.05, paperDMax: 2.9,
            paperCenter: -2.0, paperSteepness: 3.0,
            printCastTarget: SIMD3<Float>(1.00, 1.10, 0.90),
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Glacier 200D: the cool one. A blue-cyan cast aimed hard
    /// (1.20) and carried in the chain (B paper gain down, R
    /// up), the brightest key in the lineup (0.37), fine grain,
    /// almost no halation and what little there is runs cool.
    /// Crisp paper. Replay: the bluest print in the lineup
    /// (means 0.39/0.42/0.57, B/R 1.47) with the highest anchor
    /// saturation - the cold, clean opposite of Ember. (The
    /// first replay draft, cast-only, landed within 0.01 of
    /// Vesper on every axis; the chain bake is what separates
    /// it.)
    public static var glacier200D: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 5.5,
                  crystalDensity: 506,
                  crystalSize: 1.35,        // ~278 crystals per pixel
                  gamma: 1.22, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.65,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Glacier 200D",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.08,
            halationThreshold: 0.92,
            halationRadius: 50,
            halationTint: SIMD3<Float>(0.75, 0.85, 1.00),
            printBalance: SIMD3<Float>(0.0691, 0.060, 0.0374),
            paperContrast: 1.05,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.04, paperDMax: 2.95,
            paperCenter: -2.0, paperSteepness: 3.1,
            printCastTarget: SIMD3<Float>(0.84, 0.98, 1.20),
            printKey: 0.37,
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Ember 250D: warm golden. The amber lean is baked into
    /// the print chain (R gain down, B up) under a warm cast
    /// aim, with the strongest warm halation of the daylight
    /// stocks - late-afternoon light as a stock. Soft-medium
    /// contrast, cozy mid key. Replay means 0.44/0.39/0.37
    /// (B/R 0.85, R/G 1.13): the warm mirror of Glacier.
    public static var ember250D: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 6.0,
                  crystalDensity: 316,
                  crystalSize: 1.35,        // ~173 crystals per pixel
                  gamma: 1.20, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.55,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Ember 250D",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.45,
            halationThreshold: 0.85,
            halationRadius: 80,
            halationTint: SIMD3<Float>(1.00, 0.38, 0.10),
            printBalance: SIMD3<Float>(0.0589, 0.0630, 0.0594),
            paperContrast: 0.90,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.05, paperDMax: 2.85,
            paperCenter: -2.0, paperSteepness: 2.8,
            printCastTarget: SIMD3<Float>(1.14, 1.00, 0.88),
            printKey: 0.33,
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Blush 320T: tungsten warmth pushed rose. The softest
    /// declared grade in the lineup (paperContrast 0.60 - a
    /// ceiling on the solver, per the library-pass lesson), a
    /// gentle print lift, pink halation with a rose tint, and a
    /// cast that holds green down (0.90) so skin and neutrals
    /// go pink rather than neutral. Portrait manners: bright
    /// key (0.35), shadows that sit up (replay p10 ~0.18).
    public static var blush320T: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 6.2,
                  crystalDensity: 298,
                  crystalSize: 1.35,        // ~164 crystals per pixel
                  gamma: 1.05, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.55,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Blush 320T",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.55,
            halationThreshold: 0.80,
            halationRadius: 90,
            halationTint: SIMD3<Float>(1.00, 0.42, 0.30),
            printBalance: SIMD3<Float>(0.064, 0.060, 0.044),
            paperContrast: 0.60,
            printLift: 0.02,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.06, paperDMax: 2.7,
            paperCenter: -2.0, paperSteepness: 2.2,
            printCastTarget: SIMD3<Float>(1.07, 0.90, 1.04),
            printKey: 0.35,
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Solana 100D: the vivid daylight stock, Ektar direction.
    /// The widest cast in the lineup (1.26 / 0.95 / 0.82) over
    /// a warm-leaning chain, the finest grain of the colour
    /// stocks, high declared contrast, and the widest replay
    /// spread of any colour stock (0.88) - saturation carried
    /// by hue separation (replay R/G 1.21, the lineup's
    /// highest) rather than by a single cast shove.
    public static var solana100D: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 4.5,
                  crystalDensity: 579,
                  crystalSize: 1.35,        // ~318 crystals per pixel
                  gamma: 1.25, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.70,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Solana 100D",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.20,
            halationThreshold: 0.90,
            halationRadius: 60,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            printBalance: SIMD3<Float>(0.0550, 0.060, 0.0511),
            paperContrast: 1.15,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.04, paperDMax: 3.0,
            paperCenter: -2.0, paperSteepness: 3.1,
            printCastTarget: SIMD3<Float>(1.26, 0.95, 0.82),
            printKey: 0.33,
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Keepsake 400: the faded/expired look, honestly built -
    /// a thin negative (dMax 2.45, gamma 1.05), a real print
    /// lift (0.025) and a soft, low paper (DMax 2.3,
    /// steepness 2.2) under a warm cast, so the blacks sit up
    /// grey-warm and the whole print reads sun-faded rather
    /// than merely washed. Replay: the lowest spread (0.67)
    /// and saturation (0.009) of the colour lineup, p10 ~0.20.
    public static var keepsake400: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 6.5,
                  crystalDensity: 335,
                  crystalSize: 1.35,        // ~184 crystals per pixel
                  gamma: 1.05, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: 2.45,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Keepsake 400",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0), // blue-sensitive
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2), // red-sensitive
            ],
            halationStrength: 0.35,
            halationThreshold: 0.82,
            halationRadius: 80,
            halationTint: SIMD3<Float>(1.00, 0.40, 0.14),
            printBalance: SIMD3<Float>(0.064, 0.060, 0.044),
            paperContrast: 0.70,
            printLift: 0.025,
            printToe: 0.10,
            displayGamma: 2.2,
            paperDMin: 0.08, paperDMax: 2.3,
            paperCenter: -2.0, paperSteepness: 2.2,
            printCastTarget: SIMD3<Float>(1.09, 1.01, 0.91),
            printKey: 0.36,
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Marquee: the split-tone. Per-layer H&D curves do the
    /// work - the blue-sensitive layer runs a shallow gamma
    /// (1.15) over a short density range while the
    /// red-sensitive layer runs steep (1.45) and deep, so the
    /// print's shadow leg leans teal and its highlight leg
    /// leans warm; a warm-leaning print chain sets the overall
    /// balance between them. Replay zone test: shadow B/R
    /// minus highlight B/R is +0.30 to +1.10 on all eight
    /// archived scenes (interiors at the gentle end, outdoor
    /// tele at the strong end); no other stock in the lineup
    /// separates its zones at all. Design note: the naive
    /// assignment (steep blue layer, shallow red layer) splits
    /// BACKWARDS - the dMin mask dominates the shadow leg -
    /// which the replay caught before any device build did.
    public static var marquee: FilmStock {
        func layer(_ sensitivity: SIMD3<Float>, dMin: Float, dyeSpread: Float,
                   gamma: Float, dMax: Float) -> Layer {
            Layer(sensitivity: sensitivity,
                  speed: 6.8,
                  crystalDensity: 350,
                  crystalSize: 1.35,        // ~192 crystals per pixel
                  gamma: gamma, toe: -1.2, shoulder: -0.1,
                  dMin: dMin, dMax: dMax,
                  dyeSpread: dyeSpread)
        }
        return FilmStock(
            name: "Marquee",
            layers: [
                layer(SIMD3<Float>(0.20, 0.42, 1.00), dMin: 0.45, dyeSpread: 2.0, gamma: 1.15, dMax: 2.52), // blue-sensitive: shallow
                layer(SIMD3<Float>(0.28, 1.00, 0.22), dMin: 0.30, dyeSpread: 2.6, gamma: 1.30, dMax: 2.60), // green-sensitive
                layer(SIMD3<Float>(1.00, 0.30, 0.08), dMin: 0.18, dyeSpread: 3.2, gamma: 1.45, dMax: 2.63), // red-sensitive: steep, deep
            ],
            halationStrength: 0.40,
            halationThreshold: 0.85,
            halationRadius: 80,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            printBalance: SIMD3<Float>(0.0563, 0.060, 0.0519),
            paperContrast: 1.02,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.05, paperDMax: 2.95,
            paperCenter: -2.0, paperSteepness: 3.3,
            printCastTarget: SIMD3<Float>(1.12, 1.00, 0.90),
            printKey: 0.33,
            filmBase: SIMD3<Float>(0.95, 0.58, 0.30),
            exposureScale: 1.0,
            monochrome: false)
    }

    /// Argent 400: the classic B&W the lineup lacked - a
    /// panchromatic silver layer (green-strong, some red,
    /// little blue) at a moderate gamma, honest mid greys,
    /// medium grain, and a neutral paper with no lift and no
    /// tricks. Where Technoir is a look, Argent is a film:
    /// the deepest honest shadows of the mono stocks at the
    /// standard key (replay p10 0.09 vs Technoir's lifted
    /// 0.15), its spread carried by the negative rather than
    /// the paper.
    public static var argent400: FilmStock {
        let silver = Layer(
            sensitivity: SIMD3<Float>(0.34, 0.50, 0.24), // panchromatic, balanced
            speed: 6.5,
            crystalDensity: 380,
                  crystalSize: 1.35,                          // ~208 crystals per pixel
            gamma: 1.22, toe: -1.2, shoulder: -0.1,
            dMin: 0.12, dMax: 2.50,
            dyeSpread: 1.2)                             // silver image: almost no cloud spread
        return FilmStock(
            name: "Argent 400",
            layers: [silver, silver, silver],
            halationStrength: 0.18,
            halationThreshold: 0.65,
            halationRadius: 40,
            halationTint: SIMD3<Float>(1.00, 0.92, 0.82),
            printBalance: SIMD3<Float>(0.050, 0.050, 0.050),
            paperContrast: 0.98,
            printLift: 0.0,
            printToe: 0.10,
            displayGamma: 2.2,
            paperDMin: 0.05, paperDMax: 2.7,
            paperCenter: -2.0, paperSteepness: 3.0,
            printCastTarget: SIMD3<Float>(1, 1, 1),
            filmBase: SIMD3<Float>(0.95, 0.95, 0.95),
            exposureScale: 1.0,
            monochrome: true)
    }

    /// Carbon 1600: pushed B&W. A fast, sparse emulsion (~72
    /// crystals per pixel, the strongest grain amount in the
    /// app; crystal size is the library-standard 1.35 like
    /// every stock since 2026-12-20) driven up a steep H&D
    /// (gamma 1.55)
    /// and printed on the hardest paper in the lineup
    /// (DMax 3.2, steepness 3.8) at the darkest key (0.28):
    /// crushed blacks, chalky highlights, mid-tones mostly
    /// evacuated. Replay luminance 0.04/0.12/0.93, spread
    /// 0.89 - the widest of the mono stocks. Night, flash,
    /// and bad light as a style.
    public static var carbon1600: FilmStock {
        let silver = Layer(
            sensitivity: SIMD3<Float>(0.30, 0.55, 0.15), // Technoir's panchromatic cut
            speed: 11.5,
            crystalDensity: 131,
                  crystalSize: 1.35,                          // ~72 crystals per pixel
            gamma: 1.55, toe: -1.2, shoulder: -0.1,
            dMin: 0.12, dMax: 2.75,
            dyeSpread: 1.0)                             // hard silver: minimal cloud
        return FilmStock(
            name: "Carbon 1600",
            layers: [silver, silver, silver],
            halationStrength: 0.30,
            halationThreshold: 0.70,
            halationRadius: 45,
            halationTint: SIMD3<Float>(1.00, 0.32, 0.10),
            printBalance: SIMD3<Float>(0.050, 0.050, 0.050),
            paperContrast: 1.25,
            printLift: 0.0,
            printToe: 0.15,
            displayGamma: 2.2,
            paperDMin: 0.05, paperDMax: 3.2,
            paperCenter: -2.0, paperSteepness: 3.8,
            printCastTarget: SIMD3<Float>(1, 1, 1),
            printKey: 0.28,
            filmBase: SIMD3<Float>(0.95, 0.95, 0.95),
            exposureScale: 1.0,
            monochrome: true)
    }

    /// Umber 200: warm-toned mono. A soft B&W negative
    /// (gamma 1.18, dMax 2.45, a touch of lift) printed
    /// through a warm paper chain - the print balance itself
    /// is the toner (R gain low at 0.040, B gain high at
    /// 0.064), so the print lands sepia-brown (replay print
    /// means 0.48/0.42/0.35) with a warm film base to match
    /// in the negative view. The gentlest mono: lifted
    /// shadows (p10 0.15), the lowest mono spread (0.69),
    /// fine-medium grain, a slightly warm halation tint.
    public static var umber200: FilmStock {
        let silver = Layer(
            sensitivity: SIMD3<Float>(0.32, 0.52, 0.20),
            speed: 5.5,
            crystalDensity: 316,
                  crystalSize: 1.35,                          // ~173 crystals per pixel
            gamma: 1.18, toe: -1.2, shoulder: -0.1,
            dMin: 0.12, dMax: 2.45,
            dyeSpread: 1.3)                             // a slightly softer cloud for the soft look
        return FilmStock(
            name: "Umber 200",
            layers: [silver, silver, silver],
            halationStrength: 0.22,
            halationThreshold: 0.62,
            halationRadius: 45,
            halationTint: SIMD3<Float>(1.00, 0.85, 0.60),
            printBalance: SIMD3<Float>(0.040, 0.050, 0.064),
            paperContrast: 0.92,
            printLift: 0.008,
            printToe: 0.08,
            displayGamma: 2.2,
            paperDMin: 0.06, paperDMax: 2.5,
            paperCenter: -2.0, paperSteepness: 2.7,
            printCastTarget: SIMD3<Float>(1, 1, 1),
            printKey: 0.35,
            filmBase: SIMD3<Float>(0.97, 0.93, 0.86),
            exposureScale: 1.0,
            monochrome: true)
    }

    /// All bundled presets, in picker order.
    public static var presets: [FilmStock] {
        [.trueColor160, .tungsten800T, .vesper640T, .solstice400D, .verity640, .technoirBW, .impossible640T,
         .verdant400D, .glacier200D, .ember250D, .blush320T, .solana100D, .keepsake400,
         .marquee, .argent400, .carbon1600, .umber200]
    }
}
