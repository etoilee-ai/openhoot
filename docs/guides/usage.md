# Using OpenHoot on macOS

OpenHoot turns speech into text on your Mac. Transcription and optional polish work offline. [Proofreading](#proofreading) uses Codex. Voice Assistant uses a local agent. Install [model files](#speech-models) once and keep them on a local disk.

## First launch

[Install OpenHoot](release-install.md) and open it. OpenHoot preselects **Chinese** if Chinese is your Mac’s first language and **English** otherwise. It checks installed models and the local cache, then starts downloading missing recommendations from Hugging Face while you choose. The speech model installs first, followed by optional polish. You can follow progress in the top bar and continue setup without waiting.

1. On **Choose your dictation language**, select **English** or **Chinese**. Your choice takes effect when you click **Next**. If you changed languages, OpenHoot switches to the new recommendations and reuses matching files. The interface follows the system language by default. You can change it separately in the top bar.
2. On **Try Dictation**, choose **Allow microphone** or press right ⌥ Option, then accept the macOS prompt. The shortcut lights up blue on the keyboard when you press it. Then choose **Open Accessibility settings** and turn on OpenHoot. Return to OpenHoot and choose **Continue**.
3. On **Voice Assistant**, choose **Open screen recording settings** and turn on OpenHoot under **Screen & System Audio Recording**. If OpenHoot shows **Reopen to apply**, choose it. OpenHoot returns to step 3 and checks access again. Choose **Continue** once all three permissions are active.
4. On **Connect your AI subscription**, choose Claude or ChatGPT to connect, or choose **Set up later** to defer only the subscription. [Cloud proofreading](#proofreading) is on by default. Without a Codex connection, dictation stays on your Mac.

On the two permission screens, each click or shortcut requests one permission. The button changes to **Continue** once all permissions required so far are active. OpenHoot skips prompts for permissions you already granted.

Shortcut practice is optional. Choose **Change shortcut** to try another key or combination. If access is missing, use the shortcut to request it. After granting all permissions for a step, press the shortcut again to practice. Voice Assistant shows scripted examples. Practice shows your microphone level without taking screenshots, inserting text, saving your words or running a task.

Use **Back** to revisit a step. Quitting before you finish saves your place. After setup, the checklist on **Home** shows missing models and permissions. If you chose **Set up later**, select **Connect** on the **AI subscription** row. Without an AI subscription, you can still dictate, but OpenHoot won’t check proper nouns.

To try real dictation, wait for the speech model to finish installing. Click inside a new TextEdit document, tap right ⌥ Option, say “Bring the notes at three,” then tap again. Check the inserted text.

After setup, click the Dock icon or choose **Window → Open main window**. Click the globe in the navigation bar to change the interface language. To change your dictation language or manage downloads, open [**Settings → AI models → Dictation**](#speech-models).

OpenHoot does not keep a status icon in the system menu bar. Closing the window leaves OpenHoot running. Choose **Quit OpenHoot** to exit.

On first launch, OpenHoot registers to open when you log in to your Mac. If setup is unfinished, the setup window comes to the front at login. After setup, only the island appears and the main window stays closed. To turn this off, go to **Settings → General → Launch OpenHoot at login**. If macOS asks for approval, allow OpenHoot in **System Settings → General → Login Items**. Updates keep your existing choice.

To change the icon in the Dock and the navigation bar, choose one under **Settings → App icon**. **Background** switches the four alternatives between light and dark. The default icon is always dark. The Dock shows your choice while OpenHoot is running, and the default icon returns after you quit. Finder always shows the default icon.

## Permissions

Use **Settings → Permissions** in OpenHoot or **System Settings → Privacy & Security** in macOS. Grant permissions to the copy you run. [OpenHoot Dev](../../BUILD.md#daily-development) has a separate identity.

For Accessibility or Screen & System Audio Recording, use the shortcut or button on the setup step or choose **Open System Settings** in OpenHoot’s permission settings. Turn on **OpenHoot** in the list that opens. macOS may show that name for OpenHoot Dev too. If it is missing, drag the app from the guide into the list or use **+** to add it. Confirm any macOS prompt and reopen OpenHoot if asked.

If the recording switch is on but OpenHoot still asks for access, return to setup and Control-click **Open screen recording settings**. After setup, go to **Settings → Permissions** instead. Choose **Request again…** and confirm **Reset & request**. This clears only the current app’s screen recording decision and lets you approve it again.

| Permission | Purpose |
| --- | --- |
| Microphone | Capture speech for Dictation and Voice Assistant. |
| Accessibility | Insert text at the cursor, listen for assigned mouse side buttons and let Voice Assistant control other apps through Computer Use. |
| Screen & System Audio Recording | Required for Voice Assistant setup and for including audio from other apps. Lets Voice Assistant capture the active window and lets [proofreading](#dictionary) read visible text using local OCR. Reopen OpenHoot if macOS asks. |

## Shortcuts

Tap **right ⌥ Option** to start and tap again to finish. If you previously denied microphone access, the shortcut opens the microphone settings directly. You can also hold it while speaking and release to finish.

Double-tap **right ⌥ Option** to start [Voice Assistant](#voice-assistant). To replace either shortcut, click it in **Settings → Capture**. You can also change any shortcut shown on **Home**. Press a key, a key combination or a mouse side button (Mouse 4–8) once or twice. This changes only the selected shortcut. Press **Esc** to cancel or choose **Reset** to restore its default. Left and right modifiers are distinct. Avoid shortcuts you use for typing.

Mouse shortcuts require Accessibility permission. A bound button replaces its usual action, such as Back or Forward, on every mouse sending that button number. This includes single clicks when you bind a double-click. If a driver intercepts the button, or you use a programmable keypad or pedal, map it to an unused key such as F13–F20 and record that key in the same shortcut field.

<a name="openhoot-tasks"></a>
<a name="voice-tasks"></a>

## Voice Assistant

1. Install a [speech model](#speech-models). In **Settings → AI models → AI subscription**, choose **Connect** and complete the agent’s sign-in if prompted.
2. Use **Intent detection** to choose which agent interprets the request. Use **Agent tasks** to choose which agent carries it out. Each has its own model, effort and Fast settings. Connecting a subscription selects it for both roles.
3. Double-tap **right ⌥ Option** and say “Create a short packing list for a day hike.” Pause to submit. To speak through pauses, hold the second press and release to submit. Press **Esc** to discard the capture.
4. Follow progress in OpenHoot. Answer a question or review a Computer Use confirmation on the island. You can cancel a running task, follow up on a recent task or open a supported session in the agent app. Opening History never starts saved work.

**Replying to a task.** While the card says **Listening**, your first transcribed reply goes to that task. You can answer part of a question, ask for details or change the plan. For example, if the agent asks for an address and phone number, you can say “Use the office address. I’ll give you the number later.” In **Tasks**, type an answer in the field below the conversation, or click its microphone and speak. Click the microphone again to stop listening without replying. Starting dictation or a new spoken task pauses the card’s microphone. Collapse the card to stop listening if other people are speaking nearby.

**Confirming a step.** Say “Go ahead” to approve the action as shown, use the confirmation button or choose **Cancel step** to decline. You can also say “Wait, change the date to Friday” or ask a question. OpenHoot returns those words to the agent and leaves the proposed action unapproved. A revised action that needs approval gets a new confirmation.

OpenHoot first checks the Codex CLI bundled with ChatGPT or Codex, or the Claude Code CLI managed by Claude Desktop. It then checks other local copies. If none works, install the agent on your Mac and retry. Claude Code may require its own sign-in even when Claude Desktop is signed in.

To translate a short selection, select the text in an editable field, double-tap the shortcut and say “Translate this into English.” For a rewrite, say “Polish the selected text.” Simple requests can finish after about a second of silence. Hold the second press if you want to pause while speaking.

Voice Assistant can type a response into the field where you first pressed the shortcut. In editors that need a paste, including web editors, OpenHoot checks that the original field is still editable and focused, then sends **⌘V** once. If you see **Check whether the text was pasted**, check the field before pasting manually to avoid a duplicate.

If you switch fields or apps, or OpenHoot detects secure input or cannot verify the field, it leaves a private copy for you to paste. Unconfirmed pastes and private copies stay out of History. Clipboard copies stay on this Mac, where clipboard managers may still read them.

**What the agent can access.** OpenHoot transcribes audio on this Mac. The installed agent may send task text, screen context and tool results to its provider and consume your subscription quota. Only request work you trust it to perform. Codex runs with full access and Claude Code skips its per-command permission prompts. Both can read and write files and run commands.

Computer Use gives the agent access to the Mac for the current task. With permission, OpenHoot can include a picture of the active window. Review any action that OpenHoot asks you to confirm. These confirmations cover the connector’s specified actions and do not restrict commands the agent runs independently.

## Meetings

Call detection is on by default after setup. OpenHoot checks which supported calling apps and browsers are using the microphone. It can mistake a voice message or a microphone test for a call. With existing Accessibility access, it can also check call control identifiers in Zoom, Teams, Slack and browser toolbars. Detection never reads page content, URLs, window titles or messages. To turn off reminders, clear **Settings → Capture → Automatically detect any call**.

The **Start Meeting** button fills from left to right over 20 seconds. The countdown pauses while you hover over the reminder, focus it with the keyboard or VoiceOver, or open the arrow menu. You can dismiss the reminder or choose **Snooze for 2 min** from the menu. If the countdown ends, the reminder disappears without recording.

Get everyone’s permission, then choose **Start Meeting** in the reminder or in **Meetings**. In the separate Note window, edit the title or write in **My thoughts**. **Transcript** labels your microphone **You** and mixed system audio **Them**. Closing the window leaves recording running in the background. Use the floating timer to reopen the note or choose **Stop recording** there or in the note.

**Settings → Capture → Stop recording when a call ends** is on by default. It works independently of start reminders. Turning it off dismisses a pending end prompt and keeps recording.

- If you started from a reminder, OpenHoot follows that app. For a manual start, it can link a single Zoom, Teams or Webex app that starts using the microphone within the first six minutes and keeps using it for a minute.
- When the app releases the microphone, OpenHoot checks for a device switch, reconnection, active call controls and recent speech from other apps. **Has the meeting ended?** can appear even with the Note closed. When the prompt says **Stopping in**, OpenHoot stops after the ten-second countdown. Continued system audio can pause the countdown. You can choose **Stop now** or **Keep recording** even while it’s paused. A browser can use the microphone for many reasons. A browser prompt marked **Keeps recording** closes without stopping.
- For a manual recording without a linked call, the first words start a silence check. After ten minutes of healthy capture without new transcription, you have 30 seconds to keep recording. New words cancel the warning.
- Hover over the prompt or focus it to pause the countdown. Click the question to focus it, then use Tab and Return or Space to choose. Escape keeps recording. Reconnecting before the countdown ends cancels the prompt. Once stopped, a note won’t start recording again.

Mute and device changes can look like a hang-up. A browser or app that keeps the microphone open can hide one. Use **Stop recording** when you know the call has ended.

**Before you start**, check the agent named under **Meeting detected** or in **Meetings**. The reminder shows **Now** if no agent is selected. The **Start Meeting** tooltip and VoiceOver hint also explain consent and possible cloud use.

Transcription runs on your Mac. After a manual or automatic stop, once the final words are saved, OpenHoot can send the final transcript and **My thoughts** to the named Codex or Claude Code command-line app. The agent may send this text to a cloud model and use subscription credits. Generation never sends meeting audio.

The agent can fill a blank title even for a short meeting. Meetings lasting at least one minute also get a summary automatically. For shorter meetings, choose **Generate summary**. If no agent was named before recording or a different agent is selected when you stop, OpenHoot skips automatic generation. To set up an agent, connect an **AI subscription** under **Settings → AI models** and select it under **Agent tasks**.

Opening a past note never starts generation. Choose **Generate summary** or **Regenerate** to use your current agent and fill a missing title. Edit the summary directly or choose **Copy Summary** for just its text. OpenHoot asks before replacing edits and keeps your previous summary if generation fails.

### Review a saved note

Under **Past notes**, hover over a saved note to preview it. Click the row to edit it in the main window. If the note has a summary, it opens on **Summary**. Use the magnifying glass to find text in the summary. The reading time is an estimate.

The arrows move through all saved notes, newest first, even when you opened the note from a folder. When you search for notes, the arrows stay within the results. Choose **Open note in window** to move the editor to its own window. **Back to Meetings** returns to your list.

On a saved note’s row, choose **… → Copy Transcript** to copy just the dialogue with speaker labels. If the note has a summary, choose **… → Copy Summary** to copy just the summary.

**Share** opens the macOS share menu with the note text, including the transcript. In the editor, choose **… → Copy entire note** to copy that text. The editor’s link button copies a local link that opens the saved note in the same OpenHoot build channel on this Mac. The link contains only a note ID. Copying it uploads nothing and gives other people no access to the note.

### Organize or delete notes

Click **Add to folder** or the folder name on a row or beside the date. Search for a folder or choose **Create new folder** to create one and file the note. You can check several folders. Click a checkmarked folder to remove the note from it.

Under **Folders**, choose **Create folder** to make an empty folder, or open a folder to browse its notes. Right-click a note and choose **Remove from folder** to unfile it. Use the folder’s **…** menu to rename it or choose **Delete folder**. Confirming folder deletion keeps every note.

To permanently delete a saved note, choose **… → Delete** on the row or in the editor, then confirm. This removes the note, transcript and summary from this Mac. It cannot recall text you already shared or sent to an agent. Wait until recording and transcription have finished before deleting a meeting.

## Dictation

Place the cursor in an editable field, start dictation, speak and finish. Your editor handles **Esc** during dictation and while you wait for the text to appear. **Keep the cursor in the intended field until the words appear.** If you switch apps, conversations or fields, the text can land in the new location.

When you dictate into another app, OpenHoot puts the finished text on this Mac’s clipboard and sends **⌘V** once. It restores the previous contents if it has a complete copy and can confirm the paste. **If OpenHoot can’t confirm an ordinary paste, it leaves your words on the clipboard.** Some editors accept the text without letting OpenHoot verify it. Check the field before pressing **⌘V** yourself. OpenHoot never retries automatically or overwrites a newer copy.

Some apps draw their own text boxes and can receive a paste even when macOS cannot identify the field. In browsers, OpenHoot sends **⌘V** only when it can verify that the focused field is editable. Otherwise, you can paste the text yourself. Inside OpenHoot, dictation can insert text directly without changing the clipboard.

**Avoid dictating passwords or other secrets.** OpenHoot can paste into password fields. It never reads their contents to check a paste. Detected secure input skips polish, proofreading, History, statistics and audio retention. An unidentified field also skips polish, History and statistics. The optional [Preview replay trial](#local-data) can retain its audio. The clipboard copy stays on this Mac, where other apps and clipboard managers may read it.

- **Copied to clipboard** means you can paste the words yourself. Check the field first, then press **⌘V** if the words are missing.
- **Check whether the text was pasted** means the clipboard changed during delivery. OpenHoot keeps the newer copy. Check the editor before trying again. OpenHoot asks VoiceOver to announce this warning once without moving focus or reading your dictation aloud.

Home keeps your cumulative word count and estimated time saved on this Mac.

### Insights

**Insights** shows your speaking pace, dictations, speaking time and estimated time saved. Choose **7 days** or **30 days** for the figures and both rankings. The activity grid spans the dates shown below the figures. Darker squares mark the times when you dictated more.

- **Where your words went** shows each app’s share of words with a known destination. With more than five apps, the last row combines all but the top four.
- **Your dictionary in your dictations** shows the five most used spellings in your current [Dictionary](#dictionary). Each spelling counts once per dictation retained in **History**, even if you said it several times. Verified corrections and **Undo** update the counts.

Insights stays on this Mac. It counts delivered dictations, including copies to the clipboard. It excludes private dictation, Voice Assistant requests and failed or unconfirmed deliveries. Speaking pace and time saved use only words recorded with a duration. Time saved compares that duration with typing at 40 words or Chinese characters per minute.

On first use, Insights also counts older entries still in **History**. These can include Voice Assistant text because older versions did not record the source. They contribute to the word count, dictation count, activity grid and dictionary matches. Missing durations and destination apps stay unknown.

### Optional usage sharing

Preview and stable releases preselect **Share usage to help improve OpenHoot** on the last step of first-time setup. Clear the checkbox to keep sharing off. Sharing stays off until you finish setup or choose **Set up later**. You can change your choice in **Settings → General → Help improve OpenHoot**. Updates preserve your setting. Usage sharing and [proofreading](#proofreading) have separate settings. OpenHoot Dev does not offer usage sharing.

While sharing is on, the app sends new usage outcomes, timings and reliability counts to OpenHoot for analysis in PostHog. A random identifier connects events across launches. Audio, transcripts, task content, screenshots and logs stay out of these events. Switch it off to stop reporting and cancel pending requests. The random installation ID stays in app preferences on your Mac. If you switch sharing back on, OpenHoot uses the same ID for new events. It does not upload activity from the time sharing was off. [Event details](posthog.md) · [Privacy Policy](https://openhoot.ai/privacy)

### Live text

In **Settings → Capture → While you speak**, select a card to apply it immediately. The three previews animate automatically without using the microphone or typing into your apps.

- **Waveform at the bottom** shows only the waveform while you speak.
- **Text at the bottom** shows the latest words beside the waveform.
- **Text below the cursor** shows an underlined draft in a small window below the insertion point. New or revised words appear in gray. As consecutive drafts agree, earlier words darken. The waveform stays at the bottom.

**Text at the bottom** can show speech even when the cursor is in a password field. If you include system audio, drafts can include speech from other apps. This mode also shows Voice Assistant drafts. Switch to **Waveform at the bottom** to hide them.

**Text below the cursor** follows the text cursor in the original field, even if you move the mouse. Near the bottom of the screen, the draft can appear above the cursor. The preview leaves the field and clipboard untouched. Cancel to dismiss it. When you stop, OpenHoot inserts the result at the current keyboard focus and follows your usual proofreading settings.

The floating draft requires microphone dictation and a single insertion point in a supported editor. Only the waveform appears in password fields, when text is selected or when OpenHoot cannot locate the cursor. The same applies when including system audio or using **On stop**.

New installations start with **Waveform at the bottom**. OpenHoot keeps your previous all-fields **Show live text** choice as **Text at the bottom** if it was on, or **Waveform at the bottom** if it was off. If you previously chose **Type at the caret**, that choice now shows the floating draft.

Under **Settings → AI models → Dictation → Advanced…**, change **Dictation update rate** to control how often the draft changes. **On stop** waits until you finish to transcribe. New choices apply to the next recording.

### Proofreading

**Settings → Capture → Enable proofreading** is on by default. This switch also covers [fields OpenHoot can’t read back](#proofreading-without-readback).

**Upgrading?** If your installation already received the one-time proofreading default, this update keeps your choice. Otherwise, OpenHoot turns proofreading on once, even if you previously turned it off. You can turn it off before dictating. Later launches and reconnects keep your choice. Preview and stable have separate preferences.

The switch keeps your choice even while Codex is disconnected. Turn it off to stop proofreading and visible context requests. Dictation and optional [polish](#polish) then run on your Mac.

Proofreading requires Apple silicon, GPU acceleration and a Codex sign-in with access to GPT-6.3 Astra audio input. Choose Parakeet Unified English 0.6B for English or Qwen3-ASR 1.7B or 0.6B for Chinese, English or automatic language detection. All three use the Q4_K_M variant.

**What OpenHoot sends.** In an ordinary field, Codex sends Astra your microphone audio, the transcript, every enabled [dictionary spelling](#dictionary) and up to 20 nearby names available for that request. Astra receives no surrounding screen text, screenshot or custom local polish instructions.

**When proofreading starts.** Once the first transcript is ready, Astra can start checking it while your Mac prepares the local draft. For longer dictations, OpenHoot can send stable sections **while you are still speaking**. When you stop, it sends the remaining section without waiting for earlier replies. A later section can correct an earlier one if you change your mind. OpenHoot combines the sections into one revision.

**How corrections work.** Astra checks names and wording together. It can remove false starts, keep your final choice when you correct yourself and organize a list into numbered points. You can send the draft right away or wait for the revision. In Stable and Preview, Luna can find [names on screen and names to save](#dictionary) separately. Astra can review your draft without these names.

OpenHoot skips detected password fields, secure input and system audio. Only dictate content you are willing to share. Each request can use subscription credits, even if you cancel or the transcript or paste fails. OpenHoot cannot recall data already sent or guarantee a refund.

When proofreading is available, the capsule shows **Checking** from release through insertion and review. Local dictation without review finishes silently.

If Astra leaves the draft unchanged or returns an unusable suggestion, **Checking** closes and your draft stays in place. Connection or account failures can show **Review incomplete**. You can start a new recording while a check is running. Review feedback stays off the island.

In an ordinary field, if Astra’s complete revision is ready first and automatic replacement is on, OpenHoot inserts it directly. There’s no **Undo** button because there’s no earlier draft to restore.

If your Mac finishes first, or you chose manual review, OpenHoot inserts the local draft. Before applying a revision, OpenHoot checks that the draft is still there and unchanged. The strip beside the editor shows the original and corrected words it can match, such as **Rekrist → Raycast**. In supported editors, the corrected words briefly turn green in place. Scroll across a long strip to see more changes. If there are no clear word pairs, the revision is applied silently. When the strip appears, click **Undo** within five seconds to restore the entire draft, including any local polish.

Typing, sending the message, clicking elsewhere, scrolling outside the strip or starting a new recording cancels a pending automatic change. An app or space activation alone does not cancel a check in progress. Switching apps closes a visible strip. The app checks the destination and draft again before editing. Continuing to type after a change closes the strip and its **Undo** button. OpenHoot never sends the message.

When keyboard verification is required, OpenHoot skips post-insertion review if it can’t monitor input. In other editors, unavailable input monitoring leaves manual confirmation available. OpenHoot also asks for confirmation if you previously chose manual review or the editor cannot undo the change. For individual word corrections, hover over a suggestion to emphasize its word. Click **×** to keep that word. Click **Replace** or press **Tab** when the button displays that key to apply the remaining suggestions together. Only a manual strip showing the Tab hint reserves that key.

In supported web editors, OpenHoot can paste a revision with paragraph breaks without pressing Return. It restores your clipboard unless you copied something newer. Undo follows the same checks. If OpenHoot cannot save every clipboard format, automatic paste is unavailable.

If OpenHoot can identify an ordinary field but cannot verify a replacement, **Copy revision** copies the revised dictation for manual use. If the editor cannot confirm a monitored keyboard paste, the strip can still show matched word pairs and offer **Undo** for five seconds. OpenHoot checks the revised text before restoring the original.

#### Proofreading without readback

Some editors accept a paste but cannot reliably report what appeared. With proofreading on, Astra can review the recording and OpenHoot’s draft even if the editor ignored the paste. OpenHoot skips detected password fields, but an unidentified field could be a password field. **Avoid dictating secrets.**

For an unidentified field, OpenHoot checks the original destination and input monitoring after the paste command. OpenHoot can then use [whole-window OCR](#dictionary) and ask Luna to extract names for this review only. If extraction fails, Astra still receives the recording and draft. These fields skip local polish, saved dictionary spellings, History, usage statistics and automatic learning.

OpenHoot only selects text in these editors when it needs to apply or undo a correction. It selects backward from the cursor by the length of the draft and copies the selection for comparison on your Mac. **Clipboard managers may see this selection.** OpenHoot pastes the revision only if the original text matches exactly. **Undo** requires the same check against the revision. Neither model receives the clipboard selection.

A change of destination prevents replacement. Switching apps alone may leave a request in progress. OpenHoot stops the check if it can’t monitor input. Browser pages that cannot accept ordinary dictation still require manual paste. Selection, copy and paste shortcuts can behave differently across editors. Check the result before sending. WeChat requested a new sign-in during testing. Replacement and undo across paragraphs in WeChat remain unverified.

### Dictionary

Open **Dictionary** in the top navigation bar. Search by spelling or alias, or choose **Add a word**, type a spelling such as *KiteDeck* and press Return. Entering the same spelling again brings the existing term into view. Click a row to edit, disable or remove the word. Press Return to save or Escape to cancel. **Undo** is available for five seconds after removal.

The most frequently used words appear first. For equal counts, newer entries come first. Click **Heard in 30 days** or **Added** to change the order. A dash marks an unknown date on older entries. **Heard in 30 days** counts the local dictation records containing that spelling, including records from before the word was added. Repeating the word in one dictation counts once. The bars reflect the largest count in the current results. Counts follow corrections, undo and history expiration. Private dictations and recordings kept for replay do not contribute.

In an ordinary field, **Astra receives every enabled spelling** during proofreading, including automatically added names and words unrelated to the draft. This applies even when no screen text is available. OpenHoot excludes aliases and disabled entries from the list. The local recognizer’s 20-term limit does not apply to the saved dictionary sent to Astra.

Use **All**, **Manual** and **Auto** to filter the list. A sparkle marks an automatically added name. Editing an entry preserves its source. When learning new names, OpenHoot gives existing manual entries priority if pronunciations overlap. Existing entries without a source are treated as manual. Disabling or removing a term excludes it from dictionary suggestions and automatic additions. It does not redact that spelling from your dictation or visible text.

**Visible context.** With Codex connected and Luna context extraction enabled, Stable and Preview can send visible text to OpenAI **without redaction**. This includes timestamps, @mentions, links and potentially sensitive details such as private messages, passwords, API keys and verification codes. Turn off **Enable proofreading** before dictating if the window may contain information you do not want to share.

In an ordinary field, OpenHoot can send visible lines to Luna during recording to find nearby names. Names available at release can help local recognition. Names available by the time Astra starts can help proofreading. Neither step waits for extraction. The request can use credits even if you cancel the recording. Turning off proofreading stops further context requests and cannot recall text already sent.

**Whole-window text recognition (OCR).** By default, OpenHoot reads the entire window where you started dictating. If you’ve already granted **Accessibility** and **Screen & System Audio Recording**, no additional setup is needed. Luna can receive up to 64 KiB of text with no line limit, including the title, sidebars, previews of other chats and existing drafts. OpenHoot processes one image in memory on your Mac and never saves or uploads it. If you switch apps after capture, the original text can still go to Luna for that dictation. OpenHoot does not capture the new window.

If capture is unavailable or OCR returns no text, OpenHoot can use Accessibility to read the column above a verified ordinary field. If the initial window or focus checks fail, OpenHoot sends no screen text. The column excludes the draft, detected password fields, sidebars and the top 60 points of the window. OpenHoot sends up to 48 distinct, nonempty lines (16 KiB total), starting nearest the field.

Launching OpenHoot with `-openhoot.windowOCR NO` keeps the scan within that column. If Accessibility returns no text and Screen Recording is authorized, OpenHoot can run local OCR on the same region. If the editor moves or Accessibility stops responding, OpenHoot can retry the column scan once during recording. It must verify the same field and window, and the new region must fit inside the original region.

For an [unidentified field](#proofreading-without-readback), OpenHoot requires Screen Recording access and checks the original paste destination before sending recognized text to Luna. Up to 20 names from that window can accompany the audio check. Detected password fields, secure input and system audio remain excluded.

**Local dictionary hints.** On supported Apple silicon models with GPU acceleration, enabled saved names can help the first transcript even when proofreading is off or Codex is disconnected. OpenHoot checks the original editor for up to 40 ms. Password fields, unverified destinations and system audio are excluded. The local helper can use up to 20 spellings in total, starting with nearby names, then manual entries, then automatically learned names. The saved-only path uses no screen text. Aliases stay out of the decoder. OpenHoot uses the list only for the last unfinished part of dictation. The recognizer receives the eligible names together in one pass. It can still miss a name or mistake an ordinary word for a name. If it returns the entire list of two or more names together in order, OpenHoot stops delivery to avoid exposing the list. This can also happen if you intentionally say all the names in sequence.

The supported Q4_K_M models are Qwen3-ASR 1.7B in Chinese, automatic and English modes, Qwen3-ASR 0.6B in English, Parakeet Unified English 0.6B and Whisper Small English. Whisper uses only saved entries. In Chinese and automatic modes, Qwen3-ASR 0.6B uses only verified nearby names.

**Automatic additions in Stable and Preview.** With visible context enabled, OpenHoot can learn names of people, projects, internal teams and tools after a successful review. Luna considers names found on screen that also appear in the text you keep, even if they were correct from the start. It can also consider corrected words in a revision. A whole message never counts as a dictionary entry.

This check runs in the background. This request can use credits and sends OpenAI **the full final dictation** and candidate spellings. It includes no audio, screenshot, surrounding lines or separate copy of the earlier draft.

Typing or switching apps after a replacement closes the strip and lets learning finish. If you use the strip’s **Undo** within five seconds and OpenHoot restores the draft, it cancels pending learning or removes only new entries from that correction that you haven’t edited or reused. A failed check or copied revision adds nothing. If the background request fails, your text stays as written.

Turn off **Settings → Capture → Enable proofreading** to stop context matching and automatic additions. This leaves the saved dictionary on your Mac. Deleting or renaming a term prevents its old spelling from being learned again. Use **Undo** or add that spelling manually to restore it. OpenHoot starts with an empty dictionary and never mines your history or previous installations.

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

**Local Preview replay.** Launching Preview with `-openhoot.keepDictationAudio YES` saves completed microphone dictations as 16 kHz mono 16-bit PCM WAV files, including those in unidentified fields. This is independent of proofreading. It excludes detected password fields, secure input, system audio, practice, spoken tasks and cancelled or failed captures. The WAV files stay in `~/.openhoot-preview/openhoot-input/replay-audio/` by default and have no automatic expiry. Launch without the flag to stop saving new files.

If you used `Voice.app`, quit it before starting OpenHoot. The two apps use the same default shortcut and helper port. OpenHoot leaves `~/.voice` and the older app’s preferences untouched. It does not import history, models or settings from that installation. Use the older app to view those records. In OpenHoot, grant permissions and [choose a speech model](#speech-models) again. Both apps can reuse compatible files from a shared Hugging Face cache.

| Path | Contents |
| --- | --- |
| `openhoot-input/history.json` | Recent dictation text, subject to a 30-day retention period. |
| `openhoot-input/replay-audio/*.wav` | Optional Preview microphone recordings, separate from History. |
| `openhoot-input/insights.json` | Insights keeps daily word counts, speaking time and hourly counts without text. It removes app identifiers outside the last 30 calendar days at launch, hourly while running and when recording a dictation. |
| `state/openhoot.sqlite` | SQLite is an embedded file format for local records. OpenHoot can read saved work without restarting it. |
| `meeting-notes/` | One local file per note with its title, transcript, thoughts and summary. The separate `folders.v1` file stores private folder names and note IDs. |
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
| You see **Copied to clipboard** | Click an editable field and press **⌘V**. If this keeps happening in TextEdit, check **Accessibility** for the running copy of OpenHoot. |
| Dictation sounds correct but a cleanup is missing | Check **Dictation language** and **Advanced… → Polish model** in [Dictation settings](#speech-models). Test with polish off to compare. |
| The helper cannot start | Check that no other copy is using the same data directory or port. Keep the files in place. |
