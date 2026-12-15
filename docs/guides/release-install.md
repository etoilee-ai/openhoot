# Install and update OpenHoot

OpenHoot runs on **macOS 15 or later**. The download includes the app and its Swift helper. You do not need the source, Node.js or a development toolchain.

## Choose a build

Open Apple menu → **About This Mac**. A **Chip** entry such as Apple M2 means Apple silicon. An Intel **Processor** uses the Intel build.

| Mac | Stable | Preview |
| --- | --- | --- |
| Apple silicon (`arm64`) | [DMG](https://updates.openhoot.ai/macos/arm64/openhoot-macos-arm64.dmg) | [ZIP](https://openhoot.ai/download/mac) |
| Intel (`x64`) | [DMG](https://updates.openhoot.ai/macos/x64/openhoot-macos-x64.dmg) | Unavailable |

The [OpenHoot website](https://openhoot.ai/download) offers the Apple silicon preview. For the exact revision described here, [build from source](../../BUILD.md).

**Earlier downloads.** Older packages may contain an app with a different name. Keep its data in place and follow the instructions included with that version.

## Install

### Homebrew

[Homebrew](https://brew.sh/) selects the DMG for your Mac from the [latest stable release](https://github.com/etoilee-ai/openhoot/releases/latest), even when you run this command from the notes for a preview or an older release.

```sh
brew tap etoilee-ai/openhoot https://github.com/etoilee-ai/openhoot.git && brew install --cask etoilee-ai/openhoot/openhoot
```

The first command adds this repository as a Homebrew package source (a tap). Using the full name in the second command [trusts only the OpenHoot cask](https://docs.brew.sh/Tap-Trust#installing-from-a-tap). Launch OpenHoot from Applications to [finish setup](usage.md#first-launch).

- To update, quit OpenHoot and run `brew upgrade --cask openhoot`.
- To remove the app and keep your data in `~/.openhoot`, run `brew uninstall --cask openhoot`.
- To install again while the tap is configured and the cask is trusted, run `brew install --cask openhoot`.

The download URL follows the latest release, so the cask has no fixed SHA-256 checksum. To [verify a checksum](#check-a-stable-download) before installation, use a versioned DMG instead.

### DMG or ZIP

Use these steps only for a DMG or ZIP containing `OpenHoot.app`.

1. Choose **OpenHoot → Quit OpenHoot** to quit the running copy. Closing the window keeps OpenHoot running.
2. Open the DMG or extract the ZIP, then drag `OpenHoot.app` into Applications. If an older copy has a different name, macOS keeps both copies. Open the new one.
3. Launch the app. [First launch](usage.md#first-launch) automatically downloads missing recommended models from Hugging Face. After setup, use **Settings → AI models** to cancel a download or [choose another model](usage.md#speech-models).

Packaged builds of `OpenHoot.app` keep [settings, models and records](usage.md#local-data) under `~/.openhoot`. On first launch, grant permissions to OpenHoot and select your local models. OpenHoot leaves other installations and their data untouched.

## Check a stable download

[GitHub Releases](https://github.com/etoilee-ai/openhoot/releases) provides versioned downloads for releases published in this repository, matching `.sha256` files and a `release.json` file that identifies the build. A SHA-256 checksum lets you check that an archive matches the published file.

Download the archive and its matching checksum from **the same release**. In the folder containing both files, run the command for your download. For example, for an Apple silicon DMG named `openhoot-macos-arm64.dmg`, run the following.

```sh
shasum -a 256 -c openhoot-macos-arm64.dmg.sha256
```

Look for `openhoot-macos-arm64.dmg: OK`. For Intel, use the checksum ending in `x64.dmg.sha256`. If verification fails, stop and check the version, filenames and architecture before downloading again.

The [release workflow](release-signing.md) signs distribution builds with Developer ID Application (Team `F35A6WMBBN`), submits them to Apple for notarization and attaches the ticket. Local builds, pull request artifacts and historical ad hoc releases have different signing guarantees. Use [OpenHoot Dev](../../BUILD.md) for development. Pull request artifacts can share the installed app’s identifier and affect its macOS permissions.

## Update or switch channels

Choose **OpenHoot → Check for Updates…** to check your installed build’s channel and architecture. This only contacts the release feed when requested, including during first-launch setup. If a newer build requires a newer macOS version, OpenHoot shows the requirement. For a compatible update, **Download Update** opens the versioned ZIP in your browser. Installation is manual. Network or feed errors are shown separately from an up-to-date result. To switch channels, obtain the desired package separately. Verify the package, quit OpenHoot and replace the app in Applications. Reopen it and confirm your model and permissions. Keep your data directory intact.

[Test builds](#test-a-pull-request-build) have no release channel. Download the artifact for the desired commit from Checks. For local development builds, rebuild from the desired Git revision using the [build guide](../../BUILD.md).

## Test a pull request build

On Apple silicon, choose a successful [Checks](https://github.com/etoilee-ai/openhoot/actions/workflows/checks.yml)
run that built the app. Check the commit on the run page because different revisions use the same
artifact name. [PRs without native changes](ci.md#pull-request-checks) can skip packaging.

1. Sign in to GitHub with read access to the repository that ran **Checks**. Under **Artifacts**, download and extract `openhoot-macos-arm64`.
2. Follow the [ZIP installation steps](#dmg-or-zip) with `openhoot-macos-arm64.zip` inside, replacing your previous test copy of OpenHoot.
3. In **Settings → General → Build information**, compare **Commit** with `commit` in the `.zip.build.json` file next to the archive.

For Intel, use the stable download above or [build from source](../../BUILD.md) on an Intel Mac
to test a specific revision. PR and manual Checks produce Apple silicon packages only.
