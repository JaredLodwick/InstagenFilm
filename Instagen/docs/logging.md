# Logging & Diagnostics

**Breadcrumbs:** [Docs Home](TABLE_OF_CONTENTS.md) ▸ Logging

## Log Files
`AppLogger` writes to two destinations simultaneously:
- **Device log**: `Documents/Instagen/<timestamp>_session.log`
- **Developer mirror**: `/Users/jared/Documents/Instagen/Instagen/logs/dev_session.log`

Each entry is timestamped with millisecond precision.

## What Gets Logged
- Upload lifecycle, job polling, and error handling.
- Prompt module loading and validation.
- Camera capture and permission failures.
- Credits lookup requests and responses.

## Debugging Tips
- If uploads stall, check the background session entries for HTTP response codes and missing `job_id` fields.
- If polling never ends, confirm VMPS returns terminal status (`complete`, `failed`, `null`).
- If a prompt module disappears, inspect `prompt_modules.invalid.json` for parse errors.

See also: [Job Polling](workflows/job-lifecycle.md), [Services](services/api-calls.md).
