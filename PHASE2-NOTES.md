# Phase 2 Notes - Bayer RAW Capture + RAW-to-Linear Decoder

Outputs in `fork/Instagen/` (copies of the `src/` originals with changes;
`src/` untouched):

- `PhotoCaptureProcessor.swift` (modified)
- `CameraEngine.swift` (modified - 4 change sites, everything else identical)
- `RawPhotoDecoder.swift` (new)

---

## 1. `PhotoCaptureProcessor.swift` - what changed and why

**`CapturedPhoto` gains one field:**

```swift
let rawImageData: Data? = nil
```

The DNG file data for the RAW companion photo, when the capture requested
RAW; `nil` for processed-only captures. It has a default value so existing
construction sites keep compiling. The DNG is the full-sensor, un-cropped
capture - nothing in the capture path decodes or trims it.

**Two-delivery buffering.** A RAW capture delivers *two* photos through
`didFinishProcessingPhoto` (the RAW photo and its processed companion), in
no guaranteed order. The processor now:

- learns whether a RAW photo is coming in `willBeginCaptureFor`
  (`resolvedSettings.rawPhotoPixelFormatType != 0`);
- stashes the RAW photo's `fileDataRepresentation()` (the DNG bytes) when
  `photo.isRawPhoto` is true, without decoding it;
- builds the usual preview `CapturedPhoto` from the processed photo exactly
  as before (same `fileDataRepresentation()` -> `UIImage` decode, same
  depth conversion to `kCVPixelFormatType_DisparityFloat32`);
- completes **exactly once**, when both halves have arrived, merging the
  DNG data into the delivered `CapturedPhoto`.

Processed-only captures behave exactly as before (complete on the processed
photo). A `didComplete` guard makes completion once-only - this also fixes
a latent double-completion in the original (an error surfacing only in
`didFinishCaptureFor` after a successful processing callback would have
called the completion twice). As a defensive backstop, if the processed
photo arrived but the RAW companion never did, `didFinishCaptureFor`
delivers what it has instead of leaving the capture hanging.

An error on *either* delivery fails the capture, matching the original
error semantics.

## 2. `CameraEngine.swift` - what changed and why

Four sites; lens selection, session-queue discipline, orientation, and
the crop contract are untouched.

1. **`configureSession()`** - after the existing
   `maxPhotoQualityPrioritization` setup, ProRAW is enabled when supported:
   `photoOutput.isAppleProRAWEnabled = true`. Reason: ProRAW formats only
   appear in `availableRawPhotoPixelFormatTypes` while ProRAW is enabled,
   whereas Bayer formats are listed regardless. Doing it at configure time
   (on `sessionQueue`, with the other output setup) keeps `capturePhoto()`
   free of output reconfiguration. Cost: on ProRAW-capable devices the
   photo output carries ProRAW support even for shots that end up
   processed-only (selection below can still return nil only when *no*
   RAW format exists at all).
2. **`capturePhoto()`** - settings construction only. If
   `preferredRawPixelFormatType()` returns a format, settings are built as
   `AVCapturePhotoSettings(rawPixelFormatType:processedFormat:)` with an
   HEIC processed companion (JPEG if HEIC is not in
   `availablePhotoCodecTypes`) so the preview path still receives exactly
   the kind of data it decodes today. Otherwise the original
   `AVCapturePhotoSettings()` is used. Everything after that - flash,
   Smart HDR quality prioritization, `maxPhotoDimensions`, depth flag -
   is the original code, unchanged, applied to whichever settings object
   was built. Note the quality prioritization now affects only the
   processed companion; the RAW photo is not computationally processed,
   which is the point.
3. **`handleCaptureResult(_:)`** - one line: the `CapturedPhoto` forwarded
   to `onCapture` now carries `capture.rawImageData` through. The 2:3 crop
   still applies to the preview `image` only; the DNG stays full-sensor
   and the crop becomes a *print* crop after development (per the
   integration brief's branching guidance).
4. **`preferredRawPixelFormatType()`** (new helper, next to
   `configureDepthDelivery()`) - reads
   `photoOutput.availableRawPhotoPixelFormatTypes` fresh on every capture
   (the list changes with the active device/format) and returns:
   - the first entry matching one of the four 14-bit Bayer constants
     (`kCVPixelFormatType_14Bayer_RGGB/BGGR/GBRG/GRBG`), else
   - the first entry overall (a ProRAW format), else
   - `nil` (no RAW for this device/format -> processed-only capture).

## 3. `RawPhotoDecoder.swift` - new

`RawPhotoDecoder.shared.decodeLinear(_ data: Data) -> CVPixelBuffer?`

- `CIRAWFilter(imageData:identifierHint:)` with a deliberately neutral
  render: full-quality (non-draft) decode at scale 1.0, `exposure = 0`
  (baseline exposure comes from the RAW metadata), `boostAmount = 0`
  (linear response - no tone curve), `boostShadowAmount = 0`,
  `localToneMappingAmount = 0`, `contrastAmount = 0`,
  `sharpnessAmount = 0`, color + luminance noise reduction at 0, lens
  correction disabled. White balance is **not** overridden -
  `neutralTemperature`/`neutralTint` are left unset so the as-shot
  neutral point from the metadata is used.
- Rendered through a `CIContext` pinned to linear sRGB working and output
  color spaces into a `kCVPixelFormatType_64RGBAHalf` buffer with
  `kCVPixelBufferMetalCompatibilityKey` set - the exact input format
  `FilmEngine.develop(...)` accepts (pass `inputIsSRGB: false`, the
  default; the buffer is linear).
- Returns nil on any failure (bad data, unsupported RAW, allocation) so
  callers fall back to the processed-image path.
- The buffer is at full native resolution in the RAW's own orientation:
  the decoder applies no rotation and no crop. (The preview path's
  orientation normalization lives in `CameraEngine.process(image:)` and
  deliberately does not apply here.)

## 4. Hand-off contract for Phase 3

Phase 3 consumes the existing `CameraEngine.onCapture` callback. No new
callback or type was introduced.

```swift
// In CameraOrchestrator (or wherever the develop step lives):
func develop(_ capture: CapturedPhoto, stock: FilmStock) async -> CVPixelBuffer? {
    if let dng = capture.rawImageData,
       let linear = RawPhotoDecoder.shared.decodeLinear(dng) {
        return await filmEngine.develop(pixelBuffer: linear, stock: stock,
                                         seed: seed, progress: progress)
    }
    // Fallback: no RAW (or decode failed). Convert capture.image to a
    // pixel buffer as the app does today and develop that instead -
    // pass inputIsSRGB: true, since a UIImage is display-referred.
}
```

Contract points Phase 3 must respect:

- `capture.image` is the **cropped 2:3 preview**; `capture.rawImageData`
  is the **full-sensor negative**. They have different dimensions and
  fields of view. Develop from the DNG, then apply the 2:3 crop to the
  developed output as the print crop if the fork keeps the viewfinder
  framing contract.
- The decoder output is **not orientation-normalized** (see §5, item 3).
  Phase 3 owns rotating the developed print to `.up`, using the DNG's
  EXIF orientation (the same metadata the preview's embedded orientation
  came from).
- `rawImageData == nil` is a normal state (older/front cameras, formats
  without RAW), not an error. The fallback path above is required, not
  optional.
- `depthData` is unchanged and still delivered on the same
  `CapturedPhoto`.

## 5. Device-capability caveats

- **Bayer RAW** is available on most iPhones from the iPhone 12 generation
  onward for the rear wide camera, but availability is per *device +
  active format*: ultra-wide and telephoto constituents and some virtual
  device formats do not offer it, and the front camera generally does not
  offer Bayer RAW. That is why selection is recomputed per capture rather
  than cached - switching lenses can legitimately flip a shot between RAW
  and processed-only.
- **ProRAW** requires iPhone 12 Pro or later (Pro models only) and, per
  §2.1, only appears in the format list because the fork enables it at
  configure time. A ProRAW "RAW" photo is **not** Bayer data: it is an
  already-demosaiced, partially processed linear DNG. The decoder contract
  (linear half-float buffer out) still holds, but the film engine will be
  simulating grain on top of an image that already has Apple's demosaic
  and some noise reduction baked in - expect a different (cleaner) negative
  than true Bayer. On non-Pro devices this path never triggers.
- On devices with **no RAW at all** (older hardware, unsupported formats),
  capture is byte-for-byte the old behavior.
- RAW + processed dual delivery roughly doubles per-shot data (a DNG is
  ~10-25 MB for Bayer, more for 48 MP ProRAW) and adds latency; the
  engine's existing single-capture-at-a-time discipline (one retained
  `PhotoCaptureProcessor`) is unchanged.
- Depth delivery and RAW are both requested when supported, as before.
  Whether a given device delivers depth alongside a RAW capture is
  resolved by AVFoundation per capture; if it cannot, the capture errors
  through the delegate (handled as a normal capture failure) rather than
  crashing. See §6 item 2 if this shows up on the test device.

## 6. Not verified without compiling / a device

1. **CIRAWFilter property names** in `RawPhotoDecoder` (`boostAmount`,
   `boostShadowAmount`, `localToneMappingAmount`, `contrastAmount`,
   `sharpnessAmount`, `colorNoiseReductionAmount`,
   `luminanceNoiseReductionAmount`, `isLensCorrectionEnabled`,
   `isDraftModeEnabled`, `scaleFactor`) are written against the iOS 26 SDK
   API as documented, but nothing here was compiled. First build should
   confirm them against the SDK header; they are the most likely source
   of a trivial rename fix.
2. **RAW + `maxPhotoDimensions` + depth as a combination.** The settings
   lines after construction are the original code applied unchanged
   (`maxPhotoDimensions` is copied from the output's own supported max,
   so it should be legal for RAW settings too). First on-device captures
   should smoke-test: Bayer device, ProRAW device, and a lens switch in
   between. If RAW+depth captures error on the test device, the fix is
   one line in `capturePhoto()`: skip `settings.isDepthDataDeliveryEnabled`
   when RAW settings were built.
3. **Decoder orientation.** The decoder applies no orientation transform;
   whether `CIRAWFilter.outputImage`'s extent comes out in sensor or
   display orientation on iOS 26 needs one on-device comparison against
   the preview image. Phase 3 should verify before assuming either way
   (§4 already assigns orientation handling to Phase 3).
4. **ProRAW enablement timing.** `isAppleProRAWEnabled` is set inside
   `configureSession()` alongside the other output setup but not inside a
   `beginConfiguration`/`commitConfiguration` pair (the original code sets
   `maxPhotoQualityPrioritization` the same way, inside the pair's scope -
   the new lines sit within the same `sessionQueue` block). If a future
   iOS version requires it to change only during configuration, moving it
   two lines up into the existing configuration block is sufficient.
5. Nothing was compiled (no Xcode in this environment) and no capture has
   run on hardware; all AVFoundation behavior above is from the API
   contract and the codebase's existing usage, not from a test shot.
