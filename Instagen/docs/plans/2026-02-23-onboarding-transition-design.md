# Welcome → Tutorial Transition Animation Design

## Overview

Rebuild the onboarding transition from the welcome screen to tutorial screen 1. On touch-up of the interactive glass, the glass expands to fill the screen while its background switches to show the colored WallpaperGrid (decelerating + fading) and a matched tile animating to the tutorial hero position. The grid behind the glass also decelerates and fades. Once the glass covers the screen, it's removed and the tutorial screen is revealed.

## Animation Timeline

```
TOUCH-UP (T=0)
│
├── computeCenteredTileIndex() → matchedItem, matchSourcePosition
├── decelerationStartDate = Date()
├── Glass: freeze drag, hold expanded 350×350, switch bg to colored grid + tile
├── Text + CTA: fade out (0.2s easeOut)
│
├── T=0 → T=0.5s ──── GRID DECELERATION
│   Both WallpaperGrid (behind glass) and transition grid (inside glass)
│   decelerate in sync via shared startDate + decelerationStartDate
│
├── T=0.3s → T=0.5s ── GRID FADE
│   Both grids fade to 0% opacity (0.2s easeOut)
│
├── T=0 → T=0.8s ──── GLASS EXPANSION
│   Size:   350×350 → screenSize × 1.3  (spring 0.8s, damping 0.85)
│   Pos:    current → screen center
│   Radius: 350 → 0
│   Shader: rim/specular/distortion fade toward 0
│   B&W desaturation removed instantly
│
├── T=0 → T=0.7s ──── TILE MATCH-MOVE (inside glass)
│   Matched tile: grid position → tutorial hero frame
│   Size: 150×225 → full-width hero frame
│   Spring animation (response 0.7, damping 0.85)
│
├── T=0.7s ──── MOUNT TUTORIAL
│   phase = .tutorial, contentOpacity = 0
│
├── T=0.85s ──── HANDOFF
│   welcomeGlassRemoved = true
│   contentOpacity → 1 (0.2s easeIn)
│   showTutorialText → true (0.3s easeOut)
│
└── T=1.1s ──── DONE
```

## Architecture

### GlassTransitionConfig (new struct)

```swift
struct GlassTransitionConfig {
    let generatedItems: [RemoteMediaItem]
    let gridStartDate: Date
    let decelerationStartDate: Date?
    let matchedItem: RemoteMediaItem?
    let matchSourcePosition: CGPoint
    let heroFrame: CGRect
    let gridOpacity: Double
}
```

### AuthInteractiveGlassView Changes

- Remove exitPhase system (exitPhase, capturedExitOffset as exit-only concepts)
- Add `isTransitioningToTutorial: Bool` and `transitionConfig: GlassTransitionConfig?`
- On transition trigger:
  - Hold expanded size, capture offset to screen center
  - Animate size → rootSize × 1.3, cornerRadius → 0, position → center (spring 0.8s)
  - Switch background from GlassLensGrid to composite transition view
  - Remove desaturation, fade shader effects
  - Disable hit testing
- Transition background built internally from transitionConfig:
  - InfiniteMediaGrid (generated items, synced startDate, decelerating, fading)
  - Matched tile overlay animating to hero position

### InfiniteMediaGrid Changes

- Add `externalStartDate: Date?` parameter for sync
- Change deceleration duration: 0.8s → 0.5s

### OnboardingView Changes

- Remove matchMoveOverlay (tile animates inside glass now)
- Remove isWelcomeGlassExiting (replaced by isTransitioningToTutorial)
- Simplified advanceToTutorial() with cleaner timeline
- Build GlassTransitionConfig and pass to glass
- Animate welcomeOpacity (grid) and gridTransitionOpacity separately

### Z-Index (simplified)

```
zIndex 0: Color.black
zIndex 1: Welcome screen / Tutorial screen
zIndex 4: Glass (expands, then removed)
```

## Key Technical Decisions

1. **Size animation, not scaleEffect**: Glass `size` parameter animated directly so the aperture grows wider (reveals more content). scaleEffect would zoom in instead.
2. **Synced grids via shared startDate**: The transition grid inside the glass uses the same startDate as the background WallpaperGrid, ensuring pixel-perfect scroll sync.
3. **Shader fade**: As glass grows past screen edges, rim/bevel naturally go off-screen. Additionally fade shader params for polish.
4. **Glass stays alive until handoff**: Glass removed at T=0.85s after tutorial content is ready, preventing interaction blocking.

## Files Modified

- `OnboardingView.swift`
- `Components/AuthInteractiveGlassView.swift`
- `Components/AuthMediaGrid.swift`
