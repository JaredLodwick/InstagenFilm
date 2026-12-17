# Film Pipeline: Stages, Logging and Diagnostics

The InstagenFilm fork's reason to exist: capture a real RAW negative and
develop it through the film simulation engine. This document maps the
pipeline, says where the logs live, and keeps the running bug log.
Update it whenever a stage changes or a bug is found/fixed.

## Pipeline stages

1. **Capture** - capture runs on a PHYSICAL lens, not the virtual
   multi-camera device. `bestDevice` prefers the physical wide camera
   (ultra-wide, then telephoto, behind it); the virtual triple/dual
   devices are only a last-resort fallback: they are only ever read
   in ProRAW mode (their legacy flow) and list only ProRAW (l64r)
   there, whose baked-in processing lifts blacks and caps
   highlights before the engine sees the scene. Lens changes are
   device switches (`switchCamera(to:)`, driven by the zoom pill's
   tap-to-cycle `cycleLens()` and the `availableCameras` list); there
   is no continuous zoom on a shot - `setZoomLevel` stays
   virtual-only and inert, and every physical back lens is pinned to
   `videoZoomFactor` 1.0. Because the RAW format list is a
   per-active-format property AND modal - Bayer formats list only
   with `isAppleProRAWEnabled` off, ProRAW formats only with it on -
   and `selectBestPhotoFormat` chooses purely on video criteria,
   every device activation (initial configure and both switch
   paths, inside the session configuration block - also the only
   place the ProRAW flag may be flipped) ends with
   `ensureRawCapableFormat`. On a physical back lens it reads the
   chosen format in Bayer mode first (a Bayer hit finishes there,
   ProRAW left disabled so capturePhoto's Bayer rules engage),
   remembers any ProRAW offer without settling for it, then probes
   the device's other formats closest-first (photo-intent formats
   first, then a tier that relaxes only the 420-subtype clause),
   reading each in Bayer mode then ProRAW mode: any Bayer offer
   anywhere on the device beats any ProRAW-only offer. If no format
   offers Bayer, it finishes on the closest ProRAW-offering format
   with ProRAW enabled; if no format offers RAW at all, the
   originally chosen format and the pre-existing flag state are
   restored and the companion fallback proceeds. The virtual
   fallback and the front camera keep the earlier single-mode
   (ProRAW-only) flow. (The first physical-device run listed no RAW
   on any lens because this step did not exist; the round-2 version
   then read only in ProRAW mode - its own enablement masked Bayer -
   so the wide lens came back offering only l64r. See
   BAYER-NOTES.md, Rounds 2-3.) `CameraEngine.capturePhoto()` prefers a
   Bayer RAW format (ProRAW second, processed-only fallback) and
   requests the RAW photo plus a processed companion. Bayer captures
   follow AVFoundation's RAW rules: `photoQualityPrioritization`
   forced to `.speed` (overriding the HDR toggle, which still governs
   ProRAW and processed captures), zoom pinned at exactly 1.0
   (re-pinned defensively at capture if it ever drifts), and depth
   data delivery never requested (nothing in the pipeline consumes
   it). `PhotoCaptureProcessor` buffers both delegate deliveries and
   completes once with a `CapturedPhoto` (`image` = processed
   companion, `rawImageData` = full-sensor DNG, `processedImageData`
   = the processed photo's delivered bytes, un-cropped - `image`
   itself is cropped to the 2:3 preview by `CameraEngine` before
   the hand-off, so the bytes are the only full-frame record of
   Apple's rendering).
2. **Enqueue** - `CameraOrchestrator` hands the capture to
   `DevelopmentQueue.enqueue`, which persists the DNG (the negative),
   the companion JPEG and a small preview into `Documents/FilmRoll/`,
   and inserts a `FilmShot` into the roll index. For RAW shots it
   also persists the processed bytes verbatim as the shot's
   **normal photo** (`<id>-normal.heic`/`.jpg`,
   `FilmShot.normalPhotoFilename`) - Apple's own rendering of the
   capture, kept as the tuning reference (see DEV-DATA-NOTES.md).
   Companion-only shots keep no normal photo: their companion is
   the input itself. Development never reads the normal photo.
   The shutter never waits for development.
3. **Decode** - `RawPhotoDecoder.decodeLinear` runs the DNG through
   `CIRAWFilter` (neutral settings: no tone curve, no noise reduction,
   no lens corrections, as-shot white balance) into a linear
   `64RGBAHalf` CVPixelBuffer at full sensor resolution, sensor
   orientation.
4. **Develop** - `FilmEngine.develop` runs the Metal kernels
   (halation, expose/activate per 256-row tile, dye diffusion,
   print-through) with the shot's loaded `FilmStock` and per-shot seed.
   Input and output buffers are the same size. First, a CPU
   **negative-metering** stage measures the decoded input and sets
   the exposure the emulsion receives (see **Negative metering**
   below - without it, bright scenes saturate crystal activation
   and develop to fog, bug #6). Development then runs
   in two loops over per-tile density textures: loop 1 exposes and
   diffuses every tile into its own texture, the lab measures that
   density and sets the printer (see **Auto-print** below), then
   loop 2 runs print-through from the same tile textures with the
   corrected print balance. (An earlier build routed the tiles
   through one full-frame density texture instead - that is bug
   #5, and it is gone.)
5. **Print finishing** - RAW path only: `DevelopmentQueue.makePrint`
   center-crops the developed frame to the companion's aspect (the 2:3
   print crop). No rotation: CIRAWFilter's output is already in display
   orientation (see bug #1). The companion path skips this stage
   (already cropped and upright).
6. **Write** - the print is encoded to JPEG (`<shot id>-developed.jpg`)
   and the shot is marked developed.

## Capture feedback

- Shutter click: `AudioClickPlayer` plays the `shutter` data asset
  (shutter.wav). It is triggered from `CameraOrchestrator.capturePhoto`
  so every capture route (on-screen button, volume buttons, Camera
  Control) sounds at tap time. The player is prepared in
  `InstagenFilmApp`'s root task.
- Haptic + flash: `CameraScreen.handleShutterPress` fires a heavy
  impact haptic and a white flash overlay (0.07 s in, 0.28 s fade) at
  tap time, before the capture is dispatched.

## Logging

- `AppLogger` writes per-session files to `Documents/Instagen/` and
  prints to the Xcode console in DEBUG builds. Film pipeline lines use
  the category `FilmLab`; the development queue prefixes its lines with
  the shot's short id.
- Every development writes a **diagnostics record onto the FilmShot**
  (stage sizes/formats/bytes-per-row, EXIF orientation, target aspect,
  path taken, engine time, JPEG size). Since the capture-path
  instrumentation (2026-12-16) it opens, right after `develop start:`,
  with a `capture:` line recorded at capture time - the active lens,
  the HDR toggle state, the quality prioritization actually applied,
  the requested RAW pixel format with its family, and the full RAW
  inventory the active device/format offered
  (`capture: device=<ultrawide|wide|tele|front|virtual>
  smartHDR=<on/off> quality=<speed|balanced|quality>
  rawFormat=<FourCC> (<bayer|proraw>) rawOffered=<FourCC,FourCC,...>`
  or `rawFormat=none rawOffered=none`), carried
  on the CapturedPhoto and stored on the shot (`captureInfo`). The
  `rawOffered=` inventory (added with the Round 2 format probe) makes
  the share package alone settle whether a device/format offered RAW
  at all; device activation also logs the same inventory, plus the
  probe outcome (`activate:` lines, category `Camera`): on physical
  lenses the outcome carries a mode - `mode=bayer` (won in Bayer
  mode, ProRAW left disabled), `mode=proraw` or `mode=none`, with
  `formatsProbed=` counting every format read in Bayer mode, the
  selected format included, so a `mode=proraw` line whose count
  covers the whole sweep is a provable negative (Bayer was read for,
  and not found on, every probed format). The
  quality field is the applied value: `.speed` on every Bayer
  capture, whatever the toggle says. The line originally existed to
  settle whether the "Enable HDR capture" toggle decides RAW
  survival; the Dec 16 test pair settled that (both states kept
  their DNG - the toggle only ever set `photoQualityPrioritization`),
  and the line now documents the Bayer decision chain instead.
  `PhotoCaptureProcessor` logs each delivery (`capture delivery:` /
  `capture assembled:` lines, category `Camera`) with RAW presence
  and byte counts, and `capturePhoto` debug-logs the full RAW format
  inventory the active device offers before choosing. Since bug #6
  the record also carries
  three instrumentation lines, in pipeline order: `input:` (percentiles
  p10/p50/p92/p99 of the decoded linear buffer per channel and for
  luminance, plus the p92 of the largest per-layer exposure),
  `negExposure:` (the negative-metering factor those percentiles
  produced), and `density eff:` (the same percentiles of the developed
  density per layer and for luminance eff), alongside the `autoPrint:`
  line. Read a fog report from these first: they show where the scene
  sat on the emulsion's operating band and where the density landed.
  For RAW shots the record also carries, right after the `negative:`
  line, a `companion:` line - the kept normal photo's pixel
  dimensions and byte size (`companion: <W>x<H> <n> bytes`) - so a
  share package states what Apple delivered alongside what the
  sensor delivered.
  The record is shown in the shot detail
  view under **Diagnostics**, together with two stage renders:
  - `<id>-debug-decoded.png` - the decoded linear negative, gamma 0.45
    so the scene is visible. Written on BOTH input paths: the
    companion path renders its processed input buffer the same way,
    so every developed shot has a negative render.
  - `<id>-debug-developed.png` - the engine output before print
    finishing, values as-is.
  Since dev-data pass 2 the record also carries the developed
  density's full histograms (four `hist L0/L1/L2/lum:` lines after
  the `density eff:` line: 64 bins over eff in [0, 2.5], counts
  normalised to sum 1000 - the exact distribution behind the
  percentiles, so an offline solver replay needs no proxies), a
  `debug renders:` line naming the side renders that were written,
  and four more stage renders, all produced by the engine during
  development as side outputs (the print is identical without
  them; see DEV-DATA-NOTES.md for each one's formula):
  - `<id>-debug-negative.png` - the developed negative rendered AS
    a negative (lightbox view): per print channel, transmittance
    10^-eff times the stock's `filmBase` tint, display-gamma
    encoded. Inverted, orange-masked on colour stocks.
  - `<id>-debug-layers.png` - the CMY dye separations as one
    labelled triptych (C | M | Y = layers 2 | 1 | 0), each panel
    its layer's eff as grayscale (eff 0 white, max eff black,
    linear in density), panels slimmed to <=1600 px.
  - `<id>-debug-clean.png` - the clean develop: expected crystal
    activation (no Poisson draw) printed with the shot's own
    auto-print factors - tonality and colour with zero grain.
  - `<id>-debug-halation.png` - the halation extraction mask the
    negative stage consumed, at its native quarter resolution
    (mask 0 black, 1 white).
- Reading a bug report: find the first stage whose render or numbers
  diverge from the previous stage. That stage owns the bug.

## Sharing diagnostics from the phone

The shot detail view's **Share** button sends the shot's debug bundle
as one ZIP (ShareLink carries a single item), to hand a shot straight
into a debugging session. The package is deliberately slim: chat
share targets cap attachments at 25 MB and the original bundle (the
full-size stage PNGs) blew past that, so the ZIP now carries
**downscaled JPEGs (long edge <= 1600 px, quality 0.8)** of the
developed print and the two stage renders, plus a `diagnostics.txt`
with the shot's metadata and diagnostics text. Since the
development-data pass (2026-12-16) the ZIP also carries
`normal-photo.jpg` (same downscale) whenever the shot kept Apple's
processed rendering, and the text file's header states its status
on a `normalPhoto:` line (`companion saved (Apple processed
rendering)` / `none (companion-only shot - companion was the
input)` / `none (not delivered)`) - every package now holds the
reference alongside our stages, so tuning decisions run on
complete data. Dev-data pass 2 (same day) added the pass-2 stage
renders on the same slim terms - `negative.jpg`, `clean.jpg`,
`layers-cmy.jpg`, `halation.jpg` - plus `delta.jpg`, the
print-vs-normal difference map (the normal photo center-cropped
to the print's aspect and resized onto it; mid-grey where the two
agree, difference amplified x4), with its per-channel mean on a
`deltaVsNormal:` header line (`n/a` when the shot kept no normal
photo). A note in the text
file says what was slimmed. The full-resolution print, the stage
PNGs and the DNG negative stay in the roll on the device - no DNG
and no full-size PNG ever goes into the zip - and the auto-save to
Photos / the roll itself keep full resolution; only the share package
shrinks. (First attempt used a UIActivityViewController in a SwiftUI
sheet and rendered blank - nested sheet presentation; the ZIP +
ShareLink route replaced it.)

## Viewing

The shot detail's main image is a full-resolution zoomable view
(pinch, or double-tap to jump in) - built for inspecting grain up
close. The whole photo fits the viewer at zoom 1.0 (the image view is
pre-scaled to the fit rect; no initial zoom call). UIScrollView
rasterizes only the visible region while zooming; at 2688x4032 a
single texture suffices. If prints go to full 48MP, swap in a
CATiledLayer-backed view.

Below the print - in the viewer's page, one full screen below
it (see below) - a **Stages** card shows all of the shot's
stages as a two-column thumbnail grid (the thumbnail style the
Diagnostics section once used for two of them). Tapping a
thumbnail expands that stage full-width inside the same card,
pinch-zoomable like the print; tapping the expanded stage
collapses back to the grid. (Until 2026-12-17 the section was
one large zoomable view switched by a segmented tab control;
Jared replaced it with the grid - one tap to open, one to
close, no separate image view mode.) Each stage appears only
when the shot has its file. **Normal** is
the normal photo (Apple's rendering, saved at capture time), so
it is present as soon as the shot is enqueued, before
development finishes; companion-only shots never show it - their
companion was the input. **Raw** is the decoded/input stage
(it was labelled "Negative" until dev-data pass 2 - a positive
render wearing the wrong name). **Negative** is the developed
film rendered as a real negative (lightbox view, orange mask on
colour stocks), and **Developed** is the pre-print output. The
section is there for every developed shot, RAW or
companion-only: the stages are first-class parts of the
pipeline, not diagnostics thumbnails. The
Diagnostics section further down keeps
the text
record only - its stage thumbnails moved here, so no stage
image appears twice.

The detail viewer is also the one place the app may rotate:
while it is open the app-wide orientation lock widens to
`.allButUpsideDown` (see `OrientationGate` in
InstagenFilmApp.swift), so a landscape print can
be viewed with the phone turned. Portrait is restored when
the viewer closes.

**The viewer page itself** (2026-12-17, later the same day):
the sheet detail view is retired. Shots open in
`FilmShotViewer` - a full-page viewer restored from the
original Instagen app's MediaViewer design (the 3,331-line
`MediaViewer.swift` the fork surgery deleted; Jared
recognized its absence by the buttons). Full-screen cover,
not a sheet: the X close button, centered date pill and
ellipsis menu (Share / Delete) from the original's chrome,
paging across the roll in a page-style TabView, and the
camera session stops while the roll is up (a sheet had left
it running underneath). Each page is the iOS Photos
arrangement: the print centered in a stage exactly one
screen tall, with the record (the image's file name as the
headline, capture date, the stock demoted to a record line),
the Stages card, Diagnostics, Lab Controls and the action
stack all below the fold - scroll the photo up to reach
them. The ZoomableImageView fit re-runs on live bounds
changes, so a landscape print centers correctly in both
orientations.

Note: the viewer shows the flat print. For the emulsion itself -
the three dye layers as a field of discrete grains you can dive
through - use the shot detail's **Grain Cloud** button instead; see
the next-but-one section. It needs no persisted density buffers:
the grains are re-simulated procedurally from the shot's seed.

## Lab Controls (tuning)

Two levels of the same controls (exposure, paper contrast, print
lift, display gamma, per-channel print balance, halation, grain
size), stored as `FilmOverrides` and applied over the stock preset
at develop time:

- **Global defaults** - a row of compact chips inside the
  viewfinder on the zoom control's row, one per setting (EXP,
  CON, LIFT, GAM, BAL, HAL, GRN, plus RESET), each showing its
  current effective value. Tapping a chip pops a small slider
  card up directly above the row - no sheet - so the print
  preview stays visible while a look is dialed in; tapping the
  chip again, the shutter, or the preview toggle closes it.
  Edits write `FilmLabSettings` (persisted in UserDefaults)
  seed-relative, exactly as the sheet did: only fields moved
  away from the seed land in the overrides (bug #8). Every
  capture snapshots the current globals onto its `FilmShot` at
  enqueue time, so shots keep the settings they were developed
  with and later edits never rewrite older shots. This is where
  the stocks' default looks get dialed in. (The former sheet,
  `GlobalLabControlsView`, is no longer presented anywhere; the
  view code remains in FilmRollView.swift.)
- **Per-shot** - the shot detail view's Lab Controls panel
  (developed shots) re-develops that one shot in place from its
  kept negative with the panel's settings. The panel is closed
  by default (2026-12-17): the detail's **Re-develop** button
  in the action stack opens it, its **Run Re-develop** button
  starts the in-place re-development and dismisses the viewer
  back to the roll, where the entry shows itself developing.

Stock default note (2026-12-16): Tungsten 800T's preset print
balance is daylight-balanced - an 85B-filter equivalent (R x1.60,
G x1.15, B x0.55 over the orange-mask balance) is baked into the
stock itself, with paper contrast 1.00 and print lift 0. Raw
tungsten balance in daylight prints deep blue; that cast is one
balance-slider move away (roughly R 0.63, G 0.87, B 1.82) for
anyone who wants it. After installing a build with new stock
defaults, hit Reset in the global Lab Controls so old dialed-in
globals do not compose with the new preset.

## Negative metering (the camera stage)

Auto-print meters the print; this stage meters the negative, and
it runs first, inside `FilmEngine.develop`, before any GPU work.
It exists because the emulsion's usable operating band is much
narrower than the H&D toe-to-shoulder span suggests (bug #6 has
the full arithmetic):

- A crystal activates with probability p = 1 - exp(-E * speed);
  the activated fraction is recovered from a Poisson draw over
  ~125 crystals per pixel and clamped to 0.9999, so the recovered
  exposure can never exceed ln(10000)/speed - for 800T (speed 9)
  that is E' ~1.02, log10 E' ~0.01. (Before the Part B density
  pass the H&D shoulder sat at 0.6 and the whole top of the
  curve was unreachable dead range; the shoulder now sits at
  -0.1, just below the clamp, so pinned highlights land at
  dMax exactly - see the Part B tuning entry.)
- Well before that ceiling, once E * speed >> 1, the estimator's
  noise dwarfs 1 - p: recovered exposures become noise pinned at
  the clamp, and dye diffusion averages the noise into a smooth,
  nearly uniform density. A bright scene therefore develops to
  flat fog even though every stage is "working".
- The estimator only carries clean signal for layer exposures up
  to roughly E ~ 0.3 (800T). Nothing in the chain used to keep
  scenes there: the decoder is deliberately neutral and the
  stock's exposureScale was fixed at 1.0, so whether a scene
  landed in the band depended entirely on the camera's exposure
  and the RAW baseline. Dim scenes landed in the band by luck;
  bright daylight scenes landed 1-2 stops above it.

The metering stage is what a camera + film chain did with its
meter: choose the exposure so the scene sits on the film's
straight-line portion. Per shot, deterministically:

- **What it measures** - the decoded input buffer itself, sampled
  on the CPU on a ~160x160 grid (the same values the kernels will
  read, sRGB-decoded first on the companion path). Per channel
  and luminance percentiles, plus the p92 of the largest per-layer
  exposure (max over layers of dot(scene, sensitivity) x the
  stock's exposureScale) - the quantity that actually saturates
  activation.
- **The factor** - `negExposure = clamp(0.30 / p92 layerE, 0.02, 8)`.
  The target 0.30 puts the p92 layer exposure at log10 E = -0.52,
  t = 0.62 of the stocks' H&D segment (eff ~1.2-1.3 at p92 since
  the Part B density pass): high on the segment, below the
  clamp's dead zone, with the scene median (typically 3-5x
  lower) mid-curve where the estimator is quiet. The target did
  not move in Part B - the estimator's noise is a function of
  E * speed and crystal count only, so the density mapping
  could be widened around the band without re-opening bug #6.
- **Order of application** - the factor multiplies into the one
  exposure-scale uniform, composing after the stock's
  exposureScale and the user's exposure override (both already
  folded into the stock the engine is handed). Halation exposure
  scales by the same uniform - halation is scene light and meters
  with the scene.
- **Where it lands** - logged to the shot's diagnostics as
  `negExposure: x<factor> (p92 layerE <v> -> target 0.300; p92 lum
  <v>)`, next to the `input:` distribution line it was solved
  from. Auto-print is untouched: it still meters the developed
  density and sets the printer, exactly as before.

## Auto-print (the minilab stage)

Real film was point-and-shoot because the LAB metered every frame:
the printer set exposure and colour balance per shot. The engine
does the same, between the two develop loops, and it is what makes
the stocks usable without touching the Lab Controls - the sliders
are trim on top of the lab's settings, never a substitute for them.

- **What it measures** - the developed density itself (the per-tile
  density textures after dye diffusion - never the decoded scene,
  never the JPEG). The CPU samples the tiles' valid rows on a
  ~192x192 grid over the frame and computes exact percentiles of
  eff = density - dMin per layer, plus a luminance eff (layers
  weighted in print-channel order: R from the cyan layer, G from
  magenta, B from yellow), plus per-layer medians over the
  brightest quartile of pixels (the balance stage's bright
  anchor). Print stage v2 raised the grid from ~128x128 and
  replaced v1's binned histograms with sorted-sample percentiles:
  the quantisation was part of the solver's noise floor.
- **Auto exposure** - one factor for the whole print, solved
  through the actual printThrough formula (the paper H&D curve,
  print stage v3 - including the solved effective paper
  contrast, the stock's lift and display gamma). The factor
  scales the PAPER EXPOSURE, so its direction flipped at v3
  (larger = darker print): the median term puts the median
  luminance eff at the stock's `printKey` - display 0.34
  across the lineup (v2.1 keyed at 0.44), 0.27 for Vesper
  640T, whose identity is a darker print - and the
  highlight guard (the smallest factor that brings the 92nd
  percentile to 0.93) can only raise it from there, so the max
  of the two wins - the median sets the key, the highlights are
  protected. Clamped to [0.2, 5].
- **Auto contrast** - the paper grade: a multiplier on the stock's
  paperContrast. The solve (spread objective since v2.1) picks
  the multiplier that makes `display(p92) - display(p10)` -
  both through the same printThrough formula (paper toe
  included - see below), at the exposure the median anchor
  implies for that grade - reach 0.65 of the display range on
  the v3 paper (v2.1 aimed at 0.80 on the power-law paper,
  where the caps bound on every real negative), found by
  bisection (the spread is monotonic in the grade on these
  negatives: exposure pivots around the median, so a higher
  grade stretches both legs around the key). Constraints, in
  priority order: (1) the median key (the stock's `printKey`
  via exposure) is never traded away - the solve range is capped at the KEY
  CAP, the grade where the unclamped median exposure rises to
  the 5.0 ceiling, because past it the ceiling seizes the
  exposure and the key escapes downward; (2) the shadow cap -
  p10 must not display above 0.08, and if the spread solution
  leaves it lighter the grade rises until it complies or a cap
  binds (on the H&D paper this is reachable - replay p10
  0.08-0.10 on all eight archived scenes - where the power law
  never got below 0.23); (3) the exposure step's highlight
  guard (p92 -> 0.93). The search range is [0.8, 2.0]. The
  achieved spread is reported per shot (below), with the
  binding cap named, and any shortfall is accepted rather than
  chased. If the shot carries an explicit Lab Controls
  contrast override, the solve abstains (multiplier 1) - the
  user's grade is absolute. Monochrome stocks get the same
  spread solve on their single channel; balance stays
  colour-only.
- **Auto balance** - cast preservation (print stage v3; v2
  aimed at neutral and the prints measured red-leaning
  against the reference - channel means B/R 0.88 where
  AaronFilm's print of the same corner runs 1.28). The anchor
  per layer blends the frame's median eff with the median eff
  of its brightest quartile of pixels (weight 0.4 on the
  bright anchor, v2's blend). Each channel's full correction
  is bisected in DISPLAY space at the solved contrast and
  exposure: the balance multiplier that puts the channel's
  anchor display at the geometric mean of the three anchor
  displays times the stock's `printCastTarget` - the solver
  corrects a scene's deviation FROM the stock's declared cast
  (800T: (0.82, 0.97, 1.26), a deliberate cool lean), not
  toward neutral. Applied at v2's adaptive strength: 0.40 when
  the implied cast is small (max |ln k| <= 0.15, plausibly an
  illuminant error), ramping down to 0.15 as the cast grows
  to 0.60 (a cast that large is the scene itself, and is
  mostly left alone). Clamped per channel to [0.6, 1.7]. The
  applied strength is logged as `balanceStr=`, the target as
  `cast=`. If any channel's anchor display is ~0 the balance
  step abstains.
- **Paper toe** - printThrough re-references density through
  `eff' = eff^2 / (eff + toe)` before the paper curve, where
  `toe` is the stock's `printToe` (800T: 0.15 density units).
  The curve is a smooth density-referenced subtraction: it tends
  to (eff - toe) for dense pixels and compresses the bottom of
  the shadow leg quadratically into paper black. It exists
  because every negative is a ProRAW decode with a lifted shadow
  floor - the lowest ~0.15 density of a typical negative is the
  decode's offset, not scene - and without it the print's
  shadows float (nothing reaches true black). Every auto-print
  solve replays the toe in its paperDisplay() mirror of the
  kernel, and the grain cloud's print inversion inverts it in
  closed form, so the three consumers of the print curve
  cannot drift. The toe is a paper
  property of the stock, NOT a Lab Controls trim: the panel's
  print-lift slider means the opposite thing (it raises the
  black point after the curve) and was deliberately left alone.
- **Order of application** - preset stock -> auto-print factors ->
  the shot's Lab Controls overrides -> the print kernel. Auto-print
  folds in through `FilmStock.applyingAutoPrint` (exposure and
  balance as print-balance multiplication, contrast as a
  paperContrast multiplication), so it composes with the override
  balance multipliers in either order; the lift/gamma overrides
  are absolute and untouched by it, and a contrast override
  replaces the grade outright (the solve abstained for that shot,
  and the override is an absolute set in `applied(to:)`).
- **Where it lands** - the factors are a pure function of the
  shot's density, so development stays deterministic. They are
  stored on the shot (`autoPrintExposure`, `autoPrintBalance`,
  `autoPrintContrast`), logged to the shot's diagnostics as
  `autoPrint: exp x<factor> contrast x<factor> balance (<r>, <g>, <b>) toe=<toe> balanceStr=<strength> spread=<display spread> cast=(<r>, <g>, <b>) key=<printKey>`,
  plus ` spreadCapped=<clamp|key|shadow|highlight>` when a
  constraint capped the contrast solve, and folded
  back in by `FilmShot.effectiveStock`, which is what the grain
  cloud viewer inverts the print with - the inversion uses the
  exact print values that made the print.
- **Tripwire** - if the measured luminance-eff p92 - p50 spread is
  under 0.05, the density being metered is nearly uniform and the
  print would be fog (bug #5's signature). The shot's diagnostics
  then carry the line `autoPrint: WARNING density spread
  implausibly small` instead of failing silently. A photo of a
  genuinely blank surface can trip it legitimately; it is a label,
  not a block.

**Tuning entry (2026-12-16) - what the two-factor solve does to
the reference negative.** Shot 3B623014 (Tungsten 800T, neutral
overrides; density eff lum p10 0.471 / p50 0.604 / p92 0.958)
under the old single-factor solver printed at display
~0.38 / 0.46 / 0.72 - the whole scene squeezed into the middle.
The two-factor solve grades it hard against the contrast clamp:
the unclamped spread root is x4.78, so the multiplier lands at
**x2.0**, exposure re-solves to x0.182 on the median term and
x0.175 on the highlight guard, and the exposure floor then binds
at **x0.200**. Resulting anchors: **0.34 / 0.46 / 0.99**. The
median sits at the top of its band and the whites are true
whites now (hotter than the 0.93 guard, because the exposure
floor overrode the guard's last trim), but the shadow anchor is
arithmetically out of reach for this negative: its p10 sits only
0.133 density below its median, and printing that leg at
0.08-vs-0.44 needs a contrast multiplier around x12. The binding
constraint is the negative's own compressed shadow leg, not the
clamp - widening the clamp would chase it into chalk. Follow-up
if deeper blacks are wanted: a print-stage black point (a small
density-referenced subtraction in printThrough, a paper toe), as
its own pass. A dark-scene check (lum eff ~0.12 / 0.28 / 0.50)
solves to exp x1.05, contrast x2.0 (unclamped root x5.9), anchors
0.25 / 0.44 / 0.77 - median exact, highlight shortfall accepted,
no chalk. Full arithmetic: AUTOPRINT-NOTES.md, "Print contrast
tuning".

**Tuning entry (2026-12-16) - print stage v2.** Field verdict on
the two-factor build, from side-by-side packages against
stock-camera references: colour wrong (the gray-world balance
bleached warm scenes - the brown recliner rendered beige-grey),
contrast/brightness wrong (washed, shadows floating, no true
blacks), and output inconsistent between similar frames. The
revision, replayed offline against the three evidence negatives
before it was coded (full table: AUTOPRINT-NOTES.md, "Print
stage v2"): restrained adaptive balance (balances on the three
scenes move from (0.80, 0.93, 1.35) / (0.82, 0.94, 1.29) /
(0.75, 0.96, 1.38) to a mutually consistent ~(0.92, 0.98, 1.11) -
red no longer cut by a fifth), the paper toe above (the bottom
of the density distribution now reaches display 0.02-0.04 where
it printed at 0.05-0.10), and the contrast shrinkage (all three
scenes key their medians at 0.434-0.435, vs 0.43-0.69 before).
One target the replay refused: p10 at display <= 0.05 with the
median held at 0.44 needs an effective paper contrast of ~x8 on
these negatives - their shadow legs span only ~0.2-0.27 density
from p10 to p50 - which is the chalk regime the two-factor pass
already rejected. The toe delivers true black at the bottom of
the distribution instead, and p10 lands at 0.25-0.33. Also
recorded by the replay: the Dexter close-up's v1 factors
(exp x0.675, contrast x1.000) reproduce ONLY with the
user-contrast abstention active - part of the perceived
inconsistency was the abstention boundary (a shot carrying any
explicit contrast prints at the user's grade while its neighbour
auto-grades at the clamp), not solver noise. The abstention is
a deliberate rule and stays; v2 stabilises the auto path itself.
Same pass, negative stage untouched except one stock default:
800T halation threshold 0.55 -> 0.85 and strength 0.85 -> 0.70
(the threshold reads the raw decode, whose ordinary bright
midtones sit at 0.5-0.7 - halation was firing on midtones and
veiling frames; see bug log #7).

**Tuning entry (2026-12-16) - print stage v2.1 (spread
objective).** The first v2 device print (chaise 0C1B8DE1) came
out flat and hazy, and its diagnostics (`contrast x1.000`)
first read as the new solver relaxing. The replay disproved
that: the shot's v2 factors reproduce only with the
user-contrast abstention active. Its overrides were the global
Lab Controls snapshot - every field at its seeded neutral
value except grain (x0.754) - but the panel's writer wrote all
nine fields absolutely, so a paperContrast nobody chose pinned
the shot (and every capture after it) to the bare nominal
grade. Two fixes (bug #8): the panels now write only the
fields the user actually moved from their seed, so a seeded
default can no longer trip the abstention, while a deliberate
contrast still wins outright; and the contrast solve's
objective is the display spread (see the Auto contrast bullet
above), with the grade range widened back to [0.8, 2.0] under
a key cap. Six-scene replay (full table: AUTOPRINT-NOTES.md,
"v2.1 spread objective"): the chaise, auto-graded, goes from
spread 0.199 to 0.321 (anchors 0.35/0.44/0.55 ->
0.32/0.44/0.64); the Dexter close-up 0.291 -> 0.502; the living
room 0.409 -> 0.485; the Kaiser frame 0.344 -> 0.367 (key cap
x1.733); and two later v2 field scenes with the identical
x1.000 signature - the outdoor path/car frame 8C7B4E0F (the
worst haze of the set) 0.159 -> 0.248 (key cap x1.888) and the
outdoor tele frame C4B06271 0.228 -> 0.377. All six medians
stay at exactly 0.44, no highlight passes 0.79, and balances
move by at most 0.007 per channel from their v2 values. Scene
5 is the shadow cap's worst case: holding the key, p10 ->
0.10 alone demands a x11.3 grade (the spread target alone
demands x5.9), and past the key cap the floor lifts the whole
curve faster than any grade darkens its 0.130-density shadow
leg, so the cap is unreachable at any grade - reported, not
chased (full arithmetic in the notes). The brief's targets of a 0.75-0.85
chaise spread and p10 <= 0.10 are arithmetically out of reach
on these negatives - holding the key, a 0.80 spread needs a
x3.0-4.8 grade, and at x3.0 the exposure floor seizes the key
(medians 0.75-1.11, highlights clipped past 1.25) - so the
caps bind and the shortfall is reported per shot via
`spread=` / `spreadCapped=`. Note for existing installs: saved
global defaults written by the old panel keep their pinned
contrast until the global sheet is next touched - any slider
move rewrites them seed-relative and clears the pin (or use
Reset to stock defaults). Awaiting on-device confirmation.

**Tuning entry (2026-12-16) - print stage v3 (the filmic
paper).** The reference that forced this pass: Jared shot the
chaise corner on AaronFilm (Liminal 640T) - display
0.00/0.24/0.74, spread 0.74, channel means 0.29/0.33/0.37
(blue-leaning) - against our same-corner print at
0.27/0.44/0.65, spread 0.38, means 0.46/0.46/0.41
(red-leaning), the solver pinned at its grade clamp. The
v2.1 solver was working; the power-law paper was the ceiling
(no shoulder, no true toe - every pass since v1 hit the same
arithmetic wall on p10). v3 replaces the print curve with a
paper H&D curve (per-stock DMin/DMax/centre/steepness on
FilmStock; tanh response in log paper exposure; reflectance
read-out), re-aims the solve (median key 0.44 -> 0.34,
spread target 0.80 -> 0.65, shadow cap 0.10 -> 0.08 as a real
priority, exposure direction flipped with the curve), and
aims the balance at the stock's declared cast instead of
neutral (800T (0.82, 0.97, 1.26)). Eight-scene offline replay
(full table: PRINTV3-NOTES.md): every scene's p10 lands at
0.08-0.10 (was 0.23-0.33), medians key at exactly 0.34,
spreads 0.66-0.81 (was 0.25-0.50); the chaise scenes' model
means move from 0.460/0.454/0.406 (B/R 0.88) to
0.351/0.395/0.508 (B/R 1.45, Aaron 1.28 - direction right, a
touch strong). Named shortfalls: Dexter and outdoor-tele
p92 at 0.89/0.87 (soft shoulder, unclipped; pulling them
down would break the key), and the path/car scene's p10 at
exactly 0.10 - its 0.130-density shadow leg is the binding
constraint, which is the negative's width (a separate pass),
not the printer. The grain cloud's inversion inverts the new
curve in closed form (atanh), with documented saturation
bounds. Awaiting on-device confirmation.

**Tuning entry (2026-12-16) - negative density pass (Part B,
built together with v3).** Part A's residual named the next
lever: the negatives themselves are thin. The archived scenes'
density ran ~0.42-0.61 / 0.63-0.80 / 0.80-1.00 eff - a
~0.3-0.45-wide band in the lower half of a ~2.0 span - because
the metered recovered-exposure band (~0.56 decades, ProRAW) sat
at t ~0.46-0.64 of a 3.2-decade H&D window (toe -2.6, shoulder
0.6, gamma 2.0) whose local slope is ~0.75 density/decade. The
fix is in the activation-to-density mapping only, and the
reason it is safe is arithmetic: the crystal estimator's noise
in log10(recovered E) is a function of E * speed and the
crystal count alone (sd = sqrt(p/n) * e^x / (x ln 10),
x = E * speed) - it contains no H&D parameter. A monotone
remap multiplies signal spread and noise by the same local
slope, so density SNR is invariant under it; fog (bug #6)
returns only if E itself is pushed up, so the metering target
(0.30), speeds and crystal populations are all unchanged.
Chosen mapping, all three stocks (the logE axis is recovered
exposure and the metering is stock-blind, so one window fits
all): gamma 1.3, toe -1.2, shoulder -0.1 (just past the
recovered-exposure clamp at log10 E' = 0.01, so pinned
highlights reach dMax exactly), dMax 2.65 / 2.55 / 2.60
(800T / Technoir / Impossible; spans 2.20-2.47). Combined
eight-scene replay - recorded densities inverted to recovered
logE, remapped, printed through the v3 paper and solver (full
table: NEGDENSITY-NOTES.md; the split-normal distribution
model reproduces the two histogram-bearing scenes' remapped
percentiles within 0.04): density moves to ~0.06-0.57 /
0.60-1.11 / 1.18-1.74 per scene; display p10 lands at
0.05-0.08 on all eight (was 0.23-0.33 pre-v3, 0.08-0.10 under
v3 alone), medians 0.31-0.34, spreads 0.75-0.87, and the 800T
daylight prints stay blue-leaning (channel means B/R
1.30-1.68; Aaron reference 1.28 - direction right, strong on
the outdoor scenes, the cast target is the trim if Jared
wants it tamer). The path/car scene's shadow leg widens from
0.130 to ~0.37 density and its p10 improves to 0.08, solved
under the shadow cap at grade x0.84 instead of pinned at the
clamp. Named shortfalls: display p92 runs 0.83-0.93 - the
solver's highlight guard (ceiling 0.93, Part A's design) binds
on dense negatives before the paper shoulder can pull p92
into the 0.70-0.85 band; the values are soft and unclipped
(paper ceiling 0.958), and lowering them is a solver-priority
question, not a negative-stage one. The solver's grade sits
at its 0.80 floor on seven of eight scenes (even the minimum
grade overshoots the 0.65 spread target on negatives this
wide) - prints will be contrasty; steepness or the grade
floor is the trim, in the printer, if Jared finds them harsh.
Layers widen together (p92 at 0.42-0.76 of span, mass above
the shoulder <= 1% - no clipping, no collapse), and the
absolute density noise grows with the slope as it must (same
photons, wider ruler): post-diffusion estimator noise at the
median runs ~0.04-0.08 density, the grain-contrast price of
the width, visible as stronger grain in the highlights of the
bright scenes. Debug renders hold up: the CMY triptych gains
real contrast (median eff/span ~0.25 -> ~0.40), the negative
view's dense end now reaches 10^-1.9 transmittance, the
histogram range [0, 2.5] still covers every span (max 2.47).
Technoir and Impossible are unreplayed (no archived density
stats) - their first device shots are the check, as in prior
passes. Awaiting on-device confirmation.

**Tuning entry (2026-12-16) - the stock lineup: Vesper 640T
and Solstice 400D.** The v3 pass matched the AaronFilm
reference's ballpark with Tungsten 800T, but that reference
was a 640T night stock, not a tungsten generalist - so the
lineup grows by two, designed from the same anchors (full
derivations and tables: STOCKS-NOTES.md). **Vesper 640T** is
the night stock the reference measured: the 640-speed crystal
geometry the Impossible preset establishes (speed 8.0, ~152
crystals/px - estimator noise at the metered p92 ~0.15
decades, vs 800T's 0.21), H&D gamma 1.45 over the shared
fitted window (slope concentrated toward the shoulder,
shadows compressed deep), the lineup's strongest halation
(0.85 at the v2 threshold - the glow is the signature), a
deeper paper (DMax 3.1), the highest nominal grade (1.10), a
teal cast target (0.90, 1.00, 1.11), and a new per-stock
solver key: `FilmStock.printKey` (0.27 here, 0.34 elsewhere;
plumbed through measureAutoPrint and logged as `key=`).
**Solstice 400D** is the daylight accuracy reference: a
400-speed fine population (~225 crystals/px, p92 estimator
noise ~0.10 decades), gamma 1.15 (the flattest slope
distribution in the lineup), a whisper of halation (0.15,
threshold 0.90, rem-jet intact), the softest paper
(steepness 2.6) and lowest nominal grade (0.85), the shared
daylight print balance declared natively, and a cast target
a hair warm of neutral (1.06, 1.00, 0.94) calibrated so
ordinary scenes land B/R ~1.0-1.1. Eight-scene replay
(through each stock's own negative remap + the v3 solver;
the replay port first re-validated against the Part B
table, reproducing it to ~0.01): Vesper keys at 0.27 on
seven of eight scenes (the Dexter close-up's median is
pulled to 0.19 by the highlight guard - the same tax 800T
pays at 0.31 against its 0.34 key, deepened by the darker
key), spreads 0.76-0.88, p10 0.04-0.06, B/R 1.20-1.25 on
interior scenes. Solstice keys at exactly 0.34 on all
eight, B/R 1.04-1.12 on interior scenes. Named shortfalls:
on the bright-window chaise scenes every stock's means run
blue (B/R 1.4-1.6) because the guard holds the window at
~0.9 where Apple renders it at ~0.75 - a solver-ceiling
property, not a cast defect, and Solstice sits closest to
Apple's 1.19 of the three; and Solstice's spread lands
0.71-0.83, above the gentle 0.55-0.70 the design brief
hoped for - the solver's envelope (shadow cap 0.08,
highlight guard 0.93, grade floor 0.8) normalises every
stock into 0.7+, and Solstice is the gentlest print in the
lineup by p92 softness rather than by spread. The rejected
alternative is recorded in the notes: Solstice's first
balance candidate (the mask-only un-bake (0.040, 0.052,
0.080)) prints strongly red under v3 semantics - the
solver's correction budget cannot walk it back - which is
why the daylight stock shares the tungsten stocks' baked
reference balance and differs by cast, not by reference.
Picker order is now Tungsten 800T, Vesper 640T, Solstice
400D, Technoir B&W, Impossible 640T (FilmStockID case order
drives both pickers); existing stock ids are untouched, so
saved rolls and re-develops are unaffected. Awaiting
on-device confirmation.

**Tuning entry (2026-12-16) - differentiating the tungsten
stocks: red halation and a magenta trim for Tungsten 800T.**
Jared's first Vesper device shots read almost identical to
800T, and physically they nearly were: both stocks shared
the halation tint (1.00, 0.32, 0.10), whose distribution
across the layers is (0.43, 0.62, 1.10) - red-first but with
a broad green share - and casts landing within ~0.1 B/R of
each other. Two changes, 800T only (full tables and method:
STOCKS-NOTES.md appendix). (1) **Per-layer halation
weights**: a new `FilmStock.halationLayerWeights` (layer
order [blue, green, red]-sensitive; default (1, 1, 1)),
carried in a `halationWeights` float4 appended at the END
of FilmUniforms (Swift and Metal layouts unchanged
elsewhere) and applied in exposeActivate where the halation
exposure is added per layer - the physically correct place,
since halation light arrives at the emulsion from behind,
filtered by two passes through it, and meets the
red-sensitive layer first. 800T takes (0.25, 0.45, 1.85):
its effective distribution becomes (0.11, 0.28, 2.04), the
red layer's halation exposure roughly doubling while green
halves and blue quarters - CineStill's red halos, as a
distribution rather than a post tint. Vesper keeps
(1, 1, 1) and its clean white-teal glow; Solstice, Technoir
and Impossible also keep (1, 1, 1) and are bit-identical.
(2) **Cast trim**: 800T's printCastTarget moves (0.82,
0.97, 1.26) -> (0.90, 0.96, 1.16) - blue still leads, red
no longer trimmed below green. Eight-scene replay (the
house distribution port, extended with an explicit
halation term in E space: the old neutral halation is
subtracted from the recovered exposures and each stock's
own added, using the shots' recorded metering factors and
input luminance percentiles; the mask model is calibrated
against the two real halation masks that survive, whose
means it reproduces within ~0.002): interior means land
B/R 1.25-1.30 for 800T (was 1.30-1.39) against Vesper's
1.19-1.25, with R/G at or above Vesper's on every interior
scene and saturation a third higher (proxy 0.037-0.043 vs
0.025-0.031); the fringe measure (print RGB at a
bright-surround operating point, stock halation vs neutral
weights at the same strength and print factors) moves the
red channel +0.02-0.06 display on window and outdoor
scenes, green -0.01-0.02, blue ~-0.005, while Vesper's
fringe is unchanged by construction. Both stocks keep
their v3 shapes (spread 0.75-0.88, p10 0.04-0.08) and the
standing separations (key 0.34 vs 0.27, 800T the coarser
grain). Named convergences: the Kaiser exterior's means
nearly meet (B/R 1.25 vs 1.19 - a blue-facade scene both
solvers land alike; separation there is key and fringe
only), the window-chaise scenes' B/R still runs blue on
every stock (the highlight guard's standing property), and
the warm Dexter close-up's fringe delta is small
(+0.002-0.016 red) because its highlights are soft and its
mask thin. Awaiting on-device confirmation: the check is a
window or night-street shot on both stocks - 800T should
fringe red where Vesper fringes pale teal.

**Tuning entry (2026-12-16) - Verity 640, a stock baked
from a hand-dialed look.** Jared took Vesper 640T, dialed
the Lab Controls to "color match the world as closely as
possible, but it still looks like film" (shot 756E972C:
exposure x0.765, contrast 0.69884485, gamma 2.0960395,
balance (1.111, 1.306, 1.593), halation x1.597, grain
x0.5), and the result is now a stock of its own - Verity
640, fourth in the picker. Every override is folded in
with `FilmOverrides.applied(to:)` semantics: multipliers
multiply (exposureScale 0.76485145, halationStrength
1.35775583 - the lineup's strongest bloom, printBalance
(0.0711, 0.0783, 0.0701), crystalSize halved to 0.725 for
~609 crystals per pixel, the lineup's finest grain) and
absolutes replace (displayGamma 2.0960395). The one
non-obvious fold is the grade: his develop ran with the
contrast solve ABSTAINED (explicit user contrast), so a
stock naively declaring his absolute 0.69884485 gets the
full solve instead and lands flatter (replay: C 0.611,
spread 0.650 vs his 0.703). Verity declares 0.87355606 =
his grade / 0.8, putting the solver's floor multiplier
exactly at his grade - the lab may grade Verity up, never
below its baked contrast, the same floor-running the
lineup's other stocks show. The cast target (0.90, 0.98,
1.13) is his print's effective cast measured against its
own Apple normal photo; the balance fold rides in the
print chain, NOT the cast, because the solver composes
its aim on top of the chain and a cast-side fold would
double-count. Replay (his shot's own recorded densities
serve both configurations - every negative-stage override
folds 1:1, so the negative is shared): the no-override
develop reproduces his print exactly in spread and key,
means within 0.002 per channel. Across the archived eight
scenes Verity is the neutral reader of the tungsten
family: interior B/R 0.98-1.06, saturation in Apple's
neighbourhood, key 0.27 and spread 0.68-0.86, the window
chaise scenes still running blue (1.17-1.24, the
highlight guard's standing property, halved vs Vesper).
Full fold math and tables: STOCKS-NOTES.md.

**Tuning entry (2026-12-16) - the library pass: ten new
stocks.** The lineup grows from six to sixteen, designed
as a set against one brief: every stock leans toward a
particular tone/hue family and differs in contrast, grain
and key enough that the choice feels real. New colour
stocks: **Verdant 400D** (the green/yellow stock - foliage
separation written into the layer sensitivities, a
green-gold lean carried in the print chain; the only stock
whose green channel leads its replay means), **Glacier
200D** (the cool one - cast aimed at B 1.20 and baked into
the chain, brightest key in the lineup at 0.37, finest
daylight grain, almost no halation; replay B/R 1.47, the
bluest print and the highest anchor saturation), **Ember
250D** (warm golden - amber chain bake, strong warm
halation, B/R 0.85), **Blush 320T** (rose - green held
down in the cast, the softest declared grade in the
lineup at 0.60, a gentle lift, pink halation), **Solana
100D** (vivid daylight, Ektar direction - widest cast,
finest colour grain, widest replay spread 0.88, R/G 1.21),
**Keepsake 400** (faded/expired - thin negative, real
print lift 0.025, soft low paper; lowest spread and
saturation in the lineup), and **Marquee** (split-tone -
per-layer H&D gammas 1.15/1.30/1.45 with ascending dMax,
so shadows lean teal and highlights warm; zone-test
separation +0.30 to +1.10 on all eight scenes). New mono
stocks: **Argent 400** (the classic "normal" B&W -
balanced panchromatic layer, honest mid greys, deepest
unlifted shadows of the mono stocks), **Carbon 1600**
(pushed - gamma 1.55, the app's coarsest grain at ~72
crystals per pixel, hardest paper, darkest key 0.28;
replay luminance 0.04/0.12/0.93), and **Umber 200**
(warm-toned mono - a soft negative printed through a warm
paper chain, the balance itself as toner; replay print
means 0.48/0.42/0.35).

Method, briefly (full record: STOCKS-NOTES.md, LIBRARY
section; replay script: replay-work/library_pass.py):
every candidate was run through the established port over
the archived eight scenes, and the distinctness gate was
applied pairwise - no two stocks within ~0.02 on all of
interior means, spread and saturation proxy at once. All
sixteen pass; the closest pairs are Verity/Marquee
(means delta 0.051) and Blush/Keepsake (0.027/0.031/
0.013). Two design lessons the pass produced: a hue lean
aimed only through the cast target is applied by the
solver at adaptive strength and can wash out entirely
(Glacier's first draft landed on top of Vesper), so
strong leans are baked into printBalance, Verity-style;
and a declared paperContrast far under the solver's
spread target behaves as a grade ceiling, not a target
(Blush and Keepsake use this deliberately). Marquee's
first draft split BACKWARDS (warm shadows, teal
highlights - the dMin mask dominates the shadow leg);
the shipped layer assignment is the mirrored one, chosen
by the replay, not by intuition. Mono caveat: the port's
comonotonic scene recovery floors a mono negative's
shadow decile at base density, which trips the solver's
shadow-cap fallback in the port in a way device negatives
do not (Technoir's device prints key normally), so mono
signatures were read with that one branch off and are
the least certain numbers in the table - first device
develops on Argent, Carbon and Umber are the real check.
Picker order keeps the existing six first, then the new
colour stocks, then the mono stocks (FilmStockID case
order in FilmRoll.swift; existing raw values unchanged).

## Print preview (the viewfinder stage)

The camera screen can show the print before it exists
(`FilmPreview.swift`, kernels appended to FilmKernels.metal).
The motivation is a trap in the stages above: the auto-print
solver normalises every stock toward the same envelope (key,
spread, cast aim), so through the raw viewfinder the stocks
look more alike than their prints are - and a Lab Controls
change was invisible until a shot came back from the lab. The
preview therefore replays the WHOLE chain, solver included;
a preview of the negative stage alone would lie by omission.

Feed: an `AVCaptureVideoDataOutput` (BGRA) that lives in the
session from configuration (CameraEngine) with no delegate
until the preview is switched on - a disabled preview costs
the session nothing, and the capture path never reads it. The
connection is rotated to portrait (mirrored on the front
camera) to match the raw preview layer, whose view stays
mounted underneath for tap-to-focus and swipes; the Metal
view only replaces what the viewfinder shows, and a
PRINT PREVIEW badge (viewfinder top-left, naming the loaded
stock) says so while it is on.

Per frame (one command buffer, feed processed at <= 960 px
long edge, 30 fps target): `previewLinearize` decodes the
processed feed to linear; `previewHalationExtract` +
`blurH`/`blurV` build the halation map at quarter preview
resolution (radius rescaled from the stock's full-resolution
pixels); `previewNegative` computes density pointwise;
`previewPrint` runs printThrough's paper H&D with the
effective print stock; `previewDisplay` presents with the
same centred aspect-fill crop as `resizeAspectFill`.

The negative is the clean develop in closed form: with the
expected activation (f == p) the recovered exposure is the
true E, so density = hdDensity(log10(E)) with E arranged
exactly as exposeActivate arranges it (sensitivities,
halation tint x per-layer weights, the one exposure scale).
Dye diffusion is skipped (sub-pixel at preview resolution).
The print's uniforms are built from
`overrides.applied(to: stock)` with the preview lab's factors
folded in via `applyingAutoPrint` - the same two folds
development makes, from the same live sources (loaded stock,
FilmLabSettings), so the Lab Controls sheet edits the preview
as it edits the next capture.

The lab: every ~200 ms a `previewStats` pass grid-samples the
feed at 64x64 (linear + density, halation from the frame's
own map) and the CPU advances two solves, both smoothed
toward their targets (geometric lerp 0.25 per tick for the
multiplicative factors, linear for the grade - settling in
~a second, no pumping). Metering is the engine's formula and
target (p92 of the largest per-layer exposure ->
negMeterTargetLayerExposure, clamp [0.02, 8]) over the grid's
linear samples. The print solve (PreviewSolver.solve) is a
port of measureAutoPrint: same paperDisplay mirror, spread
objective 0.65, key cap then 0.08 shadow cap, median key at
the stock's printKey, 0.93 highlight guard, cast-aimed
balance at the adaptive strength, the same clamps, and the
same abstention under an explicit user contrast. It differs
only in its input (64x64 feed statistics instead of ~192x192
density samples) and its output (smoothed, shown, never
persisted). If measureAutoPrint changes, the port must
change with it.

Preview grain (toggle in the viewfinder's control row,
default on): density-space Gaussian noise added to eff
inside previewPrint, before the paper curve, so the paper's
local contrast shapes its visibility as it shapes the real
grain's. Per-layer draws from the engine's RNG seeded per
frame (the grain animates), sigma scaled by the layer's
crystal population (the 1/sqrt(n) law) and its position on
the H&D curve, at a reduced strength of 0.55. It is a mood
texture: the developed grain is the Poisson draw's pattern,
which no pointwise preview reproduces.

What the preview cannot promise: the feed is Apple's
processed, tone-mapped rendering - highlight headroom the
ProRAW negative holds simply is not in it, so the brightest
highlights print a little harder on screen than they will
from the negative, and the metering/solve converge over
~a second after a hard scene change where development
meters one-shot. Colour, contrast, key and cast - the
things the Lab Controls steer - track closely. The preview
is read-only: development never reads it, and pausing is
automatic (roll sheet, settings sheet, background).

## Grain cloud viewer

The shot detail's **Grain Cloud** button (developed shots) opens a
full-screen Metal viewer (`GrainCloudView`): the print as a thin
emulsion slab - three layer strata stacked top (blue-sensitive) to
base (red-sensitive) - filled with discrete grains. It starts as the
flat print; pinching in crossfades to the grain field, and you can
dive to x3000, where a single dye cloud fills the screen. The camera
is strictly top-down: pinch zooms, drag pans, double-tap or the HUD
button resets. (A two-finger tilt shipped in the first build and was
removed after the first device test - flat zoom only.)

The print-to-grains handoff is gated on two things, not on
magnification alone: the magnification gate (a dye cloud only
becomes resolvable around x10-x26) and a coverage gate (the current
region plan's representation fraction). The print stays underneath
until the grains demonstrably cover the view - in dense areas that
is around x100, in sparse areas earlier, and at x3000 the handoff
is total. Grain sprites fade out over the outer 15% of the
enumerated region, so the region boundary is never a hard line.

Nothing is persisted for this. The grains are regenerated
procedurally per visible region by `GrainField`
(`FilmEngine/GrainField.swift`):

- **Density sourcing** - `PrintDensitySampler` decodes the developed
  JPEG once into an sRGB byte buffer and inverts the printThrough
  kernel per pixel (undo display gamma and lift, paper density
  from the reflectance, the H&D fraction inverted through atanh
  to the paper exposure, divide by print balance, -log10 by
  paper contrast, the paper toe inverted in closed form),
  honouring the dye mapping: print red <- cyan dye
  (layer 2), green <- magenta (layer 1), blue <- yellow (layer 0);
  monochrome inverts the green channel for all layers. Where the
  paper saturated (S outside [0.02, 0.98]) the inversion returns
  the boundary density - the print carries no more information
  there; see the sampler's comment for the error bounds. The stock it
  inverts with is the shot's **effective stock**
  (`FilmShot.effectiveStock`: preset -> the shot's stored auto-print
  factors -> its overrides), so the inversion uses the exact print
  values that made the print. The same buffer is uploaded as the
  viewer's print texture, so flat print and grain field share one
  layout.
- **Counts** - each layer density is inverted through the H&D curve
  and the activation curve to the Poisson mean n.f the engine used,
  and the count is drawn with the kernel's own RNG discipline: a
  splitmix stream seeded by `pixelSeed(x, y, layer, shot seed)`,
  count first (Knuth below lambda 30, normal approximation above),
  then sub-pixel position, depth and size draws from the same
  stream. Same seed + stock + region = the same grains, every time,
  at every zoom.
- **Caps** - at most 250k live instances. A coarse density estimate
  over the visible region picks a representation fraction
  (materialise only that fraction of the activated population) and
  a pixel stride (blocks stand in for pixel groups) so enumeration
  stays bounded; only the visible region (plus a 35% margin) is
  ever generated, regenerated debounced when the view moves
  materially. Grain sizes stay physical - crystal/cloud size in
  print pixels times magnification, with the sub-sampling coverage
  compensation (1/sqrt of the fraction) capped at 1.75x; the
  coverage shortfall at moderate magnification is handled by the
  gated handoff above, not by growing sprites. At deep zoom the
  fraction reaches 1 and the enumeration is the full per-pixel
  population. A small fraction (2%) of the unactivated crystals is
  also drawn, faint, as latent grains for depth.

Known v1 approximations:

- The engine seeds its streams in full-sensor space; the print is a
  centre crop and the crop offset is not stored on the shot. The
  cloud re-simulates in print space with the same seed and
  discipline - statistically identical grain, not a bit-exact replay
  of the sensor-space streams.
- Recovered densities are post-diffusion (the print was made from
  blurred densities) and saturate where the print clipped to black
  or blew out; counts there are approximate by construction.
- Sprites are billboards, painter-sorted by depth once per
  regeneration and alpha-blended with no depth buffer; the camera
  never tilts, so the sort order is stable. Depth is compressed as
  magnification grows so the slab stays in front of the camera at
  x3000.

## HDR print master (the EDR stage)

Every develop also produces an HDR master: the same SDR print
plus a per-pixel gain map, stored as one HEIC
(`<shot id>-developed-hdr.heic`, `FilmShot.developedHDRFilename`)
with an ISO 21496-1 gain map. The SDR JPEG is written exactly as
before and remains the compatibility print (share sheets, the
roll grid); the HEIC is what the shot detail view displays and
what the automatic save to Photos sends to the library (every
finished print saves itself at develop time since 2026-12-17 -
there is no Save button), where the highlights the
gain marks render past SDR white on the XDR display. (HDR10
itself is a PQ video standard - irrelevant here; still-photo HDR
on iOS is gain-map HEIC.)

**Where the headroom comes from.** The gain is anchored to
ratios of negative exposure energy, never to post-print
absolute values. That choice is forced by the reference case,
shot D477CA11 (golden-hour glare off windows): the auto-printer
keyed the frame down (exp x0.200) and the paper shoulder rolled
the glare off, so the finished print's max luminance is 0.908 -
nothing in the print exceeds SDR white to "extend". The glare
still carries ~3.5x the frame's keyed exposure, and that ratio
is what the gain maps. The `printGainMap` kernel runs over the
same developed density tiles the printer consumed, in the same
pass layout, and computes per pixel:

- `effLum` - luminance of the per-channel eff (toe applied, dye
  layers mapped to print channels: the same values printThrough
  feeds the paper curve).
- `r = 10 ^ ((effLum - keyEffToe) x print contrast)`, where
  `keyEffToe` is the print toe applied to the frame's
  luminance-eff median (from the same density statistics the
  auto-printer solved from; the toe is monotone, so
  toe(median) is the keyed reference). The solver's exposure
  cancels in the ratio - a keyed-down frame like D477 keeps its
  highlight ratios.
- `rEff = r x (1 + 2.0 x halation)`, the halation map sampled
  at global frame coords: the bloom around a specular core is
  part of the glare and gets carried with it.
- `gain = 1` while `rEff <= 2.6`; above the floor,
  `min(4.0, (rEff / 2.6) ^ 1.6)`.

Constants calibrated offline (`replay-work/hdr_pass.py`: the 8
archived scenes through the current 800T print, plus D477CA11
exact from its recorded histograms and halation mask). At these
constants D477's glare core reaches extended ~2.9 (gain 3.8-4.0
on 0.03% of pixels; 0.6% of the frame above 1.0), the archived
bright-window scenes put 3-15% of pixels above 1.0 peaking at
~3.56 (the paper reflectance ceiling x the gain cap), and a
flat scene (small ratios, low print) stays at gain 1
everywhere. Without the halation term D477's core reaches only
~1.2 - the boost is what separates the glare from merely
bright wall.

**Encoding** (`FilmEngine/HDRPhotoWriter.swift`). The base
image is the finished print itself (post-crop), rendered with
values untouched and tagged sRGB. The gain buffer is cropped by
the same makePrint step as the print, downsampled 4x4 in log
space (geometric mean - smooth across grain) to a
quarter-resolution 8-bit map, stored values
`log2(gain) / log2(4)`, and attached manually via
`CGImageDestinationAddAuxiliaryDataInfo` with
`kCGImageAuxiliaryDataTypeISOGainMap` plus the hdrgm XMP
parameters (GainMapMin 0, GainMapMax 2.0, Gamma 1, offsets 0).
The manual attach is deliberate: ImageIO's
`kCGImageDestinationEncodeToISOGainmap` request derives its
own SDR base from an HDR source, and the contract here is that
the base is the existing print, bit for bit. The aux block is
packed tight (BytesPerRow == width, data length exactly
width x height - a mismatched layout is an ImageIO hazard).
After finalizing, the writer re-reads the file and confirms a
gain map is present (ISO or Apple type); a file that lost its
map is deleted and reported as a failure rather than posing as
the master.

**Display.** Photos shows the HEIC with its HDR rendering. In
app, the shot detail's zoomable view loads the HEIC and sets
`preferredImageDynamicRange = .high` on its image view
(iOS 17+), which requests EDR rendering of gain-map content;
whether `UIImage(contentsOfFile:)` preserves the gain map for
display is a device-confirm item - if it does not, in-app
display stays SDR and Photos remains the HDR surface, which
the diagnostics line keeps honest either way.

**Fallbacks.** HDR never fails a develop. The gain pipeline is
optional at engine init (a kernel build failure costs HDR, not
the engine); a missing density measurement, a failed gain
pass, or a failed encode each degrade to a diagnostics note
(`hdr: unavailable (...)` / `hdr: encode failed (...)`) and an
SDR-only shot. On success the line reads
`hdr: HEIC <bytes> bytes, ISO gain map verified peakEDR <x>
aboveSDR <y>% peakGain <z>` with the peak and fraction sampled
by the engine from the finished print x gain (linear
reflectance, 1.0 = SDR white).

## Bug log

### #1 - Developed print: left half clipped white, image in right half (2026-12-15) - FIXED

First on-device test (Tungsten 800T, indoor). The final JPEG was split
at exactly x = width/2: left half clipped white, right half a grainy,
plausible film image.

Root cause (found via the per-shot diagnostics on the second test):
two compounding errors in print finishing.

1. **Double rotation.** CIRAWFilter already delivers its output in
   display orientation - the portrait test shot decoded to an upright
   3024x4032 buffer even though the DNG's EXIF orientation is 6.
   `makePrint` applied that EXIF orientation a second time, rotating
   the upright portrait frame into a sideways landscape one.
2. **Crop extent not normalized before render.** `CIContext.render`
   maps image-space coordinates onto the output buffer, so the cropped
   CIImage (extent starting at x = crop offset) drew shifted right and
   left the leading band unwritten. With the double rotation the crop
   offset was exactly half the output width - the observed split.

Fix: `makePrint` no longer applies EXIF orientation, and the cropped
image is translated to origin (0, 0) before rendering. The EXIF value
is still logged (informational). Note the engine itself is
orientation-agnostic: it develops whatever pixel grid it is given.

### #3 - Development fails when the app is backgrounded (2026-12-15) - FIXED

Caught by the console log on the diagnostics build: a shot resumed at
launch developed while the app was still backgrounded, Metal aborted
the command buffer (`BackgroundExecutionNotPermitted` - iOS forbids
GPU work from background apps) and the shot was marked permanently
failed. Real-world version of the same bug: shoot, immediately switch
apps, development dies.

Fix, in `DevelopmentQueue`: the queue checks the app state before
starting a shot - if backgrounded it waits for
`didBecomeActiveNotification` instead of starting GPU work; and an
engine failure requeues the shot (up to 3 retries, state back to
queued with the attempt logged) instead of failing it outright. Only
after the retries are exhausted does a shot land in failed.

### #2 - Developed print looks pale and washed out (2026-12-15) - FIX ATTEMPTED

The Developed (pre-print) stage render is very pale, low contrast and
cool, while the Decoded negative render looks correctly exposed.

Root cause: the print-through formula `out = balance * 10^((D-dMin)*C)`
never reaches black - at D == dMin (scene black) it returns
`balance`, which the display gamma then lifts to ~0.23-0.32. The whole
print floats on a milky floor. Fix: subtract the floor,
`out = balance * (10^((D-dMin)*C) - 1)`, so scene black prints at 0
and highlights can still blow out at high density. Applied in
`printThrough` (all stocks, including the monochrome path). Awaiting
on-device verification; if a cast remains after this, the next lever
is the per-stock printBalance ratios.

### #4 - High-key prints flood to a pale blank field (2026-12-16) - FIXED (auto-print)

First test of the daylight-baked 800T balance (0.064, 0.060, 0.044),
neutral overrides, bright window-wall scene (seed 3162905162): the
decoded negative was fine, but the print was a nearly blank
pale-yellow field. The old tiny balance values had been masking the
real defect on darker scenes: the printer had NO exposure control -
printThrough ran at a fixed setting, so a high-key negative's
densities pushed transmittance (10^(eff * C)) high across the whole
frame and the print flooded. No fixed balance can be right for
every scene; that is what a lab's per-frame metering is for.

Fix: the auto-print (minilab) stage - see the Auto-print section
above. Development is now two-phase so the whole density exists
before printing; the lab meters it and sets per-shot print exposure
and balance. The daylight-baked stock values stay as they are.

### #5 - Auto-print build prints flat grey fog (2026-12-16) - FIXED (restructure reverted)

First on-device shot of the auto-print build (shot 4B8E4366,
Tungsten 800T, bright living room, neutral overrides): the decoded
negative is a good photo, but the developed stage render and the
print are nearly uniform flat grey - the scene survives only as a
~5%-contrast ghost, under per-pixel grain that printed at full
strength. The pre-auto-print build printed the same kind of scene
with clear geometry, so the defect arrived with the auto-print
change itself - specifically with its two-pass restructure, which
replaced the single-pass tile loop with: develop tiles into a
scratch, blit each tile's valid rows into a full-frame
`densityFrame` texture (.shared, rgba16Float), sample it on the
CPU for the auto-print statistics, then print from the frame with
offset uniforms.

What the evidence pins down (measurements in AUTOPRINT-NOTES.md,
"Regression + fix"):

- The print and the CPU statistics agree with each other: both
  read a density whose luminance eff spans only ~[0.98, 1.17]
  (median ~1.10) - nearly constant, plus grain. Per-channel
  medians, however, are correct: the reported balance
  (0.799, 0.935, 1.338) matches a from-scratch simulation of the
  written pipeline on the same negative to three decimals. So the
  density's per-channel LEVELS survived the frame round trip; its
  spatial VARIATION was crushed roughly 3-5x toward the mean.
- A faithful numerical port of the kernel math (exposure, halation,
  H&D, dye diffusion, print) run on the shot's decoded negative
  does NOT reproduce the fog: it predicts a structured print (block
  means 0.37-0.50, std ~0.056) and the same balance. The pipeline
  as written is not the fog; something in the frame round trip as
  executed on device is.
- Every offset in the restructure was re-derived and is correct
  (blit origins/sizes, print tile uniforms, stats grid), the
  kernels are byte-identical to the pre-restructure build apart
  from bug #2's fix, and the stage renders are honest. No
  source-level defect could be pinned with confidence, so the
  restructure was reverted rather than re-debugged blind.

Fix: develop() is back to per-tile textures end to end. Loop 1
develops each tile into its own texture (expose, diffuse
tile -> scratch -> tile - the exact pre-restructure sequence);
the auto-print statistics sample the tiles' valid rows on the
same global grid; loop 2 prints each tile from its own texture
with the original halo offsets. No full-frame density texture, no
blit, no frame-offset print reads - the whole class of failure is
removed, not patched around. Auto-print itself (statistics,
targets, clamps, stored factors, diagnostics line,
`applyingAutoPrint`, `effectiveStock`) is unchanged, as is the
slim share zip.

Guard: the measurement now also reports the luminance-eff
p92 - p50 spread; under 0.05 the shot's diagnostics carry
`autoPrint: WARNING density spread implausibly small`, so if
density is ever crushed toward uniform again - by any future
change, in any stage - the failure is labeled on the shot itself
instead of looking like a bad photo. Awaiting Jared's
re-development of shot 4B8E4366 from its kept DNG to confirm on
device.

**Superseded by bug #6.** The re-development changed nothing, and
a new photo on the reverted build fogged identically - as had the
07:51 shot taken *before* the restructure existed. The density
frame round trip was innocent; the density really was nearly
uniform, and it was produced that way by the exposure stage the
restructure never touched. See #6.

### #6 - Bright scenes develop to fog: crystal activation saturates (2026-12-16) - FIXED (negative metering)

Shot 4B8E4366 re-developed on the reverted build, and a fresh
photo on it: both the same flat grey fog as the auto-print build.
Decisive overlooked evidence: the 07:51 shot from the same
morning - pre-restructure, pre-auto-print build, same bright
window-wall scene, daylight-baked stock - was already a pale
ghost. This scene fogged before the restructure existed, so the
cause lives in the shared pipeline, upstream of printing. (The
simulation behind #5's diagnosis was also weaker than it looked:
it was fed the gamma-0.45 stage JPEG of the decoded negative,
clipped at white - it never saw the true linear RAW values,
which exceed 1.0, and its "healthy spread" prediction inherited
that clipping.)

Root cause, in the exposure operating point:

- The decoder is exonerated. `RawPhotoDecoder` sets every
  `CIRAWFilter` control explicitly neutral (exposure 0, boost 0 -
  linear, no tone curve - shadow boost 0, contrast/sharpness/
  noise reduction 0, local tone mapping 0 where exposed, lens
  correction off, as-shot white balance). What it delivers is
  honest scene-linear data at the camera's exposure and the
  DNG's baseline exposure: diffuse surfaces ~0.2-0.9, sunlit
  blinds ~1-4+.
- Layer exposures are E = dot(scene, sensitivity) x exposureScale
  (fixed at 1.0). For a neutral pixel the sensitivity sums are
  1.38-1.62, so this scene's layer exposures run ~0.3-5, with
  the median around 0.5.
- Crystal activation is where that dies. p = 1 - exp(-E x speed)
  with speed 9: at E = 0.5, p = 0.989. The activated fraction f
  is a Poisson draw over ~125 crystals per pixel, so f's noise
  (std ~ sqrt(p/n) ~ 0.089) dwarfs 1 - p (0.011): the recovered
  exposure E' = -ln(1 - f)/speed is mostly noise. And f is
  clamped to 0.9999, capping E' at ln(10000)/9 ~ 1.023 -
  log10 E' <= 0.010 regardless of scene brightness, so the H&D
  shoulder (log10 E = 0.6) is unreachable and density caps at
  eff ~1.23/1.33/1.41 per layer. At E >= 0.5 roughly half the
  pixels pin at exactly that cap density (any Poisson draw >= n
  clamps); at E >= 1, essentially all of them do.
- Dye diffusion then averages the surviving per-pixel noise over
  its radius, and the density that reaches the printer is a
  smooth, nearly uniform field at the cap's neighbourhood:
  measured on device, luminance eff median ~1.10 with
  p92 - p50 of only 0.03-0.05 - a ~0.15-stop spread across a
  scene spanning several stops. The printer (fixed or auto)
  faithfully prints that flat density as flat grey fog.
- The evening shot (seed 2842550851) worked because it was dim:
  layer exposures ~0.005-0.25 keep p in 0.04-0.89, where the
  estimator's noise is a modest fraction of 1 - p, log10 E spans
  the toe-to-mid-curve range, and density keeps the scene's
  structure. Same pipeline, different operating point. Any root
  cause that does not explain both shots is not the root cause;
  this one does.

Fix: negative metering - see the **Negative metering** section
above. The engine measures the decoded input, solves a per-shot
exposure factor that puts the p92 of the largest layer exposure
at 0.30 (log10 E = -0.52, t = 0.65 of the H&D segment), clamps it
to [0.02, 8], and folds it into the exposure-scale uniform after
the stock scale and user override. Halation now scales by the
same uniform (one kernel line): it is scene light, and left
unscaled it would have dominated the metered scene by an order
of magnitude in exactly the bright scenes metering exists for.
Auto-print is unchanged - it meters the print; this meters the
negative, which is what a real camera + lab chain did at both
ends.

Instrumentation (so the next diagnosis never runs blind again):
every development now logs into the shot's diagnostics the
decoded-linear percentiles per channel and luminance (`input:`),
the metering factor (`negExposure:`), and the developed density
eff percentiles per layer and luminance (`density eff:`),
alongside the existing `autoPrint:` line. A re-developed
4B8E4366 should show input luminance p92 in the ~1.8-3.5 range,
a negExposure factor around x0.05-0.11, density luminance eff
p50 ~0.35-0.55 with p92 ~0.75-1.0 (spread ~0.3-0.5, no warning),
and a structured print: window wall brightest with the blinds'
detail kept, TV and fireplace dark and readable, the recliner a
true mid-tone. Awaiting on-device confirmation.

### #7 - Prints not true to life: bleached colour, floating shadows, frame-to-frame swings (2026-12-16) - FIXED (print stage v2)

Not a pipeline fault - a print-stage calibration failure, judged
from side-by-side share packages against stock-camera references
(living room 8F9B4F47, Dexter close-up 5FB21A27, Kaiser building
5B79CE27, all Tungsten 800T on ProRAW negatives):

- **Colour.** The v1 balance was a flat 0.7-strength gray-world
  on the median print drives. On the living room it solved
  (0.797, 0.933, 1.346) and on the Dexter close-up
  (0.823, 0.939, 1.294): red cut ~20%, blue boosted ~30%, on
  scenes whose warmth is content (wood, sunlight, a tan dog).
  The brown recliner rendered beige-grey. Gray-world assumes the
  scene median should be neutral; a real room's median is not.
- **Contrast / brightness.** Prints washed, shadows floating:
  display anchors computed from the logged factors put the
  living room at p10 0.30 / p50 0.56 / p92 0.92 and the Kaiser
  frame at 0.41 / 0.69 / 1.06 (clipped). No true blacks anywhere:
  ProRAW's lifted shadow floor (~0.15 density of offset under
  every shadow) printed straight through, and the print curve
  had no toe to absorb it.
- **Inconsistency.** Similar frames solved dissimilar factors:
  the living room pinned at exp x0.200 / contrast x2.000 while
  the close-up two minutes later solved exp x0.675 / contrast
  x1.000. The offline replay of the v1 solver reproduces both
  exactly - and the close-up only reproduces WITH the
  user-contrast abstention active, i.e. part of the swing was
  the (deliberate, kept) abstention boundary, and the rest was
  clamp pinning plus a quantised stats stage (~128x128 samples,
  0.005 histogram bins) feeding three coupled solves. Not film
  behaviour: the negative stage is seeded and deterministic, so
  all of the variance was the printer's.

Fix: print stage v2 - see the **Auto-print** section above and
AUTOPRINT-NOTES.md, "Print stage v2". Restrained adaptive
balance (bright-quartile-blended anchor, strength 0.40 -> 0.15
as the implied cast grows, clamps [0.6, 1.7]); a per-stock paper
toe in printThrough (800T 0.15) with every solver drive and the
grain-cloud inversion updated to match; contrast shrinkage to
[0.8, 1.6] around the stock's nominal grade; stats at ~192x192
with exact percentiles. Plus 800T halation discipline
(threshold 0.55 -> 0.85, strength 0.85 -> 0.70): the extraction
threshold reads the raw decode, whose bright midtones sit at
luminance 0.5-0.7, so the old threshold bloomed midtones - the
"dreamlike" veil over the mantel and window wall. Replay
prediction for the three evidence negatives: balances
~(0.92, 0.98, 1.11) on all three, medians keyed at 0.434-0.435,
p10 at 0.25-0.33, the distribution's bottom at true black.
Awaiting on-device confirmation.

### #8 - Chaise print flat: a seeded Lab Controls default silently disabled auto contrast (2026-12-16) - FIXED (print stage v2.1)

First on-device print of the v2 build (shot 0C1B8DE1, bright
chaise scene): flat, hazy, desaturated against a crisp
stock-camera reference - `autoPrint: exp x1.074 contrast
x1.000 balance (0.943, 0.965, 1.099)`. The first diagnosis
(the paper toe let the contrast solve's shadow anchor pass at
grade 1.0) was wrong, and the shot's own record disproves it:
its `overrides:` line lists a paperContrast (`contrast 1.0`),
so `userSetContrast` was true and the solve never ran - the
offline replay reproduces its factors (exp, balance,
balanceStr, to the third decimal) only with the abstention
active. The mechanism: the Lab Controls draft is seeded from
the stock/previous overrides and `makeOverrides()` wrote ALL
nine fields absolutely on any change. Jared's global defaults
had been written when only the grain slider moved (the
snapshot's sole non-neutral field is grain x0.754); the
seeded contrast (1.0, the stock's own value) rode along, and
because captures snapshot the globals, every subsequent shot
carried an explicit contrast and abstained - printing at the
bare nominal grade while looking, in the diagnostics, exactly
like a solver decision. The same leak sat in the per-shot
panel: opening it and moving any single slider pinned the
shot's contrast too.

Fix, two parts. (1) Both panels now write seed-relative
overrides (`LabControlsDraft.makeOverrides(since:)`): a field
is written only when it differs from the value the draft was
seeded with. The abstention rule itself is unchanged and now
means what it always meant - a contrast the user actually
chose. Untouched fields no longer masquerade as choices.
Saved globals written by the old panel stay pinned until the
sheet is next touched (any slider move rewrites them
seed-relative; Reset clears them outright). (2) The contrast
solve's objective became the display spread, with constraints
and a widened [0.8, 2.0] range under a key cap - see the
Auto-print section and AUTOPRINT-NOTES.md, "v2.1 spread
objective". The v2 ratio objective was not this shot's
problem, but it never measured the displayed quantity, and
the spread objective is the one that can be held accountable
per shot (`spread=` / `spreadCapped=` in the diagnostics).
Lesson, second time this week: a factor of exactly 1.000 in
the log is the abstention's signature, not a solve result -
check the overrides line before theorising about the solver.

### #9 - Prints pale and red-leaning against the AaronFilm reference: the power-law paper is the ceiling (2026-12-16) - FIXED (print stage v3)

Side-by-side on the same chaise corner, same light: AaronFilm
(Liminal 640T) prints at display p10/p50/p92 0.00/0.24/0.74
with channel means 0.29/0.33/0.37; our print (B9CD43A6, the
first fully unpinned v2.1 shot) at 0.27/0.44/0.65, means
0.46/0.46/0.41, solver pinned at the x2.000 grade clamp with
`spreadCapped=clamp`. Three separable defects, one address:
(1) the print curve family - (10^(eff*C) - 1) * balance has
no shoulder (highlights clip or the guard strangles the key)
and no true toe (shadow darkening costs grade, and the grade
the shadow legs demand is the chalk regime rejected since
v1); (2) the solver's targets - a 0.44 median key with
shadows protected at ~0.25 is a bright beige middle by
construction; (3) the balance aim - v2's gray world aimed at
neutral, so a tungsten stock's daylight cast was corrected
AWAY and the prints measured red-leaning (B/R 0.88) against
both the Aaron reference (1.28) and Apple's own rendering of
the scene (1.19).

Fix: print stage v3 - see the **Auto-print** section above,
the v3 tuning entry, and PRINTV3-NOTES.md. The paper becomes
an H&D emulsion (tanh characteristic curve, per-stock
DMin/DMax/centre/steepness); the solve keeps its structure
and is re-aimed (key 0.34, spread target 0.65, shadow cap
0.08, exposure factor redefined on paper exposure); the
balance solver corrects deviation from the stock's declared
`printCastTarget` instead of toward neutral. The grain
cloud's print inversion was rewritten to invert the new
curve in closed form. Eight-scene replay before any Swift
was touched; residuals (two scenes' soft p92 at 0.87-0.89,
the path/car p10 bound by its negative's shadow leg) are
recorded in the notes, not smoothed over. Awaiting
on-device confirmation.

### #10 - Negatives too thin: the printer is starved of density range (2026-12-16) - FIXED (negative density pass, Part B)

Not a malfunction - a range problem, visible once the dev-data
kit could measure it. Shot 6CC98A8A's histograms put the whole
density mass at eff ~0.27-1.05 of a ~2.0 span; the eight
archived scenes run ~0.42-0.61 / 0.63-0.80 / 0.80-1.00. Every
print pass from v1 to v3 hit the same wall from the other
side: shadow legs ~0.13-0.27 density wide cannot be printed
dark without chalk grades, and the v3 replay's path/car
residual named this as the binding constraint. Root cause is
geometric: negative metering (bug #6's fix, unchanged) parks
the scene's recovered-exposure band at ~0.56 decades wide, and
that band sat at t ~0.46-0.64 of a 3.2-decade H&D window
(toe -2.6, shoulder 0.6, gamma 2.0) - local slope ~0.75
density/decade, so ~0.4 density of width is all the negative
ever had. The tempting fix - expose the emulsion harder - is
exactly bug #6: the estimator saturates as E * speed grows,
independent of the mapping.

Fix: widen the activation-to-density mapping, nothing else.
All stocks: gamma 1.3, toe -1.2, shoulder -0.1, dMax raised
(800T 2.65, Technoir 2.55, Impossible 2.60; spans 2.20-2.47).
Metering target, speeds, crystal counts, halation fold: all
unchanged - the estimator's noise in log10(recovered E)
contains no H&D parameter (sd = sqrt(p/n) * e^x / (x ln 10)),
so a monotone remap preserves density SNR by construction.
Combined replay with the v3 paper (NEGDENSITY-NOTES.md):
density ~0.06-0.57 / 0.60-1.11 / 1.18-1.74, display p10
0.05-0.08 on all eight scenes, spreads 0.75-0.87, path/car
shadow leg 0.130 -> ~0.37 with its p10 at 0.08 under the
shadow cap instead of the clamp. Residuals recorded in the
notes: display p92 0.83-0.93 (the solver's highlight guard
binds on dense negatives; soft, unclipped), the solver grade
at its floor on seven of eight scenes, B/R up to 1.68 on the
outdoor scenes, and highlight grain louder in absolute
density terms (the width's price). Awaiting on-device
confirmation.
