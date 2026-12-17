# Voice decisions in one live session

This design covers the second revision of the [voice task loop](voice-tasks.md). It keeps the existing island, shortcuts, microphone controls, questions and native reviews. The helper still runs local recognition. Only the desktop talks to the signed-in model and owns the Mac connection.

## Confirmation in local development

In OpenHoot Dev (`ai.adastralab.openhoot.dev` with the development environment), a settled voice turn runs without OpenHoot operation confirmations. This includes clicks, gestures, keyboard input and batches, including actions that may send, delete or purchase. The model is instructed to act only on explicit user intent. It can still misinterpret speech or screen content. Use the Dev build with that risk in mind.

The app removes the `confirm` command and `approval` arguments from the model vocabulary and rejects them at dispatch. A native, per-invocation flag selects direct execution. It cannot be set through tool JSON. The app never simulates an approval or issues a token for these calls. A question can collect a missing detail, such as the recipient. It cannot grant permission.

Draft speech remains restricted. Native target validation, physical input interruption, access revocation, secure fields and macOS privacy permissions still apply. The standard review rules below continue to cover release builds and external MCP calls.

## Ownership and timing

The speech recognizer, window sampler and model can make progress independently. One foreground turn owns the right to issue an input. A turn has a session, a monotonically increasing speech revision and a desktop connection. Each observation has a local view ID. An outstanding direction is also bound to a single document, window, focus and visual region. These bindings stay local.

| Signal | Work that can start immediately | What must wait |
| --- | --- | --- |
| Speech starts | Hold ordinary input and collect speech and window updates. Reuse the existing connection. | A pending action waits for the owning revision to settle. |
| Stable partial words | In Dev, let the model prepare a named app or an explicit homepage in a blank tab. Keep the newest growing prefix. | The current speech ticket must still match. Drafts cannot authorize general input. |
| Confirmed words | Retire the previous decision, keep the user's history and let the model interpret the correction. | Any already posted input must retire before the new turn writes. |
| A relevant frame changes while deciding | Retire the pending prediction, observe the same verified window again and request a new decision. | The old answer cannot produce input, progress, permission or successful completion. |
| Physical input or lost focus | Wait for physical input to subside. Return the observed outcome or a missing-target receipt to the model. | A new decision is required before writing after a failed action. |
| One input posts | Consume its view and track the actual effect, including an unchanged result. | A dependent decision needs a frame displayed after that input. |
| End or disconnect | Stop sampling and cancel observation and inference. | No view or review transfers to another session. |

## Long tasks

Confirmed work stays on one worker until a result, a real blocker, cancellation, replacement or disconnect. There is no count of remaining operations, rejections or interruptions. While the user is active, the worker yields input. It observes again after release and never replays a pending gesture on a new view. A motion frame and a still picture may have different encodings. When the same window, document and target can be verified before posting, the executor can return a replacement view with no input sent. The next decision uses that image.

[VoiceContext](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceContext.swift) drops older complete exchanges and starts a new response chain to bound model input. It preserves the user's instructions and corrections, questions, latest plan, recent actions and latest visual evidence. A context rejection can trigger a smaller, self-contained request. This never resubmits a native operation. A transport failure with an unknown outcome cannot trigger that recovery.

### Recovery after speech or an ineffective action

A browser canvas can keep focus on the page itself. A live Chrome capture can use that page after checking the foreground application, focused window, bounds and document around the capture. This creates no dictation destination and exposes no text selection. When the desktop only has an Accessibility tree, unsuccessful presses are tracked against the original window and an unambiguous control, even after a fresh scan. Scroll verification can compare a narrower central pane in the same pair of images without sending another wheel event.

The desktop acknowledges a confirmed turn before waiting for the helper to release its speech hold. It binds the latest matching window capture only after release. A clarification retires the picture behind the card. The next turn requests a new foreground picture and only its matching local ticket can enable coordinates. An older draft cannot displace a usable frame.

An incomplete Accessibility focus result gets one independent read in the same window. Missing keyboard focus and a submitted press without a visible effect have different receipts. The former sends no input. The latter discards predicted actions and returns the post-action picture. The model can choose a safe physical click from fresh evidence after an ineffective Accessibility press. The device never translates an unknown outcome into an automatic second click.

[VoiceActionProgress](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceActionProgress.swift) keeps unsuccessful targets within this instruction across inspections and focus failures. It compares the window and document, normalizes pointer locations across capture sizes and recognizes unambiguous controls after renumbering. An unchanged failed click returns new evidence without posting it again. If the same dead end persists after replanning, the existing question card requests a different target. A correction, target change or successful alternative clears the corresponding history. There is no turn or task limit.

The click-through OpenHoot pointer shows voice targets without delaying the executor. A ripple marks a delivered click. The tip follows only posted drag points. The hit test can disregard that specific overlay while checking the real window under every point. Other panels still obstruct input.

### Interrupted drags

The native executor checks every planned point for obstructions before pressing the mouse button, then rechecks each point during the drag. After a press it always releases the button, including on interruption. A partial drag counts as an unknown change. The worker retires the old view, waits for the original window and Chrome document when applicable, and requests a new picture locally. An empty picture, an old view ID or another window cannot release the worker. The model receives the verified picture with the original call receipt and decides what remains. Neither the read nor the interrupted stroke is evidence of completion. Stop, a correction or disconnect supersedes recovery. Other uncertain operations keep their existing handling.

## Visual sampling and request construction

The microphone and the display have different clocks. The helper recognizes speech locally. The desktop preflights a bounded pool of sockets during speech. It can use the one whose handshake is already complete. [Speech projection](voice-tasks.md#streaming-speech) exposes stable partial words for preparation. A newly confirmed revision supersedes the previous worker and uses the conversation history. The model decides whether the words amend, continue or replace the task. Native code enforces ownership and permissions, without classifying the user's goal.

| Phase | What the desktop keeps locally | When it sends a model request |
| --- | --- | --- |
| Listening and speaking | In Dev, [VoiceSceneFeed](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceSceneFeed.swift) samples the foreground window during speech and active work. The nominal intervals are 200 ms while speaking and 200–350 ms while working. A significant transition advances the next check to 85 ms. A slow read never builds a backlog. | Drafts can include one read-only image. Speech checkpoints wait up to 150 ms for a recent observation. Silence without work does not initiate a model call. |
| Waiting for the first command | Keep the source frame, speech revision, owning request, window and capture generation local. Detect window changes and persistent changes in a downsampled image, including a dense patch smaller than the whole-window threshold. | A late first picture, a changed window or a stable transition can retire the old request. Only the newest decision may act. A burst of changes delays the next send without extending an obsolete command's authority. Receipts for previously submitted actions survive. |
| Missing window or AX result | Restrict fallback capture to verified surfaces in the foreground app. A composite with an overlapping dialog has no coordinate binding. A fresh verified single-window sample can be staged locally without displacing a view in use. | Send the new evidence with the next decision. Never manufacture a click target from a read-only image. An AX delivery acknowledgement without a verified effect requires a new decision. A definite unsupported action may use a rechecked mouse hit. An unknown outcome never authorizes replay. |
| Locating a surface | The native receipt includes a single full picture and a locally assigned view ID. | One general decision can identify an interactive area and choose the first key. |
| Waiting for a direction | [WindowMotion](../../../packages/desktop/src/OpenHootDesktop/WindowMotion.swift) requests up to 30 fps for one window with cursor and audio disabled. The app retains the newest complete sample. [VoiceWindowVideo](../../../packages/desktop/src/OpenHootDesktop/VoiceWindowVideo.swift) can keep this stream between adjacent keys for up to six seconds. | One image accompanies the pending decision. A new video frame alone never creates a queue of model calls. |
| Screen changes during inference | [VoiceDecision](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceDecision.swift) checks the region and large window changes. It samples the latest signal about every 32 ms, skips duplicate pixel comparisons and requires 50 ms of sustained change. | The desktop withdraws the old prediction, inspects the same window and uses a free connection for the fresh decision. A fresh response must identify the surface again. |
| Just before input | The native executor checks the device ticket, person, frontmost window, focus, document, secure entry, modifiers and latest visual signal. It consumes the view for one direction. | A new visual state can retire the proposal even after inference has completed. The executor returns fresh evidence and posts no key in that case. |
| After input | The display timestamp and delivery time must both follow the post. Changed frames need 64 ms of quiet and at least 95 ms total. Allow 225 ms for an unchanged scene or up to 420 ms for continuous animation. When there is no valid sample, or the only samples are unchanged and earlier than 95 ms, read the same window once more without replaying the key. | One new observation permits one new decision. An unchanged picture excludes the ineffective direction until the scene changes or a new inspection starts. |

[VoiceFrame](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceFrame.swift) crops only a directional continuation. The model supplies the area on the first full image, in thousandths of the image width and height. The crop includes a border of one eighth of the width and one sixth of the height, at least 24 pixels on each axis. It must be at least 128 pixels on both axes, occupy under 78% of the window and reduce JPEG bytes. The receipt, original bytes and region must all match. Otherwise send the full image. A lack of visible change and every eighth observation in a run also require a full image.

Chrome can append memory use and profile labels to an accessibility title while the capture API reports only the page title. Require a unique title and geometry match and check the front window ID. Retain profile and browsing context across accessibility reads. After a Chrome action, a temporary absence of a matching window can trigger one read-only retry after 65 ms if the original window and document are still verified. Ambiguity, permission loss and a different target prohibit that retry.

The crop changes only the picture for inference. Geometry, visual matching and permission checks always use the original view. A question mark, a proposed conclusion from a crop or an invalidated scene requires a new full-window observation. A shifted or missing window cannot inherit an input. Before reporting a full-window conclusion in a bound Chrome interaction, verify the document again and compare the relevant area with a fresh local picture. A mismatch requires a new decision. Physical activity follows the existing waiting indicator and automatic resume rules.

## Hints and model output

[VoiceHints](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceHints.swift) builds the general vocabulary from the [Computer Use manifest](../../../packages/connectors/src/OpenHootComputerUse/manifest.json) and the turn's permitted commands. [VoiceDirective](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceDirective.swift) parses completed output. Hints describe the observation and available actions. They do not choose a user intent or derive a move. The model receives the user's words, the active application's context, a current picture when permitted, and the last verified operation and its effect. A directional turn excludes choices that produced no effect on the same view. The model selects the next direction from the pixels. There is no game solver, page-state feed, keyword routing or local sequence of predicted directions.

| Context | Returned instruction | Local handling |
| --- | --- | --- |
| General | A single object with `op` and `value` | Parse the operation and check arguments against the current tool contract. Keep optional `say` text separate. |
| Read | `observe`, `inspect`, `find_elements` | Attach local identities to observations. Treat screen content as untrusted. |
| Wait and content | `wait_for`, `read_content`, `write_content` | Preserve scope and native checks. Reading with synthetic input is still subject to the input gate. |
| Plan | `session_plan` | Replace the session checklist. A plan has at most one active step and cannot execute a job. |
| Reviewed operations | `gesture`, `computer_actions`, `preview_commands`, `computer_commands` | Keep the [existing review and preview rules](voice-tasks.md#screen-and-interaction-tools). Directional control cannot issue a batch. |
| Act | `open`, `act`, `type_text`, `press_key`, `visit_homepage` or an existing reviewed action | Revalidate the target and preserve native reviews. The general review path remains distinct from directional input. |
| Enter directional control | `{"op":"steer","value":"R 120,100,800,900"}` | Bind one arrow and a normalized left, top, right, bottom rectangle to the current full-window picture. The rectangle cannot specify a click. |
| Directional continuation | Exactly one of `L`, `R`, `U`, `D` | Reject multiple moves, hidden arguments, stale IDs and directions known to be ineffective. |
| More context | `?` | Leave directional mode and inspect a full view. |
| Clarification or review | `ask`, `confirm` | Route through the existing card and its owning turn. |
| Finish | `voice_reply`, or `DONE result` / `BLOCKED reason` in directional mode | Require evidence for performed work. A partial stream cannot finish the task. |

Only a completed, well-formed response can authorize consideration of a command. The model cannot nominate the native view for a direction. A model answer alone is never evidence that an action ran. After an ambiguous write, inspect before continuing. Never replay a possibly delivered input.

## Transport and verification

The desktop uses [Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference) and persistent [Responses WebSockets](https://developers.openai.com/api/docs/guides/websocket-mode). Terra uses `reasoning.effort = none` and no function tools for control. The card classifier remains isolated. The app never sends a continuous microphone or video stream to this endpoint.

The API documents [parallel conversations](https://developers.openai.com/api/docs/guides/websocket-mode#run-conversations-in-parallel) with distinct `stream_id` values. The tested sign-in route rejected that field with status 400 before generation. An untagged control succeeded. Two untagged connections delivered overlapping text deltas with independent, correct replies. This measures delivery at the client. The [routing and concurrency checks](../../../tests/voice/README.md) can retest this behavior as the service changes.

[VoicePredictions](../../../packages/desktop/src/OpenHootDesktop/Voice/VoicePredictions.swift) limits concurrent predictions to the pool size, one per connection. The default ceiling is four. A static screen needs only one decision. Set OPENHOOT_VOICE_CONCURRENCY to 1, 2, 3 or 4 to compare limits in development. Only the newest can advance the session. A change of scene or speech revision revokes the old result immediately. An unsent request is cancelled. An already submitted request can drain for up to 1.5 seconds while another connection works. If the pool is full, the latest revision can reclaim the oldest retired slot. A retired result cannot emit progress, retry, commit an action or extend conversation history. Ending the session closes all connections. Native effects still have a single owner and a replacement worker awaits any pending native operation.

The desktop prefers a connected socket and preserves the current one during ordinary steps. During sustained visual interaction it replaces an idle spare after 25 seconds, alongside the next decision. Preflight sends only a WebSocket ping. Speech drafts and card replies also use this pool. A single decision never fans out to multiple sockets.

[VoiceSocket](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceSocket.swift) continues ordinary calls with `previous_response_id` when the previous receipt, connection and speech revision still match. It rebuilds after ten responses. A located directional step or a full reinspection uses the same socket without a parent. [VoiceModelRequest](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceModelRequest.swift) distinguishes conversation from decoded instructions. Carry the user's words, corrections, questions and checklist plus the current observation. Older control outputs and their pictures stay out of that request even after repeated inspections. The local harness retains up to four operation and receipt pairs per continuous directional run.

An interruption after submission cannot silently replay a turn. The socket may repair a fully received but invalid direction once with a constrained schema. No key is posted during repair. Preflight failure before submission can use the existing HTTP stream. The [live test](../../../tests/voice/README.md) disables this fallback and counts every attempted model message, including repairs and rejected requests.

### Evidence required for a browser run

1. Use a clean offscreen profile. Send only the approved task and the test window. Keep scoring outside inference.
2. Match the source ID and JPEG to the current receipt. For a crop, recompute its bytes and compare the actual outgoing payload. Check one image, one decision, one matching key and a post-input sample. A withdrawn decision must lead to an inspection before any input.
3. Measure send to first event, send to first text, completion to key, key to visual feedback and the full interval between keys. Include rejected or retired work in elapsed time. A service event is not necessarily generated text.
4. Verify the game end and score independently. A visible change is distinct from a valid move according to the game. Score and latency vary across runs.

[Decision tests](../../../tests/OpenHootAppTests/VoiceDecisionTests.swift) cover late replies, image identity, repeated full inspections, retained corrections and window changes. The [event audit](../../../tests/voice/audit.mjs) validates the isolated run offline. A browser run cannot verify a physical microphone, global shortcuts, Accessibility focus or ScreenCaptureKit on a personal desktop.
