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

An optional `incomplete: true` marks a recoverable failure after some words were confirmed. Its absence means false. The app can keep that text for ordinary dictation. A live voice instruction or correction discards partial, failed or stale output. When a provider allows recovery and there is no follow-up target, the legacy one-shot detector can still process confirmed words. Unplaced partial text cannot launch a fallback task.

For ordinary dictation, the helper can include optional integer milliseconds in the local `dictation` message. `recognitionMS` sums time spent processing audio and finishing the stream. It can accompany the complete raw text while polish is pending and the final text. On the final message, `polishMS` sums the durations of paragraph calls that returned an edit, including an empty edit. If all calls failed or were skipped, the field is absent. A partial failure can produce both `polishFailed` and a timing for the completed calls. Sensitive and discarded results omit both fields. A missing field means the stage was skipped or its duration is unavailable. Older messages still decode. The app can include these values in [optional usage sharing](../guides/posthog.md#dictation).

A missing or invalid recognition model leaves capture off and reports a problem. Saved records are delivered separately from the active capture. The helper restores older tasks into history without scheduling them. Offline capture keeps the legacy fields `network` and `lagMs` at `good` and `0`. Older values remain decodable. Recognition errors still use the capture problem fields.

<a name="openhoot-tasks-and-agents"></a>
<a name="voice-tasks-and-agents"></a>

## Voice Assistant and agents

Only an app-hosted helper accepts Voice Assistant sessions. The desktop owns the network connection to OpenAI, holds the account in Keychain and invokes Computer Use in process. A separate private pipe can supply or revoke the loopback endpoint for older agent tasks. The WebSocket cannot supply connector bindings.

| Direction | Message | Meaning |
| --- | --- | --- |
| App → helper | `voice.session.start` | Open one conversation or explicitly resume its microphone with a new capture ID. |
| App → helper | `voice.session.finish` | Drain confirmed tokens for the last utterance and close the microphone. |
| App → helper | `voice.session.mute`, `voice.session.end` | Drop the microphone capture or end the entire conversation. |
| App → helper | `voice.session.hold` | Group speech boundaries. |
| Helper → owner | `voice.session.request` | Deliver a provisional or confirmed input, a card reply or a stop. |
| Owner → helper | `voice.session.response` | Acknowledge a revision and report progress, a checklist, a visible card binding or a result. For the current confirmed revision, `waitingForIdle` reports when the desktop yields or resumes. Acknowledged confirmed work has no helper completion deadline. Cancellation and disconnect still apply. |
| App → helper | `voice.session.text` | Send text to the same conversation, including while muted. |
| App → helper | `voice.session.control` | Compatibility response for earlier clients. Current voice sessions use native action reviews. |
| Helper → app | `state`, `dictation`, `task` | Session state, the owning app's local draft and the conversation's task card. |
| App → helper | `capture.start` with `kind: "task"` | Legacy one-shot input. The current Mac helper refuses this with a state error. |
| App → helper | `capture.hold`, `capture.screen`, `capture.stop` | Listen through pauses, supply permitted window context or finish capture. |
| Helper → app | `transcript`, `dictation` | Publish task sentences. The starting app can also request the full draft by including a capture ID. |
| App → helper | `review.speech.start`, `review.speech.audio`, `review.speech.clip`, `review.speech.stop` | Start a spoken reply for a question or confirmation card, send audio for that session and stop listening. |
| Helper → app | `review.speech.partial`, `review.speech.result`, `review.speech.decision` | Return draft text, the transcription result and the model’s interpretation to the owning client. |
| App → helper | `executors.check`, `executor.select`, `executor.login`, `executor.loginCode`, `executor.cancel` | Check an installed agent, select a binary or manage its sign-in. |
| App → helper | `executor.prefer`, `executor.setModel`, `models.intent.changed` | Choose the executor, change execution model or tuning, or refresh the separate intent selection. |
| Helper → app | `wake`, `openhoot.task.ended`, `cue` | Identify a request, its detection outcome and the tasks it dispatches. |
| Helper → app | `executors`, `task`, `openhoot.task.input` | Report setup, task progress or a request to insert text. |
| Helper → speaking app | `openhoot.task.guided` | Acknowledge a correction from a normal voice request using `wakeID` and `taskId`. The original task keeps its revision. |
| App → helper | `task.steer` | Submit one task card’s live instruction for a specific revision and turn. |
| Helper → requesting app | `task.steered` | Return `requestID` and `outcome` without the instruction or image. |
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

### Live instructions

The app-hosted helper advertises `state.supportsVoiceSession` and `state.supportsDesktopVoice`. The current desktop checks both the helper capability and the selected ChatGPT model before listening. Only the client that started a session can send session controls, audio, observations or a stop for its live task. The app never opens a microphone in response to a snapshot. The standalone helper does not offer this capability.

| Input | Fields and semantics |
| --- | --- |
| `voice.session.start` | `id` and `captureID` are nonempty strings of up to 128 UTF-8 bytes each. The conversation ID stays fixed. An unmute requires a fresh capture ID. Wait for a matching active state. |
| `voice.session.hold` | `captureID`, `held`. While held, final text across pauses belongs to one input. Releasing never promotes provisional text. |
| `voice.session.frame` | Compatibility input with capture ID, sequence, time and an optional window image. Current desktop builds keep observations in memory and do not send this message. |
| `voice.session.text` | `id`, UUID `requestID` and `text`. A repeated ID cannot dispatch twice. The input limit is 128 KiB of UTF-8. |
| `voice.session.control` | `id`, UUID `requestID` and boolean `allow`. Only for earlier control requests. Current desktop sessions never use this message for native confirmation. |
| `voice.session.finish` | `id` and active `captureID`. Stop listening and drain the recognizer. Only successful final tokens can commit. Failure, cancellation or a stale capture discards the tail. |
| `voice.session.mute` | `id` and active `captureID`. Discard open speech and revoke queued pictures. |
| `task.cancel` | The owning client can stop this session’s task ID. The conversation remains available if the thread was established. |
| `voice.session.end` | `id`. Discard outstanding input, revoke pictures, cancel the turn and close the microphone. Disconnect has the same effect. |

While a voice session is muted, its owner can start an ordinary dictation with `capture.start` and `kind: "dictation"`. Dictation has its own capture ID. Its drafts, raw polish input and final text return only to the initiating connection, even if the session ends before the result arrives. The helper ignores ordinary start and stop requests from other clients during the session. A second tap discards the provisional dictation before `voice.session.start` resumes the same conversation with a fresh capture ID. Dictation never supplies agent input.

The desktop sends 16 kHz mono PCM16 in 20 ms packets for voice sessions. Ordinary dictation and reply listeners keep their 100 ms packets. At the end of a successful capture, confirmed tokens can be handed off even when the recognizer closes without an endpoint marker. Unconfirmed tokens never become authoritative.

With a streaming recognizer, stable prefixes can reach the desktop before an endpoint. A conflicting stable prefix supersedes the previous draft. During a confirmed turn, only final words steer the worker. Speech holds writes except for an eligible initial app launch in Dev. Its local ticket is restricted to the exact bundle identifier on the current revision and cannot be used for navigation, keys or pointer input. An empty endpoint or mute releases that hold. Only a confirmed utterance creates or updates the task. The helper can reserve the task ID earlier.

Both directions carry a `voice` object with `address` containing `session` (the live ID), `turn` (a UUID) and `revision` (the monotonically increasing input number). The owner and the exact address must match. Use the Codable [wire types](../../packages/core/src/OpenHootContracts/VoiceRequest.swift) for the associated values.

| Direction | Body | Semantics |
| --- | --- | --- |
| Helper to app | `command.input` | `text`, `draft` and optional `utterance`. A draft and its settled replacement share the utterance number. Input may steer an existing turn. |
| App to helper | `event.received` | Accept delivery before returning any other event. The helper can now dispatch the next queued revision. This receipt does not confirm an action. |
| App to helper | `event.progress`, `event.plan` | A short progress line or an ordered checklist with at most one step in progress. Empty progress messages leave the visible text unchanged. |
| App to helper | `event.listen` | Bind a fresh `card` UUID and the current `captureID` to a received, settled input. The helper ignores a request during an utterance or pending steer. |
| App to helper | `event.stopListening` | Detach the matching card and discard a partial answer. |
| Helper to app | `command.reply` | Return one confirmed `text` to the owning desktop with its `card` token and `captureID`. A reply does not increment the input revision. |
| App to helper | `event.cancelled` | Stop the current turn after a cancelled question or refused action. The voice session stays open. |
| App to helper | `event.completed`, `event.failed` | Final result or failure text. Provisional input cannot produce a successful task. |
| Helper to app | `command.stop` | Retire the addressed work, including a pending review. Missing delivery receipts and abandoned drafts time out without replay. |

OAuth tokens, tool arguments and automatic screen images stay out of these messages. A desktop session is recorded with executor `openhoot`. A card from a closed session cannot reopen a CLI thread.

`state.voiceSession` carries `id`, optional `captureID` (absent when muted), optional `taskID`, input `revision`, `pending`, `speaking`, `working`, optional `notice` and optional `receivedTextID`. The last field acknowledges local receipt. Desktop delivery can still be pending, rejected or uncertain. The optional `preparingRevision` identifies the current accepted draft eligible for observation and restricted preparation, including app activation and blank-tab navigation in Dev. An unsent or retired revision carries no such authority. A model-authored `plan` with `planRevision` belongs to the matching input revision. Each entry has `step` and `status`. No plan entry starts a separate executor.

The optional `replyCardID` acknowledges the listening window for one visible question or native review. While bound, `dictation` still carries the owner's partial transcript. A final answer can only reach the matching card and microphone in this turn. Speech for the card leaves its suspended review intact. A hidden card, ordinary steering or a changed capture invalidates that route.

The earlier `event.authorize`, `command.authorization`, `controlRequest` and `controlAllowed` fields remain decodable. The current desktop never requests a blanket grant or uses those fields to permit a native action.

The optional `state.voicePending` marks speech, undelivered guidance, a draining executor or a legacy request being recorded or finalized. An idle, open microphone by itself does not block tools. A menu or a local send can extend the desktop hold. The app invalidates earlier operations and blocks ordinary writes until the hold clears. While speaking, the only permitted input action is `act` with exactly `action: scroll_to`, an existing `element` and `draft` equal to `preparingRevision`. The current voice session must have completed a native action on this connection. Releasing the hold invalidates the draft ticket. Ordinary dictation has no effect on this flag.

### Task card instructions outside a live session

A running local task in a snapshot or `task` event may have a `steeringID`. The value is opaque, changes with the active Codex turn and disappears when the turn ends. The app retires the old draft, recording and attachment when this value or the task revision changes. The helper never saves the identifier to the task ledger.

`task.steer` carries `id`, `revision`, `steeringID`, `requestID`, nonblank `text` and an optional base64 `image`. Text is limited to 128 KiB of UTF-8. The JPEG is limited to 700,000 bytes before base64 encoding and needs a current Computer Use grant for that turn. The encoded message must fit within 1 MiB. A request ID is 1–128 UTF-8 bytes. The helper retains up to 256 distinct requests per live turn and rejects overflow. A repeated ID returns its first result, including after a newer instruction.

| `task.steered` outcome | Meaning |
| --- | --- |
| `accepted` | Codex acknowledged the expected turn. Execution may still be in progress. |
| `unavailable` | The task, turn or required image grant was unavailable. |
| `rejected` | Validation failed, another instruction was pending or the agent refused the instruction. |
| `unconfirmed` | The pipe closed, the response was ambiguous or the five-second acknowledgement timer expired. |

The desktop marks an unanswered delivery as uncertain after ten seconds. Neither side automatically resends. A correction from a normal voice request uses the same turn checks. The helper broadcasts `openhoot.task.ended` with `dispatched` true after acceptance, then sends only the owner `openhoot.task.guided`. Errors appear in state. No new dispatch cue accompanies the receipt.

## Local inspection

[CoreHTTPRouter](../../packages/core/src/OpenHootTransport/CoreHTTPRouter.swift) handles read-only HTTP requests. `/health` exposes build and process information. `/debug` serves the bundled diagnostics page. Its tab icon at `/debug/icon.svg` and header logo at `/debug/mark.svg` both use `image/svg+xml`. `/api/trace`, `/api/diagnostics/live` and `/api/diagnostics/runs` expose local diagnostics. `/api/tasks/` paths read saved revisions and call details. Keep their contents private. The app’s local HTTP client refuses redirects.

## Verification

Build the matching helper and run the [transport tests](../../tests/OpenHootTransportSmoke/main.swift) from the repository root.

```sh
bash scripts/lib/swift.sh build --product OpenHootCore
bash scripts/check.sh transport "$(bash scripts/lib/swift.sh build --show-bin-path)/OpenHootCore"
```

The checks exercise the real helper with a temporary data directory, including the parent pipe, frame handling, origin checks, missing models and shutdown.
