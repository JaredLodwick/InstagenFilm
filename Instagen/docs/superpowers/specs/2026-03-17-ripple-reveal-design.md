# Ripple Reveal Animation Design

## Overview

Replace the current opacity-crossfade tap-to-reveal animation in `MediaViewer` with a Metal shader-driven circular ripple effect. When the user long-presses on a generated image, a physical ripple radiates outward from the touch point, revealing the original image underneath with displacement, spectral dispersion, and HDR glow at the wavefront. On release, a second outward ripple restores the generated image. Dragging while held produces cosmetic ripples without changing the reveal state.

## Goals

- Physical, liquid-like ripple radiating from the finger's position
- Spectral dispersion (prismatic rainbow) at the wavefront edge
- Displacement/refraction creating visual "bending" at the boundary
- HDR brightness boost at the wavefront peak for glowing edge on OLED
- Soft "wake" behind the wavefront that settles
- Cosmetic drag ripples when finger moves while held down
- Symmetric behavior: touch-down reveals, release restores (both outward ripples from finger)
- No interference with page swiping (preserved 0.15s minimum press duration)

## Architecture

### Approach: `.layerEffect` on the Generated Image Layer

The existing ZStack has the original image behind the generated image. Instead of toggling opacity, a `.layerEffect` Metal shader is applied to the generated image (top layer) that:

1. **Inside the ripple circle** — sets alpha to 0, revealing the original image behind naturally through the ZStack compositing
2. **At the wavefront ring** — displaces and refracts the generated image pixels with spectral dispersion and HDR brightness
3. **Wake zone** — fading sinusoidal distortion behind the wavefront that decays
4. **Outside the ripple** — passes through the generated image normally

This requires **no structural changes** to the ZStack layout.

### Why This Approach

- Single shader pass — performant
- Works with existing ZStack compositing (original behind, generated on top)
- Matches the project's established shader pattern (`.layerEffect` + `ShaderLibrary`)
- No need to capture/snapshot images into textures
- The shader only sees the generated image layer but controls visibility of the original by punching alpha holes

## Metal Shader: `RippleReveal.metal`

### Signature

```metal
[[ stitchable ]] half4 rippleReveal(
    float2 position,
    SwiftUI::Layer layer,
    float2 size,              // view dimensions
    float2 touchPoint,        // finger location in view coordinates
    float  rippleProgress,    // 0.0 → 1.0 animation progress
    float  maxRadius,         // pre-computed max diagonal from touch to farthest corner
    float  restoreStartRadius,// for early release: wavefront radius where restore begins (0 normally)
    float  revealDirection,   // 1.0 = revealing original, -1.0 = restoring generated
    float2 dragRippleOrigin,  // current drag position for cosmetic ripples
    float  dragRippleTime     // time since last drag movement (decays)
)
```

### Logic

1. Calculate distance from pixel to `touchPoint`
2. Compute wavefront radius: `rippleProgress × maxRadius` (pre-computed on CPU as diagonal distance from touch to farthest corner)
3. **Inside wavefront**: alpha = 0 when revealing (direction 1.0), alpha = 1 when restoring (direction -1.0)
4. **Wavefront ring** (~40px wide):
   - Radial displacement: pixels pushed outward along the wavefront direction
   - Spectral dispersion: 7-sample loop across wavelengths, each with different displacement magnitude (red bends most, violet least) creating prismatic rainbow
   - HDR brightness boost at peak for glowing edge
5. **Wake zone** (~80px behind wavefront): fading sinusoidal distortion that decays proportionally with `rippleProgress` (no separate time parameter needed — wake naturally fades as wavefront moves away)
6. **Drag ripples**: when `dragRippleTime > 0` and the reveal is complete (`rippleProgress == 1.0`, `revealDirection == 1.0`), the shader applies small displacement ripples. Since the generated layer is fully transparent at this point, drag ripples are applied to the **original image layer** via a separate lightweight `.distortionEffect` modifier (distortion only, no alpha change). The generated layer's drag ripple logic is a no-op when fully transparent

### Performance

- 7 spectral samples (lighter than `refractiveGlass` at 15)
- Shader only active during ripple animation (~0.7s) and while holding (for drag ripples)
- `TimelineView` active only during `rippleActive || isPressingToRevealOriginal`, paused at idle
- `maxSampleOffset: CGSize(width: 60, height: 60)`

## State Variables

New `@State` properties in `MediaViewerPage`:

| Variable | Type | Purpose |
|----------|------|---------|
| `rippleProgress` | `CGFloat` | 0→1 animation progress |
| `rippleTouchPoint` | `CGPoint` | Touch-down location in view coordinates |
| `rippleMaxRadius` | `CGFloat` | Pre-computed diagonal from touch to farthest corner |
| `rippleRevealing` | `Bool` | true = revealing original, false = restoring |
| `rippleActive` | `Bool` | true while any ripple is animating OR user is holding |
| `isRevealed` | `Bool` | true once reveal ripple completes and user is still holding |
| `dragTouchPoint` | `CGPoint` | Current finger position during drag |
| `dragRippleTime` | `CGFloat` | Set to 1.0 on drag movement, decremented by deltaTime each frame via TimelineView, clamped to 0. Ripple amplitude proportional to this value. Decays over ~0.4s |

### Removed/Replaced

- `shouldRevealOriginal` — replaced by shader-driven reveal
- `baseGeneratedOpacity` — removed (shader controls alpha)
- `originalOpacity` — removed (original layer always full opacity)
- `.animation(.easeInOut(duration: 0.18), value: shouldRevealOriginal)` — removed from all four places

### Preserved

- `isPressingToRevealOriginal` — kept for gating logic (video playback, glow blend)
- `glowPressBlend` — intelligence glow dimming on press stays
- Haptic feedback on press/release

## Animation Sequence

### Touch Down

1. Capture `gesture.location(in: gesture.view)` → `rippleTouchPoint`
2. Convert from overlay coordinates to image-local coordinates
3. Pre-compute `rippleMaxRadius` = max distance from touch to any corner of the image
4. Set `rippleRevealing = true`, `rippleActive = true`
5. `withAnimation(.easeInOut(duration: 0.7)) { rippleProgress = 1.0 }` — SwiftUI interpolates the shader parameter
6. Original image layer stays at opacity 1.0 always
7. On completion: set `isRevealed = true`, play subtle soft haptic

### Finger Drags (While Held, After Reveal Complete)

8. Update `dragTouchPoint` from gesture `.changed` state
9. Reset `dragRippleTime` via `TimelineView` — shader renders cosmetic displacement ripple at position
10. No alpha change — purely visual distortion

### Touch Up — Early Release (Before Reveal Ripple Completes)

11. Cancel the in-flight reveal animation
12. Capture current `rippleProgress` value as `currentRadius`
13. Set `rippleRevealing = false`, `isRevealed = false`
14. Start restore ripple from `currentRadius` → expanding outward to `maxRadius`, restoring generated image alpha behind it
15. On completion: `rippleActive = false`

### Touch Up — Normal Release (After Reveal Complete)

16. Capture last touch location → new `rippleTouchPoint`, recompute `rippleMaxRadius`
17. Set `rippleRevealing = false`, `isRevealed = false`
18. Reset `rippleProgress` to 0, `withAnimation(.easeInOut(duration: 0.7)) { rippleProgress = 1.0 }` (new outward ripple restoring generated)
19. On completion: `rippleActive = false`

### Early Release Detail

To avoid a visual jump when releasing mid-ripple, the shader uses a `restoreStartRadius` parameter. On early release, this is set to the current wavefront radius. The restore ripple only affects pixels between `restoreStartRadius` and the expanding restore wavefront — pixels already inside the reveal circle remain revealed until the restore wavefront passes over them.

## Gesture Modifications (`VerticalDragObserver`)

### New Bindings

- `touchLocation: Binding<CGPoint>?` — receives touch coordinates
- `dragLocation: Binding<CGPoint>?` — receives drag coordinates during hold

### Handler Changes

- `handleLongPress(.began)`: capture `gesture.location(in: gesture.view)` into `touchLocation` binding
- `handleLongPress(.changed)`: update `dragLocation` binding for cosmetic ripples
- `handleLongPress(.ended)`: capture final location into `touchLocation` for release ripple

### Coordinate Conversion

Touch coordinates from the overlay (full screen) must be converted to the image view's local frame. The overlay covers the full screen while the image is inside a ZStack with several transforms applied:

1. Subtract image frame origin (header height offset, centering)
2. Divide by `pageScale` (the image may be scaled down to fit available space)
3. Subtract `zoomOffset` and divide by `zoomScale` (if pinch-zoomed)
4. Account for landscape rotation if applicable (`landscapeRotation`)

Pre-compute a conversion function that inverts these transforms, called once on gesture begin (not per-frame).

### Unchanged

- Pan gesture (drag-to-dismiss)
- Tap gesture (expand/collapse)
- Pinch gesture (zoom)
- Gesture priority / failure requirements
- `minimumPressDuration = 0.15` (pagination guard)

## Integration into `pagedMediaView`

### Current (lines ~1327-1367)

```swift
ZStack {
    // Original image — .opacity(originalOpacity) animated
    // Generated image — .opacity(baseGeneratedOpacity) animated
}
```

### New

```swift
ZStack {
    // Original image — .opacity(1.0) always (when layer exists)
    // Generated image — no opacity modifier, instead:
    //   .visualEffect { content, proxy in
    //       content.layerEffect(
    //           ShaderLibrary.rippleReveal(...),
    //           maxSampleOffset: CGSize(width: 60, height: 60)
    //       )
    //   }
}
```

Both image and video paths (`Image` and `LoopingPlayerView`) receive the same `.layerEffect` modifier on the generated layer.

### Clipping Order

The current code applies `.clipped()` on individual images before opacity. For the shader to sample displaced pixels at edges, the per-image `.clipped()` must be **removed**. The image overflows its frame (due to `.scaledToFill()`) but this is fine — the ZStack's `.clipShape(RoundedRectangle)` clips everything including the shader output. This gives the shader access to overflow pixels for edge displacement while maintaining the rounded corners.

```
// Before: Image → .frame → .clipped() → .opacity()
// After:  Image → .frame → .layerEffect(rippleReveal) → (no clip, no opacity)
// ZStack .clipShape handles final clipping
```

### Video Dual-Playback

During the ripple animation, both the generated and original video players must be playing simultaneously (the generated layer is partially visible, partially alpha-zeroed). Changes to `updateVideoPlaybackForCurrentPage()`:

- When `rippleActive == true` on a video page: ensure both generated and original players are playing
- Original video player is muted (no audio overlap)
- When `rippleActive == false` and not revealed: only generated player plays (current behavior)
- Performance note: two simultaneous AVPlayers is supported on modern iOS devices; the generated video's pixels are still rendered by the GPU even when the shader zeros their alpha

### Accessibility: Reduce Motion

When `@Environment(\.accessibilityReduceMotion)` is true (matching the project's existing SwiftUI convention in `IntelligenceGlow.swift`), fall back to the existing opacity crossfade behavior. The shader is not applied, and the current `.opacity()` + `.animation(.easeInOut(duration: 0.18))` logic is preserved. Gate this with a simple conditional on the modifier chain.

## File Changes

### New File

- `RippleReveal.metal` — ripple reveal shader (~80-120 lines)

### Modified File

- `MediaViewer.swift`:
  - New state variables (6 properties)
  - `VerticalDragObserver`: add `touchLocation` and `dragLocation` bindings
  - `handleLongPress`: capture touch coordinates
  - `pagedMediaView`: replace opacity with shader, wire parameters
  - Remove opacity animation lines
  - Add animation driver for `rippleProgress`

### Untouched

- `GlassShader.metal`, `LiquidMetal.metal`, `BloomPostProcess.metal`
- All component files
- All other gesture handling

## Error Handling

- If shader compilation fails at runtime: fall back to current opacity crossfade
- If touch location unavailable: default to center of image

## Testing Plan

- [ ] Touch and hold on generated image — ripple expands from touch point revealing original
- [ ] Release finger — ripple expands restoring generated image
- [ ] Early release (before ripple completes) — smooth transition without visual jump
- [ ] Touch near corner — ripple reaches far edges correctly (diagonal distance calculation)
- [ ] Touch near center — symmetric expansion
- [ ] Drag while holding (after reveal) — cosmetic ripples on original image without alpha change
- [ ] Quick swipe to paginate — no ripple triggered (0.15s guard works)
- [ ] Video pages — ripple works on video content, both players run during animation
- [ ] Intelligence glow — still dims on press
- [ ] Haptics — still fire on press/release, subtle haptic on reveal completion
- [ ] Performance — smooth 60fps during ripple animation
- [ ] HDR — wavefront glow visible on OLED displays
- [ ] Reduce Motion enabled — falls back to opacity crossfade
- [ ] Landscape rotation — touch coordinates map correctly
- [ ] Zoomed state — touch coordinates account for zoom scale/offset
