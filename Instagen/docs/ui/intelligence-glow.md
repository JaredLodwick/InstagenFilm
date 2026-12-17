# IntelligenceGlow Component

A snake-style animated glow effect that runs around the perimeter of shapes, used to indicate processing status in the app.

## Overview

The `IntelligenceGlowView` creates a chromatic aberration-inspired glow animation that travels clockwise around any shape's perimeter. It's designed to indicate that a job is being processed (queued, running, streaming, etc.).

## Visual Design

The glow mimics light refracting through glass with colors transitioning along the path:

```
[Tail] ─────────────────────────────────────────────► [Head]
 Fade → Maroon → Red → Orange → Yellow → WHITE → Cyan → Blue
```

- **Tail**: Fades from transparent to maroon
- **Trail**: Warm colors (red → orange → yellow) 
- **Bright dot**: Pure white at ~80% position (the "front")
- **Leading edge**: Cool colors (cyan → blue) that fade out

## Usage

### Inside Stroke (for clipped images)
Used on gallery thumbnails and MediaViewer images where the content is clipped:

```swift
RoundedRectangle(cornerRadius: 8)
    .intelligenceStroke(isInside: true)
```

### Outside Stroke (for buttons)
Used on the openGallery button where the glow should extend beyond bounds:

```swift
Circle()
    .intelligenceStroke(isInside: false)
```

### Parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `strokeWidth` | 5pt | Core stroke thickness |
| `blurRadius` | 5pt | Glow blur amount |
| `isInside` | true | If true, stroke stays inside bounds; if false, extends outside |

## Implementation Details

### Animation Approach
- Uses `TimelineView` at 30fps for continuous animation
- Draws 40 small path segments, each with interpolated color
- Segment length is 60% of perimeter visible at once
- One complete loop takes 3 seconds

### Memory Optimization
- Reduced from 60fps to 30fps
- 40 color steps (vs 80) for smooth gradient with lower overhead
- Uses `compositingGroup()` for efficient rendering
- Respects `reduceMotion` accessibility setting
- Pauses when app is backgrounded (`scenePhase`)

### Inside vs Outside Stroke
- **Inside**: Path is inset by half stroke width so stroke edge aligns with shape edge
- **Outside**: Canvas is expanded with padding, shape drawn centered, allowing stroke to extend beyond original bounds

## Files

- **Component**: `Instagen/Components/Inteligenceglow.swift`
- **Usage**: 
  - `GalleryView.swift` - thumbnails
  - `MediaViewer.swift` - full images
  - `CameraFooterView.swift` - openGallery button

## Debug Toggle

A temporary debug toggle exists in Settings → "Fake processing glow" that forces the glow to show on all items for testing. Search for `TODO: DELETE WHEN DONE` to find and remove these when finished.
