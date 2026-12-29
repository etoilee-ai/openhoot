# Install and update OpenHoot

OpenHoot runs on **macOS 15 or later**. The download includes the app and its Swift helper. You do not need the source, Node.js or a development toolchain.

## Choose a build

Open Apple menu → **About This Mac**. A **Chip** entry such as Apple M2 means Apple silicon. An Intel **Processor** uses the Intel build.

| Mac | Stable installer |
| --- | --- |
| Apple silicon (`arm64`) | [Download DMG](https://updates.openhoot.ai/macos/arm64/openhoot-macos-arm64.dmg) |
| Intel (`x64`) | [Download DMG](https://updates.openhoot.ai/macos/x64/openhoot-macos-x64.dmg) |

The [OpenHoot download page](https://openhoot.ai/download) also offers the stable DMG for Apple silicon. To run a specific source revision, [build from source](../../BUILD.md).

**Earlier downloads.** Older packages may contain an app with a different name. Keep its data in place and follow the instructions included with that version.

## Install

### Homebrew

[Homebrew](https://brew.sh/) selects the DMG for your Mac from the [latest stable release](https://github.com/etoilee-ai/openhoot/releases/latest), even when you run this command from the notes for a preview or an older release.

```sh
brew install etoilee-ai/tap/openhoot
```

This command adds the [OpenHoot Homebrew tap](https://github.com/etoilee-ai/homebrew-tap) and [trusts only the OpenHoot cask](https://docs.brew.sh/Tap-Trust#installing-from-a-tap). Launch OpenHoot from Applications to [finish setup](https://github.com/etoilee-ai/openhoot/blob/main/docs/guides/usage.md#first-launch).

- To update through Homebrew, quit OpenHoot and run `brew upgrade openhoot`. A general `brew upgrade` skips casks marked `latest` by default.
- To remove the app and keep your data in `~/.openhoot`, run `brew uninstall openhoot`.
- To install again while the tap is configured and the cask is trusted, run `brew install openhoot`.

The download URL follows the latest stable release, so the cask has no fixed SHA-256 checksum. To [verify a checksum](#check-a-stable-download) before installation, use a versioned DMG instead.

### DMG or ZIP

Use these steps only for a DMG or ZIP containing `OpenHoot.app`.

1. Choose **OpenHoot → Quit OpenHoot** to quit the running copy. Closing the window keeps OpenHoot running.
2. Open the DMG or extract the ZIP. Drag stable `OpenHoot.app` into Applications. For **OpenHoot Preview**, create a separate folder such as `Applications/OpenHoot Preview/` and drag the app there. Both bundles use the filename `OpenHoot.app`. Replace only a previous copy of the same channel.
3. Launch the app. [First launch](usage.md#first-launch) automatically downloads missing recommended models from Hugging Face. After setup, use **Settings → AI models** to cancel a download or [choose another model](usage.md#speech-models).

Stable keeps [settings, models and records](usage.md#local-data) under `~/.openhoot`. Preview uses `~/.openhoot-preview`. Follow the setup prompts to grant permissions separately. Quit other copies before testing the default shortcut.

## Check a stable download

The [latest stable release on GitHub](https://github.com/etoilee-ai/openhoot/releases/latest) includes versioned downloads, matching `.sha256` files and a `release.json` file that identifies the build. A SHA-256 checksum lets you check that an archive matches the published file.

Download the archive and its matching checksum from **the same release**. In the folder containing both files, run the command for your download. For example, for an Apple silicon DMG named `openhoot-macos-arm64.dmg`, run the following.

```sh
shasum -a 256 -c openhoot-macos-arm64.dmg.sha256
```

Look for `openhoot-macos-arm64.dmg: OK`. For Intel, use the checksum ending in `x64.dmg.sha256`. If verification fails, stop and check the version, filenames and architecture before downloading again.

The [release workflow](release-signing.md) signs distribution builds with Developer ID Application (Team `F35A6WMBBN`), submits them to Apple for notarization and attaches the ticket. Local builds, pull request artifacts and historical ad hoc releases have different signing guarantees. For repeated permission tests, [build Preview locally](../../BUILD.md#daily-development) with the same certificate.

## Update or switch channels

If an earlier release has no update checker or sends you to a browser to download the app, [install a release with automatic updates](#install) manually once. Keep your data directory intact. For OpenHoot Dev, [rebuild from source](../../BUILD.md). For a [pull request build](#test-a-pull-request-build), download the artifact for the desired commit.

Releases with automatic updates check at launch and daily while OpenHoot is running. To check now, choose **OpenHoot → Check for Updates…** or **Settings → General → Check for Updates**. OpenHoot downloads and verifies signed updates in the background. The **Version** row shows when an automatic download is in progress. If you start the check manually and Sparkle reports the download size, the row also shows the percentage downloaded.

When the bottom of the main window shows **A new version is ready**, choose **Restart to Update** or **Later**. A blue dot marks **Settings** until you install the update. To install a deferred update, go to **Settings → General** and choose **Restart Now** beside **Version**. When possible, Sparkle installs the update the next time you quit. Closing the window leaves the app running.

Automatic updates stay on the installed channel and CPU architecture. To switch to stable, quit Preview and [install the stable DMG](#choose-a-build). Intel Macs use the stable channel.

Older previews that shared the stable app identifier require a one-time manual installation. On Apple silicon, download the [signed Preview DMG](https://updates-dev.openhoot.ai/macos/arm64/openhoot-macos-arm64.dmg). Open just that disk image. Both channels contain `OpenHoot.app`, so check the mounted app's identifier in Terminal before installing.

```sh
plutil -extract CFBundleIdentifier raw -o - /Volumes/OpenHoot/OpenHoot.app/Contents/Info.plist
```

For `ai.adastralab.openhoot.preview`, [install Preview in its own folder](#dmg-or-zip). If the identifier is still `ai.adastralab.openhoot`, wait for the first release with the new identifier. Keep the earlier data directory intact. The new Preview starts with its own setup and permissions.

Update checks contact the distribution host even when usage sharing is off. They send no system profile, recordings, transcripts, task content or logs. Dictation and polish still work offline with installed models.

## Test a pull request build

On Apple silicon, choose a successful [Checks](https://github.com/etoilee-ai/openhoot/actions/workflows/checks.yml)
run that built the app. Check the commit on the run page because different revisions use the same
artifact name. [PRs without native changes](ci.md#pull-request-checks) can skip packaging.

1. Sign in to GitHub with read access to the repository that ran **Checks**. Under **Artifacts**, download and extract `openhoot-macos-arm64`.
2. Follow the [Preview installation steps](#dmg-or-zip) with `openhoot-macos-arm64.zip` inside. Checks uses an ad hoc signature that can change on every build. macOS may ask you to grant permissions again.
3. In **Settings → General → Build information**, compare **Commit** with `commit` in the `.zip.build.json` file next to the archive.

For Intel, use the stable download above or [build from source](../../BUILD.md) on an Intel Mac
to test a specific revision. PR and manual Checks produce Apple silicon packages only.
