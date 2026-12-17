# Camera Lens System Changes

**Date:** January 13, 2026  
**Summary:** Removed depth-only restriction, fixed duplicate 1x lenses, and implemented synthetic 2x zoom

## Problem Statement

The camera system had several issues:
1. ✅ **Depth-only restriction removed** – Now includes all standard camera lenses (ultra-wide, wide, telephoto)
2. ✅ **Duplicate 1x lenses** – Both DualWide and WideAngle showed as "1x" 
3. ✅ **Invalid 2x lens** – DualCamera device type showed 5x telephoto instead of 2x zoom

## Solution Overview

### 1. Expanded Device Discovery
All standard camera types are now discovered:
```swift
private let discoveryDeviceTypes: [AVCaptureDevice.DeviceType] = [
    .builtInDualCamera,        // Virtual device (excluded from UI)
    .builtInDualWideCamera,    // Main camera with depth (1x)
    .builtInTrueDepthCamera,   // Front-facing depth camera
    .builtInWideAngleCamera,   // Standard wide camera (1x)
    .builtInUltraWideCamera,   // Ultra-wide camera (0.5x)
    .builtInTelephotoCamera    // Telephoto camera (5x)
]
```

### 2. Lens Deduplication
**Problem:** Both `DualWideCamera` and `WideAngleCamera` showed as "1x"

**Solution:**
```swift
// If DualWide (depth-capable 1x) is available, remove regular Wide
let hasDualWide = backDevices.contains { $0.deviceType == .builtInDualWideCamera }
if hasDualWide {
    backDevices.removeAll { $0.deviceType == .builtInWideAngleCamera }
}

// Remove DualCamera (virtual device type, not a physical lens)
backDevices.removeAll { $0.deviceType == .builtInDualCamera }
```

**Result:**
- Only one "1x" button appears in UI
- Depth-capable DualWide is preferred when available
- WideAngle used as fallback on older devices

### 3. Synthetic 2x Zoom
**Problem:** `DualCamera` device type showed telephoto lens (5x) instead of 2x

**Solution:** Create synthetic 2x using digital zoom on the main 1x sensor
```swift
// Add synthetic 2x option using the main (1x) camera with digital zoom
if let main = mainCamera, main.activeFormat.videoMaxZoomFactor >= 2.0 {
    cameras.insert((label: "2x", uniqueID: main.uniqueID, zoomFactor: 2.0), at: oneXIndex + 1)
}
```

**Result:**
- Mimics Apple's native Camera app behavior
- Uses high-quality main sensor with digital zoom
- Automatically checks device support before adding
- Provides intuitive progression: 0.5x → 1x → 2x → 5x

### 4. Zoom Factor Management
Added `activeZoomFactor` tracking and application:

```swift
@Published private(set) var activeZoomFactor: CGFloat = 1.0

func switchCamera(to uniqueID: String, zoomFactor: CGFloat = 1.0) {
    // Skip input reconfiguration if only zoom is changing
    let needsInputChange = (self.currentVideoDeviceInput?.device.uniqueID != uniqueID)
    
    if needsInputChange {
        // Switch physical camera...
    }
    
    // Apply zoom factor
    self.applyZoomFactor(zoomFactor, to: device)
}

private func applyZoomFactor(_ factor: CGFloat, to device: AVCaptureDevice) {
    try device.lockForConfiguration()
    let clampedFactor = min(max(factor, device.minAvailableVideoZoomFactor), 
                            device.activeFormat.videoMaxZoomFactor)
    device.videoZoomFactor = clampedFactor
    device.unlockForConfiguration()
}
```

## Files Modified

### CameraEngine.swift
- Updated `availableCameras` type to include `zoomFactor: CGFloat`
- Added `@Published var activeZoomFactor: CGFloat = 1.0`
- Modified `prepareAvailableCameras()` to:
  - Remove duplicate 1x lenses (prefer DualWide)
  - Exclude DualCamera virtual device
  - Add synthetic 2x zoom option
- Updated `switchCamera(to:zoomFactor:)` to handle zoom
- Added `applyZoomFactor(_:to:)` helper method
- Updated `seedPreviewState()` to include zoom factor

### CameraFooterView.swift
- Updated lens selector button logic to match cameras by both `uniqueID` and `zoomFactor`
- Changed `camera.switchCamera(to: nextID)` to `camera.switchCamera(to: next.uniqueID, zoomFactor: next.zoomFactor)`

### camera-technical.md
- Documented synthetic 2x zoom feature
- Updated lens sorting order table
- Added zoom factor management section
- Updated example device configurations
- Added troubleshooting for duplicate lens and 2x zoom issues

## Testing Recommendations

### On iPhone 16 Pro/Pro Max:
- [ ] Verify 0.5x shows ultra-wide view
- [ ] Verify 1x shows main camera (depth-capable)
- [ ] Verify 2x shows 2x digitally zoomed view from main camera
- [ ] Verify 5x shows telephoto lens
- [ ] Confirm no duplicate "1x" buttons appear
- [ ] Test cycling through all lenses smoothly

### On iPhone 15/14 (non-Pro):
- [ ] Verify 0.5x shows ultra-wide view
- [ ] Verify 1x shows main camera
- [ ] Verify 2x shows 2x digitally zoomed view from main camera
- [ ] Confirm only available lenses appear

### On iPhone 13 mini:
- [ ] Verify 0.5x shows ultra-wide view
- [ ] Verify 1x shows main camera
- [ ] Verify 2x shows 2x digitally zoomed view (if supported)

### General Tests:
- [ ] Depth data still captured on compatible cameras (check logs)
- [ ] Front/back camera toggle still works
- [ ] Flash, HDR, and other camera settings unaffected
- [ ] Video recording works on all lenses
- [ ] Viewfinder cropping remains accurate

## Benefits

1. **User Access to All Lenses** – No longer restricted to depth-capable cameras
2. **No UI Confusion** – Single 1x button (no duplicates)
3. **Proper 2x Zoom** – Digital zoom on main sensor instead of telephoto
4. **Apple-like Behavior** – Matches native Camera app lens progression
5. **Maintains Depth Support** – Still captures depth data when available
6. **Better Performance** – Skips reconfiguration when only zoom changes

## Future Considerations

- Consider adding pinch-to-zoom gesture for continuous zoom control
- Explore using `.builtInTripleCamera` on future devices
- Add zoom factor indicator in UI (e.g., "2.0x" while zooming)
- Consider smooth animated transitions between zoom levels
- Explore macro mode support for compatible devices

## Related Documentation

- [Camera System Technical Reference](camera-technical.md)
- [Camera Surface UI](ui/camera.md)
- [Capture → Upload Workflow](workflows/capture-upload.md)
