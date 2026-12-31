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

Click in an email, note or chat. Hold <kbd>Right ⌥ Option</kbd> to speak and release to insert your words. With the models installed, transcription and optional polish work offline without an account.

### Correct misheard names

In the demo, the speaker says **“It works well with Raycast and Alfred.”** The first draft gets the app’s name wrong. [Cloud proofreading](docs/guides/usage.md#proofreading) checks the recording and changes ~~Rekrist~~ to **Raycast**.

OpenHoot can correct names, brands and technical terms, including English names in Chinese speech. In supported editors, it applies corrections automatically. To restore the draft, click **Undo** within five seconds, before you type again. You decide when to send.

<details>
<summary>Cloud proofreading requirements and privacy</summary>

Proofreading requires Apple silicon, GPU acceleration, a [supported speech model](docs/guides/usage.md#proofreading) and a Codex sign-in with access to Astra audio input. Some editors require manual confirmation.

Codex can send [audio and text to OpenAI](#privacy) and use subscription credits. For offline dictation, turn off **Settings → Capture → Enable proofreading**.

</details>

### More ways to dictate

- [**While you speak**](docs/guides/usage.md#live-text) lets you keep just the waveform at the bottom, preview words there or type live drafts at the caret in supported text fields.
- [**Local polish**](docs/guides/usage.md#polish) can remove repetitions and add punctuation. “Meet me at at three” becomes “Meet me at three.”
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
4. To opt out of [usage sharing](#privacy), clear the checkbox. Choose **Set up later** to dictate without a subscription. [Cloud proofreading](#privacy) is on by default and needs a Codex connection to run.

<details>
<summary>See the setup screen</summary>

![The first setup screen offers English and Chinese for dictation and a Next button.](docs/images/first-launch.png)

Shortcut practice shows your microphone level without typing or saving your words. OpenHoot starts at login by default. You can change this in **Settings → General → Launch OpenHoot at login**.

</details>

<a name="everyday-shortcuts"></a>

When the speech model is ready, open a blank TextEdit document. Tap <kbd>Right ⌥ Option</kbd>, say **“Bring the notes to the meeting”** and tap again. Keep the cursor in place until the words appear.

Change your [shortcuts](docs/guides/usage.md#shortcuts) or microphone in **Settings → Capture**. To reuse a past dictation, open **History** and copy the text.

### Speech models

Choose **English** or **Chinese** in **Settings → AI models → Dictation**. The [speech model](docs/guides/usage.md#speech-models) recognizes your words. You can start dictating while the optional polish model downloads.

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

**Transcription and polish run on your Mac.** [Proofreading](docs/guides/usage.md#proofreading) is on by default, including [in fields OpenHoot can’t read back](docs/guides/usage.md#proofreading-without-readback). Without a Codex connection, dictation stays local.

**With proofreading enabled, Codex sends the full microphone recording to OpenAI for each eligible dictation in an ordinary field.** After you stop speaking and OpenHoot sends the paste command, Luna checks the text while Astra checks the recording. Both checks start even when local recognition is confident.

Luna and Astra each receive the inserted draft and every enabled spelling in your [dictionary](docs/guides/usage.md#dictionary), including automatically added names. Each decides which spellings fit, even without screen context. The list excludes aliases and disabled entries. Luna also receives the first transcript. Astra receives the recording once and can also receive up to 20 names from nearby text.

**Stable and Preview can send visible text to OpenAI without redaction.** By default, OpenHoot uses local text recognition (OCR) for Luna proofreading when Screen Recording is authorized. It reads the entire window where you started dictating. This can include the title, sidebars, other chat previews and existing drafts. If capture is unavailable or returns no text, OpenHoot can read the column above a verified field through Accessibility. This text may contain private messages, passwords or verification codes. Screen images stay on your Mac. In ordinary fields, OpenHoot can send text to Luna to find names while you speak, even if you cancel later.

If Luna clears the draft, OpenHoot keeps valid text corrections and discards Astra’s suggestions. This cannot recall audio already sent. If Luna asks for audio verification, OpenHoot combines compatible corrections from both checks. If the text check fails, OpenHoot uses Astra’s result only for a draft flagged by local recognition. A legacy setting that disables Luna limits audio requests to those flagged drafts.

OpenHoot can send **the full text you keep** and candidate spellings to Luna in a separate background request after proofreading. Luna identifies names specific to you or your work for your local dictionary. Each request can use subscription credits. Turn off **Enable proofreading** to stop proofreading and automatic additions. OpenHoot skips detected password fields and recordings that include system audio.

OpenHoot can send text and audio even if it cannot confirm the paste. For an unidentified field, OpenHoot skips saved spellings and checks the text first. It sends audio only if Luna asks for verification or if there is no Luna decision and local recognition flagged the draft. Only [whole-window OCR](docs/guides/usage.md#dictionary) can supply screen text there. History and learning stay off. Replacement and undo require an exact match.

**Upgrading?** If your installation already received the one-time proofreading default, this update keeps your choice. Otherwise, OpenHoot turns proofreading on once, even if you previously turned it off. For offline dictation, turn off **Settings → Capture → Enable proofreading** before dictating. You can do this while disconnected.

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
