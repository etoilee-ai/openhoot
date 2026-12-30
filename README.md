<h1 align="center"><img src="assets/brand/svg/icon.svg" width="40" height="40" align="absmiddle" alt=""> OpenHoot</h1>

<p align="center">
  <strong>Between Thinking and Doing, Just Speak.</strong><br>
  Free, open-source dictation for Mac. Speak in English or Chinese, right where you type.
</p>

<p align="center">
  <a name="downloads"></a><strong>Download for macOS 15+</strong> &nbsp;
  <a href="https://updates.openhoot.ai/macos/arm64/openhoot-macos-arm64.dmg">Apple&nbsp;silicon</a> &nbsp;
  <a href="https://updates.openhoot.ai/macos/x64/openhoot-macos-x64.dmg">Intel</a>
</p>

<p align="center">
  <a href="https://openhoot.ai/#how">
    <picture>
      <source media="(prefers-reduced-motion: no-preference)" srcset="docs/images/openhoot-demo.gif">
      <img src="docs/images/openhoot-demo.png" width="100%" alt="In a scripted Mail reply, OpenHoot transcribes Raycast as Rekrist. Cloud proofreading corrects the name to Raycast and offers Undo.">
    </picture>
  </a>
</p>

<p align="center">
  <a href="https://openhoot.ai/#how">Scripted demo</a> &nbsp;·&nbsp;
  <a href="#install">Install with Homebrew</a> &nbsp;·&nbsp;
  <a href="docs/guides/usage.md">User guide</a>
</p>

<a name="features"></a>
<a name="how-it-works"></a>

## Dictate where you type

Click in an email, note or chat. Hold <kbd>Right ⌥ Option</kbd> to speak and release to insert your words. Speech recognition runs on your Mac. [Automatic polish](docs/guides/usage.md#polish) prefers a connected AI subscription. If none is available when you start recording, **Speed** uses an installed local polish model.

### Correct misheard names

In the demo, the speaker says **“It works well with Raycast and Alfred.”** The first draft gets the app’s name wrong. [Cloud proofreading](docs/guides/usage.md#proofreading) checks the recording and changes ~~Rekrist~~ to **Raycast**.

OpenHoot can correct names, brands and technical terms, including English names in Chinese speech. In supported editors, it applies corrections automatically. To restore the draft, click **Undo** within five seconds, before you type again. You decide when to send.

<details>
<summary>Cloud proofreading requirements and privacy</summary>

Proofreading requires Apple silicon, GPU acceleration, a [supported speech model](docs/guides/usage.md#proofreading) and a Codex sign-in with access to Astra audio input. Some editors require manual confirmation.

Codex can send [audio and text to OpenAI](#privacy) and use subscription credits. For offline dictation, [choose a local model or turn off polish](docs/guides/usage.md#polish) **and** turn off **Settings → Capture → Enable proofreading**.

</details>

### More ways to dictate

- [**Show live text**](docs/guides/usage.md#live-text) displays a draft beside the waveform as you speak.
- [**Polish**](docs/guides/usage.md#polish) can remove repetitions and add punctuation. “Meet me at at three” becomes “Meet me at three.”
- [**Include system audio in dictation**](docs/guides/usage.md#microphone-and-system-audio) captures both sides of a call. With speech from other apps, OpenHoot labels your microphone `You` and the other apps `Them`. Get everyone’s permission first.

## Install

[Download OpenHoot](#downloads) for [your Mac’s chip](docs/guides/release-install.md#choose-a-build). Open the `.dmg` and drag `OpenHoot.app` into Applications.

You can also install the stable release with [Homebrew](https://github.com/etoilee-ai/homebrew-tap).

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

On [first launch](docs/guides/usage.md#first-launch), OpenHoot starts downloading missing [recommended models](#speech-models) from Hugging Face based on your Mac’s language. Setup requires [three permissions](docs/guides/usage.md#permissions) even if you only plan to dictate.

1. Choose **English** or **Chinese** for dictation. Click **Next** to confirm your choice and switch downloads if needed. You can continue without waiting.
2. On **Try Dictation**, allow **Microphone** and **Accessibility**.
3. On **Voice Assistant**, allow **Screen & System Audio Recording**. Choose **Reopen to apply** if prompted.
4. To opt out of [usage sharing](#privacy), clear the checkbox. Choose **Set up later** to dictate without a subscription. Connecting Claude or ChatGPT lets [automatic polish](docs/guides/usage.md#polish) send your transcript to that provider. [Cloud proofreading](#privacy) is on by default and needs a Codex connection to run.

<details>
<summary>See the setup screen</summary>

![The first setup screen offers English and Chinese for dictation and a Next button.](docs/images/first-launch.png)

Shortcut practice shows your microphone level without typing or saving your words. OpenHoot starts at login by default. You can change this in **Settings → General → Launch OpenHoot at login**.

</details>

<a name="everyday-shortcuts"></a>

When the speech model is ready, open a blank TextEdit document. Tap <kbd>Right ⌥ Option</kbd>, say **“Bring the notes to the meeting”** and tap again. Keep the cursor in place until the words appear.

Change your [shortcuts](docs/guides/usage.md#shortcuts) or microphone in **Settings → Capture**. To reuse a past dictation, open **History** and copy the text.

### Speech models

Choose **English** or **Chinese** in **Settings → AI models → Dictation**. The [speech model](docs/guides/usage.md#speech-models) recognizes your words. During setup, you can start dictating while the recommended local polish model downloads in the background, even with a subscription connected.

**Quality** uses your AI subscription without starting a local polish model. From the moment you stop recording, text polish gets 1.8 to 5.5 seconds, including final recognition. The [Preview audio trial](docs/guides/usage.md#proofreading) allows 3.65 seconds. If a request fails or times out, OpenHoot keeps the original transcript for any section it could not finish. A late draft cannot overwrite your text.

Click **Download** for missing files or open **Advanced…** to [reuse compatible models](docs/guides/usage.md#download-in-openhoot). [Model licenses](THIRD_PARTY.md#model-files)

<a name="run-a-spoken-task"></a>
<a name="run-a-voice-task"></a>
<a name="say-make-a-hiking-checklist"></a>

## Use Voice Assistant

OpenHoot transcribes your request on your Mac and passes it to Codex or Claude Code. Your agent may need an internet connection.

> **[Review agent access](docs/guides/usage.md#voice-assistant) before you start.** Your agent can edit files and run commands without asking each time. It may send task text, screen context and tool results to its provider and use your subscription quota.

1. Connect your agent in **Settings → AI models → AI subscription** and sign in.
2. Double-tap <kbd>Right ⌥ Option</kbd> and say **“Create a short packing list for a day hike.”** Pause to submit, or hold the second press until you finish.
3. If the agent asks about the weather, wait for **Listening** and say **“It might rain.”** You can also reply, check progress or cancel in **Tasks**.

[Compare Dictation and Voice Assistant](docs/images/how-it-works.png)

## Privacy

**Transcription runs on your Mac.** With [automatic polish](docs/guides/usage.md#polish), a connected Codex or Claude subscription can send your full transcript to OpenAI or Anthropic before insertion, even when proofreading is off. Text polish uses the latest supported Luna or Haiku model available through the subscription and can consume quota. Without an available subscription, OpenHoot uses local polish when installed.

[Proofreading](docs/guides/usage.md#proofreading) is a separate option. It is on by default and requires Codex, including [in fields OpenHoot can’t read back](docs/guides/usage.md#proofreading-without-readback).

For eligible dictations, text polish can decide whether to check the audio. Claude receives only the dictated text for polish. With Codex polish and proofreading enabled, Luna can also receive up to 20 saved spellings and, in Preview, [visible text](docs/guides/usage.md#dictionary). With local polish or polish off, Codex can send Luna the first transcript, inserted draft and all enabled manual spellings for a separate check.

**Preview can send visible text to OpenAI without redaction.** By default it reads above a verified field. The optional whole-window OCR trial also covers the window title, sidebars, other chat previews and existing drafts. This text may contain private messages, passwords or verification codes. Screen images stay on your Mac. With a separate context check, text may be sent while you speak, even if you cancel later.

When the text model requests audio review, Codex can send OpenAI the microphone recording, final draft and selected spellings for Astra to check. This can happen even if you use Claude for polish. With local polish or polish off, a local risk flag can trigger audio review if Luna fails. The [parallel proofreading experiment](docs/guides/usage.md#proofreading) can send audio while you speak. The optional Preview audio draft also sends the transcript, available window text and saved spellings to Astra for polish and correction.

In Preview, OpenHoot can send **the full text you keep** and candidate spellings to Luna in a separate background request after audio review. Luna identifies names specific to you or your work for your local dictionary. Each request can use subscription credits. Turn off **Enable proofreading** to stop proofreading and automatic additions. OpenHoot skips detected password fields and recordings that include system audio.

OpenHoot can send text and audio even if it cannot confirm the paste. For unidentified fields, the default check skips polish and dictionary use. The [local Preview window trial](docs/guides/usage.md#dictionary) can send the transcript, visible text and saved spellings to Luna before insertion. History and learning stay off. Replacement and undo require an exact match.

**Upgrading?** Enabled polish moves to automatic selection once, including previous local choices. Polish stays off if you disabled it. If your installation already received the one-time proofreading default, this update keeps your choice. Otherwise, OpenHoot turns proofreading on once, even if you previously turned it off. For offline dictation, choose local polish or turn it off, then turn off **Settings → Capture → Enable proofreading** before dictating. You can do this while disconnected.

OpenHoot removes text entries older than 30 days when it loads History and periodically while running. Optional [Preview replay recordings](docs/guides/usage.md#local-data) are separate and have no automatic expiry. [Saved tasks and diagnostics](docs/guides/usage.md#local-data) can contain private text. Viewing a task in History never restarts it.

**Usage sharing is optional.** Stable and preview builds preselect it. Your choice takes effect when you finish setup or choose **Set up later**. [Usage reports](docs/guides/usage.md#optional-usage-sharing) exclude audio, transcripts, task content, screenshots and logs.

The website counts visits and download requests without analytics cookies.

## Known limitations

- Dictation needs a verified speech model. If polish is unavailable, you get the original transcript. Proofreading can miss errors or suggest the wrong word. Review the result before sending.
- [Dictation](docs/guides/usage.md#dictation) pastes at the current cursor, even if you switch apps or move to a password field. If OpenHoot cannot confirm the paste, it leaves the dictated text on your clipboard for manual pasting. Keep the intended field active and avoid dictating secrets. [Troubleshooting](docs/guides/usage.md#troubleshooting)
- OpenHoot leaves older `Voice.app` data and preferences untouched and doesn’t import them.

## Development

[Build the Mac app](BUILD.md) or run it with `pnpm dev`. The [website](packages/website/README.md#local-development) runs separately with `pnpm dev:website`. Its [demo](docs/design/homepage.md) uses scripted examples.

- Find the code in the [workspace map](docs/architecture/system.md#workspace-layout) and [documentation index](docs/README.md).
- Before [contributing](CONTRIBUTING.md), run [focused checks](CONTRIBUTING.md#run-focused-checks) and relevant [manual tests](docs/guides/validation.md).
- [Report security issues privately](SECURITY.md).

## License and credits

The [MIT License](LICENSE) covers OpenHoot’s code and documentation.

Thanks to the authors of [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp), [llama.cpp](https://github.com/ggml-org/llama.cpp), [Silero VAD](https://github.com/snakers4/silero-vad) and the speech models. See [third-party notices](THIRD_PARTY.md) for sources and licenses.
