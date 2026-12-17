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

For ordinary dictation, the helper can include optional integer milliseconds in the local `dictation` message. `recognitionMS` sums time spent processing audio and finishing the stream. It can accompany the complete raw text while polish is pending and the final text. On the final message, `polishMS` sums the durations of paragraph calls that returned an edit, including an empty edit. If all calls failed or were skipped, the field is absent. A partial failure can produce both `polishFailed` and a timing for the completed calls. Sensitive and discarded results omit both fields. A missing field means the stage was skipped or its duration is unavailable. Older messages still decode. The app can include these values in [optional usage sharing](../guides/posthog.md#dictation).

A missing or invalid recognition model leaves capture off and reports a problem. Saved records are delivered separately from the active capture. The helper restores older tasks into history without scheduling them. Offline capture keeps the legacy fields `network` and `lagMs` at `good` and `0`. Older values remain decodable. Recognition errors still use the capture problem fields.

## Skydive Beta

The app-hosted helper advertises the optional `supportsSkydive` capability in its state. The app requires it before starting a session. [Skydive.swift](../../packages/core/src/OpenHootContracts/Skydive.swift) defines the `skydive` payload in JSON messages of type `skydive.request` and `skydive.event`. These messages belong to the owning connection. The existing `capture.start` kinds stay unchanged.

| App request | Helper event | Contract |
| --- | --- | --- |
| `prepare` | `codexIssue`, `prepared` | Supply a preparation ID, native MCP catalog, `screenshots`, `codexVision`, reasoning `effort` (default `low`), optional Codex `model` ID (default `gpt-6.1-terra`) and `fast` flag (default `true`). With the same tool definitions and settings, `start` reuses the prepared Codex thread. The helper opens this thread in parallel with loading the installed Qwen3-ASR-1.7B Q4_K_M weights without opening the microphone or changing dictation. The event echoes the ID and reports Codex readiness in `ready`. |
| `start` | `codexIssue`, `listening`, `stopped` | Supply a fresh session ID, catalog, model, fast flag, effort and the `screenshots`, `codexVision` and `codexObserver` flags. The Swift request initializer defaults these flags to false. The app enables screenshots, preview sharing, live window context and parallel observation by default. It honors saved choices and enables `codexVision` only with screenshots and sharing. Listening requires local Qwen3-ASR-1.7B Q4_K_M, an available Codex app-server and a native catalog. Codex failures stop the session with reason `codex`. Conflicting captures return `busy`. |
| `context` | Existing session | A session and epoch scope the current foreground app, surface ID, control type, window title and up to ten nearby labels. Optional `controlRoles` aligns one role with each label. The helper ignores mismatched arrays. Without parallel observation it can pass the foreground app, focus role, counts and matching role names to the planner. Labels and draft speech stay out of those hints. A null observation or new surface invalidates the prior evidence. It expires after two seconds without a refresh. A control label grants no actionable reference. |
| `restartSpeech` | `audioProgress`, `speechMissed`, `stopped` | Replace only the current session and epoch’s recognizer. Discard any unconfirmed draft. Keep the planner, queued final utterances and outstanding actions. Ignore callbacks from the retired stream. |
| `audio` | `audioProgress`, `waitingForSpeech`, `transcribing`, `transcribed`, `speechMissed`, `began`, `recognized`, `inference`, `thinking`, `response`, `busy` | Include the session ID, epoch and base64-encoded 16 kHz signed little-endian PCM16 audio. Each decoded chunk must contain an even number of bytes from 2 through 32,000. Each 20 ms frame carries 640 bytes. A command gets its own ID. The session and epoch scope cumulative `transcribing` drafts. Empty text clears a draft. `transcribed` finalizes a user row immediately, even while another operation is running. `speechMissed` marks an unconfirmed utterance without dispatching it. `recognized` associates accepted speech with a command and never appends a chat row. Multiple utterances can share one command ID. `response` carries cumulative public text for the matching command. Drafts and partial responses stay in memory during listening. A full queue produces `busy` without ending the active command. |
| `reply` | `perform`, `result`, `failed` | Each `perform` names a session, command, call ID and action. Only a reply matching all three IDs can resolve the outstanding call. The optional `preview` object carries one base64 PNG in `png`, the current `context` UUID, the numeric `window` ID and screen `bounds` in x, y, width, height order. The helper reports a result or a model failure and resumes listening. Desktop action outcomes retain their own success or failure status. |
| `vision` | Existing session | The `screenshots` flag controls explicit capture, one request at a time. A change invalidates an outstanding request and updates the catalog. The app controls live window context separately. |
| `screenshotPart` | `inference`, `result` | The desktop sends PNG bytes in contiguous 320 KiB parts with the same session, command and call IDs, an offset and a fixed total up to 16 MiB. Only the part at offset zero may carry optional `evidence` of up to 8,192 UTF-8 bytes. It can include measured window bounds, recognized labels and positions, sampled colors at control centers and regions that changed since the previous capture. The optional `workspace` flag defaults to false and must agree across all parts. When true, it marks a cropped PNG of at most 1 MiB and the first part identifies the window and preview bounds. The helper rejects unauthorized previews and incomplete, reordered or late transfers. An explicit file save uses a regular reply. |
| `cancel` | `listening` | Advance the epoch by one to cancel the current command, discard queued speech and replace the recognizer stream. The first epoch is zero. Old audio and callbacks cannot start work. |
| `stop`, `release` | `stopped` for an active session | Stop ends the named session. Release drops idle preparation. Disconnecting the owner also cancels the session and releases its model resources. |

The helper sends `audioProgress` for each 32,000 bytes of audio processed, including silence, and for the first frame processed after an interruption. It contains only the session ID and epoch. The desktop waits for actual progress after cancellation. After six seconds without progress it requests a fresh recognizer. It also resends any pending cancellation for the same epoch and restarts input if no frame arrived for three seconds. Six more seconds without progress end listening with a visible error.

After an interruption the desktop also checks for at least 15 audible frames followed by a two-second pause and at least one second of recognition progress beyond the last audible frame. If recognition kept processing frames but produced no draft, final transcript or `speechMissed` event, the desktop can flag the gap and replace the recognizer once. It does not replay the audio.

A `waitingForSpeech` event holds an incomplete request for up to 12 seconds. An optional `message` flag extends the wait for missing text to 45 seconds. A changed surface invalidates a continuation tied to an earlier focus. A supplied `focusID` must still match the current surface before the desktop action can proceed.

After a `focusOnly` result or an incomplete or uncertain `desktop_type`, the helper can send a separate `desktop_snapshot` with the current `focusID` and no preview request. The desktop binds that read to the original input window, checks the focused element before and after the read and verifies the returned window identity. The helper includes current controls in the original tool result only if the context still matches. Failed or superseded observations cannot authorize another write.

A `partialInput` receipt means the tool reported dropped text or the editor returned a value that differed from the expected change. The requested length and optional confirmed count use UTF-16 code units. The count does not establish the caret position. A new observation lets the planner choose a correction. Refreshing a reference does not permit reinserting the entire string into the same focused editor. A `focusOnly` receipt means no physical input started, even if the adapter dispatched a focus request.

Only an `inputObserved` snapshot can reconcile uncertain text insertion. For an unpaced, single-line insertion in an initially empty, uniquely focused editor, the desktop compares the native value with the requested text locally. It checks the original window and Accessibility focus identity. It sends the control summary without the field value. A matching label, screenshot, general read or changed focus cannot release the write restriction. This confirms field content only. Any subsequent application action needs its own evidence.

For the main Skydive execution turn, the app-server request sets `summary` to `auto`. Only the matching thread, turn and reasoning item can publish `item/reasoning/summaryTextDelta` or a completed public summary. `thinking` carries the latest part’s trailing 240 characters to the island. A progress checkpoint can also supply this status. Empty text clears it. A tool, a reply or a new command replaces this display. Raw reasoning, observer output and tool payloads never supply this status. The desktop does not add summaries to chat or history. Some models or turns return no summary.

The optional `codexIssue` event names the preparation or session and reports `installation`, `signIn`, `model`, `isolation` or `connection`. A null issue clears the failure.

For native Codex tools, `codexActivity` carries the session ID, command ID and an `activity` object. Its `id` is an opaque UUID that pairs the start with the result. `tool` is `Shell` or `web_search`. `state` is `started`, `returned` or `failed`. These notifications omit command lines, queries, arguments and outputs. They require no `reply`. Ignore events outside the active session and command.

Codex manages conversation history on a temporary thread. After a reset the helper can supply a bounded summary of recent exchanges. Codex can receive finalized speech, foreground context, action summaries and tool results, including recognized labels, screen coordinates, colors and changed regions. Raw audio and live video stay on the Mac.

With `codexObserver` enabled, the [helper](../../packages/core/src/OpenHootApplication/Skydive/SkydiveObservation.swift) can send changed foreground context to a separate [read-only Codex thread](../../packages/core/src/OpenHootExecution/SkydiveObserverPolicy.swift) before speech starts. This thread uses the same model and service tier as the main thread, with Low effort when available and the selected effort otherwise. It receives the app name, window title, focus role and up to ten nearby control labels. It uses extra quota, has no tools and receives no audio or draft transcripts. Missing focus or a protected field clears the observation.

When screenshots and preview sharing are also enabled, the helper can pair the finalized request (up to 4,096 UTF-8 bytes) and up to three accepted corrections with the same verified workspace crop supplied to the main thread. The observer takes no additional screenshots and receives no full-window image. Only the latest distinct pending preview is retained. Continuous editing is excluded. A visual assessment carries `criterion`, `verdict` (`met`, `mismatch` or `unknown`), `description` and `missingEvidence`. Only the original criterion can carry across actions for the same goal. The main thread does not wait for passive or queued requests. A proposed finish can give an in-flight review of the current image up to 120 ms when no speech is pending. A visible conflict or a specific evidence gap requires a new result observation. A review cannot authorize input or confirm uncertain delivery. Changes to the surface, accepted steering and turn completion invalidate stale interpretations.

A finalized follow-up can use `turn/steer` with the active thread ID and `expectedTurnId`. A missing target or explicit input rejection leaves it queued. An uncertain delivery stops the command without resubmitting the follow-up. The helper extracts cumulative display text from `item/agentMessage/delta` for the current item and turn. Only the completed outcome settles the command.

The helper sets `SkydiveAction.prefersWorkspace` only on eligible calls while Codex is active, Codex previews are enabled and screenshots are enabled. The desktop checks this flag and the current permission again before sharing a verified crop. If sharing is off or a crop cannot be verified, Codex can use Accessibility data, local text recognition and geometry.

Explicit window previews use `screenshotPart` with `workspace` set to true. With **Live window context** also enabled, a `desktop_snapshot`, a supported mouse action or a `desktop_batch` may carry `reply.preview` instead. [Eligible actions](../../packages/core/src/OpenHootContracts/Skydive.swift) require a `verified` or `delivered` outcome and exclude continuous editing. This PNG is limited to 320 KiB and 1,024 pixels on the long edge. For reads the desktop verifies the same focus, window and visible work area. For input that moves focus, an optional `inputContext` identifies the original focus. The app requires the same foreground window, document node, title and bounds before and after the input. The helper checks both the original and current context IDs. Mouse and batch results require a frame captured after the action began. Without a valid frame the desktop returns the text result alone. Other automatic observations supply no images to Codex.

A preview can carry `frameID` (12 lowercase hexadecimal characters), `pixelBounds` (content x, y, width and height in PNG pixels) and `captureOffsetMS` relative to MCP return. A negative offset denotes a potentially partial effect. An image from before tool return can inform the main thread but cannot trigger a parallel completion review. The desktop waits at most one sampling interval from tool return. A stream heartbeat never changes the capture time of an image. Explicit cropped captures carry the ID and content geometry in their evidence.

When previews are enabled, the optional `frame_id` on a Codex planner’s mouse click, move, drag or pointer batch becomes `SkydiveAction.frameID`. It never reaches the native server. The desktop validates the current preview ID, focus, window, document and 12-second coordinate lifetime before dispatch. It maps all requested image points into global screen points and validates the resulting MCP arguments. A fresh observation supersedes the old ID. A dispatched write consumes it. Unmarked native arguments retain their original coordinate system.

The desktop advertises an optional `paths` argument on `desktop_drag` when it supports the native endpoint form. This standalone foreground operation accepts 1–64 paths with at least two finite coordinate pairs per path and at most 1,024 points total. The optional `duration` sets a single time budget in milliseconds for the group, including movements between paths. The host validates every point before input. Movement within a gesture can share a positive system preflight for up to 16 ms. Every press gets a fresh preflight. Each event still checks foreground identity, Accessibility and cancellation. An interrupted gesture reports how many paths finished and leaves no button pressed. The host keeps this extension out of native batches and forwards ordinary endpoint drags to agent-desktop.

The Codex outcome includes `state`, `barrier`, `remaining` and `message`. An `inProgress` outcome, a `blocked` outcome with a clear or exhausted approach, or a proposed completion with a remaining requirement marks a checkpoint. A concrete access denial, missing indispensable input or risk of duplicating an irreversible action stops continuation. The helper also checks for unobserved input, partial execution, an outstanding correction and a current visual mismatch before reporting completion.

The helper uses the original thread and command ID for further work. New results can sustain more stages. If nothing changed, the model can reconsider its approach once against that same evidence. New evidence or an accepted correction makes another review possible. A checkpoint never replays a previous action. Pending speech takes priority. A new `inference` event withdraws the earlier response draft while preserving speech and tool results.

The helper warms the temporary execution thread on the verified app-server during preparation or, if needed, when listening starts. No speech leaves the Mac before a final transcript. The helper registers only the available agent-desktop tools through `thread/start.dynamicTools` on the private app-server connection. Each desktop `item/tool/call` suspends the active Codex turn. The [adapter](../../packages/core/src/OpenHootExecution/SkydiveNativeTools.swift) checks the thread, turn, registered tool and unused call ID. It binds the app-server request ID to a fresh local token. The [typed host callback](../../packages/core/src/OpenHootContracts/Skydive.swift) passes the tool name, token and arguments directly to the session. The session validates and dispatches calls in order and returns each result to its matching request. The adapter resumes the same turn with `inputText`. A receipt with a matching preview can also carry a single `inputImage` as a PNG data URL. These request and response frames travel over the private app-server pipe. Esc, stop or a changed catalog invalidates the previous thread. The execution thread uses the selected Codex model, Fast or standard service and the selected reasoning effort (`low`, `medium`, `high` or `xhigh`). The helper sets `approvalPolicy` to `never` on both the thread and the turn. For the execution thread, it sets `sandbox` to `danger-full-access` on the thread and `sandboxPolicy.type` to `dangerFullAccess` on the turn. It verifies the returned thread settings before sending user text. Codex runs without per-request confirmation.

Each `SkydiveAction` identifies a registered desktop tool in `target` and carries its JSON `arguments`. The desktop rejects legacy `kind` fields.

Codex runs native Shell and live `web_search` inside app-server. Both bypass `perform`. The helper maps `commandExecution` and `webSearch` notifications to `codexActivity`. The isolated Codex thread excludes inherited MCP servers, skills, `AGENTS.md`, plugins and Codex computer use.

Native `desktop_launch` defaults to `activate: true` and preserves other arguments. For an exact registered alias, the desktop can substitute the bundle identifier. It checks the foreground identity after activation. A new `desktop_find` or `desktop_snapshot` supersedes earlier control references. Results can include focus and selection state. The desktop invalidates references on mutation.

For `desktop_batch`, the desktop checks nested references against the same observation and defaults `stop_on_error` to true. Explicit false allows later entries to run. The JSON delivery summary can include a `controls` string from a successful final `snapshot` or `find`. Its references become valid only when the desktop returns them with the corresponding receipt. The desktop preserves the individual delivery statuses and drops optional controls if the receipt would exceed 8,192 bytes. A final read does not upgrade uncertain delivery.

When the native server advertises `desktop_wait` and `stop_on_error`, `commands_json` entries may have an optional `before` or `after` condition. The helper expands each condition into one native `wait`, including it in the 64-entry and 16 KiB limits. A condition checks one element, text, window title or surface. Only `after` accepts an event. The wait timeout defaults to 800 ms and must be between 1 and 5,000 ms. Guarded batches require `stop_on_error` and reject unsupported conditions before dispatch. `failed_condition_index` identifies a failed wait in the expanded zero-based sequence. With image coordinates only terminal bounded checks are allowed after pointer actions. A final `snapshot` requests bounds by default. Fresh focused editor references can be reused only if the window, target revision and focus still match.

The desktop accepts each call ID once per command. A `verified` read reports an observation. A `retryableObservation` means a read produced no usable evidence or the desktop confirmed that an action did not run. A structured refusal certifying no input was delivered for an individual action lets the planner inspect again or revise the proposal. A fresh control or screenshot observation can reestablish an identical click point in the same window. The original call ID stays consumed. Permission and policy denials remain blocked. A transport timeout alone cannot certify non-delivery. A `delivered` reply confirms dispatch but leaves the effect unverified. The planner can choose a distinct next action. After `focusOnly`, `partialInput` or a partially executed batch, the helper requires a fresh observation before another write. An `uncertain` reply limits the command to reads unless the desktop reconciles a text insertion as described above. The helper never automatically replays a write. The app and helper share the [read-only tool names](../../packages/core/src/OpenHootContracts/Skydive.swift).

For an explicit ongoing goal the helper adds an optional `continuousID` to each `desktop` action. A new ID must begin with a foreground `desktop_snapshot`. The desktop binds this ID to a process and focused Accessibility window across utterances. Control references expire on each new observation and write. Codex requests for this mode include the goal, recent fragments of that same task and the current observation. A stop revokes the pending turn and discards queued material.

A missing desktop reply ends the session after 45 seconds with reason `unavailable`. See the [session tests](../../tests/OpenHootCoreTests/SkydiveSessionTests.swift).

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

For `task.archived`, the helper presents unfinished turns as interrupted or cancelled. It leaves saved revisions intact. When a waiting task or an unanswered question has an external arrangement, `task.external_may_be_active` includes its reference for manual verification. Local cancellation does not undo work in another service. Opening history never starts work, schedules a timer or requests an answer. A user can still explicitly open a supported local session or delete a record. An active turn keeps its session until it ends.

### Replies to a visible card

The app opens a dedicated microphone session with `review.speech.start`, `capturing: false` and a card. Starting dictation or another task suspends card listening. The helper rejects requests to share a capture, including requests from older clients. The app sends `review.speech.audio` for previews and `review.speech.clip` for the complete utterance. The helper sends `review.speech.partial` while listening and `review.speech.result` for the transcript. Missing text indicates a transcription failure. Blank text leaves the card listening.

The first nonempty final transcript produces one `review.speech.decision` with the same session ID and text. The app retires that session with `review.speech.stop` before delivering the reply. It ignores stale or duplicate decisions.

The helper assigns a fresh UUID (`ask.id`) each time a task asks a question. A `task.reply` echoes that UUID as `questionID` alongside the task ID, revision and answer. The helper ignores replies for a previous question, even if the revision is unchanged. A `replyKind` of `text` carries literal words, including `keep-waiting` and `stop-waiting`. Only `option` selects a waiting control. Older clients omit both new fields and retain the original button behavior. Run now still omits the answer and both new fields.

- For an agent question (`kind: "question"`, `freeAnswer: true`), the helper returns `answer` directly. The agent receives the question, ordered choices and reply.
- For OpenHoot’s waiting question, `option` identifies a built-in control by zero-based index. The app maps it to `keep-waiting` or `stop-waiting`. Any other nonempty reply continues the task with the person’s words.
- For a Computer Use confirmation, only `confirm` approves the pending step. The connector returns `user_reply` for `answer` and `action_declined` for `cancel`. Both are tool results without approval. Spoken responses include the original `userReply`. Withdrawing the card cancels the tool call.

If classification fails or times out after transcription, the app uses `answer`. It also decodes the older `unclear` and `unavailable` decisions as `answer`.

### Request tracking and agent setup

The optional `wake.captureID` echoes the capture ID only to the client that started the request. The app can insert a spoken task reply only into the original control of the matching capture while it still has focus. A later screen-context lookup cannot change the destination. A `wake` includes its `id` and an optional `pendingWakeIDs` list of earlier requests whose detection or deferred dispatch can still arrive. An absent list means no pending requests. A `dispatch` cue for a spoken follow-up keeps its original `wakeID` even when the agent describes the action after `openhoot.task.ended`. The app uses these local IDs to keep the original sharing choice through overlapping requests. Only a new wake can start a new association. The IDs never go to PostHog.

A reply from a task card and a standalone retry both lack a `wakeID`. For a card reply the helper publishes a running task with `clarificationAnswer` before the dispatch cue, even if the agent supplies the description later. The app uses the presence of that field to keep the original task’s sharing eligibility. Only an independent retry can start a new attempt under the current sharing choice.

The helper selects a command automatically on each `executors.check`. It tries the CLI in ChatGPT.app or Codex.app, or the Anthropic-signed Claude Code copies managed by Claude Desktop. A saved standalone path comes next, followed by the login shell’s PATH, the helper’s PATH and known installation directories. After a successful `--version` check, it checks that command’s login. Only an explicit signed-out result prompts sign-in. A login error never switches binaries or triggers a trial request.

An `unchecked` snapshot reports the saved location without verifying it at startup. Checks and launches verify desktop executables before use. When a check changes the selected copy, the old version and verification time do not carry over. A check with no working copy reports `missing`. The app presents subscription choices only.

The app uses `GET /api/models/intent/<agent>` or `GET /api/models/intent/<agent>/<request-uuid>` to read the CLI model catalog. Both require the launch token in `x-openhoot-local-token`. The request ID allows a second read for Claude model details. The standalone helper provides no catalog.

## Local inspection

[CoreHTTPRouter](../../packages/core/src/OpenHootTransport/CoreHTTPRouter.swift) handles read-only HTTP requests. `/health` exposes build and process information. `/debug` serves the bundled diagnostics page. Its tab icon at `/debug/icon.svg` and header logo at `/debug/mark.svg` both use `image/svg+xml`. `/api/trace`, `/api/diagnostics/live` and `/api/diagnostics/runs` expose local diagnostics. `/api/tasks/` paths read saved revisions and call details. Keep their contents private. The app’s local HTTP client refuses redirects.

## Verification

Build the matching helper and run the [transport tests](../../tests/OpenHootTransportSmoke/main.swift) from the repository root.

```sh
bash scripts/lib/swift.sh build --product OpenHootCore
bash scripts/check.sh transport "$(bash scripts/lib/swift.sh build --show-bin-path)/OpenHootCore"
```

The checks exercise the real helper with a temporary data directory, including the parent pipe, frame handling, origin checks, missing models and shutdown.
