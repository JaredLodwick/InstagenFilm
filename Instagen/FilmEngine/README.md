# Film Simulation Engine — Phase 1

A standalone, dependency-free (Foundation + Metal + CoreVideo) module that
"develops" a linear photo through a simulated film stock. It implements the
pipeline in `../../goals/film-simulation-camera-from-instagen-mobile-fork/files/film-engine-design.md`:
no grain overlay, no halation filter — both emerge from a stochastic model of
the emulsion.

## Files

| File | Role |
|---|---|
| `FilmStock.swift` | Every tunable parameter of a stock, plus the three presets (`tungsten800T`, `technoirBW`, `impossible640T`). |
| `FilmKernels.metal` | The five compute kernels. Compiled from source at runtime by the engine, so the module is self-contained. |
| `FilmEngine.swift` | Owner class: device/queue/pipelines, texture plumbing, tiled execution, progress. `develop(pixelBuffer:stock:seed:inputIsSRGB:progress:) async -> CVPixelBuffer?`. |

## Pass order (as implemented)

1. **halationExtract** (quarter resolution, full frame) — averages scene
   luminance over 4×4 blocks, keeps the over-threshold part with a smooth
   knee. This is light that will punch through the emulsion and bounce off
   the film base.
2. **blurH + blurV on the halation map** — the same separable Gaussian
   kernels used for dye diffusion, with a wide radius (stock halation
   radius / 4, red channel only). Skipped entirely for stocks with no
   halation; the expose pass then samples a 1×1 zero texture.
3. Per horizontal tile (256 rows + halo):
   - **exposeActivate** — per pixel, per layer: exposure from spectral
     sensitivity + halation contribution; crystal activation probability
     `p = 1 - exp(-E · speed)`; Poisson draw of activated crystals;
     activated fraction inverted back to an effective exposure (this is
     where the grain noise enters); H&D curve → dye density.
   - **blurH + blurV on the density tile** — dye-cloud diffusion, with a
     different radius per layer.
   - **printThrough** — negative → positive through a paper H&D
     curve (print stage v3): per channel, paper exposure
     `pe = balance · 10^(−(density − dMin)′ · paperContrast)` (the ′
     is the stock's paper toe), paper density from the tanh
     characteristic curve (`paperDMin`/`paperDMax`/`paperCenter`/
     `paperSteepness`), print value = reflectance `10^(−P)`, then
     print lift, then display-gamma encoding. Writes straight into
     the output buffer.

Input is wrapped zero-copy via `CVMetalTextureCache` (32BGRA, 32RGBA or
64RGBAHalf). Output is a new `64RGBAHalf` pixel buffer. The RNG is seeded
per pixel from global coordinates + the per-photo seed, so tiles can run
in any order and the same seed always reproduces the same grain.

## Tuning knobs (per stock, in `FilmStock.swift`)

- **Grain amount/size** — `crystalDensity` and `crystalSize` per layer.
  Crystals per pixel = density / size². Fewer, bigger crystals → coarser,
  louder grain. Fast stocks (800T) want big crystals; the B&W stock is
  deliberately finer.
- **Contrast / tonal range** — per-layer H&D `gamma` (segment exponent),
  `toe` and `shoulder` (log₁₀ exposure range), `dMin`/`dMax` (density
  range). Per-layer `dMin` differences are the orange mask on colour
  stocks; print balance compensates. All presets run gamma 1.3 over a
  narrow window (toe −1.2, shoulder −0.1) fitted to the metered
  ProRAW band, with dMax ≈ 2.6 — the negative-density pass
  (2026-12-16); the window is deliberately NOT a real scene's
  exposure range, and widening it lives here, never in the metering
  target (bug #6). See NEGDENSITY-NOTES.md in the project notes.
- **Colour response** — per-layer `sensitivity` (a 3-vector against scene
  RGB) and `speed`. Swapping two layers' sensitivity vectors is the whole
  "impossible stock" trick.
- **Softness / fringing** — per-layer `dyeSpread` (diffusion radius in
  pixels). Deeper layers spread more.
- **Halation** — `halationStrength`, `halationThreshold`, `halationRadius`,
  `halationTint`. 800T: strong, wide, red. B&W: weak. Set strength 0 to
  disable.
- **Print look** — `printBalance` (per-channel printer exposure),
  `paperContrast`, `printLift` (shadow lift), `displayGamma`,
  `exposureScale` (global speed trim), the paper H&D fields
  (`paperDMin`, `paperDMax`, `paperCenter`, `paperSteepness`),
  and `printCastTarget` (the stock's intended rendering cast,
  which the auto-print balance solver aims at).

All preset numbers are plausible first approximations, not measurements.
Expect a tuning pass against real captures (and the future grain
microscope, which can render the density texture directly — the engine's
intermediates already have exactly that data).

## Known v1 simplifications

- **Pixel-level Poisson, not per-crystal.** One Poisson draw per pixel per
  layer with mean = crystalsPerPixel · p, instead of simulating individual
  crystals at sub-pixel positions. Consequence: grain has no spatial
  clumping of its own — apparent clumping comes only from the dye
  diffusion pass. A high-fidelity mode could subdivide pixels later.
- **Normal approximation for large Poisson means** (λ ≥ 30, i.e. bright
  areas of fine-grained layers); exact Knuth sampling in the shadows
  where counts are small and grain character matters most.
- **H&D curve is a power segment** between toe and shoulder points, not a
  fitted S-curve with independent toe/shoulder softness.
- **Dye diffusion is a normalised Gaussian convolution** of density, not
  an amount-weighted reaction-diffusion; edges between very dense and
  very clear areas will spread slightly more politely than real dye.
- **Halation is computed at quarter resolution** from 4 luminance taps per
  block and one wide blur; fine highlight structure inside the glow is
  lost (physically it mostly is too).
- **Print-through is a single equation** — no paper H&D curve, no
  interlayer (interimage) effects, no developer adjacency effects
  (Eberhard/Kostinsky), no spectral dye absorption curves: each dye is
  assumed to absorb only its complementary channel.
- **Input must already be linear** (or flagged sRGB for a decode on read);
  DNG decoding/linearisation lives in the capture side of the fork, per
  the design doc, not in this module.
- **One develop at a time per engine instance** (shared scratch textures).

## Integration notes

- `FilmEngine()` (convenience init) loads the `FilmKernels.metal` source
  from the asset catalog's "FilmKernels" data asset
  (`Assets.xcassets/FilmKernels.dataset`), falling back to a bundle
  resource of the same name; or use `FilmEngine(metalSource:)` with the
  source text directly (the Mac test harness route). Do NOT add the
  .metal file to the target's Sources or Resources - an explicit
  reference makes Xcode schedule a duplicate MetalLink for
  default.metallib. A nil engine means "unavailable" — fall back
  gracefully.
- The fork's develop step slots into the preview-before-submit seam
  described in `../INTEGRATION-BRIEF.md` §4; feed it the RAW-derived linear
  buffer, not the cropped `UIImage` pipeline output.
