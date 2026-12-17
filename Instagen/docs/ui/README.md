# UI Overview

**Breadcrumbs:** [Docs Home](../TABLE_OF_CONTENTS.md) ▸ UI

The UI is split into four primary surfaces: Auth, Camera, Gallery, and Settings. Each surface is a SwiftUI view backed by a corresponding coordinator or service layer.

## Surface Map
- **Auth** – `AuthUnifiedView` and supporting subviews inside `AuthScreens.swift`. (See [Auth Screens](auth.md))
- **Camera** – `CameraScreen` (in `CameraPreview.swift`) + `CameraFooterView` + `StylePickerMenu`. (See [Camera UI](camera.md))
- **Gallery** – `GalleryView` grid + `FullScreenPhotoView` detail viewer (`MediaViewer.swift`). (See [Gallery UI](gallery.md))
- **Settings** – `SettingsSheetView` presented from the camera. (See [Settings UI](settings.md))

## Shared Visual System
- **Glass / Liquid Glass** – `Glass.swift`, `GlassTypes.swift`, `InteractiveGlass.swift`.
- **Blur / matte effects** – `VariableBlur.swift`.
- **Animation tokens** – `AnimationTokens.swift`.
- **Audio** – `AudioClickPlayer.swift` provides randomized clicks.

See also: [Reusable Components](components.md).
