# Camera Surface

**Breadcrumbs:** [Docs Home](../TABLE_OF_CONTENTS.md) ▸ UI ▸ Camera Surface

The camera experience is composed by `CameraScreen` (defined in `CameraPreview.swift`) and `CameraFooterView` (defined in `CameraFooterView.swift`). It is the primary entry point for capture, style selection, and quick access to settings.

## Layout Overview
- **Preview Layer** – `CameraPreview` wraps `AVCaptureVideoPreviewLayer`.
- **Header / Chrome** – glass header + matte overlay for the cutout, animated via `AnimationTokens.cameraChromeSpring`.
- **Footer** – shutter button, film stock carousel, lens selector, and roll entry point.
- **Film Stock Menu** – `FilmStockMenuOverlay` displays the two-column grid of film stocks, expanded from the carousel (tap, long-press, or swipe up on the carousel).

## UI Elements (User-Facing Labels)
- **Flash Toggle** – uses `bolt.*` SF Symbols; label derived from `CameraEngine.flashLabel`.
- **Settings Button** – opens `SettingsSheetView`.
- **Lens Selector** – button to cycle between available rear-facing camera lenses (e.g., 0.5x, 1x, 2x, 5x).
- **Shutter Button** – tap to capture photo, long-press to start video recording.
- **Film Stock Carousel** – `FilmStockCarousel` (ported from the local original Instagen `PromptModuleCarouselView` in the local `CameraFooterView.swift`; an earlier port from the GitHub `StyleCarousel` was replaced Dec 17, 2026): an infinite-scroll `ScrollView` of stock labels behind a centered system `GlassContainer` pill. The ScrollView centers the selected label (`scrollTo(anchor: .center)`; item centers are measured via a preference key and used only to find the nearest label), so the highlighted label sits in the center of the pill; while the picker is expanded the pill's own text hides, the centered label shows through the glass, and a crisp copy of the labels is rendered on top of the glass (feathered by a narrower blurred capsule mask, positioned from the measured item centers) so the centered label stays legible instead of smearing through the refraction. Dragging expands the track to full width while the footer's roll and swap buttons slide away; when the carousel comes to rest it snaps to the nearest label, dwells briefly (0.35s after rest, rescheduled while it moves), then contracts back to the compact capsule. Dragging cycles the selection live (the print preview follows); tap, long-press, or swipe up on the carousel opens the stock grid; while the grid is open the pill reads CLOSE and tapping it closes the grid.

## Gestures
- **Drag Left / Right on the carousel** – cycles film stocks; the selection snaps to the label nearest the center pill.
- **Tap / Long-Press / Swipe Up on the carousel** – opens the two-column film stock grid (`FilmStockMenuOverlay`); choosing a stock loads it and closes the grid.
- **Swipe Up on preview** – opens the film roll.
- **Tap to Focus** – triggers auto-focus + exposure on the tapped point and shows a yellow focus square.

## Camera Lens Selection
The app discovers and exposes all available rear-facing camera lenses automatically. On iPhone 16 Pro/Pro Max, this typically includes:
- **0.5x** – Ultra Wide camera
- **1x** – Main/Wide camera (depth-capable on DualWide devices)
- **2x** – Dual camera (on devices with .builtInDualCamera)
- **5x** – Telephoto camera

**Depth Data**: When available, depth data is automatically captured with photos. The system prefers depth-capable lenses (like DualWide for 1x) over standard lenses when both provide the same focal length. This ensures the best quality data for post-processing while still allowing access to all lenses.

**Deduplication**: If a device has both `.builtInDualWideCamera` (1x with depth) and `.builtInWideAngleCamera` (1x without depth), only the DualWide camera is exposed to avoid duplicate "1x" entries in the UI.

**Discovery**: The `CameraEngine` uses `AVCaptureDevice.DiscoverySession` with all standard device types:
- `.builtInUltraWideCamera`
- `.builtInWideAngleCamera`
- `.builtInDualWideCamera` (preferred for 1x)
- `.builtInDualCamera`
- `.builtInTelephotoCamera`
- `.builtInTrueDepthCamera` (front-facing only)

See `CameraEngine.prepareAvailableCameras()` for the full lens discovery and sorting logic.

## Recording State
- Long-press on shutter triggers video recording; progress is shown as a red progress ring in `CameraFooterView` (10 second limit).
- During recording, photo capture is disabled; `camera.isRecordingVideo` drives UI state.

## HUD Messaging
Transient messages (e.g., “No credits remaining”) appear centered above the shutter via `ContentView.hudOverlay`.

See also: [Capture → Upload Workflow](../workflows/capture-upload.md), [Prompt Modules](../prompt-modules.md).
