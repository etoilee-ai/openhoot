# Voice sessions

[Using Voice Assistant](../../guides/usage.md#voice-assistant) · [App and helper protocol](../../contracts/app-helper.md#live-instructions)

A person opens one conversation and stays in it until they end it. The first confirmed utterance starts one task card. A follow-up can interrupt that turn or continue its saved conversation. The selected agent decides what the person meant, which steps to keep and what to do next. The helper controls delivery and cancellation. It never dispatches the entries in the plan as jobs.

## Lifecycle

```mermaid
sequenceDiagram
    participant Mac as OpenHoot on Mac
    participant Core as Local helper
    participant CLI as Selected agent
    Mac->>Core: Start one conversation and microphone capture
    loop While the microphone is open
        Mac->>Core: Local PCM and permitted window samples
        Core-->>Mac: Speech hold and live text in the task capsule
        opt Stable text and a compatible Codex executor
            Core->>CLI: Replaceable speech draft and latest changed image
            CLI-->>Mac: Inspect or preview the target through Computer Use
        end
        Core->>CLI: Confirmed utterance and recent observations
        CLI-->>Core: Progress and result in the same thread
        Core-->>Mac: Update the single task card, keep listening
    end
    Mac->>Core: End session
    Core->>CLI: Cancel remaining work and release tools
```

[VoiceControls](../../../packages/desktop/src/OpenHootApp/VoiceControls.swift) uses the existing [task capsule](../../../packages/desktop/src/OpenHootViews/DictationBar.swift), island and task card. The capsule shows the listening waveform and the optional live caption. Only a local start or unmute opens the microphone. [VoiceLifecycle](../../../packages/core/src/OpenHootApplication/Capture/VoiceLifecycle.swift) binds the session to its connection. Each unmute uses a new capture ID. A state update or a saved task cannot open a microphone.

**Done, hand it to OpenHoot** drains confirmed tokens and closes the microphone. **Mute** discards the unfinished utterance and revokes unsent samples. An unsent draft can be withdrawn without cancelling earlier submitted work. If a draft already reached the agent or is in flight, withdrawing it stops that turn. The conversation stays available if the thread is known. A submitted task can still use its authorized tools while muted. Ending the session or losing the connection drops pending input, cancels the active turn and releases the grant.

Shortcut routing follows the local microphone, including a pending permission prompt. A muted conversation keeps its thread and can accept an independent local dictation. The first tap starts dictation immediately. A second tap on the shared shortcut discards that dictation and resumes voice with a fresh capture ID. The helper routes dictation results only to the initiating connection throughout this handoff. Neither speech drafts nor window samples are sent to the task for a single tap.

## Streaming speech

[AudioSampleBoundary](../../../packages/desktop/src/OpenHootDesktop/AudioSampleBoundary.swift) switches from 100 ms to 20 ms packets for live voice at the capture boundary. Dictation, practice and reply listeners retain their original cadence. A partial packet from the previous capture cannot cross the handoff. Microphone recovery measures PCM duration so a shorter packet does not accelerate its silence timeout.

[VoiceCapture](../../../packages/core/src/OpenHootApplication/Capture/VoiceCapture.swift) keeps provisional and confirmed text separate. [SpeechProjection](../../../packages/core/src/OpenHootApplication/Capture/SpeechProjection.swift) compares two hypotheses at least 180 ms apart on the sample clock. It uses their common prefix at a character boundary, backs off an incomplete ASCII word and requires at least four characters. For a growing utterance, another update needs four additional characters and 1.2 seconds of audio. A rewrite can be sent after 480 ms. The first conflicting hypothesis immediately invalidates the previous target, even if its receipt arrives later. These checks measure recognition stability. They never classify intent or choose a tool.

In [live transcription](../../../packages/core/src/OpenHootKit/AudioStreamTranscriber.swift), Qwen Metal and windowed recognizers with partial results target a 560 ms first preview and a minimum 480 ms decode interval. Native streaming models can keep their own cadence. The [segmenter](../../../packages/core/src/OpenHootKit/SpeechSegmenter.swift) stops requesting speculative decodes after 128 ms of quiet while continuing to hold earlier actions. A short utterance ends after 520 ms of silence. The threshold drops to 420 ms after 1.5 seconds of voiced input. These thresholds exclude decoding, scheduling, provider and tool latency.

Only confirmed recognition tokens can submit an instruction. Holding the shortcut groups pauses and suppresses drafts to the agent. Releasing it never promotes tentative words. An explicit **Done** can submit confirmed text after a successful recognizer drain without a trailing endpoint marker. A failed drain, cancellation or stale capture cannot commit the tail. An oversized instruction is rejected in full.

## One executor

[VoiceSession](../../../packages/core/src/OpenHootApplication/Tasks/VoiceSession.swift) owns a bounded queue of up to 16 undelivered inputs. At most one turn runs and one correction is in flight. One unsent draft can be replaced behind it. Confirmed messages retain their order. An input revision identifies a snapshot. The first draft's revision identifies its utterance. A task revision identifies a turn on the card. One revision on that card can span many messages and several consecutive CLI turns. Scheduled wake-ups resume only after shutdown of the session executor.

| Event | Handling |
| --- | --- |
| First stable draft | Reserve an ID and open the selected conversation. Keep progress and preliminary replies out of the task store. Leave a previous result intact. |
| Later stable draft | Replace the previous text of that utterance. Send only the newest unsent snapshot. |
| First confirmed input | Start a turn or finalize the prepared turn. Publish one card with the confirmed instruction and the conversation identity. |
| More input during startup | Wait for a steerable turn or for that turn to finish. |
| Active Codex turn | Send [turn/steer](../../../packages/core/src/OpenHootExecution/CodexSteering.swift) with the exact thread and expected turn. A matching acknowledgement removes the message from the queue. |
| Agent answers a draft early | Keep the same reservation, card revision, thread and live Codex process. Wait without polling. If that process exits cleanly, leave the next input queued until the same thread can be resumed. |
| Address retired before the write | Continue on the next turn of the same conversation. |
| Rejected or uncertain delivery | Never replay an uncertain input. Report a missing final receipt. A failed draft still permits an authoritative final message. |
| Confirmed reply completed | Keep listening. The next input resumes the same thread. A later turn can use a new process. |
| Cancel task | Cancel pending work and the active turn. Keep listening if a conversation was established. A lost identity requires an explicit new session. |

The [Codex adapter](../../../packages/core/src/OpenHootExecution/CodexExecution.swift) asks the installed app-server for a read-only sandbox, disables shell, goal and multi-agent features for this conversation and registers a dynamic `session_plan` tool. It checks the resumed thread identity before sending input. These features depend on the installed CLI. The [Claude Code adapter](../../../packages/core/src/OpenHootExecution/ClaudeExecution.swift) disables built-in tools with `--tools ""`, uses strict MCP configuration and resumes the same session on the next turn. It cannot accept mid-turn steering. A queued correction blocks new desktop writes while it waits. The product uses the agent's account and provider connection.

No intent model or text classifier runs ahead of a live turn. Even an utterance such as “stop” goes to the agent in context. **Cancel task**, **End voice session** and **Esc** are direct local controls. Existing one-shot clients and older task cards retain their separate contracts.

## Model-owned plan

The [plan](../../../packages/core/src/OpenHootDomain/Tasks/VoicePlan.swift) is a session-local ordered list. The model can read or replace it with `session_plan`. Replacement carries a base version and at most 32 steps, each up to 240 characters. Status is `pending`, `inProgress` or `completed`. At most one step is active. A stale version yields a conflict and the latest state. Duplicate call IDs do not advance the version twice. A newer input retires the earlier plan snapshot. This checklist belongs to the agent and has no separate user interface. An update for a retired turn cannot bring it back. Codex plan notifications are also accepted when their thread and turn match. Closing discards the plan. Saved task records and the agent's own conversation remain subject to their existing retention rules.

## Permission to act

The first ordinary Mac action after a confirmed instruction asks for **Allow for this session** on the existing island confirmation card. Only the owning client can answer the current request ID. Denial prevents another prompt for that input revision. A new instruction, stop, connection loss or timeout releases pending calls without sending an action. The grant covers one conversation and the current connection UUID. It is never written to disk as a permanent CLI approval.

Codex uses interactive approvals with Computer Use. The adapter recognizes only a matching `mcpServer/elicitation/request` for a tool declared by the bound, official loopback provider. It answers for a single call. A separate [relay check](../../../packages/connectors/src/OpenHootConnectorExecution/MCPHeaderRelay.swift) enforces the same consent for both agents before dispatch. The embedded manifest determines read-only status. An unknown operation fails closed. Sensitive actions, coordinate gestures and command batches keep their native confirmation. Moving the mouse to grant permission can invalidate an earlier view. If so the agent needs a fresh one.

During speech, only the current accepted draft can prepare a target. The relay accepts a navigation request only for `act` with exactly `draft` equal to its revision, `action` equal to `scroll_to` and one existing `element`. It cannot request a new grant. [AppElements](../../../packages/desktop/src/OpenHootDesktop/AppElements.swift) checks the foreground window, focus and element again before a native scroll. A failed scroll cannot fall back to a click. The [desktop interruption check](../../../packages/desktop/src/OpenHootDesktop/ComputerUseInterruption.swift) keeps draft tickets separate from ordinary actions. A correction, takeover, changed binding, stale ticket or finished utterance invalidates the earlier target. Clicks, typing, app launches, gestures and command batches require settled input.

## Screen and interaction tools

The desktop samples the verified foreground window on entry and during speech, at most once per 400 ms. There is one outstanding read. It skips missed intervals. Speech and picture capture run concurrently. A draft carries at most the latest image. Repeating identical JPEG bytes within that utterance sends the observation text alone. Drafts omit actionable view IDs. Confirmed input can include up to three samples in chronological order, within four seconds of the CLI write. The active Computer Use grant must still be present. Automatic pictures are JPEGs with a maximum long side of 1,024 pixels. Without recording permission a verified Accessibility description may still be available. The sample is dropped on a sensitive or unverifiable focus. A changed window, mute or explicit clear revokes the previous images. Automatic samples and preliminary replies stay out of task history. The agent and its provider can receive and retain provisional speech and observations before the user finishes. Revisions can consume additional subscription quota. Withdrawing input cannot recall messages that already reached the agent.

A picture exposed during a voice hold can carry a [view ID](../../../packages/desktop/src/OpenHootDesktop/DesktopView.swift). The Mac retains the geometry, capture time, window identity, input counters and a digest. Only the latest matching reference can be claimed after that hold ends. A new instruction invalidates older actions. Before a reviewed action the Mac checks the view again against the front window, permissions and current pixels at the same resolution. Coordinates are window pixels and map to Mac screen points. An expired or stale view requires another inspection.

| Tools | Behavior |
| --- | --- |
| `observe`, `find_elements`, `read_content` | Inspect Accessibility targets and permitted content. |
| `inspect`, `wait_for` | Request a full window image up to 1,600 pixels on the long side, wait locally for a visual change for up to two seconds, or wait for an element condition. |
| `act`, `type_text`, `press_key`, `write_content`, `open` | Use the existing native operations and their target and approval checks. |
| `preview_commands` | Stage increments or show a pointer or ink overlay. Cannot post app input. |
| `computer_commands` | Present the parsed steps for review. On approval revalidate each target and report completed, interrupted and skipped steps. Return a fresh picture when available. |
| `gesture`, `confirm` | Review a coordinate gesture or a specified sensitive operation. |

[Command batches](../../../packages/desktop/src/OpenHootDesktop/DesktopCommands.swift) start at 1 for each view. `begin`, `delta`, `ready` and `cancelled` updates apply to a copy before the batch advances. Invalid or out-of-order updates reject the whole candidate. Visual previews have no side effects outside the overlay. A reviewed executable sequence must end at a navigation boundary and keeps the device’s existing sensitive-action checks. A physical takeover, a new speech hold or loss of authorization can interrupt unfinished steps. A submitted write may already have taken effect. Inspect before attempting any uncertain action again.

## Verification and scope

[Voice session tests](../../../tests/OpenHootCoreTests/VoiceSessionTests.swift) exercise ownership, speech boundaries, interruptions, cancellation, picture lifetime and thread loss. [Plan tests](../../../tests/OpenHootCoreTests/VoicePlanTests.swift) cover revisions, concurrent edits, replay and redaction. [Executor tests](../../../tests/OpenHootCoreTests/AsyncTaskExecutorTests.swift) exercise the local pipes. [Computer Use tests](../../../tests/OpenHootAppTests/ComputerUseTests.swift) and [screen tests](../../../tests/OpenHootAppTests/TaskScreenReaderTests.swift) exercise view expiry, review, batches and focus changes without operating a real application.

Measure speech onset to write hold, last voiced sample to final text, final text to CLI receipt, model reply to tool start and tool completion to next observation separately. A CLI receipt does not imply that the model has acted. A local fixture cannot establish provider latency or real Mac interaction time.

This implementation uses installed CLI turns, local speech recognition and sampled window observations. It does not implement continuous audio or video transmission to the model, direct access to a private realtime service, a remote scheduler, multiple display video or rollback of completed actions. There is no guaranteed equivalence to another product’s model, prompts or server behavior.
