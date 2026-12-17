# Product & Architecture Overview

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ Overview

Instagen is an iOS 17+ SwiftUI camera client that captures photos/videos, uploads them to the Visionairy Media Processing Server (VMPS), and presents generated results in a unified gallery. The app is intentionally “thin” on-device: capture, upload, and display. VMPS performs heavy processing and returns job status + generated assets.

## Architectural Layers
- **UI / SwiftUI surfaces** – Auth screens, Camera surface, Gallery surface, Settings. (See [UI Overview](ui/README.md))
- **Orchestration** – `CameraOrchestrator` coordinates capture, uploads, polling, and gallery state. (See [Capture → Upload Workflow](workflows/capture-upload.md))
- **Services** – `TicketService`, `UploadService`, `MediaManifestManager`, `UserCreditsService`. (See [Services](services/api-calls.md))
- **Persistence** – prompt modules, manifest, finals cache, and logs stored in Documents + UserDefaults. (See [Data Persistence](data/persistence.md))
- **Backend (VMPS)** – external service accessed via REST. (See [VMPS Manual](VMPS_Manual.md))

## Core Client Responsibilities
- **Authentication & profile caching** (password, Apple, Google) via `AuthScreens.swift` + `TicketService`. (See [Authentication](authentication.md))
- **Camera capture** using `AVCaptureSession` + custom preview overlays.
- **Uploads** via a background `URLSession` (`UploadService`).
- **Job polling + normalization** via `TicketService.pollJobStatus` and `CameraOrchestrator.startPolling`.
- **Gallery presentation** merging VMPS jobs and local Photos “Recents.”

## Where to Look When Debugging
- **Uploads / jobs stuck** → `UploadService.swift`, `TicketService.pollJobStatus`, `CameraOrchestrator.handleJobUpdate`. (See [Job Polling](workflows/job-lifecycle.md))
- **Auth issues** → `AuthScreens.swift`, `TicketService` cache. (See [Authentication](authentication.md))
- **Gallery mismatches** → `MediaManifestManager`, `GallerySync`. (See [Media Manifest](services/media-manifest.md))
- **UI weirdness** → `CameraPreview.swift`, `CameraFooterView.swift`, `GalleryView.swift`, `MediaViewer.swift`. (See [UI Overview](ui/README.md))

## Glossary
- **VMPS**: Visionairy Media Processing Server, the backend handling generation jobs.
- **Job**: A single processing task with a `job_id`, status, and generated assets.
- **Loadstream**: Intermediate preview images emitted while VMPS is still processing.
