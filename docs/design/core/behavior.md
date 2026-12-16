# Local processing

[CoreAssembly](../../../packages/core/src/OpenHootComposition/CoreAssembly.swift) selects the implementations used by the shipped helper. OpenHoot supports local dictation and Voice Assistant.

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

An explicit start opens one [voice session](voice-tasks.md). The microphone stays on across turns until the person finishes speaking explicitly, mutes, ends the session or loses the connection. Supported local recognizers can send a stable prefix to Codex while the person is speaking. The final text replaces every earlier draft of that utterance. A preparation alone leaves no task or answer in history. Confirmed speech and protocol text use the same selected CLI conversation. The helper has no command classifier in this path. It sends input to a live Codex turn when available and resumes the same conversation across turns. Local speech activity blocks pending desktop actions before the transcript is ready. A current draft can inspect a target and, only with prior session permission, scroll an observed element into view in the foreground window.

The desktop can share recent front-window samples, inspect at higher resolution, preview commands and review a sequence before execution. Continuous audio and video streaming to the model, a private realtime API, mid-turn steering for Claude Code and rollback of completed actions are unavailable. Older one-shot task messages still use the separate detector. A completed voice request does not create a meeting.

Setup, login, intent detection, model discovery and execution prefer the CLI supplied by the desktop client. [ExecutorLocator](../../../packages/core/src/OpenHootExecution/ExecutorLocator.swift) looks in ChatGPT.app and Codex.app under /Applications and ~/Applications. [ClaudeDesktopCLI](../../../packages/core/src/OpenHootExecution/ClaudeDesktopCLI.swift) checks the fixed slots in `~/Library/Application Support/Claude/claude-code-fixed` and then the versioned downloads in `claude-code`, newest first within each group. OpenHoot verifies OpenAI and Anthropic signatures on the respective desktop executables, including saved paths and aliases. The same Developer ID, team and signing identifier are required by macOS at launch. Terminal resume and Claude's pseudo-terminal use OpenHootCore to apply that check when the command actually runs. A successful fallback remembers failed version probes across restarts until the executable changes or another check tests it again. If the desktop copies fail, the helper checks the saved command and other local installations.

When Codex explicitly rejects a model before any output or tool activity, OpenHoot reads the same CLI’s `model/list`. It prefers the advertised default and then follows the visible catalog order, skipping the rejected model and duplicates. Each request can try at most two alternatives. The retry preserves accepted input and does not change saved preferences. Authentication errors, rate limits and network failures do not trigger a model change.

The app can cancel a task or send a reply. Cancellation stops the agent process group and revokes task tools. The first nonempty transcript on a question card goes to the original task, including partial answers, questions and changes. Only built-in waiting controls and Computer Use confirmations use the intent model to select an action. If it cannot select one, the original words go to the task without authorizing a step. The standalone helper exposes neither task execution nor agent setup. [Protocol](../../contracts/app-helper.md#voice-assistant-and-agents)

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
