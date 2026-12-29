# Using OpenHoot on macOS

OpenHoot turns speech into text on your Mac. Transcription and optional polish work offline. [Proofreading](#proofreading) uses Codex. Voice Assistant uses a local agent. Install [model files](#speech-models) once and keep them on a local disk.

## First launch

[Install OpenHoot](release-install.md) and open it. OpenHoot checks installed models and the local cache, then automatically downloads missing recommendations from Hugging Face. The speech model installs first. The top bar shows read-only progress throughout setup. After setup, manage downloads and choose your dictation language in **Settings → AI models → Dictation**.

The first two steps each have one main button. Each click or shortcut requests one permission. The button changes to **Continue** when all permissions for that step and the previous one are active. If all required permissions are already active, you can continue without another prompt. The permission rows show the current status.

1. On **Try Dictation**, choose **Allow microphone** or press right ⌥ Option, then accept the macOS prompt. The shortcut lights up blue on the keyboard when you press it. Then choose **Open Accessibility settings** and turn on OpenHoot. Return to OpenHoot and choose **Continue**.
2. On **Voice Assistant**, choose **Open screen recording settings** and turn on OpenHoot under **Screen & System Audio Recording**. If OpenHoot shows **Reopen to apply**, choose it. OpenHoot returns to step 2 and checks access again. Choose **Continue** once all three permissions are active.
3. On **Connect your AI subscription**, choose Claude or ChatGPT to connect, or choose **Set up later** to defer only the subscription. [Cloud proofreading](#proofreading) is on by default. Without a Codex connection, dictation stays on your Mac.

Shortcut practice is optional. Choose **Change shortcut** to try another key or combination. If access is missing, use the shortcut to request it. After granting all permissions for a step, press the shortcut again to practice. Voice Assistant shows scripted examples. Practice shows your microphone level without taking screenshots, inserting text, saving your words or running a task.

Use **Back** to revisit a step. Quitting before you finish saves your place. After setup, **Home → Finish setting up** shows missing models and permissions. If you chose **Set up later**, you can connect your subscription with **Connect** on **Home**.

To try real dictation, wait for the speech model to finish installing. Click inside a new TextEdit document, tap right ⌥ Option, say “Bring the notes at three,” then tap again. Check the inserted text.

The interface follows the system language by default. The dictation language is a separate setting. After setup, click the Dock icon or choose **Window → Open main window**. OpenHoot does not keep a status icon in the system menu bar. Closing the window leaves OpenHoot running. Choose **Quit OpenHoot** to exit.

On first launch, OpenHoot registers to open when you log in to your Mac. If setup is unfinished, the setup window comes to the front at login. After setup, only the island appears and the main window stays closed. To turn this off, go to **Settings → General → Launch OpenHoot at login**. If macOS asks for approval, allow OpenHoot in **System Settings → General → Login Items**. Updates keep your existing choice.

To change the icon in the Dock and the main window, choose one under **Settings → App icon**. **Background** switches the four alternatives between light and dark. The default icon is always dark. The Dock shows your choice while OpenHoot is running, and the default icon returns after you quit. Finder always shows the default icon.

## Permissions

Use **Settings → Permissions** in OpenHoot or **System Settings → Privacy & Security** in macOS. Grant permissions to the copy you run. [OpenHoot Dev](../../BUILD.md#daily-development) has a separate identity.

For Accessibility or Screen & System Audio Recording, use the shortcut or button on the setup step or choose **Open System Settings** in OpenHoot’s permission settings. Turn on **OpenHoot** in the list that opens. macOS may show that name for OpenHoot Dev too. If it is missing, drag the app from the guide into the list or use **+** to add it. Confirm any macOS prompt and reopen OpenHoot if asked.

If the recording switch is on but OpenHoot still asks for access, return to setup and Control-click **Open screen recording settings**. After setup, go to **Settings → Permissions** instead. Choose **Request again…** and confirm **Reset & request**. This clears only the current app’s screen recording decision and lets you approve it again.

| Permission | Purpose |
| --- | --- |
| Microphone | Capture speech for Dictation and Voice Assistant. |
| Accessibility | Insert text at the cursor, listen for assigned mouse side buttons and let Voice Assistant control other apps through Computer Use. |
| Screen & System Audio Recording | Required for Voice Assistant setup and for including audio from other apps. Lets Voice Assistant capture the active window. Reopen OpenHoot if macOS asks. |

## Shortcuts

Tap **right ⌥ Option** to start and tap again to finish. If you previously denied microphone access, the shortcut opens the microphone settings directly. You can also hold it while speaking and release to finish. Press **Esc** to cancel. **Undo** brings the recording back for three seconds.

Double-tap **right ⌥ Option** to start [Voice Assistant](#voice-assistant). To replace either shortcut, click it in **Settings → Capture**. **Home** also lets you change a shortcut that cannot be used. Press a key, a key combination or a mouse side button (Mouse 4–8) once or twice. This changes only the selected shortcut. Press **Esc** to cancel or choose **Reset** to restore its default. Left and right modifiers are distinct. Avoid shortcuts you use for typing.

Mouse shortcuts require Accessibility permission. A bound button replaces its usual action, such as Back or Forward, on every mouse sending that button number. This includes single clicks when you bind a double-click. If a driver intercepts the button, or you use a programmable keypad or pedal, map it to an unused key such as F13–F20 and record that key in the same shortcut field.

<a name="openhoot-tasks"></a>
<a name="voice-tasks"></a>

## Voice Assistant

1. Install a [speech model](#speech-models). In **Settings → AI models → AI subscription**, choose **Connect** and complete the agent’s sign-in if prompted.
2. Use **Intent detection** to choose which agent interprets the request. Use **Agent tasks** to choose which agent carries it out. Each has its own model, effort and Fast settings. Connecting a subscription selects it for both roles.
3. Double-tap **right ⌥ Option** and say “Create a short packing list for a day hike.” Pause to submit. To speak through pauses, hold the second press and release to submit. Press **Esc** or choose **✕** to cancel the request. A canceled request cannot be brought back.
4. Follow progress in OpenHoot. Answer a question or review a Computer Use confirmation on the island. You can cancel a running task, follow up on a recent task or open a supported session in the agent app. Opening History never starts saved work.

**Replying to a task.** While the card says **Listening**, your first transcribed reply goes to that task. You can answer part of a question, ask for details or change the plan. For example, if the agent asks for an address and phone number, you can say “Use the office address. I’ll give you the number later.” In **Tasks**, type an answer in the field below the task, or click its microphone and speak. Click the microphone again to stop listening without replying. Starting dictation or a new spoken task pauses the card’s microphone. Collapse the card to stop listening if other people are speaking nearby.

**Confirming a step.** Say “Go ahead” to approve the action as shown, use the confirmation button or choose **Cancel step** to decline. You can also say “Wait, change the date to Friday” or ask a question. OpenHoot returns those words to the agent and leaves the proposed action unapproved. A revised action that needs approval gets a new confirmation.

OpenHoot first checks the Codex CLI bundled with ChatGPT or Codex, or the Claude Code CLI managed by Claude Desktop. It then checks other local copies. If none works, install the agent on your Mac and retry. Claude Code may require its own sign-in even when Claude Desktop is signed in.

Voice Assistant can type a response directly into the field where you first pressed the shortcut. It never sends **⌘V** for a spoken reply. If you switch fields or apps, or the editor only supports pasting, paste the response yourself. OpenHoot also asks you to paste when it detects secure input or cannot verify the field. In these cases the copy stays on this Mac and the text stays out of History. Clipboard managers may still read it.

**What the agent can access.** OpenHoot transcribes audio on this Mac. The installed agent may send task text, screen context and tool results to its provider and consume your subscription quota. Only request work you trust it to perform. Codex runs with full access and Claude Code skips its per-command permission prompts. Both can read and write files and run commands.

Computer Use gives the agent access to the Mac for the current task. With permission, OpenHoot can include a picture of the active window. Review any action that OpenHoot asks you to confirm. These confirmations cover the connector’s specified actions and do not restrict commands the agent runs independently.

## Dictation

Place the cursor in an editable field, start dictation, speak and finish. **Keep the cursor in the intended field until the words appear.** If you switch apps, conversations or fields, the text can land in the new location.

When you dictate into another app, OpenHoot puts the finished text on this Mac’s clipboard and sends **⌘V** once. It restores the previous contents if it has a complete copy and can confirm the paste. **If OpenHoot can’t confirm an ordinary paste, it leaves your words on the clipboard.** Some editors accept the text without letting OpenHoot verify it. Check the field before pressing **⌘V** yourself. OpenHoot never retries automatically or overwrites a newer copy.

The capsule at the bottom of the screen shows your voice while you speak and a tick once the text has been sent to the field. Move the pointer over it to cancel with **✕** or finish with **✓**. If your microphone delivers no sound for four seconds, it says **No sound detected**.

**Canceling.** Press **Esc** or choose **✕** at any time before insertion starts, also while you wait for polishing. If you had said something, **Canceled** stays for three seconds. **Undo** types the text into the field you are in at that moment. OpenHoot finishes the transcript on this Mac during those seconds and forgets it if you don't undo. Press **Esc** again to drop it at once.

**Reviewing changes.** When polish or your dictionary changes a longer dictation a lot, the capsule shows the number of changes instead of the tick. Choose **View** to see them. **Use as spoken** puts your original words in place of the typed text until you type, click elsewhere or switch apps. **Copy as spoken** copies them. OpenHoot does not offer this for private fields, dictation with system audio or text that is being proofread.

Some apps draw their own text boxes and can receive a paste even when macOS cannot identify the field. In browsers, OpenHoot sends **⌘V** only when it can verify that the focused field is editable. Otherwise, you can paste the text yourself. Inside OpenHoot, dictation can insert text directly without changing the clipboard.

**Avoid dictating passwords or other secrets.** OpenHoot can paste into password fields. It never reads their contents to check a paste. If it detects secure input or cannot identify the field when you start dictation, it skips polish, History, statistics and [recordings](#recordings) for that dictation. The clipboard copy stays on this Mac, where other apps and clipboard managers may read it.

- **Copied** means you can paste the words yourself. Check the field first, then press **⌘V** if the words are missing.
- **Check whether the text was pasted** means the clipboard changed during delivery. OpenHoot keeps the newer copy. Check the editor before trying again. OpenHoot asks VoiceOver to announce this warning once without moving focus or reading your dictation aloud.

### Counts

Home and Insights count the dictations OpenHoot delivered: words, speaking time, the hour and the app that received them. The numbers stay on this Mac and hold no text. Daily numbers start with the first launch of a version that keeps them. That launch also counts the dictations still in History, whose speaking time and app are unknown. Deleting a dictation does not change the numbers.

### Dictionary

Add names and terms under **Dictionary** to correct their spelling in finished dictations. OpenHoot replaces words on this Mac after recognition and polish, just before it inserts the text. The dictionary does not change what the speech model hears. Use **Heard as** for a word that comes out as something else. Without it, OpenHoot only corrects names with a capital inside, such as OpenHoot, and counts the others. A listed word that is already right stays as it is, even if it contains something you entered under **Heard as**. OpenHoot leaves detected password fields alone.

The dictionary stays on this Mac. With [proofreading](#proofreading) on, a draft sent to Codex contains words the dictionary has already corrected, never the dictionary itself.

### History

**History** lists your dictations and spoken tasks by day. Filter by **Dictation** or **Voice Assistant**, choose an app or search the final text and the words as spoken. Select an entry to read it. If polish, the dictionary or proofreading changed the text, **Changes** marks what was removed and added, and **As spoken** shows the original words. Use ↑ and ↓ to move, **⌘C** to copy, **⌘F** to search, Space to play a [recording](#recordings) and Delete to remove a dictation. Delete a spoken task on the **Tasks** page. Dictations saved by earlier versions show only their text and time.

### Recordings

**Settings → Capture → Keep recordings** is off by default. While it is on, OpenHoot keeps the microphone's sound of each delivered dictation for seven days so you can play it in History. OpenHoot keeps no recording of a private dictation, one that includes system audio or one longer than 30 minutes. If you turn the setting off while dictating, that dictation keeps no recording. Existing recordings are deleted when their seven days end. To delete one sooner, delete its dictation in History. Recordings are left out of Time Machine backups.

### Optional usage sharing

Preview and stable releases preselect **Share usage to help improve OpenHoot** on the last step of first-time setup. Clear the checkbox to keep sharing off. Sharing stays off until you finish setup or choose **Set up later**. You can change your choice in **Settings → General → Help improve OpenHoot**. Updates preserve your setting. Usage sharing and [proofreading](#proofreading) have separate settings. OpenHoot Dev does not offer usage sharing.

While sharing is on, the app sends new usage outcomes, timings and reliability counts to OpenHoot for analysis in PostHog. A random identifier connects events across launches. Audio, transcripts, task content, screenshots and logs stay out of these events. Switch it off to stop reporting and cancel pending requests. The random installation ID stays in app preferences on your Mac. If you switch sharing back on, OpenHoot uses the same ID for new events. It does not upload activity from the time sharing was off. [Event details](posthog.md) · [Privacy Policy](https://openhoot.ai/privacy)

### Live text

**Settings → Capture → While you speak** sets what you see during dictation and Voice Assistant requests. **Play example** shows each choice without recording.

- **Voice only** shows the waveform without words. This is the default.
- **At the bottom** shows the draft above the waveform, up to three lines.
- **By the cursor** shows the draft where you are typing. If the app does not tell where its cursor is, the draft appears at the bottom.

A draft can appear even when the cursor is in a password field or OpenHoot cannot identify the field. If you include system audio in dictation, drafts can also show speech from other apps. Stop or cancel the recording or choose **Voice only** to hide it.

If you had turned on **Show live text** in an earlier version, OpenHoot shows the draft at the bottom until you choose something else.

Under **Settings → AI models → Dictation → Advanced…**, change **Dictation update rate** to control how often the draft changes. **On stop** waits until you finish to transcribe. New choices apply to the next recording.

### Proofreading

**Settings → Capture → Enable proofreading** is on by default. This switch also covers [fields OpenHoot can’t read back](#proofreading-without-readback).

**Upgrading?** If your installation already received the one-time proofreading default, this update keeps your choice. Otherwise, OpenHoot turns proofreading on once, even if you previously turned it off. You can turn it off before dictating. Later launches and reconnects keep your choice. Preview and stable have separate preferences.

Without a Codex connection, the switch still shows your setting and dictation stays on your Mac. To keep dictation local even after Codex connects, turn off **Enable proofreading**. You can do this offline. Your [local polish model](#polish) still cleans up the transcript if enabled.

Proofreading requires Apple silicon, GPU acceleration and a Codex sign-in with access to GPT-6.3 Astra audio input. Choose Parakeet Unified English 0.6B for English or Qwen3-ASR 1.7B or 0.6B for Chinese, English or automatic language detection. All three use the Q4_K_M variant. Choose English explicitly with Qwen to use its English confidence threshold.

For regular text fields, Codex can prepare empty sessions with OpenAI while you speak. This step sends no audio or text. OpenHoot checks recognition confidence on your Mac. A high error risk or an uncertain English term in mixed Chinese and English can trigger proofreading.

OpenHoot sends a recording or transcript for proofreading only when Codex is connected and the local check flags a likely error. **This can happen after OpenHoot sends the paste command, even if it cannot confirm the paste.** Codex can send two requests to OpenAI in parallel. Each can use subscription credits.

- **Astra** checks **the full microphone recording and OpenHoot’s final draft**. The draft includes local polish when it succeeds. Otherwise it contains the first transcript.
- **Luna** compares **the first transcript and OpenHoot’s final draft** without audio. The first transcript can include words that local polish removed.

Neither request includes custom polish instructions, surrounding editor text or personal dictionaries. Words already in the submitted text are included. Only dictate content you are willing to share. Turning off proofreading stops future requests to both models. It cannot recall data already sent.

OpenHoot skips both checks if it detects a password field or secure input, if the recording includes system audio or if recognition is incomplete or unscored. Recording duration does not change that decision. OpenHoot sends the entire recording in a single Astra request. Long requests can take more time, use more credits or exceed a provider limit. If local polish fails, a complete scored recognition can still be reviewed. A review failure or timeout leaves the inserted text in place. OpenHoot asks for all clear word corrections, with no fixed edit count. Astra can miss errors or make mistakes. It is instructed to preserve local cleanup, including removed fillers. No suggested words are automatically saved to a dictionary.

The bottom capsule shows **Checking…** only when an eligible check starts. A skipped check has no review message. If Luna finishes first and finds no reason to wait, OpenHoot ends the check and ignores any later Astra suggestions. Otherwise, Astra review proceeds as usual, even if Luna is unavailable. Cancelling an in-flight request may leave work running at the provider and does not guarantee a refund.

The **Checking…** capsule closes immediately when Luna ends the check early, Astra suggests no changes or OpenHoot filters out all suggestions. The draft stays as written and may still contain mistakes. You decide when to send it. If the review fails, **Review incomplete** appears. Suggestions open beside the editor and the capsule closes. You can start a new recording while a check is running. Review feedback stays off the island.

OpenHoot applies corrections automatically by default. A green outline briefly marks the original words. If the editor cannot locate a word reliably, the strip shades that original word instead. After about half a second, OpenHoot applies the changes together. The new words briefly turn green and the strip shows each original word next to its replacement. Click **Undo** within five seconds to restore the inserted draft, including any local polish. Scroll across a long strip to see all the changes.

Typing, clicking elsewhere, scrolling outside the strip, switching apps or starting a new recording cancels a pending automatic change. The app checks the destination and draft again before editing. Continuing to type after a change closes the strip and its **Undo** button. OpenHoot never sends the message.

When keyboard verification is required, OpenHoot skips proofreading if it can’t monitor input. In other editors, unavailable input monitoring leaves manual confirmation available. OpenHoot also asks for confirmation if you previously chose manual review or the editor cannot undo the change. Hover over a suggestion to emphasize its word. Click **×** to keep that word. Click **Replace** or press **Tab** when the button displays that key to apply the remaining suggestions together. Only a manual strip showing the Tab hint reserves that key.

When corrections span paragraphs in a supported web editor, OpenHoot selects the affected text and pastes the changes together. It preserves the paragraph breaks and restores your clipboard unless you copied something newer. Undo follows the same checks. If OpenHoot cannot save every clipboard format, automatic paste is unavailable.

If OpenHoot can identify an ordinary field but cannot verify a replacement, **Copy revision** copies the revised dictation for manual use. An ambiguous edit shows **Check the text in your editor**. Inspect the result before trying another change.

#### Proofreading without readback

Some editors accept a paste but cannot reliably report what appeared. With proofreading on, Codex can review the recording and OpenHoot’s draft even if the editor ignored the paste. OpenHoot skips detected password fields, but an unidentified field could be a password field. **Avoid dictating secrets.** When OpenHoot cannot identify the field, it skips polish, History and usage statistics for that recording.

OpenHoot only selects text in these editors when it needs to apply or undo a correction. It selects backward from the cursor by the length of the draft and copies the selection for comparison on your Mac. **Clipboard managers may see this selection.** OpenHoot pastes the revision only if the original text matches exactly. **Undo** requires the same check against the revision. Neither model receives the clipboard selection.

OpenHoot stops the check if you change apps or windows, or if it can’t monitor input. Browser pages that cannot accept ordinary dictation still require manual paste. Selection, copy and paste shortcuts can behave differently across editors. Check the result before sending. WeChat requested a new sign-in during testing. Replacement and undo across paragraphs in WeChat remain unverified.

### Microphone and system audio

Choose **Settings → Capture → Microphone**. **Follow system** uses the current default input. Stop capture before changing devices. If the selected microphone disconnects, reconnect it or choose another before trying again.

Dictation uses only the microphone by default. To include speech from other apps, turn on **Include system audio in dictation** and grant the [recording permission](#permissions). Check that everyone involved is comfortable with recording.

OpenHoot starts a new paragraph after a pause longer than three seconds or a change of source. If system audio contains speech that OpenHoot transcribes, the whole dictation labels microphone paragraphs `You` and system paragraphs `Them`. People sharing one source share a label. If only the microphone produces text, you get plain paragraphs. Copying and History preserve the same layout.

## Speech models

In **Settings → AI models → Dictation**, choose **Chinese** or **English** under **Dictation language**. New installations start in Chinese when Chinese is the first macOS language, and in English otherwise. Upgrading preserves manual selections.

Choosing Chinese or English resets both model choices for that language to **Automatic selection**. OpenHoot prefers compatible speech and polish models already on your Mac. If files are missing, it shows the download size.

**Models selected** means OpenHoot has chosen a pair. Wait for speech verification to finish before dictating. Once dictation is ready, you can start speaking even if the optional polish model is still installing. Until polish is ready, OpenHoot keeps the original transcript.

| Language | Recommended speech model | Recommended local polish |
| --- | --- | --- |
| English | Parakeet Unified English 0.6B (`Q4_K_M`) | S1-mini by Superwhisper (`Q4_K_M`) |
| Chinese | Qwen3-ASR 1.7B (`Q4_K_M`) | Utter Dictation Polish v8b (`Q8_0`) |

On first launch in Chinese, OpenHoot looks for Qwen3-ASR 1.7B even if a different speech model is cached. If you already use the previous automatic Chinese model, Qwen3-ASR 0.6B (`Q4_K_M`), OpenHoot downloads the new model (about 1.32 GB) in the background. You can keep dictating. The next recording after verification uses the new model. OpenHoot keeps the old files and your Voice Assistant and polish settings.

You can cancel the upgrade in **Settings → AI models → Dictation**. Quitting during the transfer allows it to resume on launch. After a lost connection, OpenHoot retries once on the next launch. If you cancel or the retry fails, use **Advanced…** to resume or download the model when convenient.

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

Stable stores data under `~/.openhoot` and Preview under `~/.openhoot-preview`. An explicit `OPENHOOT_HOME` selects a different directory. See [build defaults](../../BUILD.md#daily-development) before testing another build. Files can contain sensitive text. Preserve existing directories when upgrading.

If you used `Voice.app`, quit it before starting OpenHoot. The two apps use the same default shortcut and helper port. OpenHoot leaves `~/.voice` and the older app’s preferences untouched. It does not import history, models or settings from that installation. Use the older app to view those records. In OpenHoot, grant permissions and [choose a speech model](#speech-models) again. Both apps can reuse compatible files from a shared Hugging Face cache.

| Path | Contents |
| --- | --- |
| `openhoot-input/history.json` | Recent dictation text, the words as spoken, speaking time and the receiving app, subject to a 30-day retention period. |
| `openhoot-input/usage.json` | Words, dictations and speaking time by day, hour and app, without text. |
| `openhoot-input/dictionary.json` | Your dictionary. |
| `openhoot-input/recordings/` | Recordings of dictations, kept for seven days while **Keep recordings** is on. |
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
| The shortcut does nothing | Check the selected model and microphone, then right-click the island and choose **Dictation**. Quit other copies using the same shortcut. |
| The text did not appear | Check where the cursor was when dictation finished. If the words are still on the clipboard, click the field and press **⌘V**. Otherwise, check **History** for a copy. |
| You see **Copied** | Click an editable field and press **⌘V**. If this keeps happening in TextEdit, check **Accessibility** for the running copy of OpenHoot. |
| Dictation sounds correct but a cleanup is missing | Check **Dictation language** and **Advanced… → Polish model** in [Dictation settings](#speech-models). Test with polish off to compare. |
| The helper cannot start | Check that no other copy is using the same data directory or port. Keep the files in place. |
