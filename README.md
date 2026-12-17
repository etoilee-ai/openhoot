<h1 align="center"><img src="assets/brand/svg/icon.svg" width="40" height="40" align="absmiddle" alt=""> OpenHoot</h1>

<p align="center">
  Tap <kbd>Right ⌥ Option</kbd> to dictate offline, or double‑tap for Voice Assistant with ChatGPT.
</p>

<p align="center">
  <a name="downloads"></a><strong>Download for macOS 15+</strong> &nbsp;
  <a href="https://updates.openhoot.ai/macos/arm64/openhoot-macos-arm64.dmg">Apple&nbsp;silicon</a> &nbsp;
  <a href="https://updates.openhoot.ai/macos/x64/openhoot-macos-x64.dmg">Intel</a>
</p>

<p align="center">
  <a href="https://openhoot.ai/">
    <picture>
      <source media="(prefers-reduced-motion: no-preference)" srcset="docs/images/openhoot-demo.gif">
      <img src="docs/images/how-it-works.png" alt="OpenHoot transcribes speech on your Mac. Dictation pastes text at the cursor. Voice Assistant works in a single conversation.">
    </picture>
  </a>
</p>

<p align="center">
  <a href="https://openhoot.ai/#how">Scripted&nbsp;demo</a> &nbsp;
  <a href="#install">Homebrew</a> &nbsp;
  <a href="docs/guides/usage.md">User&nbsp;guide</a>
</p>

<a name="features"></a>
<a name="how-it-works"></a>

## Say “Make a hiking checklist”

| Right&nbsp;Option | What happens |
| --- | --- |
| Tap&nbsp;or&nbsp;hold | **Dictation** puts those words at your cursor. |
| Double‑tap | [Voice Assistant](#use-voice-assistant) asks ChatGPT to make the list. |

OpenHoot is free and open source. Dictate in English or Chinese without an account. [See how both modes work](docs/images/how-it-works.png)

## Install

Check [About This Mac](docs/guides/release-install.md#choose-a-build) and [download the build for your chip](#downloads). Open the `.dmg` and drag `OpenHoot.app` into Applications.

Or install the stable release with [Homebrew](https://github.com/etoilee-ai/homebrew-tap).

```sh
brew install etoilee-ai/tap/openhoot
```

<details>
<summary>Verify, update or build from source</summary>

- [Verify a stable download](docs/guides/release-install.md#check-a-stable-download)
- [Update with Homebrew](docs/guides/release-install.md#homebrew)
- [Update or switch channels](docs/guides/release-install.md#update-or-switch-channels)
- [Build from source](#development) to run this revision. Published builds can differ.

</details>

## Dictate your first sentence

On [first launch](docs/guides/usage.md#first-launch), OpenHoot downloads missing [recommended models](#speech-models) from Hugging Face. Setup requires [three permissions](docs/guides/usage.md#permissions) even for dictation alone.

1. On **Try Dictation**, allow **Microphone** and **Accessibility**.
2. On **Voice Assistant**, allow **Screen & System Audio Recording**. Choose **Reopen to apply** if prompted.
3. To opt out of [usage sharing](#privacy), clear the checkbox. Choose **Set up later** to dictate without a subscription.

<details>
<summary>See the setup screen</summary>

![Try Dictation highlights the right Option key and lists the Microphone and Accessibility permissions.](docs/images/first-launch.png)

Shortcut practice shows your microphone level without typing or saving your words. OpenHoot starts at login by default. You can change this in **Settings → General → Launch OpenHoot at login**.

</details>

<a name="everyday-shortcuts"></a>

When the speech model is ready, click in a new TextEdit document. Hold <kbd>Right ⌥ Option</kbd>, say **“Bring the trail map”** and release. Wait for the words to appear before moving the cursor.

You can also tap to start and tap again to finish. Press <kbd>Esc</kbd> to cancel. Change your shortcuts and microphone in **Settings → Capture**.

<details>
<summary>See a live draft or transcribe a call</summary>

- [**Show live text**](docs/guides/usage.md#live-text) displays a draft as you speak.
- [**Include system audio in dictation**](docs/guides/usage.md#microphone-and-system-audio) captures the other side of a call. Get everyone’s permission first. When OpenHoot transcribes speech from other apps, it labels those paragraphs `Them` and yours `You`. People sharing a microphone share a label.

</details>

### Speech models

Choose **English** or **Chinese** in **Settings → AI models → Dictation**. The [speech model](docs/guides/usage.md#speech-models) recognizes words. Optional [polish](docs/guides/usage.md#polish) can turn “meet me at at three” into “Meet me at three.”

Click **Download** for missing files or open **Advanced…** to [reuse compatible models](docs/guides/usage.md#download-in-openhoot). [Model licenses](THIRD_PARTY.md#model-files)

<a name="run-a-spoken-task"></a>
<a name="run-a-voice-task"></a>

## Use Voice Assistant

OpenHoot transcribes your speech locally. Voice Assistant uses [Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source) and the Responses API. The model chooses how to handle each instruction. OpenHoot performs requested Mac actions through Computer Use.

> **[Review what is shared](docs/guides/usage.md#voice-assistant) before starting.** Voice Assistant can send stable speech drafts, confirmed text, permitted window observations and tool results to OpenAI. These requests use your ChatGPT plan. During the session OpenHoot can open apps, click ordinary controls and type. It asks before sensitive actions such as sending or deleting.

1. In **Settings → AI models → AI subscription**, choose **Connect** next to **ChatGPT**. Authorize OpenHoot in the browser. The app selects an available model automatically.
2. Double-tap <kbd>Right ⌥ Option</kbd> and ask for the [hiking checklist](#how-it-works). Pause to submit, or hold the second press until you finish.
3. Say **“It might rain”** to update the same task. You can check progress or cancel in **Tasks**.

**The microphone stays on after an answer.** Tap right ⌥ Option once while listening to end the conversation, stop work and release Mac control. You can also press **Esc** or choose **End voice session**. To pause only the microphone, choose **Mute** in the OpenHoot menu.

## Privacy

**Dictation and polish work offline** once the models are installed. Open **History** to copy past dictations. Viewing a task never restarts it.

OpenHoot removes dictation entries older than 30 days when it loads History and periodically while running. [Saved tasks and diagnostics](docs/guides/usage.md#local-data) can contain private text.

**Usage sharing is optional.** Stable and preview builds preselect it. Your choice takes effect when you finish setup or choose **Set up later**. [Usage reports](docs/guides/usage.md#optional-usage-sharing) exclude audio, transcripts, task content, screenshots and logs.

The website counts visits and download requests without analytics cookies.

## Known limitations

- Dictation needs a verified speech model. If polish is unavailable, you get the original transcript.
- If OpenHoot can’t verify the field, it leaves a local copy. When you see **Copied to clipboard**, check the field before pressing <kbd>⌘V</kbd>. [Troubleshooting](docs/guides/usage.md#troubleshooting)
- OpenHoot leaves older `Voice.app` data and preferences untouched and doesn’t import them.

## Development

[Build the Mac app](BUILD.md) or run it with `pnpm dev`. The [website](packages/website/README.md#local-development) runs separately with `pnpm dev:website`. Its [demo](docs/design/homepage.md) uses scripted examples.

- Find the code in the [workspace map](docs/architecture/system.md#workspace-layout) and [documentation index](docs/README.md).
- Before [contributing](CONTRIBUTING.md), run [focused checks](CONTRIBUTING.md#run-focused-checks) and relevant [manual tests](docs/guides/validation.md).
- [Report security issues privately](SECURITY.md).

## License and credits

The [MIT License](LICENSE) covers OpenHoot’s code and documentation.

Thanks to the authors of [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp), [llama.cpp](https://github.com/ggml-org/llama.cpp), [Silero VAD](https://github.com/snakers4/silero-vad) and the speech models. See [third-party notices](THIRD_PARTY.md) for sources and licenses.
