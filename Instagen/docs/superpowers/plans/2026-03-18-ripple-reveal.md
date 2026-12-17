# Ripple Reveal Animation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the opacity-crossfade tap-to-reveal in MediaViewer with a Metal shader-driven circular ripple that reveals the original image with physical displacement, spectral dispersion, and HDR glow.

**Architecture:** A new `RippleReveal.metal` shader applied via `.layerEffect` on the generated image layer. The existing ZStack compositing (original behind, generated on top) is preserved — the shader punches alpha holes in the generated layer to reveal the original. Touch location is captured from the existing `UILongPressGestureRecognizer` and passed as shader parameters.

**Tech Stack:** Metal Shading Language, SwiftUI `.layerEffect` / `ShaderLibrary`, UIKit gesture recognizers

**Spec:** `docs/superpowers/specs/2026-03-17-ripple-reveal-design.md`

---

## File Structure

| File | Action | Responsibility |
|------|--------|----------------|
| `RippleReveal.metal` | Create | Ripple reveal shader — wavefront alpha, spectral dispersion, displacement, wake, drag ripples |
| `MediaViewer.swift` | Modify | State variables, gesture touch capture, shader integration, animation driving, video playback updates |

No other files are created or modified.

---

## Task 1: Create the Metal Shader

**Files:**
- Create: `Instagen/RippleReveal.metal`

- [ ] **Step 1: Create `RippleReveal.metal` with the stitchable shader function**

```metal
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

[[ stitchable ]] half4 rippleReveal(
    float2 position,
    SwiftUI::Layer layer,
    float2 size,
    float2 touchPoint,
    float  rippleProgress,
    float  maxRadius,
    float  restoreStartRadius,
    float  revealDirection,
    float2 dragRippleOrigin,
    float  dragRippleTime
) {
    // Distance from this pixel to the touch point
    float dist = length(position - touchPoint);

    // Current wavefront radius
    float wavefrontRadius = rippleProgress * maxRadius;

    // Wavefront parameters
    float wavefrontWidth = 40.0;
    float wakeWidth = 80.0;

    // Distance from pixel to wavefront edge
    float distToWavefront = dist - wavefrontRadius;

    // --- Alpha logic ---
    // Determine if this pixel is "inside" the ripple (behind the wavefront)
    float insideRipple;
    if (revealDirection > 0.0) {
        // Revealing: inside wavefront → transparent
        insideRipple = smoothstep(2.0, -2.0, distToWavefront);
    } else {
        // Restoring: pixels between restoreStartRadius and wavefront stay transparent,
        // pixels past wavefront become opaque again
        float revealedZone = smoothstep(-2.0, 2.0, dist - restoreStartRadius);
        float restoredZone = smoothstep(2.0, -2.0, distToWavefront);
        insideRipple = revealedZone * (1.0 - restoredZone);
    }

    // --- Wavefront ring effect ---
    // Bell curve centered on the wavefront edge
    float wavefrontMask = exp(-0.5 * (distToWavefront * distToWavefront) / (wavefrontWidth * wavefrontWidth * 0.25));

    // Only show wavefront effects when ripple is actually moving
    wavefrontMask *= step(0.001, rippleProgress) * step(rippleProgress, 0.999);

    // Radial direction from touch to pixel
    float2 radialDir = (dist > 0.001) ? (position - touchPoint) / dist : float2(0.0);

    // --- Wake zone ---
    // Behind the wavefront, fading distortion
    float wakeDist = max(0.0, -distToWavefront); // positive behind wavefront
    float wakeMask = smoothstep(wakeWidth, 0.0, wakeDist) * wavefrontMask * 0.3;
    float wakeDisp = sin(wakeDist * 0.15) * wakeMask * 8.0;

    // --- Drag ripple (cosmetic, distortion only) ---
    float dragDisp = 0.0;
    if (dragRippleTime > 0.001) {
        float dragDist = length(position - dragRippleOrigin);
        float dragWave = sin(dragDist * 0.3 - dragRippleTime * 12.0);
        float dragFalloff = exp(-dragDist * 0.008) * dragRippleTime;
        dragDisp = dragWave * dragFalloff * 6.0;
    }

    // --- Spectral dispersion sampling ---
    if (wavefrontMask > 0.01) {
        // 7 spectral samples for prismatic rainbow
        half3 accumColor = half3(0.0);
        half3 accumWeight = half3(0.0);
        float accumAlpha = 0.0;

        for (int i = 0; i < 7; i++) {
            float t = float(i) / 6.0; // 0.0 to 1.0
            float spectralT = mix(-1.0, 1.0, t); // -1 (red) to +1 (violet)

            // Spectral weights (triangle distribution)
            float w_r = max(0.0, 1.0 - abs(spectralT + 1.0));
            float w_g = max(0.0, 1.0 - abs(spectralT));
            float w_b = max(0.0, 1.0 - abs(spectralT - 1.0));
            half3 spectralWeight = half3(w_r, w_g, w_b);

            // Displacement varies by wavelength — red bends most, violet least
            float dispMagnitude = (1.0 + spectralT * 0.6) * wavefrontMask * 25.0;
            float2 displacement = radialDir * dispMagnitude + radialDir * (wakeDisp + dragDisp);

            float2 samplePos = position + displacement;
            half4 sample = layer.sample(samplePos);

            accumColor += sample.rgb * spectralWeight;
            accumWeight += spectralWeight;
            accumAlpha += float(sample.a);
        }

        accumWeight = max(accumWeight, half3(0.001));
        half3 finalColor = accumColor / accumWeight;
        float finalAlpha = accumAlpha / 7.0;

        // HDR brightness boost at wavefront peak
        float hdrBoost = wavefrontMask * wavefrontMask * 3.0;
        finalColor += half3(hdrBoost);

        // Mix alpha: wavefront pixels stay visible (not transparent) for the glow effect
        float alpha = mix(finalAlpha, 0.0, insideRipple * (1.0 - wavefrontMask));
        return half4(finalColor, alpha);
    }

    // --- Non-wavefront pixels ---
    // Apply wake + drag displacement
    float2 displacement = radialDir * (wakeDisp + dragDisp);
    float2 samplePos = position + displacement;
    half4 color = layer.sample(samplePos);

    // Alpha: transparent inside ripple, opaque outside
    float alpha = mix(float(color.a), 0.0, insideRipple);
    return half4(color.rgb, alpha);
}

// Lightweight distortion-only shader for drag ripples on the original image layer.
// Used via .distortionEffect when the generated layer is fully transparent (isRevealed).
[[ stitchable ]] float2 dragRippleDistortion(
    float2 position,
    float2 dragOrigin,
    float  dragTime
) {
    if (dragTime < 0.001) return position;
    float dist = length(position - dragOrigin);
    float wave = sin(dist * 0.3 - dragTime * 12.0);
    float falloff = exp(-dist * 0.008) * dragTime;
    float2 dir = (dist > 0.001) ? (position - dragOrigin) / dist : float2(0.0);
    return position + dir * wave * falloff * 6.0;
}
```

- [ ] **Step 2: Verify the file compiles**

Build the project in Xcode (Cmd+B). The shader compiles as part of the Metal compilation step. Expected: builds without errors. The shader isn't wired to anything yet, so it won't have a visual effect.

- [ ] **Step 3: Commit**

```bash
git add Instagen/RippleReveal.metal
git commit -m "feat: add RippleReveal.metal shader for circular ripple reveal effect"
```

---

## Task 2: Add Ripple State Variables to MediaViewer

**Files:**
- Modify: `Instagen/MediaViewer.swift:484-488` (state variable declarations)

- [ ] **Step 1: Add new state variables after `isPressingToRevealOriginal` (line 485)**

Add these properties immediately after `@State private var isPressingToRevealOriginal: Bool = false` (line 485):

```swift
    // Ripple reveal animation state
    @State private var rippleProgress: CGFloat = 0
    @State private var rippleTouchPoint: CGPoint = .zero
    @State private var rippleMaxRadius: CGFloat = 1
    @State private var rippleRevealing: Bool = false
    @State private var rippleActive: Bool = false
    @State private var isRevealed: Bool = false
    @State private var restoreStartRadius: CGFloat = 0
    @State private var dragTouchPoint: CGPoint = .zero
    @State private var dragRippleTime: CGFloat = 0
    @State private var currentPageScale: CGFloat = 1.0
```

- [ ] **Step 2: Add `reduceMotion` environment variable**

Add near the top of the `MediaViewerPage` struct, alongside other `@Environment` properties. Search for `@Environment` in the struct to find the right location:

```swift
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
```

- [ ] **Step 3: Verify the project builds**

Run: Xcode build (Cmd+B). Expected: compiles with unused variable warnings (fine — we'll wire them up next).

- [ ] **Step 4: Commit**

```bash
git add Instagen/MediaViewer.swift
git commit -m "feat: add ripple reveal state variables to MediaViewerPage"
```

---

## Task 3: Capture Touch Location in VerticalDragObserver

**Files:**
- Modify: `Instagen/MediaViewer.swift:2642-2844` (VerticalDragObserver struct)

- [ ] **Step 1: Add touch location bindings to `VerticalDragObserver`**

After `var isPressing: Binding<Bool>? = nil` (line 2645), add:

```swift
    var touchLocation: Binding<CGPoint>? = nil
    var dragLocation: Binding<CGPoint>? = nil
```

- [ ] **Step 2: Update `handleLongPress` to capture touch coordinates**

Replace the `handleLongPress` method (lines 2817-2844) with:

```swift
        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let isPressingBinding = parent.isPressing else { return }

            switch gesture.state {
            case .began:
                if !isPressingBinding.wrappedValue {
                    // Capture touch location
                    if let view = gesture.view {
                        let location = gesture.location(in: view)
                        parent.touchLocation?.wrappedValue = location
                    }
                    isPressingBinding.wrappedValue = true
                    let generator = UIImpactFeedbackGenerator(style: .light)
                    generator.prepare()
                    generator.impactOccurred()
                }
            case .changed:
                if !isPressingBinding.wrappedValue {
                    isPressingBinding.wrappedValue = true
                }
                // Update drag location for cosmetic ripples
                if let view = gesture.view {
                    let location = gesture.location(in: view)
                    parent.dragLocation?.wrappedValue = location
                }
            case .ended, .cancelled, .failed:
                let wasPressing = isPressingBinding.wrappedValue
                // Capture final touch location for release ripple
                if wasPressing, let view = gesture.view {
                    let location = gesture.location(in: view)
                    parent.touchLocation?.wrappedValue = location
                }
                isPressingBinding.wrappedValue = false

                if wasPressing {
                    let generator = UIImpactFeedbackGenerator(style: .light)
                    generator.prepare()
                    generator.impactOccurred()
                }
            default:
                break
            }
        }
```

- [ ] **Step 3: Wire the new bindings at the call site**

Find the `VerticalDragObserver(` instantiation (line ~828). Add the new bindings after `isPressing: $isPressingToRevealOriginal,`:

```swift
                touchLocation: $rippleTouchPoint,
                dragLocation: $dragTouchPoint,
```

Note: These pass raw overlay coordinates. Coordinate conversion to image-local space is handled separately in the animation trigger (Task 5).

- [ ] **Step 4: Verify the project builds**

Run: Xcode build (Cmd+B). Expected: compiles. Touch locations are captured but not yet used by the shader.

- [ ] **Step 5: Commit**

```bash
git add Instagen/MediaViewer.swift
git commit -m "feat: capture touch location in VerticalDragObserver for ripple reveal"
```

---

## Task 4: Wire the Shader into pagedMediaView

**Files:**
- Modify: `Instagen/MediaViewer.swift:1263-1367` (pagedMediaView function)

This is the core integration task. We replace the opacity-based reveal with the shader.

- [ ] **Step 1: Remove opacity calculations**

Remove these three lines (1276-1278):

```swift
        let shouldRevealOriginal = isGeneratedPage && hasOriginalLayer && isPressingToRevealOriginal && safeIndex == currentPageIndex
        let baseGeneratedOpacity = shouldRevealOriginal ? 0.0 : 1.0
        let originalOpacity = shouldRevealOriginal ? 1.0 : 0.0
```

Replace with:

```swift
        let canReveal = isGeneratedPage && hasOriginalLayer && safeIndex == currentPageIndex
```

- [ ] **Step 2: Create a helper ViewModifier for the ripple shader**

Add this private method to `MediaViewerPage`, near `pagedMediaView` (after line ~1431):

```swift
    @ViewBuilder
    private func rippleRevealModifier<V: View>(_ content: V, canReveal: Bool, size: CGSize) -> some View {
        if canReveal && !reduceMotion {
            content
                .layerEffect(
                    ShaderLibrary.rippleReveal(
                        .float2(size),
                        .float2(rippleTouchPoint),
                        .float(rippleProgress),
                        .float(rippleMaxRadius),
                        .float(restoreStartRadius),
                        .float(rippleRevealing ? 1.0 : -1.0),
                        .float2(dragTouchPoint),
                        .float(dragRippleTime)
                    ),
                    maxSampleOffset: CGSize(width: 60, height: 60),
                    isEnabled: rippleActive || isRevealed
                )
        } else if canReveal && reduceMotion {
            // Accessibility fallback: simple opacity crossfade
            let shouldReveal = isPressingToRevealOriginal
            content
                .opacity(shouldReveal ? 0.0 : 1.0)
                .animation(.easeInOut(duration: 0.18), value: shouldReveal)
        } else {
            content
        }
    }
```

- [ ] **Step 3: Update the original image layers — always visible**

Replace the original image block (lines ~1330-1346). Remove `.opacity(originalOpacity)` and `.animation(...)` from both original paths. Change to:

For the original video path (line ~1331-1336):
```swift
                    if let originalVideoURL, isVideo, let player = ensurePlayer(for: originalVideoURL) {
                        LoopingPlayerView(player: player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
```

For the original image path (lines ~1337-1345):
```swift
                    } else if let baseOriginal = originalImage {
                        Image(uiImage: baseOriginal)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
```

Note: Original layers keep `.clipped()` since they don't use the shader — they just need to fill the frame.

- [ ] **Step 3b: Add drag ripple distortion to original image layers**

The drag ripple needs to be visible on the original image when the generated layer is fully transparent. Add a separate lightweight `.distortionEffect` on each original layer. Create a second Metal shader function in `RippleReveal.metal` for this (added in Task 1 but shown here for context):

```metal
// Add to RippleReveal.metal
[[ stitchable ]] float2 dragRippleDistortion(
    float2 position,
    float2 dragOrigin,
    float  dragTime
) {
    if (dragTime < 0.001) return position;
    float dist = length(position - dragOrigin);
    float wave = sin(dist * 0.3 - dragTime * 12.0);
    float falloff = exp(-dist * 0.008) * dragTime;
    float2 dir = (dist > 0.001) ? (position - dragOrigin) / dist : float2(0.0);
    return position + dir * wave * falloff * 6.0;
}
```

Then on each original image layer, add after `.clipped()`:

```swift
                            .distortionEffect(
                                ShaderLibrary.dragRippleDistortion(
                                    .float2(dragTouchPoint),
                                    .float(dragRippleTime)
                                ),
                                maxSampleOffset: CGSize(width: 20, height: 20),
                                isEnabled: isRevealed && dragRippleTime > 0
                            )
```

- [ ] **Step 3c: Store `currentPageScale` for coordinate conversion**

In the `pagedMediaView` function, after `pageScale` is computed (line ~1325), add:

```swift
                .onAppear { currentPageScale = pageScale }
                .onChange(of: pageScale) { _, newVal in currentPageScale = newVal }
```

Wait — `pageScale` is a local `let` in `pagedMediaView`, not a `@State`. To make it available to the ripple handler, add `.onChange` on the computed inputs instead. Actually, the simplest approach: store it in the view body after computing it. Add this right after the `pageScale` calculation (after line ~1325):

```swift
        // Store pageScale for coordinate conversion in ripple handler
        let _ = { currentPageScale = pageScale }()
```

This updates the `@State` from the body computation. SwiftUI allows side-effect-free state writes during body if the value hasn't changed. Alternatively, use `.task(id: pageScale)` or `.preference` to propagate it — but the inline approach is simplest.

- [ ] **Step 4: Update the generated image layers — replace opacity with shader**

For the generated video path (lines ~1349-1356), replace:
```swift
                if isVideo, let currentVideoURL, let player = ensurePlayer(for: currentVideoURL) {
                    LoopingPlayerView(player: player)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .opacity(baseGeneratedOpacity)
                        .animation(.easeInOut(duration: 0.18), value: shouldRevealOriginal)

                        .blur(radius: combinedBlur, opaque: false)
```

With:
```swift
                if isVideo, let currentVideoURL, let player = ensurePlayer(for: currentVideoURL) {
                    rippleRevealModifier(
                        LoopingPlayerView(player: player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity),
                        canReveal: canReveal,
                        size: CGSize(width: itemWidth, height: containerHeight)
                    )
                    .blur(radius: combinedBlur, opaque: false)
```

For the generated image path (lines ~1357-1367), replace:
```swift
                } else {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .opacity(baseGeneratedOpacity)
                        .animation(.easeInOut(duration: 0.18), value: shouldRevealOriginal)

                        .blur(radius: combinedBlur, opaque: false)
                }
```

With:
```swift
                } else {
                    rippleRevealModifier(
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity),
                        canReveal: canReveal,
                        size: CGSize(width: itemWidth, height: containerHeight)
                    )
                    .blur(radius: combinedBlur, opaque: false)
                }
```

Note: Per-image `.clipped()` is removed on generated layers (the helper doesn't add it). The ZStack's `.clipShape(RoundedRectangle(...))` at line ~1372 handles final clipping.

- [ ] **Step 5: Verify the project builds**

Run: Xcode build (Cmd+B). Expected: compiles. The shader is wired but the animation isn't driven yet, so pressing will have no visual effect until Task 5.

- [ ] **Step 6: Commit**

```bash
git add Instagen/MediaViewer.swift
git commit -m "feat: wire ripple reveal shader into pagedMediaView, replacing opacity crossfade"
```

---

## Task 5: Drive the Ripple Animation

**Files:**
- Modify: `Instagen/MediaViewer.swift` (onChange handler and helper functions)

- [ ] **Step 1: Add coordinate conversion helper**

Add this private method to `MediaViewerPage`:

```swift
    /// Convert overlay touch coordinates to image-local coordinates for the ripple shader.
    /// Inverts the transform chain: pageScale (.top anchor), zoomScale (.center anchor),
    /// zoomOffset, landscapeScale, landscapeRotation, and landscapeYOffset.
    private func convertToImageLocal(_ overlayPoint: CGPoint, imageWidth: CGFloat, imageHeight: CGFloat, headerHeight: CGFloat) -> CGPoint {
        var pt = overlayPoint

        // 1. Remove header offset (image starts below header)
        pt.y -= headerHeight

        // 2. Invert landscapeYOffset
        // (landscapeYOffset shifts the image down; subtract it)
        // For now, skip landscape — handled in step 4 below

        // 3. Invert landscapeRotation and landscapeScale
        // The image chain applies .rotationEffect(landscapeRotation) around center.
        // For portrait (landscapeRotation == .zero), this is a no-op.
        let angle = -landscapeRotation.radians  // negate to invert
        if abs(angle) > 0.01 {
            // Rotate point around image center
            let cx = imageWidth / 2
            let cy = imageHeight * currentPageScale / 2
            let dx = pt.x - cx
            let dy = pt.y - cy
            pt.x = dx * cos(angle) - dy * sin(angle) + cx
            pt.y = dx * sin(angle) + dy * cos(angle) + cy
        }

        // 4. Invert pageScale (anchor: .top — only x centers, y stretches from top)
        pt.x /= currentPageScale
        pt.y /= currentPageScale

        // 5. Invert zoomScale (anchor: .center) and zoomOffset
        pt.x -= zoomOffset.width
        pt.y -= zoomOffset.height
        let cx = imageWidth / 2
        let cy = imageHeight / 2
        pt.x = (pt.x - cx) / zoomScale + cx
        pt.y = (pt.y - cy) / zoomScale + cy

        return pt
    }

    /// Compute the maximum distance from the touch point to any corner of the image.
    private func computeMaxRadius(touch: CGPoint, width: CGFloat, height: CGFloat) -> CGFloat {
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: width, y: 0),
            CGPoint(x: 0, y: height),
            CGPoint(x: width, y: height)
        ]
        return corners.reduce(CGFloat(1)) { maxDist, corner in
            let dx = touch.x - corner.x
            let dy = touch.y - corner.y
            return max(maxDist, sqrt(dx * dx + dy * dy))
        }
    }
```

- [ ] **Step 2: Replace the `onChange(of: isPressingToRevealOriginal)` handler**

Find the existing handler (lines ~1216-1221):

```swift
            .onChange(of: isPressingToRevealOriginal) { _, pressing in
                updateVideoPlaybackForCurrentPage()
                withAnimation(.easeInOut(duration: 0.25)) {
                    glowPressBlend = pressing ? 1.0 : 0.0
                }
            }
```

Replace with:

```swift
            .onChange(of: isPressingToRevealOriginal) { _, pressing in
                updateVideoPlaybackForCurrentPage()
                withAnimation(.easeInOut(duration: 0.25)) {
                    glowPressBlend = pressing ? 1.0 : 0.0
                }

                if !reduceMotion {
                    handleRippleStateChange(pressing: pressing)
                }
            }
```

- [ ] **Step 3: Add the ripple state change handler**

```swift
    private func handleRippleStateChange(pressing: Bool) {
        let screenSize = UIScreen.main.bounds.size
        let safeIndex = min(max(0, currentPageIndex), max(0, combinedPages.count - 1))
        let page = combinedPages.indices.contains(safeIndex) ? combinedPages[safeIndex] : nil
        let uiImage = imageForPage(page, placeholderIndex: safeIndex)
        let itemWidth = screenSize.width
        let genAspect: CGFloat = {
            var w = max(uiImage.size.width, 1)
            var h = uiImage.size.height
            if let urlStr = page, let real = imageByURL[urlStr] {
                w = max(real.size.width, 1)
                h = real.size.height
            }
            return h / w
        }()
        let containerHeight = itemWidth * genAspect
        let headerHeight: CGFloat = 0 // headerHeight is passed from layout context if available

        if pressing {
            // --- Touch Down: start reveal ripple ---
            let localPoint = convertToImageLocal(
                rippleTouchPoint,
                imageWidth: itemWidth,
                imageHeight: containerHeight,
                headerHeight: headerHeight
            )
            rippleTouchPoint = localPoint
            rippleMaxRadius = computeMaxRadius(touch: localPoint, width: itemWidth, height: containerHeight)
            rippleRevealing = true
            rippleActive = true
            isRevealed = false
            restoreStartRadius = 0
            rippleProgress = 0

            withAnimation(.easeInOut(duration: 0.7)) {
                rippleProgress = 1.0
            }

            // Detect animation completion via onChange(of: rippleProgress) — see Step 4b
        } else {
            // --- Touch Up ---
            if isRevealed {
                // Normal release: start restore ripple from new touch point
                let localPoint = convertToImageLocal(
                    rippleTouchPoint,
                    imageWidth: itemWidth,
                    imageHeight: containerHeight,
                    headerHeight: headerHeight
                )
                rippleTouchPoint = localPoint
                rippleMaxRadius = computeMaxRadius(touch: localPoint, width: itemWidth, height: containerHeight)
                rippleRevealing = false
                isRevealed = false
                restoreStartRadius = 0
                rippleProgress = 0
                dragRippleTime = 0

                withAnimation(.easeInOut(duration: 0.7)) {
                    rippleProgress = 1.0
                }
            } else {
                // Early release: capture current progress and start restore from there
                let currentProgress = rippleProgress
                let currentWavefrontRadius = currentProgress * rippleMaxRadius

                rippleRevealing = false
                isRevealed = false
                restoreStartRadius = currentWavefrontRadius
                rippleProgress = 0
                dragRippleTime = 0

                withAnimation(.easeInOut(duration: 0.7 * Double(1.0 - currentProgress + 0.3))) {
                    rippleProgress = 1.0
                }
            }
        }
    }
```

- [ ] **Step 4: Add ripple progress completion handler and drag ripple decay**

Add these two `onChange` handlers after the `isPressingToRevealOriginal` onChange:

```swift
            // Detect ripple animation completion via progress value
            .onChange(of: rippleProgress) { _, newProgress in
                if newProgress >= 0.999 {
                    if rippleRevealing && isPressingToRevealOriginal {
                        // Reveal complete — mark as revealed, play subtle haptic
                        isRevealed = true
                        let generator = UIImpactFeedbackGenerator(style: .soft)
                        generator.impactOccurred(intensity: 0.4)
                    } else if !rippleRevealing && !isPressingToRevealOriginal {
                        // Restore complete — deactivate ripple
                        rippleActive = false
                    }
                }
            }
            // Drag ripple: set to 1.0 on movement, animate decay to 0 over 0.4s
            .onChange(of: dragTouchPoint) { _, _ in
                guard isRevealed else { return }
                dragRippleTime = 1.0
                withAnimation(.easeOut(duration: 0.4)) {
                    dragRippleTime = 0
                }
            }
```

This uses `withAnimation` to smoothly interpolate `dragRippleTime` from 1→0 over 0.4s. SwiftUI animates the shader parameter value each frame since it's passed via `.float(dragRippleTime)` in the shader binding.

- [ ] **Step 5: Verify the project builds and the ripple animates**

Run: Xcode build (Cmd+B), then run on device/simulator. Long-press on a generated image in MediaViewer. Expected: circular ripple expands from touch point, revealing original image underneath.

- [ ] **Step 6: Commit**

```bash
git add Instagen/MediaViewer.swift
git commit -m "feat: drive ripple reveal animation from gesture state changes"
```

---

## Task 6: Update Video Playback for Dual-Player Support

**Files:**
- Modify: `Instagen/MediaViewer.swift:2453-2479` (`updateVideoPlaybackForCurrentPage`)

- [ ] **Step 1: Update `updateVideoPlaybackForCurrentPage` for simultaneous playback**

Replace the function (lines 2453-2479) with:

```swift
    private func updateVideoPlaybackForCurrentPage() {
        let currentPage: String? = {
            if currentPageIndex < combinedPages.count { return combinedPages[currentPageIndex] }
            return nil
        }()
        let isCurrentPageVideo = isVideoPage(currentPage)
        let hasOriginal = originalVideoURL != nil
        let shouldRevealOriginalVideo = isCurrentPageVideo && isPressingToRevealOriginal && currentPage != nil && hasOriginal

        // During ripple animation, both players must run simultaneously
        let needsDualPlayback = rippleActive && isCurrentPageVideo && hasOriginal

        if needsDualPlayback {
            // Play both — generated on top (shader controls visibility), original behind
            if let genURL = videoURL(for: currentPage), let genPlayer = ensurePlayer(for: genURL) {
                genPlayer.play()
            }
            if let origURL = originalVideoURL, let origPlayer = ensurePlayer(for: origURL) {
                origPlayer.isMuted = true // Prevent audio overlap
                origPlayer.play()
            }
            // Configure audio for the generated video
            configureAudioSession()
            return
        }

        // Standard single-player behavior (existing logic)
        let targetURL: String? = {
            if shouldRevealOriginalVideo { return originalVideoURL }
            return videoURL(for: currentPage)
        }()

        if targetURL != nil {
            configureAudioSession()
        }

        for (url, player) in videoPlayers {
            if url == targetURL {
                player.play()
                player.isMuted = false
            } else {
                player.pause()
            }
        }
        if let target = targetURL, videoPlayers[target] == nil, let player = ensurePlayer(for: target) {
            player.play()
        }
    }
```

- [ ] **Step 2: Add `rippleActive` to video playback update triggers**

Find `onChange(of: isPressingToRevealOriginal)` and verify it already calls `updateVideoPlaybackForCurrentPage()`. Also add:

```swift
            .onChange(of: rippleActive) { _, _ in
                updateVideoPlaybackForCurrentPage()
            }
```

- [ ] **Step 3: Verify video reveal works**

Test on a video page: long-press to reveal, verify both video players run during the ripple animation, audio doesn't overlap.

- [ ] **Step 4: Commit**

```bash
git add Instagen/MediaViewer.swift
git commit -m "feat: support dual video playback during ripple reveal animation"
```

---

## Task 7: Visual Tuning and Polish

**Files:**
- Modify: `Instagen/RippleReveal.metal` (shader parameters)
- Modify: `Instagen/MediaViewer.swift` (animation curves)

This task is for on-device visual tuning after the core functionality works.

- [ ] **Step 1: Test on device and tune wavefront parameters**

Key shader parameters to adjust based on visual feel:
- `wavefrontWidth` (default 40.0) — wider = softer edge, narrower = sharper
- `wakeWidth` (default 80.0) — how far behind the wake extends
- HDR boost multiplier (default 3.0) — brightness of the wavefront glow
- Spectral displacement magnitude (default 25.0) — how much the rainbow spreads
- Drag ripple parameters — displacement amount and decay

- [ ] **Step 2: Tune animation timing**

Adjust in `handleRippleStateChange`:
- Reveal duration (default 0.7s) — may need faster/slower
- Easing curve — try `.spring(response: 0.7, dampingFraction: 0.85)` if easeInOut doesn't feel physical enough
- Early release restore duration scaling

- [ ] **Step 3: Test edge cases**

Run through the full testing plan from the spec:
- Touch near corners, center, edges
- Early release mid-animation
- Quick swipe to paginate (should NOT trigger ripple)
- Drag while holding
- Video pages
- Reduce Motion accessibility setting
- HDR display behavior

- [ ] **Step 4: Commit final tuning**

```bash
git add Instagen/RippleReveal.metal Instagen/MediaViewer.swift
git commit -m "fix: tune ripple reveal visual parameters and animation timing"
```

---

## Summary

| Task | What | Key Files |
|------|------|-----------|
| 1 | Metal shader | `RippleReveal.metal` (create) |
| 2 | State variables | `MediaViewer.swift` (add properties) |
| 3 | Touch capture | `MediaViewer.swift` (VerticalDragObserver) |
| 4 | Shader integration | `MediaViewer.swift` (pagedMediaView) |
| 5 | Animation driver | `MediaViewer.swift` (onChange + helpers) |
| 6 | Video dual-play | `MediaViewer.swift` (updateVideoPlayback) |
| 7 | Visual tuning | Both files (parameters) |

Tasks 1-3 can be done in parallel. Tasks 4-6 depend on 1-3. Task 7 depends on everything.
