# Settings & Account

**Breadcrumbs:** [Docs Home](../TABLE_OF_CONTENTS.md) ▸ UI ▸ Settings

`SettingsSheetView` is presented from the camera screen and provides toggles, legal links, and account actions.

## Sections & Controls
1. **Profile Header**
   - Username
   - Photo/video counts (derived from `MediaManifestManager.jobs`)
2. **Permissions**
   - “Allow access to Camera roll” toggle triggers `PHPhotoLibrary` permission flow.
3. **Camera/Display Settings**
   - “3D Depth Reveal” (`settings.depth3DRevealEnabled`)
   - “Enable HDR capture” (`settings.enableSmartHDR`)
   - “Default to front camera” (`settings.defaultToFrontCamera`)
4. **Debug/Test**
   - “Debug view” (`settings.debugView`) – applies 1px colored strokes to UI views for sizing/padding visualization.
   - “Test mode” – toggles VMPS test mode.
5. **Legal / Contact**
   - Privacy Policy, Terms of Service (open SFSafariViewController)
   - Contact (mailto: contact@instagen.camera)
6. **Log Out**
7. **Delete Account** (destructive)

## Network Touchpoints
- **Load test mode**: `TicketService.refreshUserProfile(identifier:)` via `/users/lookup`.
- **Save test mode**: `POST /users/{username}/config/test_mode` (multipart form).
- **Delete account**: `DELETE /deleteuser/{username}`.

See also: [API Calls](../services/api-calls.md), [Authentication](../authentication.md).
