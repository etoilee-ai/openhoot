# Local processing

[CoreAssembly](../../../packages/core/src/OpenHootComposition/CoreAssembly.swift) selects the implementations used by the shipped helper for dictation, Voice Assistant and Skydive Beta.

## Model selection and installation

- The [speech](../../../packages/core/src/OpenHootModelLibrary/models.json) and [polish](../../../packages/core/src/OpenHootModelLibrary/polish.json) catalogs define supported families. [Variants](../../../packages/core/src/OpenHootModelLibrary/variants.json) pin component filenames, sizes and SHA-256 hashes. Set `isDownloadable` to `true` only after verifying the files and notices in the [OpenHoot bucket](../../../THIRD_PARTY.md#model-files). Keep earlier revision directories intact so older app versions can resume downloads.
- Families with `isDownloadable` set to `false` appear in model pickers only for variants already installed or available in the local cache. Users can discard an old partial download. No transfer is available to resume or repair it.
- [ModelInstaller](../../../packages/core/src/OpenHootModelLibrary/ModelInstaller.swift) accepts downloads and hard links from the configured Hugging Face Hub cache. A snapshot link must resolve inside that cache. Only installation with a download source can fetch missing components. Inference opens verified files in OpenHoot’s model library.
- [ModelInstallation](../../../packages/core/src/OpenHootModelLibrary/ModelInstallation.swift) records file identities. At upgrade, the app and helper share a one-time inventory of earlier installations. Old versions stored no source information, so the inventory can identify the files present at upgrade but cannot determine how they arrived. OpenHoot checks their contents before use. Later additions and replacements need a new installation. The installer publishes verified files and their record together under a lock.
- [TranscriptionModels](../../../packages/desktop/src/OpenHootDesktop/TranscriptionModels.swift) owns selection, progress and cancellation. First launch and manual downloads supply [ModelDownload](../../../packages/desktop/src/OpenHootDesktop/ModelDownload.swift) to the installer. The desktop streams missing files into staging and can resume a partial file using HTTP range requests. An automatic retry requires matching setup and library records for the current recommendation. Cancelling or superseding the recommendation stops automatic retries. The helper stays offline. A corrupt saved selection requires an explicit choice.
- Before recording, the desktop checks the recognizer for the dictation language or the saved speech model for a spoken task. A missing model or a known verification failure keeps capture off and directs the user to settings. Rescanning retries verification offline when a rejected copy returns or its files change. With a complete Hub snapshot available, the installer can also use individual files from blobs and other snapshots. Capture stays blocked until a copy passes. Users can retry verification or switch models without losing their saved choice on failure.

## Capture and text

[The capture workflow](../../../packages/core/src/OpenHootApplication/Capture/) associates incoming audio with the connection that started it. Local speech recognition supplies the transcript. An optional local model can polish it. Older settings for unavailable cleanup methods resolve to off. Preserve the recognized words if cleanup fails.

The desktop owns microphone selection, optional system audio, secure input checks and insertion. [User-visible behavior](../../guides/usage.md#dictation)

<a name="openhoot-tasks"></a>
<a name="voice-tasks"></a>

## Voice Assistant

A task capture starts with an active request. The detector snapshots the intent settings and receives locally transcribed text. It can create or update a task, request clarification or return text to insert. A completed request does not create a meeting. [AgentRunner](../../../packages/core/src/OpenHootExecution/AgentRunner.swift) checks the selected local executable and login, runs the task in its workspace and records progress, tool calls, results and supported session identifiers. Follow-ups can continue the same session.

Setup, login, intent detection, model discovery and execution prefer the CLI supplied by the desktop client. [ExecutorLocator](../../../packages/core/src/OpenHootExecution/ExecutorLocator.swift) looks in ChatGPT.app and Codex.app under /Applications and ~/Applications. [ClaudeDesktopCLI](../../../packages/core/src/OpenHootExecution/ClaudeDesktopCLI.swift) checks the fixed slots in `~/Library/Application Support/Claude/claude-code-fixed` and then the versioned downloads in `claude-code`, newest first within each group. OpenHoot verifies OpenAI and Anthropic signatures on the respective desktop executables, including saved paths and aliases. The same Developer ID, team and signing identifier are required by macOS at launch. Terminal resume and Claude's pseudo-terminal use OpenHootCore to apply that check when the command actually runs. A successful fallback remembers failed version probes across restarts until the executable changes or another check tests it again. If the desktop copies fail, the helper checks the saved command and other local installations.

When Codex explicitly rejects a model before any output or tool activity, OpenHoot reads the same CLI’s `model/list`. It prefers the advertised default and then follows the visible catalog order, skipping the rejected model and duplicates. Each request can try at most two alternatives. The retry preserves accepted input and does not change saved preferences. Authentication errors, rate limits and network failures do not trigger a model change.

The app can cancel a task or send a reply. Cancellation stops the agent process group and revokes task tools. The first nonempty transcript on a question card goes to the original task, including partial answers, questions and changes. Only built-in waiting controls and Computer Use confirmations use the intent model to select an action. If it cannot select one, the original words go to the task without authorizing a step. The standalone helper exposes neither task execution nor agent setup. [Protocol](../../contracts/app-helper.md#voice-assistant-and-agents)

## Skydive Beta

After [setup](../../guides/usage.md#skydive-beta), **Control-Shift-Space** toggles listening. **Escape** cancels the current command and keeps listening. The app ignores key repeats and Escape events attributed to the active desktop tool. The island shows speech or the task above the latest public update, then the result. Live chat shows recent steps and explains interruptions.

### From speech to action

- Qwen3-ASR-1.7B Q4_K_M runs locally alongside a prewarmed Codex thread. Dictation keeps its own model. Only finalized speech can authorize an action. The [session](../../../packages/core/src/OpenHootApplication/Skydive/SkydiveSession.swift) can wait 12 seconds for another clause or 45 seconds for missing text. A new instruction takes priority over continued work. If the active turn rejects it, the helper queues it. Uncertain delivery never triggers automatic resubmission.
- The [dialogue summary](../../../packages/core/src/OpenHootApplication/Skydive/SkydiveDialogue.swift) can restore up to four recent turns after a thread reset. It expires after 45 seconds, or 180 seconds with a recent tool outcome. Stopping clears it. Turning off [local learning](../../architecture/system.md#local-learning) disables guide lookup, learning and wait estimates while keeping ordinary dialogue and live screen context available.
- [Continuous editing](../../../packages/core/src/OpenHootApplication/Skydive/SkydiveOngoing.swift) requires an explicit ongoing goal and the same window. The helper keeps up to three recent fragments and discards pending material on stop, cancellation or failed update. Custom canvases may lack accessible controls.

### Execution limits

Codex can run Shell, web search and foreground desktop tools without confirmation. macOS permissions still apply. The [desktop](../../../packages/desktop/src/OpenHootDesktop/SkydiveDesktopServer.swift) checks current references before acting. It can check foreground activation for up to 450 ms after a launch without launching again. New observations replace old references. Writes invalidate them. A partial batch requires a fresh observation. While delivery remains uncertain, the desktop allows only reads. A fresh snapshot can confirm a single text insertion in the original empty field under the [protocol checks](../../contracts/app-helper.md#skydive-beta). The observer cannot lift that restriction.

Within one foreground window, Swift can execute a [conditional plan](../../contracts/app-helper.md#skydive-beta). Accessibility events prompt a local check. A fresh snapshot must confirm each target before input. Missing notifications or an unsupported control can require a full read. A partial view cannot prove a target is absent. A click receipt describes visible changes without assuming the click achieved the goal. A failed check returns control to Codex. The helper never repeats an uncertain input to obtain a clearer result.

For repeated navigation and pointer gestures, [visual control](../../../packages/core/src/OpenHootApplication/Skydive/SkydiveVisualControl.swift) can use a separate read-only Codex thread while a command is running. It uses the selected model and shared workspace previews and can consume extra quota. Without a current preview it returns control to the main thread. Speech or a change of focus interrupts queued gestures. The model must distinguish existing content from evidence of a newly requested action.

With **Learn apps and websites** on, Skydive tracks [workflows](../../../packages/core/src/OpenHootApplication/Skydive/SkydiveWorkflow.swift) from human demonstrations and agent actions separately. Each step needs a focus change, a newly visible control or evidence of an edit in the same window and page. A later step must use a control that appeared or gained focus. For a demonstration, the desktop can detect that a previously empty field now contains text. The guide stores a placeholder and excludes the value. Demonstrations, predictions, visual controls and observed multi-step routes provide hints only.

A verified goal can teach an eligible action or unconditional plan. Codex can request a matching executable skill through `desktop_plan`. Variable text comes from the current final command. After three separate verified goals, Swift can also handle an explicit request to focus a named field or select a tab locally. It requires an unambiguous match on the current page and revision, a fresh target and evidence of focus or selection afterward.

A correction, changed revision, missing or ambiguous target or uncertain outcome can move a skill to **Needs review**. A timeout or permission denial records the issue without discarding the learned steps. If a plan stops before any input, Skydive can learn a replacement that Codex chooses and verifies for the same goal. A failed route can point to a verified alternative with the same effect, or to a recent human demonstration with the same resulting control role. This link never triggers a retry.

Secure focus, permission loss or stopping revokes visual access. Sharing requires a verified foreground document crop or an eligible native app window without an accessible focused control. Native window sharing starts on and can be disabled separately. A screenshot stays temporary unless the user requests a new output path. See [screen context and observation](../../architecture/system.md#screen-context-and-observation) and the [app–helper protocol](../../contracts/app-helper.md#skydive-beta) for image handling, audio recovery, timers and receipt rules.

**Chat history** saves sessions locally by default under `<home>/skydive/history/`. It includes transcripts, public replies, model settings, tool names, status, timings, sanitized diagnostics and optional argument previews. Each preview is limited to 4 KiB and can contain private text even after common secrets are masked. The archive excludes audio, images, raw results and reasoning summaries. Opening history cannot start work or add rows to a prompt. Skydive leaves old `activity.json` records untouched and creates no task or dictation history entry.

## Stored records

OpenHoot leaves older hotword and meeting records untouched. The app can no longer open or delete a meeting. Deleting a task leaves the original meeting and the agent's workspace files in place.

Dictation can combine the microphone and system audio. Completed and cancelled dictation do not create task transcript files or put the dictated words into the request journal. The app keeps its separate dictation history. Tasks created through Voice Assistant keep their source transcript for follow-ups. New transcript files use `context/captures/`. The helper keeps the existing `meetingID` key and can read earlier task transcripts under `context/meetings/` in place.

When a saved task change has sentence numbers but no quote, the helper looks up those numbered sentences in the original capture for **Change history**. If the archive is missing, unreadable or lacks numbered sentences, the helper checks the task transcript for the same capture. It skips deleted captures and unnumbered speech. This lookup only fills the quote shown in the app and leaves the saved task unchanged.

The helper holds a lease on its data directory. [SQLiteStore](../../../packages/core/src/OpenHootPersistence/SQLiteStore.swift) uses `state/openhoot.sqlite`. New tasks return text. The helper reads HTML pages saved by earlier versions without generating or retrying them. Keep older task revisions, results and localized error descriptions readable. [TaskLedger](../../../packages/core/src/OpenHootDomain/Tasks/Ledger.swift) restores those records to history. A previously running task must never be retried, changed to failed or resaved just because the app opened. The archived view can mark an unfinished turn as interrupted without rewriting its status on disk. Old proposals and unanswered questions remain in history. They cannot start work or request a new answer. Agent questions and Computer Use confirmations for current work are separate.

## Build verification

PRs with native changes, pushes to `main`, manual Checks and preview releases build for Apple silicon
(`arm64`). Manual Checks run all fast suites without distribution signing or publication. Stable Release
also builds for Intel (`x64`), tests the packaged helper over local sockets and verifies the relocated
app. See [packaging](../../guides/ci.md#packaging) for testing on Intel before a merge.

[Local logs](../desktop/logging.md) · [App and helper protocol](../../contracts/app-helper.md)
