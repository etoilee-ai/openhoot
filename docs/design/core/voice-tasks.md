# Voice sessions

[Using Voice Assistant](../../guides/usage.md#voice-assistant) · [App and helper protocol](../../contracts/app-helper.md#live-instructions)

A person opens one conversation and stays in it until they end it. The first confirmed utterance starts one task card. A follow-up can interrupt that turn or continue its saved conversation. The selected ChatGPT model decides what the person meant, which steps to keep and what to do next. The helper controls delivery and cancellation. It never dispatches the entries in the plan as jobs.

## Lifecycle

```mermaid
sequenceDiagram
    participant Mac as OpenHoot on Mac
    participant Core as Local helper
    participant API as OpenAI Responses
    participant UI as Computer Use
    Mac->>Core: Open a conversation and start microphone capture
    loop While listening
        Mac->>Core: Local PCM
        Core-->>Mac: Provisional or settled speech and revision
        Mac-->>Core: Received
        Mac->>API: Text, recent window observations and native tool declarations
        API-->>Mac: Stream text and one function call
        opt Clarification or native action review
            Mac->>Core: Bind the visible card to this microphone and turn
            Core-->>Mac: Show partial words and deliver one confirmed reply
            Mac->>Mac: Apply a choice or classify explicit approval
        end
        opt Completed, validated tool call
            Mac->>UI: Perform or review the action
            UI-->>Mac: Outcome and current view
            Mac->>API: Return the result for the next step
        end
        Mac-->>Core: Progress, plan or final result
        Core-->>Mac: Update the same task card
    end
    Mac->>Core: End session and release control
```

[VoiceControls](../../../packages/desktop/src/OpenHootApp/VoiceControls.swift) uses the existing [task capsule](../../../packages/desktop/src/OpenHootViews/DictationBar.swift), island and task card. The capsule shows **Listening** after the helper acknowledges the current microphone. The optional live caption appears beside the waveform. The island presents model progress and the complete reply in place. Prior tasks stay in the main window. Only a local start or unmute opens the microphone. [VoiceLifecycle](../../../packages/core/src/OpenHootApplication/Capture/VoiceLifecycle.swift) binds the session to its connection. Each unmute uses a new capture ID. A state update or a saved task cannot open a microphone.

**Done, hand it to OpenHoot** drains confirmed tokens and closes the microphone. **Mute** discards the unfinished utterance and revokes unsent samples. An unsent draft can be withdrawn without cancelling earlier submitted work. If a draft already reached the model or is in flight, withdrawing it stops that turn. The conversation stays available if the thread is known. A submitted task can still use its authorized tools while muted. Ending the session or losing the connection drops pending input, cancels the active turn and releases the grant.

Shortcut routing follows the local microphone, including a pending permission prompt. A muted conversation keeps its thread and can accept an independent local dictation. The first tap starts dictation immediately. A second tap on the shared shortcut discards that dictation and resumes voice with a fresh capture ID. The helper routes dictation results only to the initiating connection throughout this handoff. Neither speech drafts nor window samples are sent to the task for a single tap.

## Streaming speech

[AudioSampleBoundary](../../../packages/desktop/src/OpenHootDesktop/AudioSampleBoundary.swift) switches from 100 ms to 20 ms packets for live voice at the capture boundary. Dictation, practice and reply listeners retain their original cadence. A partial packet from the previous capture cannot cross the handoff. Microphone recovery measures PCM duration so a shorter packet does not accelerate its silence timeout.

[VoiceCapture](../../../packages/core/src/OpenHootApplication/Capture/VoiceCapture.swift) keeps provisional and confirmed text separate. [SpeechProjection](../../../packages/core/src/OpenHootApplication/Capture/SpeechProjection.swift) compares two hypotheses at least 180 ms apart on the sample clock. It uses their common prefix at a character boundary, backs off an incomplete ASCII word and requires at least four characters. For a growing utterance, another update needs four additional characters and 1.2 seconds of audio. A rewrite can be sent after 480 ms. The first conflicting hypothesis immediately invalidates the previous target, even if its receipt arrives later. These checks measure recognition stability. They never classify intent or choose a tool.

In [live transcription](../../../packages/core/src/OpenHootKit/AudioStreamTranscriber.swift), Qwen Metal and windowed recognizers with partial results target a 560 ms first preview and a minimum 480 ms decode interval. Native streaming models can keep their own cadence. The [segmenter](../../../packages/core/src/OpenHootKit/SpeechSegmenter.swift) stops requesting speculative decodes after 128 ms of quiet while continuing to hold earlier actions. A short utterance ends after 520 ms of silence. The threshold drops to 420 ms after 1.5 seconds of voiced input. These thresholds exclude decoding, scheduling, provider and tool latency.

Only confirmed recognition tokens can submit an instruction. Holding the shortcut groups pauses and suppresses drafts to the model. Releasing it never promotes tentative words. An explicit **Done** can submit confirmed text after a successful recognizer drain without a trailing endpoint marker. A failed drain, cancellation or stale capture cannot commit the tail. An oversized instruction is rejected in full.

## One executor

[VoiceSession](../../../packages/core/src/OpenHootApplication/Tasks/VoiceSession.swift) owns the local input queue. [DesktopVoiceChannel](../../../packages/core/src/OpenHootApplication/Tasks/DesktopVoiceChannel.swift) addresses the desktop connection that opened the session. It waits for a receipt before delivering another revision. The first confirmed instruction creates one card. A correction uses the same turn, and a follow-up after completion uses another turn on that card.

The [voice controller](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceHarness.swift) owns one worker. It records confirmed words in order, skips superseded work and cancels a stale response stream immediately. Its successor waits for any native write to retire. A tool call that may already have changed the UI requires a fresh observation before another action. There is no automatic replay after cancellation, network failure or missing completion.

[Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) registers OpenHoot in a browser with PKCE and a temporary loopback callback. The desktop verifies the ID token and plan scope and stores credentials in a local Keychain item. A rotating refresh is serialized for the active profile. The [model catalog](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference) preserves server ordering among visible image-capable entries. A new profile uses the first eligible model. Signing out ends live work. The settings row shows connection status and a sign-out action.

The [model adapter](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceModelRequest.swift) uses streamed Responses with storage and parallel tool calls disabled. A request contains at most 36 retained history items within 192 KiB plus transient turn context. The model can choose a native tool, `session_plan`, `ask` or `voice_reply`. No shell, CLI, file API, delegation or background scheduling tool is registered. Progress text can stream to the island. Dispatch requires a completed response containing a single valid call. A performed result needs successful native action evidence for the current instruction. A blocked result, denial, interruption or uncertain action is reported separately. A confirmed revision has a bound of 32 conversation calls. A spoken native confirmation can use one additional, isolated judgment request. Drafts get at most one.

## Model-owned plan

The [plan](../../../packages/core/src/OpenHootDomain/Tasks/VoicePlan.swift) is a session-local checklist. The model can replace it with `session_plan`. The helper validates the revision and its current plan version. There are at most 32 steps of up to 240 characters and at most one in progress. Steps cannot run independently. Spoken corrections go to the model in context. The native cancel and end controls remain deterministic.

## Permission to act

An explicit local voice start binds the desktop to one conversation and one Computer Use connection. Opening apps, pressing ordinary controls and typing into ordinary fields proceed directly after the instruction settles. Disconnecting the device or ending the conversation invalidates that access. Starting dictation or viewing a saved task cannot activate it.

The [in-process provider](../../../packages/connectors/src/OpenHootMCP/LocalToolProvider.swift) reuses the Computer Use manifest, argument validation, native device, review UI and connection generation checks. The local owner must still be active. Sensitive operations, coordinate gestures and command batches retain their native reviews. The connector validates the approved target and the device ticket before committing a change.

During speech, only the current accepted draft can prepare a target. The desktop accepts a navigation request only for `act` with exactly `draft` equal to its revision, `action` equal to `scroll_to` and one existing `element`. A draft can only scroll after a successful native action in this conversation. [AppElements](../../../packages/desktop/src/OpenHootDesktop/AppElements.swift) checks the foreground window, focus and element again before a native scroll. A failed scroll cannot fall back to a click. The [desktop interruption check](../../../packages/desktop/src/OpenHootDesktop/ComputerUseInterruption.swift) keeps draft tickets separate from ordinary actions. A correction, takeover, changed binding, stale ticket or finished utterance invalidates the earlier target. Clicks, typing, app launches, gestures and command batches require settled input.

## Visible questions and confirmations

The model calls `ask` for a clarification with up to three suggestions. The [island](../../../packages/desktop/src/OpenHootViews/LocalActionConfirmationView.swift) shows the question, choices and live reply strip. A choice or a free answer returns as user text in the same turn. A new question cannot substitute for the connector's own action review.

The [card listener](../../../packages/desktop/src/OpenHootDesktop/Voice/VoiceCardListener.swift) pairs the active turn, current microphone and a fresh token for each visible card. The helper suppresses speculative requests while listening to that card. Partial words update the strip. Only a final, nonempty utterance can answer. Folding the card, losing the microphone or replacing the turn retires the token. A new capture needs a fresh binding.

For a native confirmation, the desktop sends the visible review and the final words to the existing [reply policy](../../../packages/core/src/OpenHootConfiguration/ReplyJudgePolicy.swift) through a separate direct model request. That request has one judgment function and no Mac tools, history or screen images. Only explicit approval of the exact visible action can authorize it. A correction, malformed answer or missing decision returns the words without approval. New speech or a dismissed review cancels a pending decision. The desktop uses the regular connector checks after review.

## Screen and interaction tools

The desktop samples the verified foreground window on entry and during speech, at most once per 400 ms. Only one read runs at a time. [VoicePictures](../../../packages/desktop/src/OpenHootDesktop/Voice/VoicePictures.swift) keeps up to three recent, consecutive distinct JPEGs for the same window within four seconds. A draft uses the latest picture without the live view ID. A settled request can also reuse a recent observation for the same utterance. Images are excluded from retained conversation history. Tool calls can request fresh images, including after an action.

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

[Delivery tests](../../../tests/OpenHootCoreTests/DesktopVoiceChannelTests.swift) exercise the real message codec, owner gates, corrections and session control. [Controller tests](../../../tests/OpenHootAppTests/DirectVoiceTests.swift) exercise native routing against a synthetic device. [Protocol tests](../../../tests/OpenHootAppTests/VoiceProtocolTests.swift) cover the tool list, streamed completions and frame freshness. [Sign-in tests](../../../tests/OpenHootAppTests/ChatGPTLoginTests.swift) use synthetic credentials, an ephemeral signing key and loopback.

The offline HTTP fixture replays split events with different or absent media types and rejects invalid bodies. A response requires a valid terminal event before any action. Verify real microphone latency and application behavior separately with permission. Measure speech onset, final text, first model output, first tool dispatch and visible change separately.

This path uses local speech recognition, fresh window samples and direct model inference. OpenHoot does not stream microphone audio or continuous video to a realtime service.
