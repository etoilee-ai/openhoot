# Using OpenHoot on macOS

OpenHoot turns speech into text on your Mac. Dictation and optional polish work offline. Voice Assistant uses a local agent. Install [model files](#speech-models) once and keep them on a local disk.

## First launch

[Install OpenHoot](release-install.md) and open it. OpenHoot checks installed models and the local cache, then automatically downloads missing recommendations from Hugging Face. The speech model installs first. The top bar shows read-only progress throughout setup. After setup, manage downloads and choose your dictation language in **Settings → AI models → Dictation**.

The first two steps each have one main button. Each click or shortcut requests one permission. The button changes to **Continue** when all permissions for that step and the previous one are active. If all required permissions are already active, you can continue without another prompt. The permission rows show the current status.

1. On **Try Dictation**, choose **Allow microphone** or press right ⌥ Option, then accept the macOS prompt. The shortcut lights up blue on the keyboard when you press it. Then choose **Open Accessibility settings** and turn on OpenHoot. Return to OpenHoot and choose **Continue**.
2. On **Voice Assistant**, choose **Skip screen recording · Skydive works without it** to continue with dictation and Skydive. To also use Voice Assistant, choose **Open screen recording settings** and turn on OpenHoot under **Screen & System Audio Recording**. If OpenHoot shows **Reopen to apply**, choose it. OpenHoot returns to step 2 and checks access again. Choose **Continue** once all three permissions are active.
3. On **Connect your AI subscription**, choose Claude or ChatGPT to connect, or choose **Set up later** to defer only the subscription. You can dictate offline without a subscription.

Shortcut practice is optional. Choose **Change shortcut** to try another key or combination. If access is missing, use the shortcut to request it. After granting all permissions for a step, press the shortcut again to practice. Voice Assistant shows scripted examples. Practice shows your microphone level without taking screenshots, inserting text, saving your words or running a task.

Use **Back** to revisit a step. Quitting before you finish saves your place. After setup, **Home → Finish setting up** shows missing models, a deferred subscription or any permissions you later revoke.

To try real dictation, wait for the speech model to finish installing. Click inside a new TextEdit document, tap right ⌥ Option, say “Bring the notes at three,” then tap again. Check the inserted text.

The interface follows the system language by default. The dictation language is a separate setting. After setup, click the Dock icon or choose **Window → Open main window**. OpenHoot does not keep a status icon in the system menu bar. Closing the window leaves OpenHoot running. Choose **Quit OpenHoot** to exit.

On first launch, OpenHoot registers to open when you log in to your Mac. If setup is unfinished, the setup window comes to the front at login. After setup, only the island appears and the main window stays closed. To turn this off, go to **Settings → General → Launch OpenHoot at login**. If macOS asks for approval, allow OpenHoot in **System Settings → General → Login Items**. Updates keep your existing choice.

## Permissions

Use **Settings → Permissions** in OpenHoot or **System Settings → Privacy & Security** in macOS. Grant permissions to the copy you run. [OpenHoot Dev](../../BUILD.md#daily-development) has a separate identity.

For Accessibility or Screen & System Audio Recording, use the shortcut or button on the setup step or choose **Open System Settings** in OpenHoot’s permission settings. Turn on **OpenHoot** in the list that opens. macOS may show that name for OpenHoot Dev too. If it is missing, drag the app from the guide into the list or use **+** to add it. Confirm any macOS prompt and reopen OpenHoot if asked.

If the recording switch is on but OpenHoot still asks for access, return to setup and Control-click **Open screen recording settings**. After setup, go to **Settings → Permissions** instead. Choose **Request again…** and confirm **Reset & request**. This clears only the current app’s screen recording decision and lets you approve it again.

| Permission | Purpose |
| --- | --- |
| Microphone | Capture speech for Dictation, Skydive and Voice Assistant. |
| Accessibility | Insert text at the cursor, expose app names and controls to Skydive, and enable Voice Assistant computer control. |
| Screen & System Audio Recording | Required for Voice Assistant and for audio from other apps. Skydive uses Screen Recording for screenshots, live window context and local recognition of visible text. Reopen OpenHoot if macOS asks. |

## Shortcuts

Tap **right ⌥ Option** to start and tap again to finish. If you previously denied microphone access, the shortcut opens the microphone settings directly. You can also hold it while speaking and release to finish. Press **Esc** to cancel.

Double-tap **right ⌥ Option** to start [Voice Assistant](#voice-assistant). Change either shortcut in **Settings → Capture**. Click the shortcut and press your preferred key or combination. Left and right modifiers are distinct. Avoid shortcuts you use for typing. Press **Esc** to cancel shortcut recording.

## Skydive Beta

Open **Experiment → Skydive Beta** above **Settings**. Under **Local speech recognition**, prepare **Qwen3-ASR 1.7B (Q4_K_M)**. This is the only local model Skydive needs. Your dictation model stays unchanged.

Under **Command model → ChatGPT plan**, choose **Sign in with ChatGPT** and finish authorization in your browser. Skydive connects directly to ChatGPT and uses your plan allowance. Its sign-in is separate from Voice Assistant and requires no Codex installation. Use the account menu to **Manage usage**, **Refresh models** or **Disconnect**.

Skydive keeps its sign-in in a local file under `~/Library/Application Support/OpenHoot/skydive/credentials/`. Only your macOS user has file permissions. Other processes running as you can read the file, so keep it private. Rebuilding the same development app keeps the sign-in. If you used a build that stored it in Keychain, sign in once in this build. Existing Keychain entries stay untouched.

Select a vision model under **Model**. The default is GPT-6.1 Terra. If that model is missing, refresh the list or choose another available model. Skydive checks your selection before listening. **Fast** is on by default when supported and can use more quota. Turn it off to request standard service. Actual availability depends on your plan and model. If you reach the subscription sharing limit, open **Connected → Manage usage**. Signing in again does not reset your quota.

Choose **Reasoning effort** before listening. The default is **None**. Depending on the model, you can select **Low**, **Medium**, **High** or **Extra high**. Changing the model keeps a supported effort or selects the lowest available level. Parallel observation uses the same model and prefers **None**, then **Low**.

**While listening, Skydive can act without confirmation.** Shell commands run with your macOS permissions. They can read and change files, including files outside their temporary working directory. Screenshot settings control the images Skydive shares. They do not restrict Shell access. If your account supports web search, queries can leave your Mac.

ChatGPT can receive your request, app and control information, action summaries and tool results. These can include file contents, window labels, recognized text, screen coordinates, sampled colors and regions that changed during an action. Microphone audio and live video stay on your Mac. The **Screenshots & vision** settings below control whether Skydive can attach a cropped image.

**Optional Chrome page controls for development builds**

1. Run `pnpm dev` from the repository root. Once the app opens, run `pnpm skydive:chrome` in a second terminal to register its local connection with Chrome.
2. In `chrome://extensions`, enable **Developer mode**, click **Load unpacked** and select [packages/desktop/chrome](../../packages/desktop/chrome). You can limit site access in Chrome.
3. Start listening in Skydive and focus an HTTP or HTTPS page. If needed, click the OpenHoot extension icon to reconnect.

The extension reads visible controls in the active top-level page. Skydive can share their labels, states and positions with the selected model. It matches the URL locally and excludes form values and private windows from this feed. Images follow your screenshot settings. Content inside a canvas still needs vision. Other apps and unsupported pages keep using the regular desktop tools.

Expand the steps in Live Chat to see the Chrome connection and the number of available page controls. After updating an unpacked extension, reload it in `chrome://extensions` and refresh the page.

To disconnect, remove **OpenHoot for Chrome** in Chrome. Its local registration file is `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/ai.openhoot.skydive.json`.

Turn on **Enable Skydive Beta**. Listening starts only when you press **⌃⇧Space** or use **Start Listening**. Once you see **Listening**, try “Open the browser” or “Show me the buttons”. You can also combine steps such as “Open Notes, then click the New Note button”. Skydive can run several actions in sequence and check their results. The pointer animation marks the target. An action can bring another app to the front.

Skydive can switch apps, click, type, send messages, capture screenshots and export event traces. macOS permissions still apply. Press **Esc** to cancel the current command and keep listening. Press the shortcut again to stop. Neither can undo work already delivered. Locking the Mac, sleeping or losing the helper connection stops listening.

When you start speaking, Skydive holds pending desktop inputs while it listens. It can still read the screen. An action already sent may finish. If you change your mind, say the new instruction directly.

If you pause mid-command, the island and live chat can show **Listening for more…**. Continue within 12 seconds or restate the full instruction. The island switches back to **Listening…** when it detects your voice. If a word such as “type” signals missing text, Skydive can wait up to 45 seconds. Keep the intended field focused. Press **Esc** to discard an unfinished request.

You can add details while ChatGPT works. Skydive waits for each phrase to finish before adding it to the active request. If that turn has ended, the next phrase can start another turn. Press **Esc** to stop an action immediately. A spoken correction cannot undo input already delivered.

The island shows your words as you speak. During a command, the top line shows the task or your latest speech. The second line shows the current action, brief tool result, public thinking summary when available, or reply. The final result stays for up to three seconds or until you speak again. The virtual pointer moves to the target and pulses when it clicks.

While listening, live chat fills the panel below the status and stop controls. Each finalized utterance appears immediately, including instructions queued behind a long action. An unconfirmed draft stays visible and does not run. If a command stops, live chat shows the reason. After an interruption, **Restoring speech** stays visible until audio processing resumes. If Skydive detects speech but gets no transcript, it reports the gap and restarts recognition without replaying the audio.

Live Chat shows public progress summaries when available and the final reply. **Observed only** means Skydive checked the screen or app. **Action taken** means it performed an operation. Check the reply to see whether it verified the outcome. Running or failed steps expand automatically. Select **desktop_plan** to see the chosen branches and skipped steps. **Shell** and **web_search** show activity status. Output stays out of chat.

**Parallel** lists work that can overlap the main task. It includes control reads, predictions, visual checks and recovery suggestions. With local learning on, it also shows when Skydive loads app knowledge, learns controls, reuses a skill or reassesses learned steps. **Ready** means a result is available. **Used by main task** means it reached the task. An unused suggestion or a failed check does not mark the task as failed. Expand the list to review older results. Use **Jump to latest** to resume automatic scrolling. **Stop Listening** clears the live conversation and returns to the page you had open.

**Work continuously in one window.** With the target window in front, start a request with “As I speak” and describe the ongoing edit. Wait for Skydive to confirm the window, then speak the material. Skydive reads the controls again for each update. A window change stops the task. Say “stop” or press **Esc** to return to ordinary commands. Skydive shares the goal, recent speech from this task and current control labels with ChatGPT automatically.

After listening stops, select **Chat history** under **Listening** to open its own page. New sessions show the provider next to the model. Search by provider, transcript, reply, strategy update, app, model, tool, argument preview or status. Filter by **Incomplete tasks** or choose a tool under **Chats with step issues**. Counts refer to matching sessions. A session can include a failed step even when the task later succeeded. Viewing a session cannot run commands. Use the breadcrumb to return to **Skydive Beta**.

Choose **Analysis** to compare speech, decisions, observations, tools, parallel work and replies on one timeline. Select a command to zoom in. The full session also includes activity with no associated command. Click a bar or an event for timing and available details. **Strategy** shows recorded public milestones. **Attention** includes incomplete tasks, interrupted work and step issues. An unused prediction alone does not indicate failure. Older records may lack milestones or timestamps.

**Event span** includes idle gaps and counts overlapping time once. **First action** measures from command acceptance to the start of the first step with an action receipt. The session shows the median when several commands qualify. A dispatch does not prove the intended effect. **Parallel used** counts results adopted by the main task.

In Live Chat, expand the steps and click a tool to see the result above the arguments. You can copy each separately. Live desktop calls can show up to 4 KiB of filtered text. Previews hide common credentials but can still contain private text. Screenshots and internal checks show summaries only. Shell shows the exit status and output size. Web search shows a source count when available. Saved chats keep result summaries and argument previews. Older chats may lack these fields. A late reply or tool group for a previous instruction shows its source.

Skydive saves nonempty conversations on this Mac by default when listening stops. You can delete individual chats or turn off **Save new chats** without removing older sessions. Records distinguish when a phrase was transcribed from when it joined a command. The archive excludes microphone audio, screenshots, raw results and reasoning summaries. OpenHoot does not send saved history to ChatGPT. The former **Command history** files and preferences stay untouched.

While listening, expand a group in live chat to see which tools ran and what happened. Skydive uses Model Context Protocol (MCP) to discover and call agent-desktop tools locally. Accessibility-based actions work without Screen Recording permission.

The model can give Skydive several steps at once. Skydive can wait for controls to appear or gain focus, choose the next step from what’s visible and check the result. It follows focus changes within the same window. If the window changes, several controls still match or a check fails, Skydive stops that sequence and gives the model the latest observations so it can decide how to continue.

| Service | What it does |
| --- | --- |
| **agent-desktop MCP** | Inspect accessible controls, work with apps and windows, navigate, enter text, manage the clipboard and use other available native tools. This build provides 75 tools with screenshots on and 74 with them off. Some actions need Accessibility or physical input support. |
| **Shell** | OpenHoot runs each command in a fresh temporary directory with a minimal environment, a 15-second timeout and up to 16 KiB of output. |
| **web_search** | ChatGPT can search the web if the current account and model support it. Other tools remain available when search is unsupported. |

Skydive can continue an unfinished task across several stages when new tool results show progress. A rejected desktop action can lead to a fresh observation or a different action. Skydive never automatically repeats an input that may have reached the app. For launches, Skydive can resolve exact names, aliases and the default browser.

Skydive keeps the current conversation in memory while you listen. After a reset, Skydive can supply a brief summary of up to four recent exchanges. The summary lasts for three minutes after a command with tool results or 45 seconds after a reply without tools. You can follow up with the name of an app, the intended contact or the text you want to enter. If speech recognition misses a name, try the spelling shown in the app.

**Local learning → Learn apps and websites** is on by default and respects your saved choice. To compare results, stop listening, turn learning off and start a new session. Skydive keeps your records but skips loading, using and updating them. It can still use the current screen and conversation. **Chat history** has separate settings and can include private text.

While listening with learning on, Skydive remembers controls, shortcuts and steps that led to visible changes. For example, it can learn which button reveals a search field without saving the search term. Your demonstrations and verified agent steps can give ChatGPT hints next time. A correction or changed interface can put a skill in **Needs review**. If another approach works, Skydive can link it to the failed one.

With **Allow screenshots** and **Live window context** on, Skydive also looks for toolbar commands locally. A visual entry can include the label, its approximate area and a short signature of its appearance. Guides exclude raw URLs, field values, transcripts, images, audio and exact click locations. **Parallel observation** lets ChatGPT classify controls. Screenshot sharing has its own switch.

Skydive keeps browser controls separate from websites. If it verifies a public HTTPS site but cannot confirm the browser profile or browsing mode, it remembers only static controls. Less certain sites can provide temporary hints. Skydive skips detected private windows.

After verifying the same action in three separate requests, Skydive can focus a named field or select a tab locally when your final command and the current controls match. It checks the result. Skydive also learns wait times after two verified transitions and proceeds as soon as a control is ready.

After listening stops, choose **Manage…** under **Local learning**. The list refreshes when Skydive saves new records. Search by app, site or action. An installed app’s localized names also match its records. Filter by **Controls**, **Demonstrations**, **Skills** or **Needs review**. **All records** also includes older action patterns and wait times. You can delete selected items or clear all records even with learning off. Deleting learned records leaves chat history intact.

**Sending messages.** Name the app, contact and intended action. The model uses the same desktop tools to locate controls and check the selected conversation in each app. Some apps expose only part of their interface to Accessibility. Skydive looks for more evidence when the target is unclear. If it cannot verify the recipient or content, it reports the obstacle without sending.

**A send request can deliver a message without another prompt.** If the result is uncertain, check the conversation before repeating the request.

**Screenshots & vision**

All six settings start on. Skydive keeps your saved choices. Turn off **Share the active native app window** to limit shared images to verified document areas.

- **Allow screenshots** lets Skydive request an image to locate controls or check a result. Grant macOS access under **Permissions → Screen & System Audio Recording**. Turning this off also disables live images and previews while preserving those choices.
- **Live window context** lets Skydive compare the front window before and after an action. Skydive can prepare a cropped preview or recognize text locally while you speak and throughout active commands. A change alone cannot confirm success. With live context off, explicit screenshots still work.
- **Send screenshot previews to ChatGPT** lets an active request share a verified crop of the visible document, web page or editor. It may contain private information. With live context enabled, supported inspections, mouse actions, key presses and batches can also include a preview. Changing this setting stops listening.
- **Share the active native app window** requires the three settings above. When no focused control is available, inspections and action results can share the entire front window of a native app. This may expose private chats. Browser windows and other apps are excluded. Changes stop listening.
- If sharing is off or the app cannot verify a preview, ChatGPT can still use Accessibility data, text recognized locally in an authorized screenshot, positions and measured changes.

Skydive removes temporary images. Request a new PNG path explicitly to keep a screenshot. Skydive never saves a video.

**Parallel observation** is on by default. While listening, Skydive warms up Accessibility with one local read of the front window and discards the result. It uses extra ChatGPT plan allowance for read-only conversations with the selected model. They prefer **None**, then **Low**, then your chosen effort. One analyzes Accessibility text, including the app name, window title, focus and up to ten nearby control labels. Titles and labels can contain personal information. While listening, it can analyze interface changes even before you speak. As you speak, it can receive possible control types, such as a checkbox. The observer never receives draft words.

**Plan while I speak** is on by default and requires **Parallel observation**. To keep drafts on this Mac, turn it off under **Screenshots & vision**. Skydive remembers this choice. When your words match controls in the current window, a separate read-only ChatGPT conversation can plan the first step while you speak. It may receive unfinished words, recent dialogue, the app name and matching controls, even if you later change your mind. It receives no audio or images. This uses extra plan allowance. Skydive waits for the final words and checks the window and controls before acting. If they no longer match, it discards the suggestion. Changing the setting stops listening.

With both settings on, Skydive can use a second prediction if the transcript changes. For a named field, it can prepare the action while you dictate a quoted value. It fills the value only from your final speech. During the first decision, an action or recovery from a failed call, read-only ChatGPT conversations can look for the next step or missing evidence using your final instruction, corrections, app name, control types and recent tool names. While a multi-step plan runs, a read-only conversation can also use an outline of its actions and control types to suggest what comes next. Skydive checks the suggestion against the current window before passing it to the main conversation. These checks use extra quota and receive no screenshots or audio.

You can add details or correct a request while Skydive works. It uses the latest correction, keeps compatible parts of the request and checks what already happened. It can prepare the next step while waiting for dictated text.

Skydive compares each phrase with recent command volume and changes in the recognition draft. It keeps the transcript visible even when it skips likely background speech. An uncertain phrase can still reach the main model for interpretation against the current task. This check cannot identify who is speaking. Stop listening before a private conversation.

Skydive also prepares a local list of controls while you speak. When your final instruction names a nearby control on the same window, the main model can receive this list with your request. Live chat marks the read as **Prefetched**. If the list is missing or out of date, the model can inspect the window as usual.

When previews are shared, a separate read-only conversation can check the finalized request against the same authorized preview the main conversation receives. It can run while ChatGPT analyzes window text. With sharing off, only the text analysis runs. Neither observer can control the Mac, take extra screenshots or receive audio. The main conversation keeps working during review. If the observer identifies a visible discrepancy or missing evidence, Skydive can check the result and continue in the same conversation. During continuous control the observer can share what a control appears to do and mark visible progress. The observer can also flag an alternative and the visible condition that would make it useful. Skydive keeps these notes for the current task and workspace. A correction clears them.

When repeated checks show no new progress, the observer can set aside the current plan and look for a missed requirement in the same view.

Skydive can plan up to three directional movements together, lasting up to 2.5 seconds in total. It checks the view before each turn and drops the remaining movements if the scene changes unexpectedly. With live previews and parallel observation on, Skydive can plan ahead while the last direction key is still down. It may share one additional workspace preview from the live stream. It checks the result after release before moving again. A plan that gets discarded can still use model quota.

**Event traces** are off by default. You can request an events-only session, inspect the temporary timeline with `desktop_trace_show` or export a new HTML file with `desktop_trace_export`. Traces can contain sensitive action details. Stopping listening removes the temporary trace. An export stays on your Mac.

For protected files, check **Permissions → Full Disk Access**. **On** means the running copy can open a protected system database. The check closes it immediately without reading its contents. If access is off or uncertain, choose **Open System Settings**, allow OpenHoot under **Privacy & Security → Full Disk Access** and reopen the app if macOS asks.

<a name="openhoot-tasks"></a>
<a name="voice-tasks"></a>

## Voice Assistant

1. Install a [speech model](#speech-models). In **Settings → AI models → AI subscription**, choose **Connect** and complete the agent’s sign-in if prompted.
2. Use **Intent detection** to choose which agent interprets the request. Use **Agent tasks** to choose which agent carries it out. Each has its own model, effort and Fast settings. Connecting a subscription selects it for both roles.
3. Double-tap **right ⌥ Option** and say “Create a short packing list for a day hike.” Pause to submit. To speak through pauses, hold the second press and release to submit. Press **Esc** to discard the capture.
4. Follow progress in OpenHoot. Answer a question or review a Computer Use confirmation on the island. You can cancel a running task, follow up on a recent task or open a supported session in the agent app. Opening History never starts saved work.

**Replying to a task.** While the card says **Listening**, your first transcribed reply goes to that task. You can answer part of a question, ask for details or change the plan. For example, if the agent asks for an address and phone number, you can say “Use the office address. I’ll give you the number later.” You can also type an answer in **Tasks**. Starting dictation or a new spoken task pauses the card’s microphone. Collapse the card to stop listening if other people are speaking nearby.

**Confirming a step.** Say “Go ahead” to approve the action as shown, use the confirmation button or choose **Cancel step** to decline. You can also say “Wait, change the date to Friday” or ask a question. OpenHoot returns those words to the agent and leaves the proposed action unapproved. A revised action that needs approval gets a new confirmation.

OpenHoot first checks the Codex CLI bundled with ChatGPT or Codex, or the Claude Code CLI managed by Claude Desktop. It then checks other local copies. If none works, install the agent on your Mac and retry. Claude Code may require its own sign-in even when Claude Desktop is signed in.

Voice Assistant can type a response directly into the field where you first pressed the shortcut. It never sends **⌘V** for a spoken reply. If you switch fields or apps, or the editor only supports pasting, paste the response yourself. OpenHoot also asks you to paste when it detects secure input or cannot verify the field. In these cases the copy stays on this Mac and the text stays out of History. Clipboard managers may still read it.

**What the agent can access.** OpenHoot transcribes audio on this Mac. The installed agent may send task text, screen context and tool results to its provider and consume your subscription quota. Only request work you trust it to perform. Codex runs with full access and Claude Code skips its per-command permission prompts. Both can read and write files and run commands.

Computer Use gives the agent access to the Mac for the current task. With permission, OpenHoot can include a picture of the active window. Review any action that OpenHoot asks you to confirm. These confirmations cover the connector’s specified actions and do not restrict commands the agent runs independently.

## Dictation

Place the cursor in an editable field, start dictation, speak and finish. Press **Esc** to discard the current dictation, including while you wait for polishing. For compatibility with Chrome, VS Code and other editors, ordinary dictation sends **⌘V** to the verified frontmost app when recognition and polish finish. Keep the cursor in the intended field until the words appear. If you switch fields in that app at the last moment, the text can land in the new field.

If OpenHoot detects secure input or cannot verify the field when you start dictation, it skips polish, automatic pasting, History and statistics for that recording. You can paste the local copy yourself.

OpenHoot restores your previous clipboard after a paste unless you copied something new. If the destination becomes sensitive or cannot be verified, or another app reads the clipboard before OpenHoot sends **⌘V**, OpenHoot leaves a local copy for manual pasting and skips History. If you see **Copied to clipboard**, check the field first and press **⌘V** if the words are missing. Clipboard managers may still read the copied text. Avoid dictating passwords or other secrets.

If you see **Check whether the text was pasted**, look in the editor before trying again. OpenHoot sent **⌘V** but could not confirm delivery. It keeps anything you copied afterward and never repeats the shortcut automatically. OpenHoot asks VoiceOver to announce the warning once, without moving focus or reading your dictation aloud.

Home keeps your cumulative word count and estimated time saved on this Mac.

### Optional usage sharing

Preview and stable releases preselect **Share usage to help improve OpenHoot** on the last step of first-time setup. Clear the checkbox to keep sharing off. Sharing stays off until you finish setup or choose **Set up later**. You can change your choice in **Settings → General → Help improve OpenHoot**. Updates preserve your setting. Dictation works offline with sharing off. OpenHoot Dev does not offer usage sharing.

While sharing is on, the app sends new usage outcomes, timings and reliability counts to OpenHoot for analysis in PostHog. A random identifier connects events across launches. Audio, transcripts, task content, screenshots and logs stay out of these events. Switch it off to stop reporting and cancel pending requests. The random installation ID stays in app preferences on your Mac. If you switch sharing back on, OpenHoot uses the same ID for new events. It does not upload activity from the time sharing was off. [Event details](posthog.md) · [Privacy Policy](https://openhoot.ai/privacy)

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
| `skydive/guides.sqlite` and `skydive/memory.json` | Optional app and website guides, action patterns and wait estimates. |
| `skydive/history/` | Saved Skydive chat sessions. |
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
| The text was copied | Click an editable field, press ⌘V and check Accessibility for the running copy of OpenHoot. |
| Dictation sounds correct but a cleanup is missing | Check **Dictation language** and **Advanced… → Polish model** in [Dictation settings](#speech-models). Test with polish off to compare. |
| The helper cannot start | Check that no other copy is using the same data directory or port. Keep the files in place. |
