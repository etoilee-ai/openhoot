# App and helper protocol

The Mac app and the bundled helper ship together. [Contract.swift](../../packages/core/src/OpenHootContracts/Contract.swift) defines message encoding and decoding. [CoreServer](../../packages/core/src/OpenHootTransport/Server.swift) accepts connections on `127.0.0.1` only. Loopback is a connection back to the same machine.

## Startup and shutdown

1. The app launches the bundled `OpenHootCore` with a data root, a local port and `OPENHOOT_PARENT_PIPE=1`. The helper claims its storage directory before opening local records.
2. The app writes a newline-delimited bootstrap message to the child’s standard input. The temporary `localToken` binds that helper session to this launch. Keep the pipe open for the lifetime of the app.
3. The helper reports its process ID and listening port on standard output. Port `0` lets macOS assign a port for an app-hosted helper. The default installed port is `47601`.
4. [CoreClient](../../packages/desktop/src/OpenHootClient/CoreClient.swift) connects to `ws://127.0.0.1:<port>/openhoot` with `x-openhoot-local-token`. An incorrect or absent token fails the upgrade when the parent has supplied one. The app waits for a `snapshot` before treating the connection as ready.
5. Closing the pipe or terminating the helper stops capture, closes sockets and releases the port. A fresh launch uses a new session.

## Dictation

Text frames carry JSON messages with a `type` field. Audio frames carry binary samples. The helper limits incoming messages to 1 MiB. Audio alone cannot start capture. The helper accepts only `dictation` and `task` for the required `kind` in `capture.start`. It ignores missing or unknown kinds and retired hotword, `meeting.summary.retry` and meeting deletion commands. Subscription sends no dictionary or meeting records.

| Direction | Message | Meaning |
| --- | --- | --- |
| Helper → app | `snapshot`, `state` | Initial and updated capture state, capabilities and problems |
| App → helper | `models.dictation.changed` | Refresh the saved local selection |
| App → helper | `capture.start` with `kind: "dictation"` | Start a capture. The request may include an ID, sensitive-field flag, system audio selection and either `astraReview` or `localRiskOnly`. The app sets the sensitive flag for both sensitive and inconclusive initial focus checks. |
| App → helper | `capture.audioEvent` | Report a device or audio-engine change |
| App → helper | `capture.stop` | Finish the recording. Set `discard` to cancel it. A dictation ID scopes cancellation to one recording. |
| Helper → app | `dictation` | Draft, final text or a stable prefix requested by a legacy client |

A `capture.stop` message with `discard: true` and a nonempty dictation `id` cancels only that connection’s matching dictation, whether queued, recording or finishing. Cancellation can arrive while the app is still preparing vocabulary. A queued start is dropped. An active dictation closes without a final recognition pass or polish. A late stop for that ID cannot stop a later recording with a different ID or a spoken task.

A scoped stop with spellings carries the dictation `id` and an array of current editor spellings in `vocabulary`. The app can include a second array of saved dictionary spellings in `savedVocabulary`. Even when only saved spellings are available the app sends an empty `vocabulary` array, so an older helper still recognizes a scoped stop. A plain stop remains unchanged. Discard takes precedence.

The helper stops only a matching dictation from the same connection. Hints apply only to the pending final window of an ordinary microphone recording. With `astraReview`, the helper accepts current editor and saved spellings. Without proofreading, supported local recognizers can still use saved spellings. The helper ignores current editor spellings in this mode. Using saved spellings requires no Codex connection, screen context, confidence score or cloud review. The helper checks the actual recognizer again after model loading in case it selected a fallback. Sensitive and unidentified destinations, system audio and `localRiskOnly` receive neither list.

Each array is validated independently. A malformed array is ignored without blocking the stop. Each spelling must be visible, contain at most 64 UTF-16 units and have no leading or trailing whitespace, control characters, default-ignorable scalars or special token opener. The two arrays together can contain at most 20 terms. If the valid arrays exceed that limit, only the current context is retained. Both arrays are transient and must stay out of logs and history.

The helper retains the optional `earlyReview` flag for compatibility. It defaults to false. The current desktop never requests prefixes or sends audio to Astra during recording. A legacy client can request `earlyReview` with `astraReview` for an ordinary physical microphone dictation with a nonempty ID. The helper excludes sensitive fields, system audio and `localRiskOnly`. Only the connection that started the capture can receive these separate `dictation` updates while recording. The outer `text` is empty and the event carries the capture `id` and a `reviewPrefix` object.

- `text` inside `reviewPrefix` is the cumulative first pass with standard spacing. It includes overlap-resolved words from the open paragraph, even with live text off. It excludes provisional words.
- `endSample` is the exclusive end of the last included speech on the 16 kHz input clock, counted from the start of this recording.

Clients must not display, insert or save a prefix as a draft. The current desktop ignores `reviewPrefix` events. The complete first pass and final event remain authoritative. Check the capture ID, sample bounds and prefix alignment against the complete first pass before using an early result. A legacy helper or an unsupported recognizer may provide no prefixes. Spellings supplied at stop never change an earlier prefix.

The optional `astraReview` flag defaults to false. The helper ignores it for sensitive destinations, system audio, non-dictation captures and requests without an ID. On an eligible request the helper asks the first recognizer for confidence. It sends only the owner the complete, spacing-formatted first pass with `polishing: true`. The app holds that draft for validation and timeout recovery. The helper runs the selected local polish model if enabled. The app inserts the final event’s text once. A polish failure leaves the available text and the original recognition risk eligible for review. Only the owner can receive the following optional fields on that event.

- `reviewRisk` contains the recording risk in `score` and up to three `suspects`. Each position has an inclusive `startUTF8`, exclusive `endUTF8` and estimated `risk`. Scores are in [0, 1]. Offsets address the formatted first pass before polish. A missing or invalid score skips cloud review. English recognizers send an optional `threshold` in (0, 1]. The desktop treats a score at or above that value as a locally flagged result. An invalid threshold fails closed. With this field absent, Chinese and automatic modes and older helpers retain the 0.6391434499231643 threshold. Only in this legacy mode, below that threshold, the optional boolean `englishTermReview` is true only for a [locally flagged English term](../design/core/behavior.md#capture-and-text) in mixed Chinese and English. For a term-based decision the client requires a nonempty list of suspects or `localWindowEvidence: true`. The helper sets that optional field only when it verifies a qualifying position within an original decoder window but cannot align it in the merged first pass. Neither the flag alone nor a missing score can trigger review.
- `reviewTranscript` is the original recognition before display spacing. Only a complete result flagged by the helper includes it. The desktop checks this field against the first pass locally, ignoring display whitespace. The desktop can send its final draft and recording for review after posting the paste shortcut, even if the editor cannot confirm delivery. The desktop must verify the exact text before replacing it or undoing a change.

The helper has no remote client. The desktop manages the proofreading switch, its in-memory audio buffer and [proofreading requests](../guides/usage.md#proofreading). In ordinary fields with Luna enabled, every eligible, scored draft starts concurrent text and audio checks after the paste command, regardless of the risk flag or screen availability. For an unflagged result, the desktop uses the owner-only first pass from the same capture because the final packet omits `reviewTranscript`. Both reviewers receive the inserted draft and all enabled dictionary spellings, including automatically added names. The list excludes aliases and disabled entries. The helper’s 20-term limit applies only to local recognition.

Luna also receives the first pass. By default, Stable and Preview can send Luna [unredacted visible text](../guides/usage.md#dictionary) from the entire original window. The helper receives no screen images or surrounding lines. Astra receives the complete recording once and can receive up to 20 verified nearby names. The desktop marks exact dictionary matches in the draft for Astra and excludes surrounding screen lines.

If Luna clears the draft, the desktop keeps any valid text edits and discards the audio result. If Luna requests verification, the desktop combines compatible edits. If Luna fails, only a locally flagged draft can use the concurrent result. With Luna disabled, only locally flagged drafts can start audio review. These decisions and any [background classification of private names](../design/core/behavior.md#capture-and-text) require no additional helper messages. When the helper uses private spellings, only the initiating connection receives the final event. Cancelled, failed and incomplete recognition cannot request review. A late reply never causes a second insertion.

The optional `localRiskOnly` flag defaults to false. It applies only to microphone-only dictation with `sensitive: true` and a capture ID. Only the connection that started it receives drafts and the final text. The recognizer may attach `reviewRisk` to a complete, nonempty final result. Its offsets refer to the formatted final text. There is no extra transcript, `polishing` event or timing sample, even if the score exceeds the threshold. The helper stays offline and ignores `astraReview` even if both flags arrive together on a sensitive capture. For [unidentified fields](../guides/usage.md#proofreading-without-readback), the desktop checks the original destination, input monitoring, the proofreading switch and the Codex connection. An eligible final result with a valid score goes to Luna at any risk level. The desktop omits saved spellings and waits for Luna to check the unchanged draft after paste. It sends audio only on referral or, if there is no Luna decision, for a locally flagged draft. Only [whole-window OCR](../guides/usage.md#dictionary) can supply screen text to Luna after the destination checks. The helper receives no window content and runs no polish. History and automatic learning stay off. Detected password fields and secure input remain excluded.

For ordinary dictation, the helper can include optional integer milliseconds in the local `dictation` message. `recognitionMS` sums time spent processing audio and finishing the stream. It can accompany the complete raw text while polish is pending and the final text. On the final message, `polishMS` sums the durations of paragraph calls that returned an edit, including an empty edit. If all calls failed or were skipped, the field is absent. A partial failure can produce both `polishFailed` and a timing for the completed calls. Sensitive and discarded results omit both fields. A missing field means the stage was skipped or its duration is unavailable. Older messages still decode. The app can include these values in [optional usage sharing](../guides/posthog.md#dictation).

A missing or invalid recognition model leaves capture off and reports a problem. Saved records are delivered separately from the active capture. The helper restores older tasks into history without scheduling them. Offline capture keeps the legacy fields `network` and `lagMs` at `good` and `0`. Older values remain decodable. Recognition errors still use the capture problem fields.

## Meetings

When helper state advertises `supportsMeeting: true`, the app can send `meeting.start` with a new UUID in `id`. Only that connection and ID can send audio or stop the session. The helper acknowledges the start with an empty `meeting.update` or rejects it with `ended: true` and a `problem`.

- `meeting.audio` carries `id` and base64 `pcm` in a JSON frame. Each 16 kHz frame contains two signed little-endian 16-bit samples, microphone first and mixed system playback second.
- `meeting.stop` carries `id`. The helper stops accepting audio and drains the local recognizer once. Disconnect cancels the stream.
- `meeting.update` carries a [meeting](../../packages/core/src/OpenHootContracts/Meeting.swift) value with `id`, `turns`, `ended` and optional `problem`. Turn times use milliseconds on the shared sample clock. The sources identify devices, so system playback can contain several speakers.

Append confirmed turns and replace all previous drafts on each live update, even when `turns` is empty. A single audio packet can yield several batches. An update includes all new confirmed turns and only the latest draft set. The last update has `ended: true`. On success the app drops any remaining drafts. If recording or transcription failed and the last update has no turns, the app keeps the latest drafts in the interrupted note. Drafts never go to the agent.

Only the owner receives updates. The app stores notes locally. Meeting audio and text stay out of dictation, proofreading, tasks, diagnostics and subscription snapshots.

Only the app-hosted helper advertises `supportsMeetingGeneration: true`. Both ends require `hasExplicitPreference: true` in the executor snapshot and a saved, verified sign-in for the selected agent. A restored sign-in remains eligible until a new check starts. Setup discovery alone cannot enable generation.

- After recording and transcription finish, `meeting.generate` carries a `request` with a fresh UUID `id`, the chosen `agent`, final `transcript`, `thoughts` and Boolean `title` and `summary` flags. The text limit is 96 KiB combined in UTF-8. The helper accepts up to two concurrent requests with a 90-second deadline. It sends text over a private pipe to the selected CLI, which may use a cloud model.
- Only the requesting connection receives `meeting.generated`. The `meeting` field contains the request `id` and the requested fields as strings. An ID alone signals failure or cancellation. The app keeps the previous note.
- Only the owner can send `meeting.cancel` with that `id`. Disconnect, helper shutdown, loss of agent readiness or a new recording also cancels pending work. No request runs automatically on reconnect.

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
