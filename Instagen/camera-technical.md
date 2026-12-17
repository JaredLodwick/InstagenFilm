# Camera System Technical Reference

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ Reference ▸ Camera Technical

This document provides technical implementation details for the camera system, including lens discovery, depth data handling, and capture pipeline.

## Camera Lens Discovery & Selection

### Overview
The app uses `AVCaptureDevice.DiscoverySession` to discover all available camera lenses on the device. The system no longer restricts to depth-capable cameras only, allowing users to access all standard lenses (ultra-wide, wide, telephoto, etc.).

### Device Types Discovered
```swift
private let discoveryDeviceTypes: [AVCaptureDevice.DeviceType] = [
    .builtInDualCamera,        // Dual-lens system (2x on many devices)
    .builtInDualWideCamera,    // Main camera with depth (1x)
    .builtInTrueDepthCamera,   // Front-facing depth camera
    .builtInWideAngleCamera,   // Standard wide camera (1x)
    .builtInUltraWideCamera,   // Ultra-wide camera (0.5x)
    .builtInTelephotoCamera    // Telephoto camera (5x)
]
```

### Lens Deduplication Logic
When multiple cameras provide the same focal length (e.g., both `DualWideCamera` and `WideAngleCamera` for 1x), the system prefers the depth-capable variant to provide better quality data:

```swift
// If DualWide (depth-capable 1x) is available, remove regular Wide to avoid duplicate 1x entries
let hasDualWide = backDevices.contains { $0.deviceType == .builtInDualWideCamera }
if hasDualWide {
    backDevices.removeAll { $0.deviceType == .builtInWideAngleCamera }
}
```

This ensures:
- **No duplicate UI entries** (users won't see two "1x" buttons)
- **Depth data preference** (DualWide cameras support depth capture)
- **Fallback support** (if DualWide isn't available, standard Wide is still used)

### Lens Sorting Order
Lenses are sorted in ascending focal length order for intuitive UI progression:

| Rank | Device Type | Typical Label | Notes |
|------|-------------|---------------|-------|
| 0 | UltraWideCamera | 0.5x | Ultra-wide field of view |
| 1 | DualWideCamera | 1x | Main camera with depth support (preferred) |
| 2 | WideAngleCamera | 1x | Standard main camera (fallback) |
| 3 | DualCamera | 2x | Dual-lens system on older devices |
| 4 | TelephotoCamera | 5x | Long-distance telephoto |

### Example Device Configurations

**iPhone 16 Pro/Pro Max:**
- 0.5x (UltraWide)
- 1x (DualWide with depth)
- 2x (Dual)
- 5x (Telephoto)

**iPhone 15/14 (non-Pro):**
- 0.5x (UltraWide)
- 1x (Wide)
- 2x (Digital zoom or Dual depending on model)

**iPhone 13 mini:**
- 0.5x (UltraWide)
- 1x (Wide)

## Depth Data Capture

### Automatic Depth Delivery
When supported by the active camera, depth data is automatically enabled:

```swift
private func configureDepthDelivery() {
    if photoOutput.isDepthDataDeliverySupported {
        photoOutput.isDepthDataDeliveryEnabled = true
    } else {
        photoOutput.isDepthDataDeliveryEnabled = false
    }
}
```

This happens:
- **During session configuration** (app launch / camera switch)
- **Before each photo capture** (ensures settings are current)

### Depth-Capable Devices
The following device types typically support depth data:
- `.builtInDualCamera` – uses parallax between two lenses
- `.builtInDualWideCamera` – uses parallax between two lenses
- `.builtInTrueDepthCamera` – uses dot projector (Face ID hardware)
- `.builtInLiDARDepthCamera` – uses LiDAR scanner (iPad Pro, iPhone Pro models)

**Note:** Depth capability is determined by `photoOutput.isDepthDataDeliverySupported`, not by device type. The system gracefully degrades when depth is unavailable.

## Capture Pipeline

### Photo Capture Flow
1. User taps shutter button
2. `CameraEngine.capturePhoto()` configures settings:
   - Flash mode (off/on/auto)
   - Photo quality prioritization (HDR/Smart HDR if enabled)
   - Max photo dimensions (iOS 16+)
   - Depth data delivery (if supported)
3. `AVCapturePhotoOutput` captures the image
4. `PhotoCaptureProcessor` receives callbacks:
   - `willCapturePhoto`: Fires immediately (for UI feedback)
   - `didFinishProcessingPhoto`: Provides final image + depth data
5. Image processing:
   - Normalize orientation to `.up`
   - Crop to viewfinder guide rect (2:3 aspect ratio)
   - Return `CapturedPhoto` struct with image + optional depth data
6. Upload to VMPS for processing

### Video Capture Flow
1. User long-presses shutter button
2. `CameraEngine.startVideoRecording()`:
   - Sets max duration (10 seconds)
   - Configures video orientation
   - Starts recording to temporary file
3. Timer tracks progress (red ring in UI)
4. On completion:
   - Video saved to temporary URL
   - Uploaded to VMPS
   - **Note:** Videos are NOT cropped to viewfinder on client

### Cropping & Coordinate Conversion
The app uses `AVCaptureVideoPreviewLayer.metadataOutputRectConverted(fromLayerRect:)` to convert UI coordinates to camera sensor coordinates:

```swift
let normalized = layer.metadataOutputRectConverted(fromLayerRect: viewFinderRect)
```

This normalized rect (0-1 coordinate space) is then converted to pixel coordinates for cropping:

```swift
private func pixelCropRect(fromNormalizedRect rect: CGRect, image: UIImage, isFrontCamera: Bool) -> CGRect {
    // Handle front camera mirroring
    if isFrontCamera {
        rect.origin.x = 1.0 - (rect.origin.x + rect.size.width)
    }
    
    // Convert to pixel space
    let pixelWidth = CGFloat(image.cgImage!.width)
    let pixelHeight = CGFloat(image.cgImage!.height)
    
    // ... clamp and return pixel rect
}
```

**Key Considerations:**
- Front camera preview is mirrored, but captured image is not (must flip X coordinate)
- Landscape orientation uses center crop (ignores portrait viewfinder guide)
- Aspect ratio is enforced to exact 2:3 or 3:2 via `trimRectToAspect()`

## Camera Switch Behavior

### Front/Back Toggle
`switchCamera()` toggles between `.front` and `.back` positions:
- Removes current video input
- Discovers best device for new position
- Reconfigures depth delivery
- Updates UI state (`activeCameraID`)

### Lens Cycling (Back Camera Only)
`switchCamera(to: uniqueID)` switches to a specific rear lens:
- Used by the lens selector button (0.5x, 1x, 2x, 5x)
- Only cycles through rear-facing cameras
- Preserves session configuration (no need to rebuild)

### Best Device Selection Priority
When switching positions, the system selects cameras in this order:

**Front:**
1. TrueDepth (depth-capable Face ID camera)
2. WideAngle (standard front camera)

**Back:**
1. DualWide (1x with depth – preferred default)
2. Wide (1x standard – fallback)
3. Dual (2x dual-lens)
4. UltraWide (0.5x)
5. Telephoto (5x)

## Settings Integration

### User Preferences
The following settings affect camera behavior:

| UserDefaults Key | Type | Default | Effect |
|-----------------|------|---------|--------|
| `settings.defaultToFrontCamera` | Bool | `false` | If true, app launches with front camera active |
| `settings.enableSmartHDR` | Bool | `true` | Enables `.quality` photo prioritization for better HDR |

### HDR & Quality Prioritization
When Smart HDR is enabled (iOS 13+):
```swift
if enableSmartHDR {
    settings.photoQualityPrioritization = .quality  // or .balanced if .quality unavailable
} else {
    settings.photoQualityPrioritization = .balanced
}
```

This affects:
- Multi-frame HDR processing
- Computational photography features (Deep Fusion, etc.)
- Processing time per capture

## Performance Considerations

### Session Management
- **Session startup** happens asynchronously on `sessionQueue` (serial dispatch queue)
- **Configuration changes** (lens switch, depth toggle) use `beginConfiguration()` / `commitConfiguration()` for atomic updates
- **Capture requests** are non-blocking (delegate callbacks handle results)

### Memory Management
- `PhotoCaptureProcessor` is retained during capture, released after completion
- Video recordings use temporary files (cleaned up by system)
- Depth data is optional and may be large (several MB per photo)

### UI Responsiveness
- Camera preview runs on dedicated queue (separate from main thread)
- SwiftUI `@Published` properties update UI reactively
- Animations use `AnimationTokens.cameraChromeSpring` for consistent timing

## Troubleshooting

### "No cameras available" / Empty lens selector
- Check `AVCaptureDevice.authorizationStatus(for: .video)`
- Verify device types are supported on current hardware
- Check console for `[CameraEngine]` log messages
- Test on physical device (not all simulators support camera)

### Cropping doesn't match viewfinder
- Enable verbose logging (already present in code)
- Check `[ViewFinder]` and `[Crop]` console messages
- Verify `captureGuideNormalizedRect` is being set
- Test with different orientations and camera positions

### Duplicate lens entries (e.g., two "1x" buttons)
- Should be resolved by deduplication logic
- Check that `hasDualWide` condition is working correctly
- Verify device capabilities with `AVCaptureDevice.DiscoverySession`

### Depth data not captured
- Not all lenses support depth (UltraWide/Telephoto typically don't)
- Check `photoOutput.isDepthDataDeliverySupported` at runtime
- Front camera requires TrueDepth hardware (Face ID)
- Older devices may not support depth at all

## Related Documentation
- [Camera Surface UI](camera.md) – User-facing camera interface details
- [Capture → Upload Workflow](workflows/capture-upload.md) – End-to-end capture flow
- [CAMERA_PREVIEW_AUDIT.md](CAMERA_PREVIEW_AUDIT.md) – Implementation audit and recommendations

## Implementation Files
- `CameraEngine.swift` – Core AVFoundation camera logic
- `CameraPreview.swift` – SwiftUI preview layer + UI orchestration
- `CameraFooterView.swift` – Shutter button, lens selector, prompt carousel
- `PhotoCaptureProcessor.swift` – AVCapturePhotoCaptureDelegate implementation
