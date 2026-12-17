# Reusable UI Components

**Breadcrumbs:** [Docs Home](../TABLE_OF_CONTENTS.md) ▸ UI ▸ Components

This document names the reusable components referenced throughout the UI. Use these names when describing or modifying UI behavior so the team shares a common vocabulary.

## Glass System
- **`GlassConfig` / `GlassButtonStyle` / `GlassCircleButton`** – shared visual style for glass buttons (see `Glass.swift`).
- **`GlassContainer`** – system glass on iOS 18+, custom fallback on iOS 17.
- **`InteractiveGlass`** – physics-driven glass interactions used in menus.

## Blur & Matte
- **`VariableBlurView` / `VariableBlurUIView`** – gradient blur used for the matte cutout and overlays (`VariableBlur.swift`).

## Animation Tokens
- **`AnimationTokens.cameraChromeSpring`** – spring tuning used for chrome/matte transitions.

## Film Stock Picker
- **`FilmStockCarousel`** – the camera footer's infinite-scroll stock picker (ported from the local original app's `PromptModuleCarouselView`): a `ScrollView` of stock labels behind a centered system `GlassContainer` pill; the ScrollView centers the selected label (`scrollTo(anchor: .center)`), item centers are measured via a preference key to find the nearest label, and the centered stock is bound live to `camera.loadedStockID`. While expanded, a crisp copy of the labels is layered on top of the glass (feather-masked to the pill, positioned from the measured centers) so the centered label reads clearly. Auto-collapse is scheduled 0.35s after the carousel comes to rest and rescheduled while it moves.
- **`FilmStockMenuOverlay`** – the two-column film stock grid (ported from `StyleMenuOverlay`) that grows out of the footer when the carousel is tapped, long-pressed, or swiped up. Tiles are label-only until a stock has an image asset named after its `FilmStockID.rawValue`.

## Audio Feedback
- **`AudioClickPlayer`** – plays randomized click samples for carousel + menu interactions.

## Gallery Styling
- **`GlowRing`** – animated halo used in the gallery when jobs are queued/running.
- **`intelligenceStroke()`** – custom stroke effect for in-progress status rings.

## Tab Bar (Experimental)
- **`TabBarOverlayView`** – experimental glass tab bar overlay; not currently in production flow.

## Debug Tools
- **`DebugBorderModifier`** – ViewModifier that adds a 1px inside stroke when `settings.debugView` is enabled. Uses random colors from a preset debug palette (`#0a1612`, `#8fb3a5`, `#e85d04`, `#8a5a8a`, `#3a7a8c`, `#4a8c5c`). Applied to components via `.debugBorder()` or `.debugBorder(Shape)` extension.

See also: [Camera UI](camera.md), [Gallery UI](gallery.md).
