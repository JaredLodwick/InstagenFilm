# Instagen Developer Manual

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ Developer Manual

## Document Map
- **docs/DEVELOPER_MANUAL.md** (this file) – top-level map for navigation and contributor expectations.
- **docs/TABLE_OF_CONTENTS.md** – full documentation index.
- **docs/overview.md** – product, platform, and system architecture overview.
- **docs/repository-layout.md** – file map with key entry points.
- **docs/app-lifecycle.md** – SwiftUI app lifecycle and runtime boot sequence.
- **docs/ui/** – detailed UI breakdown (camera, settings, shared components).
- **docs/data/persistence.md** – local files, caches, and UserDefaults keys.
- **docs/logging.md** – log file locations and diagnostic tips.
- **docs/film-pipeline.md** – the film capture/decode/develop/print pipeline, its logging and diagnostics, and the running bug log.
- **docs/INTERACTIVE_GLASS_SHADER_USAGE.md** – shader-specific implementation notes.

Update this list whenever developer-facing documentation is added, removed, or renamed.

## What a New Developer Should Read First
1. [Product & Architecture Overview](overview.md)
2. [Repository Layout](repository-layout.md)
3. [App Lifecycle & Entry Points](app-lifecycle.md)
4. [UI Overview](ui/README.md)

## Contribution Expectations
- **Source of truth**: the Swift code is canonical. If you find docs that diverge, update the docs.
- **Granularity**: documentation is intentionally split into smaller files for fast scanning. Add a new doc rather than growing a large one.
- **Cross-linking**: use breadcrumbs + “See also” links so readers can hop between related topics quickly.
