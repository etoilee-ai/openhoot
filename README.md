# OpenHoot

[OpenHoot](https://openhoot.ai) turns speech into text at the cursor on your Mac. Speech recognition and optional text cleanup run offline. Double-tap right ⌥ Option to ask Voice Assistant to do a task with Codex or Claude Code.

[Download for Mac](https://openhoot.ai/download) · [Build from source](BUILD.md) · [User guide](docs/guides/usage.md) · [Contribute](CONTRIBUTING.md)

## Install

OpenHoot requires **macOS 15 or later**. On Apple silicon or Intel, [Homebrew](https://brew.sh/) installs the latest stable release.

```sh
brew install etoilee-ai/tap/openhoot
```

To install manually, download a [stable DMG](docs/guides/release-install.md#choose-a-build) or the [Apple silicon preview](https://openhoot.ai/download) and drag `OpenHoot.app` into Applications.

Launch OpenHoot from Applications. Releases with [automatic updates](docs/guides/release-install.md#update-or-switch-channels) check your installed channel at launch and daily. For older versions without automatic updates, install the latest release manually once. If you installed with [Homebrew](docs/guides/release-install.md#homebrew), quit OpenHoot and run `brew upgrade openhoot`.

The app includes its speech engine. On first launch, OpenHoot checks installed models and the local Hugging Face cache. It automatically downloads missing recommended speech and polish models from Hugging Face. Setup shows read-only download progress. After setup, manage downloads in **Settings → AI models → Dictation**.

![OpenHoot’s keyboard preview, speech model and macOS permissions on Try Dictation](docs/images/first-launch.png)

## Dictate your first sentence

1. During [first launch](docs/guides/usage.md#first-launch), allow **Microphone** and **Accessibility** on the Try Dictation step, then choose **Continue**. Practicing either shortcut is optional.
2. On the Voice Assistant step, allow **Screen & System Audio Recording**. If you see **Reopen to apply**, choose it to return to this step. Choose **Continue** once all three permissions are active.
3. Connect an AI subscription or choose **Set up later** to defer just the subscription. Once the speech model is ready, you can dictate offline while the optional polish model finishes downloading.
4. Click in a TextEdit document. Tap **right ⌥ Option**, say “Meet me at three,” then tap again. You can also hold the key while speaking and release to finish. Press **Esc** to cancel.

Change your shortcut and microphone in **Settings → Capture**. Use **Home → Finish setting up** to revisit setup.

New installations enable **Settings → General → Launch OpenHoot at login** by default. At login, unfinished setup opens in the foreground. After setup, OpenHoot starts with just the island.

### Speech models

Choose **Chinese** or **English** in **Settings → AI models → Dictation**. OpenHoot selects [speech and polish models](docs/guides/usage.md#speech-models) for that language. If files are missing, click **Download**. Open **Advanced…** to choose either model yourself or restore automatic selection. [Model sources and licenses](THIRD_PARTY.md#model-files)

<a name="run-a-spoken-task"></a>
<a name="run-a-voice-task"></a>

## Use Voice Assistant

Connect an installed Codex or Claude Code agent in **Settings → AI models → AI subscription**. Double-tap **right ⌥ Option**, say what to do and pause. Check the result in **Tasks**. You can answer questions, cancel work or continue in the agent’s own session.

**Only request work you trust the agent to perform.** It can run commands, edit files, send task text and screen context to its provider and use subscription quota. Review [agent access and Computer Use confirmations](docs/guides/usage.md#voice-assistant) before starting.

## Privacy

OpenHoot processes audio on your Mac. Preview and stable releases preselect [optional usage sharing](docs/guides/usage.md#optional-usage-sharing) on the last step of first-time setup. Sharing stays off until you finish setup or choose **Set up later**. Clear the checkbox to keep it off. The website counts visits and download requests without analytics cookies. History and diagnostics can contain private text. [Review local storage and logging](docs/guides/usage.md#local-data) before sharing an error report.

## Known limitations

- Dictation needs a verified local speech model. If polish is unavailable, OpenHoot keeps the original words.
- Published builds can differ from this source. Older `Voice.app` installations keep their own data and preferences. OpenHoot does not migrate them.
- The [website demo](docs/design/homepage.md) uses scripted examples. Voice Assistant on a Mac requires a working agent login and may need a network connection.

## Development

The [Mac app and helper](docs/architecture/system.md) build together. The [public website](packages/website/README.md) runs independently. Start with the [build guide](BUILD.md), [documentation index](docs/README.md) and [validation guide](docs/guides/validation.md). [Report security issues privately](SECURITY.md).

## License and credits

OpenHoot code and documentation use the [MIT License](LICENSE). Thanks to the authors of [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp), [llama.cpp](https://github.com/ggml-org/llama.cpp), [Silero VAD](https://github.com/snakers4/silero-vad) and the speech models. See [sources and notices](THIRD_PARTY.md) for project history and the terms for dependencies, models, fonts and artwork.
