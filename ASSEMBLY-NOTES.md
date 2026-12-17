# ASSEMBLY-NOTES - Phase 4: InstagenFilm fork assembly

Assembled 2026-12-15/16 from the pristine sources in `../src/` per
`REMOVALS.md` (Phase 3), `PHASE3-NOTES.md` and `PHASE2-NOTES.md`.
`src/` was never edited. The fork tree is self-contained:

```
fork/
  Instagen/                 the app target folder (file-system synchronized)
    FilmEngine/             FilmStock.swift, FilmEngine.swift,
                            FilmKernels.metal, README.md (from ../engine/)
    InstagenFilmApp.swift   @main entry (Phase 3, patched - see below)
    FilmRoll.swift          roll store + development lab (Phase 3)
    FilmRollView.swift      roll library UI (Phase 3)
    RawPhotoDecoder.swift   Phase 2
    ... surviving camera/glass/UI sources, surgically stripped
  Instagen.xcodeproj/project.pbxproj
  REMOVALS.md / PHASE2-NOTES.md / PHASE3-NOTES.md   the specs this follows
  ASSEMBLY-NOTES.md         this file
```

Totals: 50 source files removed (the 47 in REMOVALS §1-2, plus
MediaPreview.swift, MediaViewerVideoSupport.swift and
Components/RemoteAsyncImage.swift via the REMOVALS §5 unblock paths -
see Conflicts C5/C6), 25 docs retired per REMOVALS §6, 42 Swift files
survive.

---

## 1. What was done, per file

### CameraOrchestrator.swift (4,159 -> 466 lines)
- Protocols: `GallerySyncing` deleted; `CameraCoordinating` rebuilt as
  `protocol CameraCoordinating: ObservableObject` declaring only the
  surviving surface (capture/session/engine forwards + the new
  `loadedStockID`). All 10 protocol members REMOVALS §4 names are gone,
  plus the credits/BYOK/prompt-module/gallery properties.
- Property block replaced: modulesStore, userCreditsService, gallerySync,
  creditsState, byokState (+ alerts/title), satisfactionSurvey,
  availableCredits, isRefreshingCredits, manifestJobs + LastSeen +
  polling state, galleryImages/recentsItems/imageManager, redo state,
  isSubmittingEdit, prompt-module properties, the
  `previewBeforeSubmitPhoto` @AppStorage - all deleted. Kept: lastPhoto,
  lastDepthData, hudMessage, showCameraDeniedAlert, capture cooldown,
  physicalOrientation, volumeObserver, isRunningInPreview, the engine
  forwards, and the dormant `pendingPreviewPhoto` /
  `pendingPreviewVideoURL` (see C12). Added: `lab: DevelopmentQueue?`
  and `@Published loadedStockID: FilmStockID` persisted via UserDefaults
  key `film.loadedStockID` (default `.tungsten800T`).
- `init(modulesStore:...)` replaced by
  `init(lab: DevelopmentQueue? = nil, cameraEngine: CameraEngine = CameraEngine())`.
  Only the engine-callback wiring survives (onHUDMessage,
  onCameraAccessDenied, onLastPhoto, onCapture, onVideoRecordingFinished).
  The manifest observer block, the cold-start credits fetch and the
  polling resume are gone. The onCapture sink now passes the whole
  `CapturedPhoto` (Phase 2 contract).
- `handleProcessedPhoto` rewritten per PHASE3-NOTES §1: sets lastPhoto,
  then `lab?.enqueue(capture:stockID: loadedStockID)`. No parking, no
  submission, no Photos save of the original, no provisional recents.
- Deleted wholesale (REMOVALS §4 buckets): submission/upload
  (performPhotoSubmission, performVideoSubmission, performDemoSubmission,
  both upload-result handlers, ensureActiveUserLoaded, submitPendingPhoto/
  Video, saveImageToDocuments, saveDataToDocuments, publicGalleryBase,
  predictNextGeneratedURL, applyPredictedEdit); job polling + manifest
  (startPolling, maybeStartPollingIfNeeded, resumePollingForInFlightJobs,
  isPolling/mark/unmark, statusURL, status helpers, handleJobUpdate,
  handleBackgroundCompletion, fetchGeneratedURLsFromManifestAPI,
  refreshJobIfNeeded, refreshVideoJob, finalizeGalleryStatus,
  upsertFinalGalleryItems, fetchRemoteFinalsForTerminalJobs,
  rebuildGalleryOnceFromManifestAsync, downloadImage, video thumbnail
  plumbing, markProvisionalStatus); credits/BYOK/tickets/demo (the whole
  credits region, fetchUserCredits, canProceedWithJob,
  onCreditsButtonTapped, all TicketService/DemoState reads);
  prompt modules + redo (effectivePromptModule, refreshCurrentPromptModule,
  cancelRedoPreview, submitRedo, handleRedoResult, submitRedoFromPreview,
  submitEdit, submitFromCameraRoll, restylePhotoFromRecents);
  GallerySync pass-throughs and job-gallery construction
  (saveFinalToPhotos, saveImageToPhotosReturningLocalId,
  upsertGalleryItems/Video, insertGalleryItem, finalVersion,
  bestFinalIndex).
- Patched survivors: `onAppear` (preview guard + prepare + volume
  buttons only), `prepare` (preview branch no longer seeds credits),
  `startVideoRecording` (fixed 10 s cap replaces the credits-based cap),
  `handleCapturedVideo` (saves to Photos only - no parking, no
  provisional insert). Unchanged survivors include startCaptureCooldown,
  onDisappear, startSession/stopSession (screenshot-background guard
  kept), volume-button observation, capturePhoto, saveToPhotos,
  saveVideoToPhotos, postHUD, errorDescription, the UIImage helpers,
  and `static var preview` (works against the new all-default init).

### CameraFooterView.swift (911 -> 572 lines)
- Excised lines 13-244 of the original: `StyleModuleTag`, `StyleModule`,
  `ModulesV2Response`, `PromptModulesConfig` and the `PromptModulesStore`
  class (REMOVALS §5). Preference keys, compat helpers and
  `footerStrokeParams` kept.
- The view was rewritten around the surviving chrome: the
  `StyleCarousel` slot now holds the **loaded-film capsule** - a Menu
  listing `FilmStockID.allCases` with a checkmark on the loaded stock,
  bound to `camera.loadedStockID` (PHASE3-NOTES §3). The custom-prompt
  keyboard branch, all modulesStore/auth state and every module/credits
  change handler are gone, along with the `isStyleMenuOpen`,
  `isCustomKeyboardOpen`, `inputBarHeight`, `isCreditsOpen` and
  `creditsFooterOffset` inputs.
- The last-photo thumbnail button is now the **roll button**: it calls
  the new `openRoll` closure, shows the latest developed print (loaded
  from the roll store, refreshed on `rollStore.shots` changes) falling
  back to `camera.lastPhoto`, carries an orange count pill whenever
  `rollStore.developingCount > 0`, and keeps the intelligence-stroke
  glow while anything is developing (the film equivalent of the old
  in-progress-jobs glow). The footer reads the roll via
  `@EnvironmentObject FilmRollStore`, injected at the app root.
- Zoom pill, lens cycling, swap-camera button and the shutter
  tap/hold gestures are the original code, minus credits/style-menu
  visibility conditions. The ShutterButton call site was updated to
  match the button's stripped parameter list (see the ShutterButton
  entry below and C5).

### Components/ShutterButton.swift
- Layer 5 (the prompt-module icon overlay) deleted, per REMOVALS §5's
  instruction for exactly this case: the icon was a remote CDN image
  loaded through `RemoteAsyncImage`, whose backing loader is deleted.
  The now-dead parameters `showPromptModuleOnShutter`, `moduleIconName`,
  `hasCredits` (never read in the body) and `rotationAngle` (only used
  by Layer 5) were removed from the struct, from the footer's call
  site, and from all four `#Preview` call sites.

### CameraPreview.swift (1,633 -> 1,161 lines)
- `Notification.Name.promptModuleStep` deleted (its poster and receiver
  both died); `.cameraShutterPressed` kept. The preview view's
  left/right swipe cases, which existed only to post promptModuleStep,
  are now inert (debug-logged).
- CameraScreen: `modulesStore`, `showGallery` binding and `auth`
  environment object removed. `showGallery` is replaced by an internal
  `@State showFilmRoll`; the footer's roll button and the preview's
  swipe-up both present `FilmRollView()` as a sheet (PHASE3-NOTES §3).
- Deleted: the credits pill (replaced by a slim status pill - recording
  dot + timer while filming, transient HUD message otherwise, in the
  same toolbar slot), `creditsOverlay`, `styleMenuOverlayView`,
  `updateCameraSessionForCreditsState`, all credits/keyboard layout
  math in `cameraContent` (the viewfinder now always gets
  `baseViewFinderHeight`), the MediaPreview `onChangeCompat` +
  `fullScreenCover` block (PHASE3-NOTES §2 cleanup), both BYOK alerts,
  the BYOK settings sheet, the ModalEnableAI overlay and the
  PermissionAIEditing cover.
- `handleShutterPress` / `handleVideoPressStart`: consent, credits and
  BYOK guards stripped; cooldown/recording guards, haptics, shutter
  flash and the capture calls are the originals.
- Settings sheet call updated to the gutted
  `SettingsSheetView(dismissProgress:)`; its onDismiss now only posts
  `.cameraSessionReady`.
- `bottomFooter` forwards only the surviving footer inputs.

### ContentView.swift (rewritten, 739 -> 64 lines)
- Only the camera host and the camera-denied alert survive, with the
  original alert text and wiring (`camera.$showCameraDeniedAlert`
  mirror). The gallery stack, hero transition, MediaViewer, redo
  cover, survey alerts, deep-link handling and the scene-phase
  heartbeat/manifest sync are gone. New init: `ContentView(camera:)`.

### SettingsSheetView.swift (gutted, 1,481 -> 413 lines)
- New init: `SettingsSheetView(dismissProgress:)` (the `initialTestMode`,
  `onLogout` and `initialDestination` inputs died with their callers).
- Kept, verbatim where possible: photo-library permission warning +
  handlers, "Enable HDR capture" and "Default to front camera"
  toggles, the developer section (Debug view, Fake processing glow,
  Screenshot Background picker + helpers - the orchestrator's
  `startSession` still reads that setting), version footer, Close
  toolbar, and the SheetOffsetKey dismiss-progress machinery
  CameraScreen binds its blur/opacity to.
- Removed: sign-in prompt, profile/username header, Unlimited promo +
  manage sections and their sheets, restore purchases, legal/contact
  links, log out, delete account, test mode (server), the "Preview
  photos" toggle (see C8), and every AuthState / TicketService /
  MediaManifestManager / UserCreditsService / BYOKService / DemoState /
  SatisfactionSurvey reference. `SettingsSafariView` and `TooltipShape`
  died with their only uses; the generic SettingsSection /
  SettingsToggleRow / SettingsLinkRow helpers are kept.

### InstagenFilmApp.swift (Phase 3 file, patched)
- `PromptModulesStore` removed (property, init, ContentView argument).
  The roll store and lab are built first; the lab is injected:
  `CameraOrchestrator(lab: lab)`, and `ContentView(camera:)`.
  Everything else (FilmAppDelegate portrait lock, `cameraSessionReady`,
  prewarm + `lab.resume()` task, dark color scheme, environment
  injection of rollStore + lab) is Phase 3's, unchanged.

### CameraEngine.swift / Glass.swift (comment-only)
- CameraEngine: the two RootView comment lines (REMOVALS §5) rewritten.
- Glass.swift: the `CreditsCounterStrip(...)` doc-comment example for
  `softPressFade()` replaced with a generic name.

### Instagen.entitlements / Info.plist
- Entitlements: all three keys stripped (Sign in with Apple, associated
  domains, aps-environment) - the file is now an empty plist dict.
- Info.plist: `CFBundleURLTypes` (Google OAuth scheme), `GIDClientID`
  and `NSAppTransportSecurity` removed; `UIAppFonts` kept (PHASE3 §4).

### Instagen.xcodeproj/project.pbxproj
- `PRODUCT_BUNDLE_IDENTIFIER` -> `Visionairy.InstagenFilm` (Debug +
  Release; changeable). Target and product renamed Instagen ->
  InstagenFilm (`PRODUCT_NAME = "$(TARGET_NAME)"` follows), product
  reference InstagenFilm.app, and `INFOPLIST_KEY_CFBundleDisplayName =
  InstagenFilm` added so the fork sits next to Instagen on the home
  screen. `INFOPLIST_KEY_NSPhotoLibraryUsageDescription` reworded (the
  old copy promised restyling). Camera / photo-add usage strings kept.
- `CODE_SIGN_ENTITLEMENTS = Instagen/Instagen.entitlements` added to
  both target configurations (see C4).
- VariableBlur SPM package removed entirely (see C10).
- FilmKernels.metal wired as a bundle resource (see C3).
- Project structure otherwise untouched (deployment target 26.0,
  DEVELOPMENT_TEAM = 236SLW3SHM carried over, folder-synchronized
  group unchanged).

### Docs (house rule in Instagen/AGENTS.md)
- The 25 docs in REMOVALS §6 were not copied into the fork.
- `Instagen/AGENTS.md` table of contents: the 19 lines naming retired
  docs (and the deleted `prompt_modules.json`) removed.
- `docs/DEVELOPER_MANUAL.md` Document Map: bullets naming retired docs
  removed; the ui/ bullet re-scoped; the reading list's two workflow
  items removed.
- `docs/TABLE_OF_CONTENTS.md`: retired entries removed, plus the three
  section headers they emptied (Workflows, Services & APIs,
  Legacy / Historical). One pre-existing stale entry
  (`workflows/redo.md`, a file that never existed in the sources) was
  removed with them.

---

## 2. Conflicts and deviations (manifest vs. code)

- **C1 - The recents/gallery surface (REMOVALS §2 vs §4).** §4 lists
  the Photos-recents helpers as transitional survivors, but they are
  typed on `GalleryItem`, which §2 deletes with GalleryView.swift and
  explicitly says needs no extraction ("the orchestrator's gallery
  surface is removed in this surgery"). After the footer and
  ContentView surgery, nothing consumed the recents surface at all -
  the film roll is the library now (PHASE3-NOTES §3). Resolved per §2:
  `galleryImages`, `recentsItems`, `imageManager`, `loadRecents`,
  `ensurePhotosAccessAndLoadRecentsIfNeeded`, `insertProvisionalRecent`,
  `insertProvisionalVideo`, `itemsForDisplay`,
  `updateLastPhotoFromCurrentData`, `seedPreviewDataIfNeeded` and
  `cancelPendingPreview` (PHASE3 §2 already slated it for deletion
  once unreferenced) were removed from the class and the protocol.
  `ThumbnailLoader.swift` is kept per its KEEP-BUT-BYPASS entry but is
  now unreferenced; `Components/PromptInputBar.swift` is likewise
  unreferenced (it was only used by the deleted custom-prompt branch).
  Both are inert and can be deleted whenever.
- **C2 - The pbxproj has no per-file references to remove or add.**
  The project uses a `PBXFileSystemSynchronizedRootGroup`: the target
  picks up whatever is in the `Instagen/` folder. There were no
  references to the 47 deleted files, to GoogleService-Info.plist, or
  to Item.swift in the project file, and the new files
  (InstagenFilmApp, FilmRoll, FilmRollView, RawPhotoDecoder,
  FilmEngine/*.swift) join the target by being in the folder. The only
  file needing explicit pbxproj work was FilmKernels.metal (C3).
- **C3 - FilmKernels.metal build phase.** PHASE3 §4 requires it in
  Copy Bundle Resources, NOT Sources (FilmEngine reads the .metal
  source text from the bundle at runtime). Under a synchronized group
  Xcode would compile it instead, so it is excepted from the group
  (`membershipExceptions`, the same mechanism the project already uses
  for Info.plist) and given a manual PBXFileReference +
  PBXBuildFile in the Resources phase. New IDs follow the existing
  style: fileRef `F11A00012E53EECE00F11A01`, buildFile
  `F11A00022E53EECE00F11A01`. Verified: every 24-hex ID referenced in
  the final pbxproj is defined (18/18), braces/parens balanced, and no
  string "VariableBlur", "GoogleService", "Item.swift" or
  "AuthScreens" remains in the file.
- **C4 - CODE_SIGN_ENTITLEMENTS was absent.** The original pbxproj
  never named an entitlements file. The setting was added explicitly
  (both configurations) pointing at the stripped file, so the fork
  provably signs with the empty entitlements.
- **C5 - ShutterButton / RemoteAsyncImage.** REMOVALS §5 left
  RemoteAsyncImage as KEEP-BUT-BYPASS with the instruction to check
  ShutterButton's one use at surgery time. The use was the
  prompt-module icon, a remote CDN image: dead by definition in the
  fork, and the type reference itself would not compile once
  RemoteAsyncImage.swift is deleted. Resolved per §5's own
  prescription: Layer 5 removed from ShutterButton (with its dead
  parameters), RemoteAsyncImage.swift deleted. The footer's call site
  was updated to match (this supersedes the interim "pass false/nil"
  approach - a runtime-off branch still has to type-check).
- **C6 - MediaPreview.swift / MediaViewerVideoSupport.swift deleted
  now**, not kept as bypassed: PHASE3-NOTES §2 prescribes deleting the
  cover block and the submit functions in this same surgery, after
  which REMOVALS §5 says both files "become deletable". Keeping them
  would not compile anyway (they reference PromptModulesStore,
  StylePickerCarousel and StyleMenuOverlay).
- **C7 - `styleMenuProgress` retained as dead state.** Four view
  builders (previewView, cutout overlay, guide overlay, topToolbar)
  key slide-up offsets off it. In the fork nothing ever sets it, so it
  is permanently 0 and the offsets are no-ops. Removing it would mean
  rewriting the layout math of all four builders for zero behavioral
  gain, so the @State and `styleMenuAnimation` stay. Flagged for a
  later cleanup pass.
- **C8 - Settings "Preview photos" toggle removed.** Its only reader
  was the parking branch in `handleProcessedPhoto`, which the rewrite
  deletes; in the fork the toggle would be a lie. The UserDefaults key
  is simply no longer read or written.
- **C9 - Video (PHASE3 open question 1) left dormant-capable.** The
  capture path still works end to end (long-press records, the file is
  saved to Photos), with a fixed 10-second cap; there is no develop
  path, parking or submission. Disabling capture outright would have
  meant surgery in CameraEngine and the footer gestures for no
  compile benefit.
- **C10 - VariableBlur dropped.** PHASE3 §4 said "likely droppable";
  grep confirms zero `import VariableBlur` (and zero mentions) across
  all sources, so the package reference, product dependency and
  framework entry were removed from the pbxproj. The stale
  `Package.resolved` inside src's xcworkspace was not carried over;
  Xcode will regenerate workspace internals on first open.
- **C11 - `pendingPreviewPhoto` / `pendingPreviewVideoURL` kept but
  dormant** per REMOVALS §4 ("the seam stays dormant"). They are never
  assigned in the fork. They were dropped from the
  `CameraCoordinating` protocol, since the only generic reader was the
  deleted cover.
- **C12 - Display name.** PHASE3 §4 lists the bundle-id change as a
  suggestion with the display name as an open question; the brief for
  this phase fixed the bundle id, and `INFOPLIST_KEY_CFBundleDisplayName
  = InstagenFilm` was added to match. Both are one-line changes in the
  target settings if Jared prefers different values.

---

## 3. Verification performed here (no Xcode in this environment)

Deleted-type grep - the standard for this pass. Command (run in
`fork/Instagen/`):

```
grep -rnwE "InstagenApp|RootView|AuthState|AuthUnifiedView|AppleSignInCoordinator|AppleAuthNetworking|GoogleAuthNetworking|KeyboardObserver|LoginResponse|AuthPromptModal|ModalAuthPrompt|ModalEnableAI|PermissionAIEditing|AuthTelemetry|KeychainHelper|OnboardingView|WelcomeShootView|SplashMediaStore|InfiniteMediaGrid|WallpaperGrid|BackgroundMediaCell|RemoteMediaItem|AuthInteractiveGlassView|UploadService|UploadServiceDelegate|TicketService|UserProfile|SurveyData|ManifestService|ManifestResponse|ManifestError|ServerMediaEntry|TokenResponse|MediaManifestManager|MediaManifestEntry|GallerySync|NotificationService|UserCreditsService|UserCredits|CreditsCounterStrip|ExpandedCreditsStrip|UnlimitedPlanView|PanelHeightPreferenceKey|CreditsState|Carousel3D|CarouselARView|CoverFlowCarousel3D|CoverFlowARView|CreditScrollAnimator|BYOKService|BYOKStatusResponse|BYOKError|BYOKState|APIKeySetupGuideView|APIKeyGuideContent|UnlimitedState|UnlimitedSettingsView|UnlimitedDetailView|DetailSafariView|DemoState|SatisfactionSurvey|PromptModulesStore|PromptModulesConfig|StyleModule|StyleModuleTag|ModulesV2Response|PromptModulesDebugView|StylePreferencesManager|StylePreferencesResponse|EditModeTileOverlay|ReorderDragGesture|StyleTagBadge|WiggleModifier|GesturePassthroughView|StyleMenuOverlay|StyleCarousel|StylePickerCarousel|GalleryView|GalleryItem|GalleryFilter|GallerySource|GalleryItemKind|GalleryMediaType|MediaViewer|ProcessingState|BottomFadeScrim|PerspectiveWarp|RemoteImageLoader|CacheRevalidator|RevalidationResult|RemoteUSDZLoader|MediaPreview|LoopingPlayerView|RemoteAsyncImage|GallerySyncing|showAuthPrompt|accountSuspended" --include="*.swift" .
```

**Result: zero hits** (grep exit 1). A second grep for the dying
orchestrator member names (submitPendingPhoto, submitRedo, submitEdit,
itemsForDisplay, loadRecents, availableCredits, hasCredits,
modulesStore, promptModuleStep, the BYOK alert properties, etc.) also
returns zero hits, as does a grep for the old call patterns
(`CameraOrchestrator(modulesStore:`, `ContentView(... modulesStore:`,
`SettingsSheetView(initialTestMode:`, `previewBeforeSubmitPhoto`).

Also verified:
- Every surviving Swift file is brace-balanced (strings/comments
  stripped before counting).
- Every member the generic views use through `CameraCoordinating`
  exists in the rebuilt protocol: ZoomSlider uses 4 (currentZoomLevel,
  isUsingFrontCamera, setZoomLevel, zoomPresets); CameraScreen uses 12;
  CameraFooterView uses 15 (including the new `loadedStockID`).
- pbxproj: balanced, all referenced IDs defined, no dangling
  references to removed files or the removed package.
- The one prose occurrence of "SwiftData" left in the tree is a
  comment in InstagenFilmApp.swift saying the fork has no SwiftData
  container - not a code reference.

## 4. Verify in Xcode (most likely problems first)

1. **FilmKernels.metal membership (C3).** Confirm in the target's
   Build Phases that FilmKernels.metal sits under **Copy Bundle
   Resources** and NOT under Compile Sources, and that the built app
   bundle contains the `FilmKernels.metal` source file. If it is
   compiled instead, `FilmEngine.init` finds no source text and every
   development fails with "Film engine unavailable". If Xcode's UI
   rewrites the exception on open, re-check after the first save.
2. **Phase 2 §6 caveats - CIRAWFilter property names**
   (RawPhotoDecoder.swift): written against the documented iOS 26 API
   surface but never compiled; a renamed property is the single most
   likely first build error. Trivial rename fixes expected.
3. **Phase 2 §6 - RAW + maxPhotoDimensions + depth data.** The
   capture settings combination is untested on device; if the session
   rejects it, the one-line fix in PHASE2-NOTES §6 applies (skip depth
   data when RAW settings are built).
4. **Actor isolation.** The project sets
   `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. Watch for isolation
   errors where the orchestrator calls `lab?.enqueue(...)`, where the
   app entry constructs the store/lab/orchestrator, and inside
   FilmRoll.swift's queue hops (Phase 3 code, unchanged here).
5. **Asset catalog symbols.** The fork ships only the Contents.json
   skeletons of Assets.xcassets (the source export was text-only).
   Do Jared's asset copy (below) BEFORE the first build, or generated
   asset symbols / actool will fail on missing payload files.
6. **New glass surfaces.** The status pill in the toolbar and the
   loaded-film capsule use the content-inside-GlassContainer pattern
   copied from the credits pill and zoom pill; check they render and
   that the capsule's Menu opens. The capsule label is a new
   composition - expect visual tuning, not surgery.
7. **Roll sheet environment.** FilmRollView needs `FilmRollStore` and
   `DevelopmentQueue` as environment objects; they are injected at the
   app root and the sheet is presented from CameraScreen - confirm the
   sheet inherits them at runtime (a trap here means the environment
   injection needs to move onto the sheet).
8. **Print orientation (Phase 2 §6.3).** On device, compare a
   developed print against its companion preview for front and back
   cameras; the RAW path applies the DNG's EXIF orientation, the one
   path that could not be verified off-device.
9. **Empty entitlements signing.** Confirm automatic signing accepts
   the empty entitlements file with the explicit
   CODE_SIGN_ENTITLEMENTS setting. If Xcode objects, delete the file
   and the two setting lines instead (PHASE3 §4 allows either).
10. **Dead-but-kept state.** `styleMenuProgress` (C7),
    `pendingPreviewPhoto/VideoURL` (C11) and the orchestrator's now
    uncalled `saveToPhotos` / `errorDescription` should at most draw
    warnings, not errors.

## 5. Jared's local steps

1. Copy `fork/Instagen/` and `fork/Instagen.xcodeproj/` to the working
   location (or open the project in place).
2. **Copy the binary assets from the existing Instagen checkout**
   into `Instagen/Assets.xcassets/`, replacing the skeletons - the
   source export used to build this fork contained text files only,
   so none of these payloads are in the fork yet:
   - All Assets.xcassets payload files: every imageset's image files
     (Icons/*.imageset, instagenWordmarkLogo, splashBackgroundImages,
     AppIcon, AccentColor) - the Contents.json files already in the
     fork name each expected file.
   - The two datasets' payloads: `shutter.dataset` -> `shutter.wav`
     (loaded by AudioClickPlayer via NSDataAsset) and `132350.dataset`
     -> the file named `132350`.
   - The two fonts named in Info.plist's UIAppFonts:
     `Bellota-Bold.ttf` and `Poppins-ExtraBoldItalic.ttf` (place them
     in `Instagen/` root, as in the original checkout).
   - `FilmCanister_200.usdz` - listed for completeness from the
     original checkout; note no surviving Swift file references it by
     name, so it is optional for the fork.
3. Open `Instagen.xcodeproj` in Xcode. The target is **InstagenFilm**,
   bundle id **Visionairy.InstagenFilm** (change in target settings if
   desired - it is a suggestion, not a requirement).
4. Set the signing team: the project carries the original's
   `DEVELOPMENT_TEAM = 236SLW3SHM`; change it if that is not the team
   to sign with. Note: the Apple Developer Program membership renewal
   was unconfirmed (lapsed ~Dec 14) - if it is still lapsed,
   provisioning will block here until it is renewed.
5. Build, then work the "Verify in Xcode" list above top-down.
   First smoke test: shoot a photo, watch it appear in the roll as
   developing, and confirm the developed print lands with the loaded
   stock's look; switch the loaded stock from the footer capsule and
   confirm the next shot binds the new stock.

---

## Post-assembly fix (2026-12-15, first Xcode builds on Jared's Mac)

**Duplicate MetalLink error.** The first device build failed at build
planning: "Unexpected duplicate tasks - MetalLink .../default.metallib"
(twice). Cause: FilmKernels.metal carried an explicit file reference +
Resources build file (C3) while also living inside the file-system
synchronized group folder; Xcode scheduled a second MetalLink for it.
Fix: the kernels source now ships as an asset-catalog data asset -
`Instagen/Assets.xcassets/FilmKernels.dataset/FilmKernels.metal` - and
`FilmEngine.init()` loads it via `NSDataAsset(name: "FilmKernels")`
(bundle-resource lookup kept as fallback). The explicit PBXBuildFile,
PBXFileReference and the membership exception were removed from
project.pbxproj. C3 above is superseded by this note.

**Duplicate output files (same build session).** Three .md basenames
existed in two places each (DISMISS_GESTURE_IMPROVEMENTS.md,
camera-technical.md, README.md) and collided in CpResource; also two
copies of InteractiveGlass.swift (top level + Components/) define the
same types. Fix: membership exceptions now exclude all .md files under
the synchronized root and the stale top-level InteractiveGlass.swift
(the Components copy is newer - it carries the state-mutation fix).
