# Glass Shader Package Usage Guide

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ Reference ▸ Glass Shader Usage

This package allows you to apply a realistic, physics-based refractive glass effect to any SwiftUI view.

## 1. Installation

To add this glass effect to your project, simply copy the following three files into your Xcode project:

1.  **`GlassShader.metal`** (The rendering logic)
2.  **`GlassTypes.swift`** (Configuration structs and MotionManager)
3.  **`InteractiveGlass.swift`** (The SwiftUI View wrapper)

## 2. Usage

The main component is `InteractiveGlass`. It takes a configuration, geometry, and a closure for the content you want to refract (usually a background image or complex UI).

### Sampling modes

`InteractiveGlass` can work in two modes so you can either reveal an alternate world (x‑ray lens) or sample what’s actually behind the view (true transparency):

1. `.customBackground` (default) — provide your own background inside the trailing closure. This is ideal when you want a different scene to appear only through the glass mask.
2. `.sampleParentLayer` — skip the trailing background and let the shader sample the already-flattened parent layer behind it. Apply `.compositingGroup()` (or `drawingGroup()` if needed) to the parent ZStack that holds both the glass and the content you want to refract.

#### Example: x‑ray lens with a custom background

```swift
InteractiveGlass(
    config: GlassConfig.authmenu,
    size: CGSize(width: 180, height: 180),
    cornerRadius: 160,
    lightAngle: 225,
    lightIntensity: 1.0,
    mode: .customBackground
) {
    // This alternate layer only shows through the glass mask.
    InfiniteScrollingMediaGrid()
        .saturation(0)
        .colorMultiply(.white)
        .ignoresSafeArea()
}
```
