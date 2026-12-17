# REMOVALS.md - Instagen → InstagenFilm: auth/backend removal manifest

Verified against the pristine sources in `~/workspace/instagen-film/src/Instagen/`
on 2026-12-15. Every "referenced by" list below comes from a grep of the
declared type names across the whole tree, not from memory.

**Direction (Jared, 2026-12-15): the fork has no user sign-in, no account,
no VisionairyServer/VMPS backend, no credits, no uploads. Developed photos
save to the iOS photo library. The app opens straight into the camera.**

Verdicts:
- **DELETE** - the file exists only for auth/accounts/backend/credits/BYOK/
  tickets/gallery-sync/prompt-module styles (or is superseded by the film
  roll) and can be removed outright once the listed references in surviving
  files are stripped.
- **KEEP-BUT-BYPASS** - the file stays in the target for now; the fork
  routes around it. Each entry says what unblocks its later deletion.

**Totals: 47 files DELETE outright, 5 files KEEP-BUT-BYPASS, plus the
in-file surgery on `CameraOrchestrator.swift` (§4) and reference-stripping
in four surviving files (§5).**

---

## 1. DELETE - auth & accounts

| File | Types it defines | Referenced by (outside itself) |
|---|---|---|
| `AuthScreens.swift` | `InstagenApp`, `RootView`, `AuthState`, `AuthUnifiedView`, `AppleSignInCoordinator`, `AppleAuthNetworking`, `GoogleAuthNetworking`, `KeyboardObserver`, `LoginResponse`, + auth views | **Extract first - see §3.** `AuthState` is referenced by CameraFooterView, CameraPreview, ContentView, SettingsSheetView, StylePickerMenu, UnlimitedDetailView, UnlimitedSettingsView, UserCredits (all deleted or stripped per §5) |
| `AuthPromptModal.swift` | `AuthPromptModal` | nothing (dead presentation path) |
| `ModalAuthPrompt.swift` | `ModalAuthPrompt` | PermissionAIEditing, StylePickerMenu, UnlimitedSettingsView (all DELETE) |
| `ModalEnableAI.swift` | `ModalEnableAI` (+ `updateConsentOnServer`) | AuthScreens, CameraPreview, PermissionAIEditing, SettingsSheetView (CameraPreview/SettingsSheetView refs stripped per §5) |
| `PermissionAIEditing.swift` | `PermissionAIEditing` | AuthScreens, CameraPreview, SettingsSheetView (same stripping) |
| `AuthTelemetry.swift` | `AuthTelemetry` | AuthScreens only |
| `KeychainHelper.swift` | `KeychainHelper` | AuthScreens, ManifestService, TicketService (DELETE) and CameraOrchestrator (sole use is line 2307, inside the dying manifest-API path - §4) |
| `OnboardingView.swift` | `OnboardingView` + onboarding-only helpers (`GlareCanvas`, `GyroscopeGlareOverlay`, `StyleModuleScrollGrid`, …) | AuthScreens (RootView) only |
| `WelcomeShootView.swift` | `WelcomeShootView` | OnboardingView only; itself uses `AuthLogoAndTitle` from AuthScreens |
| `Components/AuthMediaGrid.swift` | `SplashMediaStore`, `InfiniteMediaGrid`, `WallpaperGrid`, `BackgroundMediaCell`, `RemoteMediaItem`, … | AuthPromptModal, ModalAuthPrompt, ModalEnableAI, PermissionAIEditing, OnboardingView, WelcomeShootView, AuthScreens, AuthInteractiveGlassView (all DELETE) |
| `Components/AuthInteractiveGlassView.swift` | `AuthInteractiveGlassView` | AuthMediaGrid, AuthScreens, OnboardingView, WelcomeShootView (all DELETE); sole user of the `GlassConfig.authmenu*` presets in AuthScreens |
| `GoogleService-Info.plist` | - | nothing: no Swift file references it and Firebase is not in the SPM graph (`Package.resolved` has only VariableBlur). Dead config. |

## 2. DELETE - backend services, credits, BYOK, styles, job gallery

### Backend services

| File | Types | Referenced by |
|---|---|---|
| `UploadService.swift` | `UploadService`, `UploadServiceDelegate` | AppDelegate (background-session handler), CameraOrchestrator |
| `TicketService.swift` | `TicketService`, `UserProfile`, `SurveyData` | AuthScreens, BYOKService, CameraOrchestrator, DemoState, ManifestService, MediaViewer, ModalEnableAI, PromptModulesStore, SatisfactionSurvey, SettingsSheetView, StylePreferencesManager, UserCredits (all DELETE or gutted per §4/§5) |
| `ManifestService.swift` | `ManifestService`, `ManifestResponse`, `ManifestError`, `ServerMediaEntry`, `TokenResponse` | nearly everything backend-facing; `ManifestResponse` is also named in CameraOrchestrator (dies with its job path, §4) |
| `MediaManifestManager.swift` | `MediaManifestManager`, `MediaManifestEntry` | AuthScreens, CameraOrchestrator, ContentView, GalleryView, MediaViewer, SettingsSheetView |
| `GallerySync.swift` | `GallerySync` | CameraOrchestrator only (pass-through wrappers in §4) |
| `NotificationService.swift` | `NotificationService` | AppDelegate (APNs), CameraOrchestrator, ContentView (heartbeat/badge) |

### Credits, subscription, BYOK, demo

| File | Types | Referenced by |
|---|---|---|
| `UserCredits.swift` | `UserCreditsService`, `UserCredits`, `CreditsCounterStrip`, `ExpandedCreditsStrip`, `UnlimitedPlanView`, `PanelHeightPreferenceKey` | CameraPreview (credits strip UI - strip per §5), CreditScrollAnimator, Glass.swift (`CreditsCounterStrip` in a preview/helper - verify at surgery), SettingsSheetView, UnlimitedDetailView, AuthScreens |
| `CreditsState.swift` | `CreditsState` | AuthScreens, CameraOrchestrator, CameraPreview |
| `CreditsCarousel3D.swift` | `Carousel3D`, `CarouselARView` | nothing outside itself |
| `CreditsCoverFlow.swift` | `CoverFlowCarousel3D`, `CoverFlowARView` | UserCredits only |
| `CreditScrollAnimator.swift` | `CreditScrollAnimator` | CameraPreview, UserCredits |
| `BYOKService.swift` | `BYOKService`, `BYOKStatusResponse`, `BYOKError`, … | AuthScreens, CameraOrchestrator, SettingsSheetView, UnlimitedSettingsView, UserCredits |
| `BYOKState.swift` | `BYOKState` | nothing - already unreferenced (the orchestrator's `byokState` is an `UnlimitedState`, not this type) |
| `APIKeySetupGuideView.swift` | `APIKeySetupGuideView`, `APIKeyGuideContent` | UnlimitedSettingsView only |
| `UnlimitedState.swift` | `UnlimitedState` | AuthScreens, CameraOrchestrator (`byokState`), CameraPreview, DemoState, SettingsSheetView, UnlimitedDetailView, UnlimitedSettingsView, UserCredits |
| `UnlimitedSettingsView.swift` | `UnlimitedSettingsView` | SettingsSheetView only |
| `UnlimitedDetailView.swift` | `UnlimitedDetailView`, `DetailSafariView` | SettingsSheetView, UserCredits |
| `DemoState.swift` | `DemoState` | AuthScreens, CameraOrchestrator, MediaViewer, SettingsSheetView, UserCredits. **Also defines `Notification.Name.showAuthPrompt`** - the name dies with the file; its poster (CameraOrchestrator) and observer (RootView) both die too. |
| `SatisfactionSurvey.swift` | `SatisfactionSurvey` | CameraOrchestrator, ContentView, SettingsSheetView. Judgment call: it is server-driven survey plumbing (posts via TicketService/ManifestService), so it goes with the backend; survivors drop the references. |

### Prompt-module styles (the AI style system)

| File | Types | Referenced by |
|---|---|---|
| `PromptModulesStore.swift` | *extension only* - `PromptModulesStore` class + `PromptModulesConfig`/`StyleModule` are **defined in CameraFooterView.swift** (line 74 ff.); this file adds the CDN fetch (`fetchRemoteConfig`, `TicketService.shared.serverBase` URLs) | n/a - delete the file; the class definition inside CameraFooterView is excised per §5 |
| `PromptModulesDebugView.swift` | `PromptModulesDebugView` | nothing |
| `StylePreferencesManager.swift` | `StylePreferencesManager`, `StylePreferencesResponse` | AuthScreens, CameraFooterView, PromptModulesStore, StylePickerMenu |
| `StyleEditMode.swift` | `EditModeTileOverlay`, `ReorderDragGesture`, `StyleTagBadge`, `WiggleModifier`, `GesturePassthroughView` | StylePickerMenu only |
| `StylePickerMenu.swift` | `StyleMenuOverlay` | CameraPreview (line ~961 overlay), MediaPreview - strip from CameraPreview per §5 |
| `Components/StyleCarousel.swift` | `StyleCarousel` | CameraFooterView only (replaced by the loaded-film picker, see PHASE3-NOTES) |
| `Components/StylePickerCarousel.swift` | `StylePickerCarousel` | MediaPreview only |
| `prompt_modules.json` | - | bundled fallback config for `PromptModulesStore.load()` |

### Job gallery / viewer (superseded by the film roll)

| File | Types | Referenced by |
|---|---|---|
| `GalleryView.swift` | `GalleryView`, `GalleryItem`, `GalleryFilter`, `GallerySource`, `GalleryItemKind`, `GalleryMediaType`, cells | CameraOrchestrator, ContentView, MediaViewer, CameraFooterView (`GallerySource`). **The model types (`GalleryItem` etc.) die with their consumers** - the orchestrator's gallery surface (§4) and ContentView's gallery stack are removed in the same surgery, so no extraction is needed; do not delete this file before that surgery lands. |
| `MediaViewer.swift` | `MediaViewer` (3,331 lines) | ContentView only |
| `MediaViewerImageSupport.swift` | `ProcessingState`, `BottomFadeScrim`, `PerspectiveWarp` | MediaViewer only (`LoopingPlayerView` is *not* here - see KEEP-BUT-BYPASS) |

### Remote loaders (no remote content remains)

| File | Types | Referenced by |
|---|---|---|
| `RemoteImageLoader.swift` | `RemoteImageLoader` | CameraOrchestrator (remote finals - dies §4), OnboardingView, Components/RemoteAsyncImage |
| `CacheRevalidator.swift` | `CacheRevalidator`, `RevalidationResult` | RemoteImageLoader, RemoteUSDZLoader only |
| `RemoteUSDZLoader.swift` | `RemoteUSDZLoader` | CameraOrchestrator, CreditsCarousel3D, CreditsCoverFlow, UserCredits |

### Template / delegate residue

| File | Why it can go |
|---|---|
| `Item.swift` | SwiftData template model. Grep-verified: **no `@Query`, no `modelContext`, no `Item(` construction anywhere**. Its only consumer is the `ModelContainer` inside `InstagenApp` (§3). |
| `AppDelegate.swift` | Its three jobs all die or move: background-URLSession events → `UploadService` (DELETE), APNs registration/taps → `NotificationService` (DELETE), foreground-notification suppression → APNs. **Extract before deleting:** `application(_:supportedInterfaceOrientationsFor:)` returning `.portrait` - the one load-bearing piece; it moves into the slim delegate in `InstagenFilmApp.swift`. |

## 3. AuthScreens.swift - extraction spec (do this BEFORE deleting it)

`AuthScreens.swift` (2,427 lines) is 95% auth UI, but the app entry lives
inside it. Exactly three things must be salvaged or consciously dropped:

1. **`@main struct InstagenApp` (lines 286-320)** - replaced wholesale by
   `InstagenFilmApp.swift` in this folder. Nothing is copied verbatim; the
   patterns that carry over are `@UIApplicationDelegateAdaptor` (now the
   slim film delegate), `.preferredColorScheme(.dark)`, and constructing
   one `PromptModulesStore` + one `CameraOrchestrator(modulesStore:)`
   (RootView's pattern, lines 323-356, transitional until §4 lands).
2. **`extension Notification.Name` - `cameraSessionReady` only** (the
   "Account Suspension Notification" MARK, ~lines 125-131). This one name
   is load-bearing camera plumbing: CameraEngine's prepare flow posts it
   and CameraPreview observes it to start/stop the session. It is already
   re-declared in `InstagenFilmApp.swift`. `accountSuspended`, in the same
   extension, dies.
3. **Everything else in the file dies, verified:**
   - `sharedModelContainer` / SwiftData `Item` schema - `Item` has no
     other consumer (see `Item.swift` above); the fork drops the
     `ModelContainer` entirely.
   - `AuthState`, `RootView` and its onboarding/AI-consent/auth-sheet
     gating, `AuthUnifiedView`, Apple/Google sign-in networking,
     `LoginResponse`, `KeyboardObserver` (used only inside this file).
   - `extension GlassConfig` presets `.authmenu`, `.authmenusquished`,
     `.authmenuTransition` (lines 24-109) - sole user is
     `Components/AuthInteractiveGlassView.swift` (DELETE).
   - Free functions `deviceId()`, `generateDeviceToken()`,
     `addDeviceHeaders(to:includeDeviceToken:)` (lines ~111-126) - grep
     shows no callers outside this file's own auth networking.

## 4. CameraOrchestrator.swift - the in-file surgery

`CameraOrchestrator.swift` (4,159 lines) is **not** deleted; it is gutted.
The `CameraCoordinating` protocol at the top of the same file shrinks with
it. Buckets below name the actual members.

### Dies - submission & upload
`performPhotoSubmission(_:)`, `performVideoSubmission(_:)`,
`performDemoSubmission(_:)`, `handleUploadResult(photoURL:jobId:statusURL:username:)`,
`handleVideoUploadResult(videoURL:jobId:statusURL:username:)`,
`ensureActiveUserLoaded()`, `submitPendingPhoto()`, `submitPendingVideo()`
(both exist only to submit - the preview seam itself is disabled per
PHASE3-NOTES), `saveImageToDocuments(image:fileName:)`,
`saveDataToDocuments(data:fileName:)` (job originals on disk),
`publicGalleryBase(username:jobId:)`, `predictNextGeneratedURL(username:jobId:)`,
`applyPredictedEdit(jobId:sourceURL:sourceImage:)`.

### Dies - job polling & manifest sync
`manifestJobs` (`@Published`), `manifestCancellable`, the entire manifest
observer block in `init` (status mirroring, terminal-transition credits
refresh, `rebuildGalleryOnceFromManifestAsync` triggers, incremental
upserts), the cold-start `fetchUserCredits()` + `resumePollingForInFlightJobs()`
calls in `init`, `startPolling(jobId:statusURL:)`,
`maybeStartPollingIfNeeded(for:)`, `resumePollingForInFlightJobs()`,
`isPolling(jobId:)` / `markPolling(jobId:)` / `unmarkPolling(jobId:)`,
`statusURL(for:)`, `isTerminalStatus(_:)`, `isInProgressStatus(_:)`,
`pollingQueue`, `activePollingJobIds`, `lastSeenByJobId`,
`sessionJobIds`, `handledBackgroundCompletionIds`,
`handleJobUpdate(jobId:json:)`, `handleBackgroundCompletion(entry:)`,
`fetchGeneratedURLsFromManifestAPI(jobId:)` (contains the file's only
`KeychainHelper` use, line 2307), `refreshJobIfNeeded(_:forceDisplayBestRemote:allowSaving:isNewCompletion:)`,
`refreshVideoJob(_:prev:)`, `finalizeGalleryStatus(jobId:status:)`,
`upsertFinalGalleryItems(jobId:entry:urls:)`,
`fetchRemoteFinalsForTerminalJobs(entries:)`,
`rebuildGalleryOnceFromManifestAsync()`,
`downloadImage(from:bypassCache:completion:)` (remote finals),
`videoThumbnail(pathOrURL:)` / `generateVideoThumbnailAsync(...)` /
`isVideoEntry(_:)` (manifest-entry plumbing),
`markProvisionalStatus(for:status:)`.

### Dies - credits, BYOK, tickets, demo
Properties: `availableCredits`, `isRefreshingCredits`, `creditsState`,
`userCreditsService` (+ its `onHUDMessage` wiring in `init`), `byokState`,
`showBYOKAlert`, `showBYOKErrorAlert`, `byokErrorMessage`, `byokErrorCode`,
`satisfactionSurvey`.
Methods: `setCredits(_:)`, `setInitialCreditsIfNeeded(_:)`,
`setCreditsFromPurchase(_:)`, `resetCreditsForSignOut()`,
`redactCreditForJobStart()`, `redactCredits(_:)`, `updateHasCredits(_:)`,
`fetchUserCredits()`, `syncDemoCreditsFromServer()`,
`syncCreditsFromDemoState()`, `refreshCreditsForCurrentState()`,
`canProceedWithJob(jobType:)`, `onCreditsButtonTapped()`,
`clearGalleryOnSignOut()`, and every `TicketService.shared` /
`DemoState.shared` read (incl. the `isDemoShot` check in
`handleProcessedPhoto`).

### Dies - prompt modules & redo/edit jobs
Properties: `modulesStore` (+ the `init(modulesStore:)` parameter and
`modulesCancellable` sync), `currentPromptModule`, `livePromptModule`,
`customPromptText`, `showPromptModuleOnShutter`, `pendingRedoPreviewImage`,
`pendingRedoSourceURL`, `pendingRedoJobType`, `pendingRedoPromptModule`,
`isSubmittingEdit`.
Methods: `effectivePromptModule(base:)`, `refreshCurrentPromptModule()`,
`cancelRedoPreview()`, `submitRedo(jobId:)`, `handleRedoResult(...)`,
`submitRedoFromPreview(sourceURL:promptModule:jobType:thumbnail:)`,
`submitEdit(jobId:prompt:image:sourceURL:editOriginal:)`,
`submitFromCameraRoll(image:promptModule:)`,
`restylePhotoFromRecents(image:)`.

### Dies - GallerySync pass-throughs & job gallery construction
`gallerySync` property (+ `init` parameter) and its wrappers:
`hasSavedFinal(_:)`, `markSavedFinal(_:)`, `setFinalLocalId(_:for:)`,
`jobIdForLocalIdentifier(_:)`, `cachedFinalPath(for:)`,
`cacheFinal(jobId:localPath:)`, `finalsCacheDirectory()`;
`saveFinalToPhotos(jobId:image:)` and its sole helper
`saveImageToPhotosReturningLocalId(image:completion:)` (callers are the
job-refresh path only, lines 2559/2625/2670);
`upsertGalleryItems(for:preferredImage:)`,
`upsertVideoGalleryItems(for:preferredImage:)`,
`insertGalleryItem(_:atManifestIndexFor:)`, `finalVersion(for:)`,
`bestFinalIndex(for:)`, `itemsForDisplay(filter:)` (its consumers are the
deleted gallery stack).

### Survives - capture coordination, session, preview seam
Properties: `cameraEngine`, `engineCancellable`, `lastPhoto`,
`lastDepthData`, `hudMessage`, `showCameraDeniedAlert`,
`isCaptureCooldownActive` (+ `captureCooldownUntil`),
`pendingPreviewPhoto`, `pendingPreviewVideoURL` (the seam stays
dormant - PHASE3-NOTES), `imageManager` (PHCachingImageManager),
`galleryImages` / `recentsItems` **only** as far as the Photos-recents
helpers below need them during transition.
Methods: the `init` engine-callback wiring (`cameraEngine.onHUDMessage`,
`onCameraAccessDenied`, `onLastPhoto`, `onCapture` → `handleProcessedPhoto`,
`onVideoRecordingFinished` → `handleCapturedVideo`),
`prepare()`, `prewarm()`, `onAppear()`, `onDisappear()`, `startSession()`,
`stopSession()`, `startObservingVolumeButtons()`,
`stopObservingVolumeButtons()`, `startCaptureCooldown()`,
`capturePhoto()`, `startVideoRecording()`, `stopVideoRecording()`,
`handleCapturedVideo(_:)` (intake half only - its submission call dies),
`handleProcessedPhoto(_:)` (**rewritten**: park/submit fork replaced by the
roll enqueue - PHASE3-NOTES), `cancelPendingPreview()` (transitional;
deletable with the cover), `toggleFlashMode()`, `setFlashMode(_:)`,
`switchCamera()`, `switchCamera(to:)`, `cycleLens()`, `setZoomLevel(_:)`,
`saveToPhotos(image:)`, `saveVideoToPhotos(videoURL:)`,
`ensurePhotosAccessAndLoadRecentsIfNeeded()`, `loadRecents()`,
`insertProvisionalRecent(image:date:)`, `insertProvisionalVideo(at:)`
(transitional library plumbing), `postHUD(_:duration:)`,
`errorDescription(_:)`, `updateLastPhotoFromCurrentData()`,
`seedPreviewDataIfNeeded()`, and the `UIImage` helpers at the file's end
(`normalizedOrientation()`, `resized(to:)`).

`CameraCoordinating` protocol: delete the members that name dying methods
(`submitEdit`, `submitFromCameraRoll`, `submitRedo`,
`setCreditsFromPurchase`, `clearGalleryOnSignOut`,
`resetCreditsForSignOut`, `syncCreditsFromDemoState`,
`refreshCreditsForCurrentState`, `onCreditsButtonTapped`,
`resumePollingForInFlightJobs`); the rest is the surviving surface above.

## 5. KEEP-BUT-BYPASS, and survivors that need reference-stripping

### KEEP-BUT-BYPASS
| File | Why it stays for now | Unblocks deletion |
|---|---|---|
| `MediaPreview.swift` | The `pendingPreviewPhoto` cover is disabled by never parking (PHASE3-NOTES), so this view never presents - but it is still referenced by CameraPreview's `fullScreenCover` block and depends on `PromptModulesStore`, `StylePickerCarousel`, `StyleMenuOverlay`, `ThumbnailLoader`, `LoopingPlayerView`. | Remove the cover block in CameraPreview, then delete MediaPreview + StylePickerMenu + StylePickerCarousel together. |
| `MediaViewerVideoSupport.swift` | Defines `LoopingPlayerView`, used by the bypassed MediaPreview (and the deleted MediaViewer). | Delete together with MediaPreview. |
| `SettingsSheetView.swift` | Presented from CameraPreview and hosts the surviving camera settings; but it also hosts the Unlimited section and references `AuthState`, `UserCreditsService`, `BYOKService`, `UnlimitedSettingsView`, `UnlimitedDetailView`, `DemoState`, `MediaManifestManager`, `SatisfactionSurvey`, and its presenter passes an `onLogout` closure that calls `auth.signOut()` / `camera.resetCreditsForSignOut()` / `camera.clearGalleryOnSignOut()`. | Gut, don't delete: remove the account/unlimited/BYOK sections and the logout path; keep the camera-settings sections. |
| `ThumbnailLoader.swift` | `ThumbnailLoader` / `ThumbnailSource` are used by the orchestrator's Photos-recents path and ContentView, which survive transitionally, as well as by deleted/bypassed views. | Revisit once the roll replaces recents as the library. |
| `Components/RemoteAsyncImage.swift` | Used by surviving `Components/ShutterButton.swift` as well as deleted auth views and the bypassed MediaPreview. Backed by `RemoteImageLoader` (DELETE). | Check ShutterButton's one use at surgery time: if it loads a remote icon, swap to a local asset, then delete both files. |

### Survivors that reference deleted types (strip during surgery)
- **CameraPreview.swift** - `@EnvironmentObject AuthState` (line 332);
  `ModalEnableAI` overlay + `PermissionAIEditing` cover; the BYOK alerts
  (`camera.showBYOKAlert`, `camera.showBYOKErrorAlert`, …); the credits
  strip (`UserCredits`, `CreditsCounterStrip`, `PanelHeightPreferenceKey`,
  `CreditScrollAnimator`, `CreditsState`); `StyleMenuOverlay` presentation
  (line ~961); the SettingsSheetView `onLogout` closure; the MediaPreview
  `fullScreenCover` (bypassed - PHASE3-NOTES).
- **CameraFooterView.swift** - lines 1-~290 define the style system itself
  (`PromptModulesStore` class at line 74, `PromptModulesConfig`,
  `StyleModule`, `StyleModuleTag`, `ModulesV2Response`): excise that whole
  block; plus `@EnvironmentObject AuthState` (line 292), `StyleCarousel`,
  `StylePreferencesManager` / `StylePreferencesResponse` references.
  The footer view itself (shutter, lens, zoom) survives.
- **ContentView.swift** - `@EnvironmentObject AuthState` (line 30) and the
  scene-phase heartbeat gating on `auth.isAuthenticated`;
  `@ObservedObject MediaManifestManager.shared`, `SatisfactionSurvey.shared`,
  `NotificationService.shared`; `modulesStore.fetchRemoteConfig()` in
  `onAppear`; the GalleryView/MediaViewer stack (replaced by the film roll
  presentation - PHASE3-NOTES).
- **CameraEngine.swift** - no code references; only comments mention
  RootView (lines 105-106). Comment cleanup only.

## 6. Docs that retire with the code (AGENTS.md rule)

Per `Instagen/AGENTS.md`, deleting developer docs requires updating the
AGENTS.md table of contents **and** the Document Map in
`docs/DEVELOPER_MANUAL.md` in the same pass. Docs describing only deleted
systems: `docs/authentication.md`, `docs/prompt-modules.md`,
`docs/ui/auth.md`, `docs/ui/gallery.md`, `docs/ui/media-viewer.md`,
`docs/services/api-calls.md`, `docs/services/credits.md`,
`docs/services/media-manifest.md`, `docs/services/ticket-service.md`,
`docs/services/upload-service.md`, `docs/workflows/capture-upload.md`,
`docs/workflows/editing.md`, `docs/workflows/job-lifecycle.md`,
`docs/workflows/redo-workflow.md`, `docs/VMPS_Manual.md`,
`docs/VMPS_MANUAL_AUTH.md`, `docs/BYOK_SYSTEM.md`,
`docs/SERVER_MIGRATION_SUMMARY.md`,
`docs/reference/sign-in-with-apple-server-plan.md`,
`docs/reference/sign-in-with-apple-single-endpoint.md`,
`docs/legacy/sign-in-with-apple-single-endpoint_old.md`,
`PROMPT_MODULES_LOADING.md` (root and `docs/` copies),
`sample_job_20260109031647.json` (root and `docs/` copies).
These are documentation files, not counted in the 47 above.
