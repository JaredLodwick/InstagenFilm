# Data Persistence & Local Files

**Breadcrumbs:** [Docs Home](../TABLE_OF_CONTENTS.md) ▸ Data ▸ Persistence

## Documents Directory
- **`prompt_modules.json`** – runtime prompt module config (copied from bundle on first launch).
- **`prompt_modules.invalid.json`** – backup of last invalid prompt module file.
- **`media_manifest.json`** – local manifest of VMPS jobs and assets.
- **`FinalsCache/<jobId>.png`** – cached generated finals for quick reloads.
- **`Instagen/<timestamp>_session.log`** – per-session log file (see [Logging](../logging.md)).

## UserDefaults Keys
- **`auth.isAuthenticated`** – simple session flag used by `AuthState`.
- **`prompt_modules.current_module`** – saved prompt module selection.
- **`SavedGeneratedFinalIdentifiers`** – canonicalized list of generated URLs saved to Photos.
- **`FinalLocalIdByJobId`** – map of VMPS job IDs to `PHAsset` identifiers.
- **`InstagenLocalFinalsCachePaths`** – map of job IDs to cached file paths.
- **`OriginalPathByJobId`** – root original path mapping per job.
- **`LatestJobIdByRootOriginalPath`** – job chain tracking for edits.
- **`settings.defaultToFrontCamera`** – start camera on front/back.
- **`settings.enableSmartHDR`** – HDR capture preference.
- **`settings.debugView`** – debug toggle (currently UI-only).

## Keychain Keys
- **`login.identifier`** – last login identifier (username/email).
- **`login.password`** – stored only when saving test-mode password.

See also: [Media Manifest](../services/media-manifest.md), [Authentication](../authentication.md).
