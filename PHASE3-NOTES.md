# PHASE3-NOTES - develop flow, roll/lab wiring, and project changes

Phase 3 deliverables in this folder:

- `REMOVALS.md` - the auth/backend removal manifest (47 files delete,
  5 keep-but-bypass, CameraOrchestrator surgery map).
- `InstagenFilmApp.swift` - slim `@main` entry: straight into the
  camera, no auth/account state anywhere; owns the `CameraOrchestrator`,
  `FilmRollStore` and `DevelopmentQueue` and injects the latter two as
  environment objects.
- `FilmRoll.swift` - `FilmShot`, `FilmRollStore` (JSON index + files in
  `Documents/FilmRoll/`), `DevelopmentQueue` (serial lab).
- `FilmRollView.swift` - the roll library + shot detail (Save to Photos,
  Share, Delete, Re-develop).

**Direction change absorbed (Jared):** there is no blocking develop
screen. An earlier draft of this phase put a develop step inside the
post-capture preview; that is replaced by the normal-camera flow below -
shutter stays live, the loaded film stock applies at capture time, and
development is queued background work watched in the library.

---

## 1. The capture-to-roll hand-off (final Phase 2 contract)

Phase 2's contract (PHASE2-NOTES.md §4) is consumed exactly as written -
no new capture types:

- `CameraEngine.onCapture` delivers `CapturedPhoto`
  (`image` = cropped 2:3 preview, orientation `.up`;
  `rawImageData: Data?` = full-sensor DNG; `depthData` unused here).
- The orchestrator's `cameraEngine.onCapture` sink (init, currently
  `self.handleProcessedPhoto(capture.image)`) changes to pass the whole
  `capture` through, and `handleProcessedPhoto` is rewritten:

```swift
@MainActor
private func handleProcessedPhoto(_ capture: CapturedPhoto) {
    self.lastPhoto = capture.image
    // No parking, no submission, no Photos save of the original:
    lab.enqueue(capture: capture, stockID: loadedStockID)
}
```

  - `loadedStockID` is read **at capture time** - the stock is bound to
    the shot (`FilmShot.stockID`) at enqueue, so changing the loaded
    film afterwards never re-stocks queued shots. Exactly like loading
    a roll of 800T.
  - The two calls the old body made first - `saveToPhotos(image:)`
    (original auto-saved to Photos) and `insertProvisionalRecent(...)`
    (gallery) - go away: the companion lives in the roll, and developed
    prints are saved to Photos from `FilmRollView` on demand. (Open
    question 2.)
  - `lab` reaches the orchestrator by injection from the app entry
    (init parameter with the store), the same way `modulesStore` is
    injected today. `loadedStockID` is a new
    `@Published var loadedStockID: FilmStockID` on the orchestrator,
    persisted with a UserDefaults key (`film.loadedStockID`, default
    `.tungsten800T`).

- Inside `DevelopmentQueue.develop(_:)` the input resolution is the
  contract's, in order:
  1. Shot has a DNG → read the stored bytes →
     `RawPhotoDecoder.shared.decodeLinear(_:)` → develop with
     `inputIsSRGB: false`.
  2. No DNG, or decode returned nil → load the stored companion JPEG →
     32BGRA buffer → develop with `inputIsSRGB: true`.
  Development runs the stored bytes, not the in-memory capture, so
  resume-after-relaunch and re-development take the identical path.

- **The queue owns the two print responsibilities Phase 2 assigned to
  Phase 3** (PHASE2-NOTES §4), applied to the RAW path only, after
  `FilmEngine.develop` returns:
  1. **Orientation**: the decoder output is in sensor orientation. The
     print is rotated to `.up` with `CIImage.oriented(forExifOrientation:)`
     using the orientation read from the shot's own DNG bytes
     (ImageIO, `kCGImagePropertyOrientation`). Mirrored orientations
     (2/4/5/7) carry the front-camera flip, and `oriented` handles
     them. (Carries Phase 2's §6.3 caveat: verify against the preview
     on-device once.)
  2. **Print crop**: the DNG is full-sensor; the preview is the
     viewfinder's 2:3 crop. The print is center-cropped to the shot's
     `companionAspect` (the companion image's aspect, stored at
     enqueue). **Approximation, flagged:** `CameraEngine.process(image:)`
     crops the companion to the viewfinder *guide rect*, which is not
     guaranteed to be the centered crop of the full sensor. Center-crop
     to the same aspect reproduces the framing contract's shape, not
     necessarily its exact sub-rect. Replicating the exact rect would
     need Phase 2 to also hand over the crop rect (open question 3).
  Both steps run through a color-management-free `CIContext`
  (working/output color spaces `NSNull`) - the engine's output is
  already display-referred and must not be re-graded. The companion
  path skips both steps (already cropped, already `.up`).

- **Negative persistence**: at enqueue, the DNG bytes are written
  verbatim to `Documents/FilmRoll/<shot id>-negative.dng`; the
  companion JPEG and a 600 px preview JPEG are written alongside. Files
  are written when the item reaches the head of the lab queue, and the
  shot enters the store only after its files exist (no phantom rows if
  the app dies in between). Re-development (`DevelopmentQueue.redevelop`)
  creates a **new** roll entry sharing the negative/companion/preview
  files - replace-with-new-entry semantics: the source entry and its
  print are untouched, both prints coexist, and the store's delete is
  reference-counted so shared files survive until the last entry using
  them is deleted. The new entry reuses the source shot's seed (grain
  placement stays comparable across stocks; open question 7).

- **Failure behaviour**: engine nil (no Metal) → shot fails with
  "Film engine unavailable"; DNG decode nil → silent fallback to the
  companion; companion unreadable → failed with message; a shot deleted
  mid-development is not resurrected (existence is re-checked before
  the print is written). Shots left `.queued`/`.developing` at quit are
  re-enqueued by `DevelopmentQueue.resume()` from the app entry.

## 2. The MediaPreview seam - DISABLE, exact mechanism

The seam is bypassed, not reused. Three layers, from the sources:

1. **Parking (root cause)** - `CameraOrchestrator.handleProcessedPhoto`
   (CameraOrchestrator.swift ~line 1154):
   `if previewBeforeSubmitPhoto || isDemoShot { pendingPreviewPhoto = processed; return }`,
   where `previewBeforeSubmitPhoto` is
   `@AppStorage("settings.previewBeforeSubmitPhoto")` defaulting to
   **true** (line 118) and `isDemoShot` reads
   `TicketService.shared.isUserLoaded` / `DemoState.shared.hasCredits`
   (both files DELETE). The §1 rewrite removes the branch entirely -
   `pendingPreviewPhoto` is never assigned again.
2. **Presentation** - CameraPreview.swift line 1361:
   `.onChangeCompat(of: camera.pendingPreviewPhoto != nil || camera.pendingPreviewVideoURL != nil)`
   sets `showMediaPreview = true`; line 1366 presents
   `.fullScreenCover(isPresented: $showMediaPreview, onDismiss: …)`
   whose content is `MediaPreview(image:videoURL:modulesStore:customPromptText:onSend:onCancel:)`
   with `onSend → camera.submitPendingPhoto()` /
   `submitPendingVideo()` and `onCancel → camera.cancelPendingPreview()`
   (the cover's `onDismiss` safety net also calls
   `cancelPendingPreview()`). With the property never set, none of this
   can fire - the cover is inert even before it is removed.
3. **Cleanup in the same surgery** - delete the `onChangeCompat` +
   `fullScreenCover` block from CameraPreview; delete
   `submitPendingPhoto()` / `submitPendingVideo()` from the
   orchestrator (already listed as dying in REMOVALS §4);
   `cancelPendingPreview()` can be deleted once nothing references it.
   After that, `MediaPreview.swift`, `StylePickerMenu.swift`,
   `Components/StylePickerCarousel.swift` and
   `MediaViewerVideoSupport.swift` become deletable (REMOVALS §5).
   The video twin (`pendingPreviewVideoURL`, parked by
   `handleCapturedVideo`) is disabled by the same rewrite; what the
   fork does with video at all is open question 1.

## 3. Camera-screen integration (spec only - CameraFooterView /
CameraPreview are not rewritten in this pass)

- **Loaded-film picker** - replaces the prompt-module picker in
  `CameraFooterView.swift`: today the footer hosts the style carousel
  (`Components/StyleCarousel.swift`, driven by `PromptModulesStore`)
  and CameraPreview presents the full `StyleMenuOverlay`
  (StylePickerMenu.swift, ~line 961). The fork puts a compact stock
  capsule in the same footer slot - loaded stock's display name, tap
  opens a menu of `FilmStockID.allCases` - bound to
  `camera.loadedStockID` (§1). No store, no remote config: three
  presets, one binding.
- **Roll button + developing badge** - CameraFooterView's last-photo
  thumbnail button (~lines 445-474, logs "Gallery thumbnail tapped")
  today flips `CameraScreen.showGallery` (CameraPreview.swift
  `@Binding var showGallery`, line 329; set at lines 466/812), which
  swaps ContentView to the GalleryView stack. The fork keeps the
  button in the same slot but presents `FilmRollView` as a sheet from
  `CameraScreen` instead; the thumbnail shows the latest developed
  print (falling back to `camera.lastPhoto`), and a count pill
  overlays it whenever `rollStore.developingCount > 0`. Both
  `FilmRollStore` and `DevelopmentQueue` are already injected at the
  app root (`InstagenFilmApp`), so CameraScreen reads them from the
  environment with no new plumbing.

## 4. Project-level changes for the fork

- **Bundle ID**: `PRODUCT_BUNDLE_IDENTIFIER = Visionairy.Instagen`
  (pbxproj, Debug + Release) → a new id (suggestion:
  `Visionairy.InstagenFilm`); set the display name to match if the
  fork should sit next to Instagen on the home screen (question 4).
- **Entitlements** (`Instagen/Instagen.entitlements`): strip all three
  keys - `com.apple.developer.applesignin`,
  `com.apple.developer.associated-domains`
  (`webcredentials:app.instagen.camera`), `aps-environment` - leaving
  an empty plist, or delete the file and clear
  `CODE_SIGN_ENTITLEMENTS`.
- **Info.plist** (checked-in): remove `CFBundleURLTypes` (Google OAuth
  URL scheme) and `GIDClientID`; remove `NSAppTransportSecurity`
  wholesale (`NSAllowsArbitraryLoads` + the `134.199.208.172` server
  exceptions - the fork makes no network calls). **Keep** `UIAppFonts`
  (Bellota-Bold, Poppins-ExtraBoldItalic - still used by the UI).
- **pbxproj `INFOPLIST_KEY_*`**: keep
  `INFOPLIST_KEY_NSCameraUsageDescription` and
  `INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription` as-is; reword
  `INFOPLIST_KEY_NSPhotoLibraryUsageDescription` (current copy promises
  "restyle the photos you take outside of the app" - restyle is gone);
  orientations keys unchanged.
- **Target membership**: add `InstagenFilmApp.swift`, `FilmRoll.swift`,
  `FilmRollView.swift`, and the engine files (`FilmStock.swift`,
  `FilmEngine.swift` from `engine/`, `RawPhotoDecoder.swift` from
  Phase 2's `fork/Instagen/`). Add `FilmKernels.metal` under **Copy
  Bundle Resources, not Sources** - `FilmEngine.init()` reads the
  `.metal` *source text* from the bundle at runtime; compiling it into
  the default library instead would require switching the engine to
  `device.makeDefaultLibrary()` (a fine alternative, but a code
  change). Remove `AuthScreens.swift` from the target in the same pass
  (it contains the old `@main` - two entry points won't compile), and
  the rest of REMOVALS §1-2 as the surgery proceeds.
- **SPM**: `VariableBlur` is the only package; grep finds no
  `import VariableBlur` in any source. Verify in Xcode at surgery
  time; likely droppable with the gallery/onboarding UI.
- **Docs**: REMOVALS §6 lists the developer docs that retire with the
  code; per `Instagen/AGENTS.md`, update the AGENTS.md table of
  contents and the Document Map in `docs/DEVELOPER_MANUAL.md` in the
  same pass.

## 5. Open questions

1. **Video in the fork?** v1 as built is photo-only: the video path
   parks in the same (now disabled) cover and submitted like photos.
   Disable video capture in the fork, or leave the dormant code until
   a film-video story exists?
2. **Auto-save developed prints?** Current behaviour: prints are saved
   to Photos only from the detail view, and undeveloped originals are
   no longer auto-saved (a change from the original app). Should a
   finished development also write its print to Photos automatically?
3. **Exact print crop**: center-crop approximation (§1) vs plumbing
   the viewfinder guide rect through Phase 2's hand-off for an exact
   match with the preview framing.
4. **Bundle id + display name** for the fork (suggestion in §4).
5. **SettingsSheetView gutting timing**: it references deleted types
   (REMOVALS §5), so it must be gutted in the first surgery pass to
   compile - or the settings button comes out until it is.
6. **VariableBlur**: confirm no runtime use and drop the package.
7. **Re-develop seed**: new entries reuse the source seed (current
   behaviour, comparable grain). Fresh seed per entry would feel more
   like a new frame of film - Jared's call.
8. **Roll storage growth**: negatives are kept forever by design
   (10-25 MB per RAW shot). A roll-size readout / bulk delete is
   future work, not in this pass.
