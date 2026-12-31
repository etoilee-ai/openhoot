# Local runtime logs

The Mac app and helper each write a local log. Use it to identify the failing process, stage and error code. For detailed request content, see the separate [request journal](../../guides/usage.md#request-logging).

## Record format

[RuntimeLog](../../../packages/core/src/OpenHootTelemetry/RuntimeLog.swift) writes one JSON object per line. `v`, `ts`, `process`, `level` and `event` identify the record. The optional context includes `app_session_id`, `run_id`, `capture_id`, `task_id` and `revision`. The application version can identify the original build of a delayed crash report.

[LogCatalog](../../../packages/core/src/OpenHootTelemetry/LogCatalog.swift) defines the event names, allowed attributes and levels. `error_code` identifies the cause and `attrs` carries typed values. The logger drops and counts undeclared fields.

## Development terminal

During [local development](../../../BUILD.md#daily-development), the app and its bundled helper each connect to a private Unix socket created by the [launcher](../../../scripts/lib/dev-session.mjs). [DevConsole](../../../packages/core/src/OpenHootTelemetry/DevConsole.swift) mirrors new events with their time, process, severity, registered error code and selected numeric or Boolean attributes. It skips identifiers, request content and stack frames. A slow terminal can miss events without blocking local logging.

The app quits when the launcher disconnects, including after a forced exit. The helper follows its existing parent pipe so it can finish shutdown even after an app crash. Opening the bundle directly or running a distributed build does not start a terminal session.

The app writes its exit result beside the socket in the private launch directory. The launcher reads it after the app exits and removes the directory. A normal quit or a handoff to an existing instance succeeds even if terminal logs were dropped. A startup failure or a missing result fails the command unless the user stopped the session. Permission-related reopens require a clean shutdown.

## Local retention

[RuntimeLog](../../../packages/core/src/OpenHootTelemetry/RuntimeLog.swift) stores daily logs under `OPENHOOT_HOME/logs/app/` and `OPENHOOT_HOME/logs/core/`. Directories use mode `0700` and files use `0600`. Each file is named `YYYY-MM-DD.jsonl` in UTC. At 20 MiB, the writer starts another file with a numbered suffix.

On the first write each day, the logger removes files older than the 14-day retention window. If the combined size exceeds 200 MiB (`OPENHOOT_LOG_MAX_BYTES`), it removes the oldest days first. It keeps the current day and pauses logging if that day alone exceeds the limit. Cleanup skips symlinks and unrelated files.

Check `runtimeLog` in the local `/health` response for retention, removals and write failures. A failed log write does not stop capture.

## Finding an event

For confirmed, nonprivate Voice Assistant input, the macOS unified log uses subsystem `ai.adastralab.openhoot` and category `input`. The `task-delivery` event measures milliseconds from app capture stop to receipt of text (`stop_to_text_ms`) and from receipt to confirmed insertion (`text_to_field_ms`). The silence before capture stops is outside these timings. Neither field includes the text.

| Symptom | Local evidence |
| --- | --- |
| OpenHoot stopped or restarted | Check App launch and stop records, the previous session marker and the helper’s process exit. |
| A recording was interrupted | Match the capture ID across microphone startup, device changes, engine restarts and capture stop. Check the stop reason and whether the duration is estimated. |
| A record is missing | Check retention and local write failures. Check `requestTracing` separately for the request journal. |

## Crashes and unclean exits

- [SessionSentinel](../../../packages/core/src/OpenHootTelemetry/SessionSentinel.swift) tracks the App session in `OPENHOOT_HOME/logs/session.json`. A normal exit removes the marker. If the marker survives until the next launch, OpenHoot records `app.unclean_exit_detected`. An unclean exit alone cannot establish a crash.
- [CaptureHeartbeats](../../../packages/core/src/OpenHootTelemetry/CaptureHeartbeats.swift) tracks active recordings under `OPENHOOT_HOME/telemetry/captures/`. The helper removes each marker on a normal stop. It checks previous runs and their process IDs before marking an abandoned recording as interrupted. The last heartbeat provides an estimated duration.
- [CrashDiagnostics](../../../packages/core/src/OpenHootTelemetry/CrashDiagnostics.swift) reads delayed MetricKit crash reports and fingerprints them to avoid duplicates. The local report can include up to 64 frames from the crashed thread. Stack frames stay on the Mac.
