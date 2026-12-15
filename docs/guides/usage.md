# Using OpenHoot on macOS

OpenHoot turns speech into text on your Mac. Dictation and optional polish work offline. Voice Assistant uses a local agent. Install [model files](#speech-models) once and keep them on a local disk.

## First launch

[Install OpenHoot](release-install.md) and open it. OpenHoot checks installed models and the local cache, then automatically downloads missing recommendations from Hugging Face. The speech model installs first. The top bar shows its progress while you practice. Click the model button to check the dictation language or cancel a download. Expand **Advanced…** to choose models yourself.

1. **Dictation** asks for Microphone and Accessibility. Tap right ⌥ Option, speak, then tap again. Choose **Use another shortcut** to change it.
2. **Voice Assistant** lets you practice double-tapping right ⌥ Option. The first try can open the Screen & System Audio Recording pane in System Settings. You can skip this and grant it later from **Home → Finish setting up**. Practice never takes a screenshot.
3. **Connect your AI subscription** checks for installed agents and shows which are signed in. Choose Claude or ChatGPT to connect, or choose **Set up later** for offline dictation without a subscription.

Practice uses microphone levels for feedback. It never inserts text, saves your words or runs a task. Use **Skip** to move on or **Back** to revisit a step. Quitting before you finish saves your place. **Home → Finish setting up** lists any missing models, permissions or agent connection after setup.

To try real dictation, wait for the speech model to finish installing. Click inside a new TextEdit document, tap right ⌥ Option, say “Bring the notes at three,” then tap again. Check the inserted text.

The interface follows the system language by default. The dictation language is a separate setting. After setup, use the menu bar icon to open the main window. Closing the window leaves OpenHoot running. Choose **Quit OpenHoot** to exit.

## Permissions

Use **Settings → Permissions** in OpenHoot or **System Settings → Privacy & Security** in macOS. Grant permissions to the copy you run. [OpenHoot Dev](../../BUILD.md#daily-development) has a separate identity.

For Accessibility or Screen & System Audio Recording, choose **Open System Settings** and turn on **OpenHoot** in the list that opens. macOS may show that name for OpenHoot Dev too. If it is missing, drag the app from the guide into the list. OpenHoot rechecks access and offers **Reopen** when needed.

If the recording switch stays on but OpenHoot still asks for access, choose **Request again…** and confirm **Reset & request**. This clears only the current app’s screen recording decision and lets you approve it again.

| Permission | Purpose |
| --- | --- |
| Microphone | Capture speech for Dictation and Voice Assistant. |
| Accessibility | Insert text at the cursor and let Voice Assistant control other apps through Computer Use. |
| Screen & System Audio Recording | Optional. Enable this to include audio from other apps or let Voice Assistant capture the active window. Reopen OpenHoot if macOS asks. |

## Shortcuts

Tap **right ⌥ Option** to start and tap again to finish. You can also hold it while speaking and release to finish. Press **Esc** to cancel.

Double-tap **right ⌥ Option** to start [Voice Assistant](#voice-assistant). Change either shortcut in **Settings → Capture**. Click the shortcut and press your preferred key or combination. Left and right modifiers are distinct. Avoid shortcuts you use for typing. Press **Esc** to cancel shortcut recording.

<a name="openhoot-tasks"></a>
<a name="voice-tasks"></a>

## Voice Assistant

1. Install a [speech model](#speech-models). In **Settings → AI models → AI subscription**, choose **Connect** and complete the agent’s sign-in if prompted.
2. Use **Intent detection** to choose which agent interprets the request. Use **Agent tasks** to choose which agent carries it out. Each has its own model, effort and Fast settings. Connecting a subscription selects it for both roles.
3. Double-tap **right ⌥ Option** and say “Create a short packing list for a day hike.” Pause to submit. To speak through pauses, hold the second press and release to submit. Press **Esc** to discard the capture.
4. Follow progress in OpenHoot. Answer a question or review a Computer Use confirmation on the island. You can cancel a running task or follow up on a recent task.

OpenHoot keeps a [local task record and workspace](#local-data). New tasks, replies and follow-ups stay out of the conversation history in Codex and Claude Code. When you follow up, OpenHoot gives the agent your current request, your answer and the previous result when available. You can still open a supported agent session saved by an earlier version. Opening History never starts saved work.

OpenHoot first checks the Codex CLI bundled with ChatGPT or Codex, or the Claude Code CLI managed by Claude Desktop. It then checks other local copies. If none works, install the agent on your Mac and retry. Claude Code may require its own sign-in even when Claude Desktop is signed in.

Voice Assistant can type a response directly into the field where you first pressed the shortcut. It never sends **⌘V** for a spoken reply. If you switch fields or apps, or the editor only supports pasting, paste the response yourself. OpenHoot also asks you to paste when it detects secure input or cannot verify the field. In these cases the copy stays on this Mac and the text stays out of History. Clipboard managers may still read it.

**What the agent can access.** OpenHoot transcribes audio on this Mac. The installed agent may send task text, screen context and tool results to its provider and consume your subscription quota. Only request work you trust it to perform. Codex runs with full access and Claude Code skips its per-command permission prompts. Both can read and write files and run commands.

Computer Use gives the agent access to the Mac for the current task. With permission, OpenHoot can include a picture of the active window. Review any action that OpenHoot asks you to confirm. These confirmations cover the connector’s specified actions and do not restrict commands the agent runs independently.

## Dictation

Place the cursor in an editable field, start dictation, speak and finish. Press **Esc** to discard the current dictation, including while you wait for polishing. For compatibility with Chrome, VS Code and other editors, ordinary dictation sends **⌘V** to the verified frontmost app when recognition and polish finish. Keep the cursor in the intended field until the words appear. If you switch fields in that app at the last moment, the text can land in the new field.

If OpenHoot detects secure input or cannot verify the field when you start dictation, it skips polish, automatic pasting, History and statistics for that recording. You can paste the local copy yourself.

OpenHoot restores your previous clipboard after a paste unless you copied something new. If the destination becomes sensitive or cannot be verified, or another app reads the clipboard before OpenHoot sends **⌘V**, OpenHoot leaves a local copy for manual pasting and skips History. If you see **Copied to clipboard**, check the field first and press **⌘V** if the words are missing. Clipboard managers may still read the copied text. Avoid dictating passwords or other secrets.

If you see **Check whether the text was pasted**, look in the editor before trying again. OpenHoot sent **⌘V** but could not confirm delivery. It keeps anything you copied afterward and never repeats the shortcut automatically. OpenHoot asks VoiceOver to announce the warning once, without moving focus or reading your dictation aloud.

### Session statistics

Expand **Home → Dictation statistics** to check how many dictations reached an app or the clipboard and how long local recognition and polish took. The summary covers the last 100 dictations since launch and clears when you quit. Your word count and estimated time saved remain on this Mac. See [how OpenHoot counts deliveries and processing time](posthog.md#dictation).

The **Voice Assistant statistics** section appears on Home after the first request outcome, task dispatch or Computer Use decision. [Read the counting rules](posthog.md#voice-assistant-statistics) for requests, tasks and confirmations.

### Optional usage sharing

Preview and stable releases offer **Help improve OpenHoot** during setup and in **Settings → General**. It starts off, including after an upgrade from an older version that offered sharing. You can use dictation offline and read both Home summaries without enabling it.

If you opt in, the app sends new usage outcomes, timings and reliability counts to OpenHoot for analysis in PostHog. A random identifier connects events across launches. Audio, transcripts, task content, screenshots and logs stay out of these events. Switch it off to cancel pending requests and remove the identifier. Switching back on creates a new one. [Event details](posthog.md) · [Privacy Policy](https://openhoot.ai/privacy)

### Live text

Turn on **Settings → Capture → Show live text** to see a draft beside the waveform during dictation and Voice Assistant requests. The draft can appear even when the cursor is in a password field or OpenHoot cannot identify the field. If you include system audio in dictation, drafts can also show speech from other apps. Stop or cancel the recording or switch off live text to hide it.

Live text is off by default. If you enabled it in a version that hid drafts in password fields, turn it on again to use it with all fields.

Under **Settings → AI models → Dictation → Advanced…**, change **Dictation update rate** to control how often the draft changes. **On stop** waits until you finish to transcribe. New choices apply to the next recording.

### Microphone and system audio

Choose **Settings → Capture → Microphone**. **Follow system** uses the current default input. Stop capture before changing devices. If the selected microphone disconnects, reconnect it or choose another before trying again.

Dictation uses only the microphone by default. To include speech from other apps, turn on **Include system audio in dictation** and grant the [recording permission](#permissions). Check that everyone involved is comfortable with recording.

OpenHoot starts a new paragraph after a pause longer than three seconds or a change of source. If system audio contains speech that OpenHoot transcribes, the whole dictation labels microphone paragraphs `You` and system paragraphs `Them`. People sharing one source share a label. If only the microphone produces text, you get plain paragraphs. Copying and History preserve the same layout.

## Speech models

In **Settings → AI models → Dictation**, choose **Chinese** or **English** under **Dictation language**. New installations start in Chinese when Chinese is the first macOS language, and in English otherwise. Upgrading preserves existing selections.

Choosing Chinese or English resets both model choices for that language to **Automatic selection**. OpenHoot prefers compatible speech and polish models already on your Mac. If files are missing, it shows the download size.

**Models selected** means OpenHoot has chosen a pair. Wait for speech verification to finish before dictating. Once dictation is ready, you can start speaking even if the optional polish model is still installing. Until polish is ready, OpenHoot keeps the original transcript.

| Language | Recommended speech model | Recommended local polish |
| --- | --- | --- |
| English | Parakeet Unified English 0.6B (`Q4_K_M`) | S1-mini by Superwhisper (`Q4_K_M`) |
| Chinese | Qwen3-ASR 0.6B (`Q4_K_M`) | Utter Dictation Polish v8b (`Q8_0`) |

### Download in OpenHoot

Changing the language in Settings doesn’t start a download. Click **Download** to install the missing models. If you see **Use installed models**, click it to verify and use the local files.

To choose a different model, expand **Advanced…** and open **Speech model** or **Polish model**. Choose **Show more** for alternatives. Select an installed variant or choose **Download & use**. Click **Restore automatic** to reset both choices for the current language.

With **Advanced…** open, **Dictation language** also offers **Model default**. This lets the speech model determine the language. If it needs a hint, choose **Spoken language**.

OpenHoot reuses verified downloads and compatible files from the Hugging Face cache. It fetches missing parts from the [OpenHoot model bucket on Hugging Face](https://huggingface.co/buckets/OpenHoot/models) using the revision in the catalog. The download host receives the file request and your IP address. Audio and text stay on the Mac. OpenHoot checks the size and SHA-256 checksum of each file before switching models.

You can leave setup or Settings while a download runs. If you quit or lose your connection during setup, OpenHoot can resume the recommended download on the next launch, even after **Set up later**. Cancelling stops automatic retries.

Under **Advanced… → Incomplete installations**, choose **Resume & use** if available. OpenHoot can reuse compatible files for the current model revision. The download may start over if the app saved files in an older format, the model revision changed or the server sends the whole file again. Choose **Discard** to remove the temporary files.

### Reuse installed models

OpenHoot verifies models already in its own library before use. Select a variant marked **Installed** to use it offline. Copying a file into the model folder after setup does not install it.

Five speech models appear only when a compatible copy is already installed or cached on this Mac. These are Canary 1B, Granite Speech 5.0 470M TurboCTC (Non-Commercial), Moonshine Base Chinese, Moonshine Tiny Chinese and MedASR. You can discard an unfinished download of these models, but you cannot resume it.

OpenHoot reuses the Hugging Face cache through a hard link. A hard link lets the cache and OpenHoot refer to the same file without storing a second copy. Both folders must be on the same volume. If OpenHoot cannot create the link, choose **Download & use** for a model available online. Opening Settings never starts a download.

The [catalog](../../packages/core/src/OpenHootModelLibrary/variants.json) lists the expected filenames, sizes and SHA-256 checksums. A checksum is a fingerprint of the file contents. To check the recommended English speech model yourself, run `shasum -a 256 parakeet-unified-en-0.6b-Q4_K_M.gguf` in its directory. See [model sources and licenses](../../THIRD_PARTY.md#model-files).

On Apple silicon, you can change **GPU acceleration** under **Advanced…** to use Metal. Intel builds use the CPU. The reference scores in the picker compare models on common benchmark data. They do not measure performance on your Mac.

## Polish

OpenHoot can clean up punctuation and repetition locally. In **Settings → AI models → Dictation → Advanced…**, open **Polish model** to change the model. Choose **Show more → Turn off polish** to keep your original words. For models that support custom instructions, click **Edit instructions**. If no compatible model is available, local cleanup fails or an older setting points to an external tool, OpenHoot keeps the transcript.

## Local data

OpenHoot stores data under `~/.openhoot`. An explicit `OPENHOOT_HOME` selects a different directory. See [OpenHoot Dev defaults](../../BUILD.md#daily-development) before testing another build. Files can contain sensitive text. Preserve existing directories when upgrading.

If you used `Voice.app`, quit it before starting OpenHoot. The two apps use the same default shortcut and helper port. OpenHoot leaves `~/.voice` and the older app’s preferences untouched. It does not import history, models or settings from that installation. Use the older app to view those records. In OpenHoot, grant permissions and [choose a speech model](#speech-models) again. Both apps can reuse compatible files from a shared Hugging Face cache.

| Path | Contents |
| --- | --- |
| `openhoot-input/history.json` | Recent dictation text, subject to a 30-day retention period. |
| `state/openhoot.sqlite` | SQLite is an embedded file format for local records. OpenHoot can read saved work without restarting it. |
| `context/captures/` | Voice Assistant source transcripts for follow-ups. Earlier versions may also have left dictation files here. |
| `tasks/` | Task workspaces and results, including older versions. |
| `models/transcription/` and `models/polish/` | Installed speech and polish files. |
| `executors.json` and `models/intent/selection.json` | Installed agent locations and task and intent settings. |
| `models/dictation/settings.json` | Language and polish preferences. |
| `logs/app/` and `logs/core/` | Local technical events. |
| `runs/requests/` | Local diagnostic journals. |

`OPENHOOT_MODEL_HOME` can select a different root for the `models/` directory. The operating system and the receiving app control what they do with inserted or pasted text.

### Request logging

Preview and stable builds leave request logging off by default. OpenHoot Dev and standalone source builds enable it by default. Entries can include task prompts, responses and local paths. To enable logging, set `OPENHOOT_TRACE_REQUESTS=1`. To stop new entries, set `OPENHOOT_TRACE_REQUESTS=0` in the active data directory’s `.env` file and restart OpenHoot. Process settings override this file. Existing records remain on disk.

The default combined limit is 512 MiB. `OPENHOOT_TRACE_MAX_BYTES` accepts a positive byte count. The helper stops recording new entries for that run if it reaches the limit or cannot measure usage. Check `requestTracing` in [local diagnostics](../design/desktop/diagnostics.md).

### Runtime logs

[Runtime logs](../design/desktop/logging.md) record technical events separately from the journal. Review any excerpt before sharing it. Keep recordings, history and raw logs private.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| The model download stopped | Check access to Hugging Face and free disk space. Look for **Resume & use** under [**Advanced… → Incomplete installations**](#download-in-openhoot). |
| Speech model verification failed | Open **Model settings → Advanced…**. Choose **Repair** if available, **Use** to recheck a local copy, or select another installed model. |
| The shortcut does nothing | Check the selected model and microphone, then try **Dictation** in the menu bar. Quit other copies using the same shortcut. |
| The text was copied | Click an editable field, press ⌘V and check Accessibility for the running copy of OpenHoot. |
| Dictation sounds correct but a cleanup is missing | Check **Dictation language** and **Advanced… → Polish model** in [Dictation settings](#speech-models). Test with polish off to compare. |
| The helper cannot start | Check that no other copy is using the same data directory or port. Keep the files in place. |
