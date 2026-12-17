# Repository Layout

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ Repository Layout

## Root Structure
```
Instagen/
├── *.swift                         SwiftUI views, view models, and services
├── Assets.xcassets                 App assets and iconography
├── prompt_modules.json             Default prompt modules (bundled seed)
├── GlassShader.metal               Custom glass shader
├── FilmCanister*.usdz              3D assets
├── docs/                           Developer documentation
└── Instagen.xcodeproj              Xcode project
```

## Key Entry Points
- **App Entry**: `AuthScreens.swift` (`InstagenApp`, `RootView`).
- **Main Surface**: `ContentView.swift` (camera + gallery stack).
- **Camera Orchestration**: `CameraOrchestrator.swift`.
- **Networking**: `TicketService.swift`, `UploadService.swift`.
- **Persistence**: `MediaManifestManager.swift`, `PromptModulesStore` (in `CameraFooterView.swift`).

## UI Layout Files (Primary)
- `AuthScreens.swift` – Login, signup, Apple/Google auth UI.
- `CameraPreview.swift` – preview layer, swipes, camera UI shell.
- `CameraFooterView.swift` – shutter, prompt module carousel, footer controls.
- `GalleryView.swift` – grid, badges, status visuals.
- `MediaViewer.swift` – detail viewer, edits, metadata.
- `SettingsSheetView.swift` – settings panel and account actions.

## Supporting Files
- `CameraEngine.swift` – AVCapture session setup, flash, recording.
- `PhotoCaptureProcessor.swift` – capture callbacks.
- `GallerySync.swift` – mapping jobs ↔ saved assets.
- `UserCredits.swift` – credits lookup + purchase stubs.
- `AppLogger.swift` – file logging infrastructure.

See [UI Overview](ui/README.md) for a UI-centric map, and [Services](services/api-calls.md) for network/service details.
