# App Lifecycle & Entry Points

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ App Lifecycle

## Boot Sequence
1. **`InstagenApp`** (in `AuthScreens.swift`) initializes SwiftData model container and environment objects (`AuthState`, `CreditsState`).
2. **Audio preloading** runs in `InstagenApp` `.task` (`AudioClickPlayer.shared.prepare()`).
3. **`RootView`** decides between `AuthUnifiedView` (unauthenticated) and `ContentView` (authenticated).
4. **`AuthState.restore()`** reads `UserDefaults.auth.isAuthenticated` on launch.

## Background Uploads
- **AppDelegate** forwards `handleEventsForBackgroundURLSession` to `UploadService` so uploads can complete while the app is suspended.
- `UploadService` uses a long-lived `URLSessionConfiguration.background` with identifier `bundleId.upload.background.v4`.

## Scene Phase Handling
`ContentView` watches `scenePhase` and calls `camera.resumePollingForInFlightJobs()` when returning to `.active` to avoid stale status.

## Preview Mode
`CameraOrchestrator` short-circuits hardware/network work when `XCODE_RUNNING_FOR_PREVIEWS` is set, seeding lightweight preview data.

See also: [Capture → Upload Workflow](workflows/capture-upload.md), [Job Polling](workflows/job-lifecycle.md), [Logging](logging.md).
