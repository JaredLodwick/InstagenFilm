# Camera System Technical Reference

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ Reference ▸ Camera Technical

This document provides technical implementation details for the camera system, including lens discovery, depth data handling, and capture pipeline.

## Camera Lens Discovery & Selection

### Overview
The app uses `AVCaptureDevice.DiscoverySession` to discover all available camera lenses on the device. The system no longer restricts to depth-capable cameras only, allowing users to access all standard lenses (ultra-wide, wide, telephoto, etc.).

### Device Types Discovered
```swift
private let discoveryDeviceTypes: [AVCaptureDevice.DeviceType] = [
    .builtInDualCamera,        // Dual-lens system (older devices)
    .builtInDualWideCamera,    // Main camera with depth (1x)
    .builtInTrueDepthCamera,   // Front-facing depth camera
    .builtInWideAngleCamera,   // Standard wide camera (1x)
    .builtInUltraWideCamera,   // Ultra-wide camera (0.5x)
    .builtInTelephotoCamera    // Telephoto camera (5x)
]
```

**Note:** `.builtInDualCamera` is excluded from the UI lens selector entirely as it's a virtual camera type on modern devices, not a physical lens. Instead, a synthetic 2x zoom option is provided using digital zoom on the main sensor (DualWide or Wide camera).

### Lens Deduplication Logic
When multiple cameras provide the same focal length (e.g., both `DualWideCamera` and `WideAngleCamera` for 1x), the system prefers the depth-capable variant to provide better quality data:

```swift
// If DualWide (depth-capable 1x) is available, remove regular Wide to avoid duplicate 1x entries
let hasDualWide = backDevices.contains { $0.deviceType == .builtInDualWideCamera }
if hasDualWide {
    backDevices.removeAll { $0.deviceType == .builtInWideAngleCamera }
}

// Remove DualCamera as it's a virtual device type, not a physical lens
backDevices.removeAll { $0.deviceType == .builtInDualCamera }
```

This ensures:
- **No duplicate UI entries** (users won't see two "1x" buttons)
- **Depth data preference** (DualWide cameras support depth capture)
- **Fallback support** (if DualWide isn't available, standard Wide is still used)
- **No virtual cameras** (DualCamera device type is excluded)

### Synthetic 2x Zoom
The app provides a 2x zoom option by applying digital zoom to the main 1x camera:

```swift
// Add synthetic 2x option using the main (1x) camera with digital zoom
if let main = mainCamera, main.activeFormat.videoMaxZoomFactor >= 2.0 {
    cameras.insert((label: "2x", uniqueID: main.uniqueID, zoomFactor: 2.0), at: oneXIndex + 1)
}
```

This approach:
- Mimics Apple's native Camera app behavior on devices without a physical 2x lens
- Uses the high-quality main sensor with digital zoom
- Automatically checks that the device supports 2x zoom before adding the option
- Provides a familiar lens progression: 0.5x → 1x → 2x → 5x

### Lens Sorting Order
Lenses are sorted in ascending focal length order for intuitive UI progression:

| Rank | Device Type | Typical Label | Zoom Factor | Notes |
|------|-------------|---------------|-------------|-------|
| 0 | UltraWideCamera | 0.5x | 1.0 | Ultra-wide field of view |
| 1 | DualWideCamera | 1x | 1.0 | Main camera with depth support (preferred) |
| 2 | WideAngleCamera | 1x | 1.0 | Standard main camera (fallback) |
| — | **Synthetic 2x** | **2x** | **2.0** | Digital zoom on main camera |
| 3 | TelephotoCamera | 5x | 1.0 | Long-distance telephoto |

**Note:** DualCamera is excluded from this list as it's not used in the UI.

### Zoom Factor Management
The camera system tracks both the active device and its zoom factor:

```swift
@Published private(set) var activeCameraID: String?
@Published private(set) var activeZoomFactor: CGFloat = 1.0
```

When switching cameras, the zoom factor is applied using `AVCaptureDevice.videoZoomFactor`:

```swift
private func applyZoomFactor(_ factor: CGFloat, to device: AVCaptureDevice) {
    do {
        try device.lockForConfiguration()
        let clampedFactor = min(max(factor, device.minAvailableVideoZoomFactor), 
                                device.activeFormat.videoMaxZoomFactor)
        device.videoZoomFactor = clampedFactor
        device.unlockForConfiguration()
    } catch {
        AppLogger.shared.log(message: "Failed to apply zoom factor: \(error)")
    }
}
```

This ensures:
- **Smooth zoom transitions** between physical and digital zoom levels
- **Bounds checking** to prevent crashes from invalid zoom factors
- **Device-specific limits** are respected (some devices support up to 10x or higher)

### Example Device Configurations

**iPhone 16 Pro/Pro Max:**
- 0.5x (UltraWide - physical lens)
- 1x (DualWide with depth - physical lens)
- 2x (Digital zoom on DualWide sensor)
- 5x (Telephoto - physical lens)

**iPhone 15/14 (non-Pro):**
- 0.5x (UltraWide - physical lens)
- 1x (Wide - physical lens)
- 2x (Digital zoom on Wide sensor)

**iPhone 13 mini:**
- 0.5x (UltraWide - physical lens)
- 1x (Wide - physical lens)
- 2x (Digital zoom on Wide sensor)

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
`switchCamera(to: uniqueID, zoomFactor:)` switches to a specific rear lens or zoom level:
- Used by the lens selector button (0.5x, 1x, 2x, 5x)
- Only cycles through rear-facing cameras
- Supports both physical lens changes and digital zoom adjustments
- If switching to the same device with a different zoom factor, skips input reconfiguration for better performance

**Zoom Factor Handling:**
```swift
func switchCamera(to uniqueID: String, zoomFactor: CGFloat = 1.0) {
    // If we're just changing zoom on the same device, skip the input reconfiguration
    let needsInputChange = (self.currentVideoDeviceInput?.device.uniqueID != uniqueID)
    
    if needsInputChange {
        // Switch to different physical camera
        // ...
    }
    
    // Apply zoom factor
    self.applyZoomFactor(zoomFactor, to: device)
}
```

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
- **Fixed:** Deduplication logic removes duplicate 1x lenses
- DualWide is preferred over WideAngle when both are available
- DualCamera virtual device type is completely excluded
- Verify device capabilities with `AVCaptureDevice.DiscoverySession`

### "2x" shows 5x telephoto instead of 2x zoom
- **Fixed:** DualCamera is now excluded; synthetic 2x uses digital zoom on main sensor
- Check that `videoMaxZoomFactor >= 2.0` on the active device
- Verify `activeZoomFactor` is being set correctly
- Test with logging to see which device/zoom combination is active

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
