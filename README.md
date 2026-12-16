<p align="center">
  <img src="assets/brand/svg/mark.svg" width="88" height="88" alt="">
</p>

<h1 align="center">OpenHoot</h1>

<p align="center">
  <strong>Offline dictation for Mac, no account required.</strong><br>
  Tap right <kbd>⌥ Option</kbd> to type with your voice. Double-tap to give Codex or Claude Code a task.
</p>

<p align="center">
  <a href="#install"><strong>Install for Mac</strong></a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="docs/guides/usage.md">User guide</a> ·
  <a href="#development">Development</a>
</p>

[![OpenHoot turns a spoken reply into a draft in Mail, removing filler words and adding punctuation.](docs/images/dictation.gif)](https://openhoot.ai/)

<p align="center">
  <em>Scripted dictation example.</em>
  <a href="https://openhoot.ai/">Watch&nbsp;the&nbsp;full&nbsp;demo</a>
</p>

## Features

- **Dictate at the cursor.** Write an email, reply in a chat or take notes in English or Chinese. Turn on **Show live text** to see a draft beside the waveform as you speak. [Live text settings](docs/guides/usage.md#live-text)
- **Clean up a rough sentence.** Local polish can fix punctuation and remove repeated words. Some polish models also accept your own editing instructions. [Polish settings](docs/guides/usage.md#polish)
- **Transcribe both sides of a call.** Include system audio to capture the other side. When it contains speech, OpenHoot labels words from other apps `Them` and words from your microphone `You`. [System audio settings](docs/guides/usage.md#microphone-and-system-audio)
- **Choose your speech and polish models.** Use the recommended pair for your language or reuse compatible models already on your Mac. [Speech models](#speech-models)
- **Copy a past dictation.** Open **History** to copy a sentence saved on your Mac. OpenHoot removes dictation entries older than 30 days when it loads your history and periodically while it runs. [Local data](docs/guides/usage.md#local-data)
- **Give Codex or Claude Code a task.** Ask Voice Assistant to draft a reply. You can answer a follow-up by voice, review a proposed action or cancel the task as it runs. [Use Voice Assistant](#use-voice-assistant)

## How it works

OpenHoot captures audio from your microphone. A helper running on your Mac uses the installed speech model to turn that audio into text. The right <kbd>⌥ Option</kbd> key controls both modes by default.

[![OpenHoot transcribes speech locally. Dictation can polish “meet me at at three” into “Meet me at three.” Voice Assistant asks Codex or Claude Code for a hiking checklist and takes follow-ups by voice.](docs/images/how-it-works.png)](docs/images/how-it-works.png)

- **Tap or hold for Dictation.** OpenHoot pastes the text at your cursor after any local polish. If it can’t verify the destination field, it leaves a copy for you to paste.
- **Double-tap for Voice Assistant.** OpenHoot hands the transcript to your signed-in agent. The agent can send the request and screen context to its provider. Follow its progress in **Tasks**.

## Install

Choose the stable download for your Mac (**macOS 15 or later**). Open **Apple menu → About This Mac** to [check which chip you have](docs/guides/release-install.md#choose-a-build).

[![Download OpenHoot for Apple silicon (stable DMG)](docs/images/download-apple-silicon.svg)](https://updates.openhoot.ai/macos/arm64/openhoot-macos-arm64.dmg)
[![Download OpenHoot for Intel (stable DMG)](docs/images/download-intel.svg)](https://updates.openhoot.ai/macos/x64/openhoot-macos-x64.dmg)

Open the `.dmg` and drag `OpenHoot.app` into Applications. Or let [Homebrew](https://github.com/etoilee-ai/homebrew-tap) choose the right build for your Mac.

```sh
brew install etoilee-ai/tap/openhoot
```

[Verify a download](docs/guides/release-install.md#check-a-stable-download) · [Manage a Homebrew installation](docs/guides/release-install.md#homebrew) · [Update or switch channels](docs/guides/release-install.md#update-or-switch-channels)

## Dictate your first sentence

Launch OpenHoot from Applications. It downloads missing [recommended models](docs/guides/usage.md#speech-models) from Hugging Face while you [finish setup](docs/guides/usage.md#first-launch).

1. On **Try Dictation**, allow **Microphone** and **Accessibility**, then choose **Continue**.
2. On **Voice Assistant**, allow **Screen & System Audio Recording**. Choose **Reopen to apply** if prompted, then **Continue**. Setup requires [all three permissions](docs/guides/usage.md#permissions) even if you only plan to dictate.
3. Review the [usage sharing](#privacy) checkbox. Choose **Set up later** to skip connecting an AI subscription, or connect one for Voice Assistant.

Once the speech model is ready, click in a new TextEdit document. Tap right <kbd>⌥ Option</kbd>, say “Meet me at three,” then tap again. Keep the cursor in place until the words appear.

<details>
<summary>First launch and permissions</summary>

![Try Dictation with the right Option key, speech model and macOS permissions](docs/images/first-launch.png)

Shortcut practice is optional. Choose **Home → Finish setting up** to return to setup later.

By default, OpenHoot starts at login and opens any unfinished setup. After setup, only the floating island appears. To turn off automatic launch, go to **Settings → General → Launch OpenHoot at login**.

</details>

### Everyday shortcuts

| Shortcut | Action |
| --- | --- |
| Tap right <kbd>⌥ Option</kbd> | Start dictating. Tap again to finish. |
| Hold right <kbd>⌥ Option</kbd> | Dictate until you release the key. |
| Double-tap right <kbd>⌥ Option</kbd> | Start Voice Assistant. Pause to submit. |
| <kbd>Esc</kbd> | Discard the current recording. |

Change your shortcuts and microphone in **Settings → Capture**.

### Speech models

Choose **English** or **Chinese** in **Settings → AI models → Dictation**. OpenHoot selects a speech model and a polish model for that language. If files are missing, click **Download**. You can dictate while the optional polish model downloads.

Open **Advanced…** to [choose your own models or restore automatic selection](docs/guides/usage.md#download-in-openhoot). [Model sources and licenses](THIRD_PARTY.md#model-files)

<a name="run-a-spoken-task"></a>
<a name="run-a-voice-task"></a>

## Use Voice Assistant

Connect an installed copy of Codex or Claude Code in **Settings → AI models → AI subscription**. Double-tap right <kbd>⌥ Option</kbd> and say “Create a short packing list for a day hike.” Pause to submit, or hold the second press until you finish speaking.

Answer follow-up questions by voice or in **Tasks**, where you can also check progress, cancel work or continue in the agent’s own session. Opening History never restarts a task.

> **Only request work you trust the agent to perform.** It can run commands, edit files, send task text and screen context to its provider, and use subscription quota. Review [agent access and Computer Use confirmations](docs/guides/usage.md#voice-assistant) before you start.

## Privacy

- **Dictation** and optional polish work offline once their models are installed. History and diagnostics can contain private text. Check [what OpenHoot stores on your Mac](docs/guides/usage.md#local-data) before sharing an error report.
- **Usage sharing** is optional. Preview and stable builds preselect it on the last setup screen. Sharing stays off until you finish setup or choose **Set up later**. Clear the checkbox to keep it off. [See what gets shared](docs/guides/usage.md#optional-usage-sharing).
- **The website** counts visits and download requests without analytics cookies.

## Known limitations

- Dictation requires a verified local speech model. If polish is unavailable, OpenHoot keeps the original transcript.
- The [website demo](docs/design/homepage.md) uses scripted examples. Voice Assistant requires a signed-in agent and may need a network connection.
- Published builds can differ from this source. OpenHoot leaves older `Voice.app` data and preferences in place and does not import them.

## Development

- **Build the Mac app.** Package `OpenHoot.app` with its helper or run a development build with `pnpm dev`. [Build guide](BUILD.md)
- **Run the website.** Start the site independently with `pnpm dev:website`. [Website setup](packages/website/README.md#local-development)
- **Find the code.** Locate the packages that handle audio capture, text insertion and agent tasks. [Workspace map](docs/architecture/system.md#workspace-layout) · [Documentation index](docs/README.md)
- **Test a change.** Pick the checks for the files you edited, including any hands-on Mac tests. [Focused checks](CONTRIBUTING.md#run-focused-checks) · [Validation guide](docs/guides/validation.md)
- **Contribute.** Submit a fix, open a bug report or report a security issue privately. [Contributing guide](CONTRIBUTING.md) · [Private security reports](SECURITY.md)

## License and credits

OpenHoot code and documentation use the [MIT License](LICENSE). Thanks to the authors of [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp), [llama.cpp](https://github.com/ggml-org/llama.cpp), [Silero VAD](https://github.com/snakers4/silero-vad) and the speech models. See [sources and notices](THIRD_PARTY.md) for project history and the terms for dependencies, models, fonts and artwork.
