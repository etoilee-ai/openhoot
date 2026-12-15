# App and helper protocol

The Mac app and the bundled helper ship together. [Contract.swift](../../packages/core/src/OpenHootContracts/Contract.swift) defines message encoding and decoding. [CoreServer](../../packages/core/src/OpenHootTransport/Server.swift) accepts connections on `127.0.0.1` only. Loopback is a connection back to the same machine.

## Startup and shutdown

1. The app launches the bundled `OpenHootCore` with a data root, a local port and `OPENHOOT_PARENT_PIPE=1`. The helper claims its storage directory before opening local records.
2. The app writes a newline-delimited bootstrap message to the child’s standard input. The temporary `localToken` binds that helper session to this launch. Keep the pipe open for the lifetime of the app.
3. The helper reports its process ID and listening port on standard output. Port `0` lets macOS assign a port for an app-hosted helper. The default installed port is `47601`.
4. [CoreClient](../../packages/desktop/src/OpenHootClient/CoreClient.swift) connects to `ws://127.0.0.1:<port>/openhoot` with `x-openhoot-local-token`. An incorrect or absent token fails the upgrade when the parent has supplied one. The app waits for a `snapshot` before treating the connection as ready.
5. Closing the pipe or terminating the helper stops capture, closes sockets and releases the port. A fresh launch uses a new session.

## Dictation

Text frames carry JSON messages with a `type` field. Audio frames carry binary samples. The helper limits incoming messages to 1 MiB. Audio alone cannot start capture. The helper accepts only `dictation` and `task` for the required `kind` in `capture.start`. It ignores missing or unknown kinds and retired hotword and meeting commands. Subscription sends no dictionary or meeting records.

| Direction | Message | Meaning |
| --- | --- | --- |
| Helper → app | `snapshot`, `state` | Initial and updated capture state, capabilities and problems |
| App → helper | `models.dictation.changed` | Refresh the saved local selection |
| App → helper | `capture.start` with `kind: "dictation"` | Start a capture. The request may include an ID, sensitive-field flag and system audio selection. The app sets the flag for both sensitive and inconclusive initial focus checks. |
| App → helper | `capture.audioEvent` | Report a device or audio-engine change |
| App → helper | `capture.stop` | Finish the recording. Set `discard` to cancel it. The ID can identify a finishing dictation. |
| Helper → app | `dictation` | Draft or final text for this capture |

For ordinary dictation, the helper can include optional integer milliseconds in the local `dictation` message. `recognitionMS` sums time spent processing audio and finishing the stream. It can accompany the complete raw text while polish is pending and the final text. On the final message, `polishMS` sums the durations of paragraph calls that returned an edit, including an empty edit. If all calls failed or were skipped, the field is absent. A partial failure can produce both `polishFailed` and a timing for the completed calls. Sensitive and discarded results omit both fields. A missing field means the stage was skipped or its duration is unavailable. Older messages still decode. The app uses these values in [Dictation statistics](../guides/posthog.md#dictation).

A missing or invalid recognition model leaves capture off and reports a problem. Saved records are delivered separately from the active capture. The helper restores older tasks into history without scheduling them. Offline capture keeps the legacy fields `network` and `lagMs` at `good` and `0`. Older values remain decodable. Recognition errors still use the capture problem fields.

<a name="openhoot-tasks-and-agents"></a>
<a name="voice-tasks-and-agents"></a>

## Voice Assistant and agents

Only an app-hosted helper accepts requests from Voice Assistant. The parent can supply Computer Use in the bootstrap frame and update or revoke it with a `bindings` frame on the private pipe. Only the local owner’s single loopback Computer Use server is eligible. The WebSocket cannot supply connector bindings.

| Direction | Message | Meaning |
| --- | --- | --- |
| App → helper | `capture.start` with `kind: "task"` | Start a voice request using local transcription. |
| App → helper | `capture.hold`, `capture.screen`, `capture.stop` | Listen through pauses, supply permitted window context or finish capture. |
| Helper → app | `transcript`, `dictation` | Publish task sentences. The starting app can also request the full draft by including a capture ID. |
| App → helper | `review.speech.start`, `review.speech.audio`, `review.speech.clip`, `review.speech.stop` | Start a spoken reply for a question or confirmation card, send audio for that session and stop listening. |
| Helper → app | `review.speech.partial`, `review.speech.result`, `review.speech.decision` | Return draft text, the transcription result and the model’s interpretation to the owning client. |
| App → helper | `executors.check`, `executor.select`, `executor.login`, `executor.loginCode`, `executor.cancel` | Check an installed agent, select a binary or manage its sign-in. |
| App → helper | `executor.prefer`, `executor.setModel`, `models.intent.changed` | Choose the executor, change execution model or tuning, or refresh the separate intent selection. |
| Helper → app | `wake`, `openhoot.task.ended`, `cue` | Identify a request, its detection outcome and the tasks it dispatches. |
| Helper → app | `executors`, `task`, `openhoot.task.input` | Report setup, task progress or a request to insert text. |
| App → helper | `task.reply`, `task.cancel`, `task.openSession` | Answer or cancel a current task, or request a session handoff. |
| App → helper | `task.feedback` | Save a rating and optional reason locally for a task revision. |
| App → helper | `system.woke` | Check current waiting tasks when the Mac wakes. |
| Helper → app | `task.archived`, `tasks.cleared` | Publish a saved task, or remove IDs from the active set after archiving or deletion. |
| App → helper | `page.generate`, `page.cancel` | Look up a saved page by task and revision. The helper ignores the legacy retry flag and cancel command. |
| Helper → app | `result.page` | Return the page or an error for this revision and attempt. |
| App → helper | `task.approve` | Accepted from older clients and ignored. It cannot dispatch a task. |
| App → helper | `record.delete` with `kind: "task"` | Delete a local task by ID. |
| Helper → app | `record.removed` with `kind: "task"` | Confirm deletion after storage commits. The `tasks` array contains only the deleted task’s `id`. |
| Helper → app | `task.session.opened` | Return the session to open in the agent’s app. Pass the fallback command as one argument vector. For a desktop-managed CLI it starts OpenHootCore with --resume-desktop-cli to enforce the publisher requirement at launch. |

New tasks and follow-ups omit `TaskSnapshot.session`. The helper uses the local task record for `task.reply`. Only an explicit `task.openSession` can open a local agent session saved by an earlier version. The helper returns `task.session_unavailable` when there is no local session and `task.session_running` when a task with a saved session is still running.

For `task.archived`, the helper presents unfinished turns as interrupted or cancelled. It leaves saved revisions intact. When a waiting task or an unanswered question has an external arrangement, `task.external_may_be_active` includes its reference for manual verification. Local cancellation does not undo work in another service. Opening history never starts work, schedules a timer or requests an answer. A user can still explicitly delete a record.

The optional `wake.captureID` echoes the capture ID only to the client that started the request. The app can insert a spoken task reply only into the original control of the matching capture while it still has focus. A later screen-context lookup cannot change the destination. A `wake` includes its `id` and an optional `pendingWakeIDs` list of earlier requests whose detection or deferred dispatch can still arrive. An absent list means no pending requests. A `dispatch` cue for a spoken follow-up keeps its original `wakeID` even when the agent describes the action after `openhoot.task.ended`. A standalone retry has no `wakeID`. The app uses these local IDs to keep the original sharing choice through overlapping requests. Only a new wake can start a new association. The IDs never go to PostHog.

The helper selects a command automatically on each `executors.check`. It tries the CLI in ChatGPT.app or Codex.app, or the Anthropic-signed Claude Code copies managed by Claude Desktop. A saved standalone path comes next, followed by the login shell’s PATH, the helper’s PATH and known installation directories. After a successful `--version` check, it checks that command’s login. Only an explicit signed-out result prompts sign-in. A login error never switches binaries or triggers a trial request.

An `unchecked` snapshot reports the saved location without verifying it at startup. Checks and launches verify desktop executables before use. When a check changes the selected copy, the old version and verification time do not carry over. A check with no working copy reports `missing`. The app presents subscription choices only.

The app uses `GET /api/models/intent/<agent>` or `GET /api/models/intent/<agent>/<request-uuid>` to read the CLI model catalog. Both require the launch token in `x-openhoot-local-token`. The request ID allows a second read for Claude model details. The standalone helper provides no catalog.

## Local inspection

[CoreHTTPRouter](../../packages/core/src/OpenHootTransport/CoreHTTPRouter.swift) handles read-only HTTP requests. `/health` exposes build and process information. `/debug` serves the bundled page. `/api/trace`, `/api/diagnostics/live` and `/api/diagnostics/runs` expose local diagnostics. `/api/tasks/` paths read saved revisions and call details. Keep their contents private. The app’s local HTTP client refuses redirects.

## Verification

Build the matching helper and run the [transport tests](../../tests/OpenHootTransportSmoke/main.swift) from the repository root.

```sh
bash scripts/lib/swift.sh build --product OpenHootCore
bash scripts/check.sh transport "$(bash scripts/lib/swift.sh build --show-bin-path)/OpenHootCore"
```

The checks exercise the real helper with a temporary data directory, including the parent pipe, frame handling, origin checks, missing models and shutdown.
