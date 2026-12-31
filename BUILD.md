# Build OpenHoot from source

See [installation instructions](docs/guides/release-install.md) for packaged builds. To change the app or the website, start with a Git checkout. The build uses Git to identify the source revision.

## Prerequisites

| Target | Tools |
| --- | --- |
| Both | Git, Node.js 24 and pnpm 12.11.2, as pinned in [package.json](package.json) |
| Mac app, core or connectors | macOS 15 or later, the macOS SDK and Swift 6 from Xcode or its Command Line Tools, CMake 3.21 or later and `pkg-config` |
| Website | No Mac or Swift toolchain required. The website is optional for Mac development. |

If you already use Homebrew on macOS, `brew install cmake pkgconf` provides CMake and `pkg-config`. The [contributing guide](CONTRIBUTING.md#lint-and-formatting) lists tools for code checks.

## Get the source

```sh
git clone https://github.com/etoilee-ai/openhoot.git
cd openhoot
pnpm install --frozen-lockfile
```

Use your fork’s URL if you plan to contribute from a fork. Run the remaining commands from the repository root. One [pnpm lockfile](pnpm-lock.yaml) covers all four packages. The Mac app and its helper share one [Swift package](Package.swift).

## Mac app

### First build

```sh
OPENHOOT_SIGN_IDENTITY=- pnpm build:desktop
open output/OpenHoot.app
```

The first build downloads Swift dependencies and checks the pinned source archives for [transcribe.cpp](scripts/lib/prepare-transcribe.cmake) and [llama.cpp](scripts/lib/prepare-polish.cmake). Before going offline, make sure a [compatible model](README.md#speech-models) is installed on your Mac. The website is independent of this build.

The build produces **OpenHoot Dev** in `output/OpenHoot.app` and `output/openhoot-macos-<arch>.zip` for the current architecture. The `-` selects an ad hoc signature for local use. It does not create a signing certificate or submit the app for notarization. macOS may ask for permissions again after a rebuild.

To check the archive without opening the app, run `pnpm check:package` after the build. The check moves a copy to a temporary path, verifies its resources and signature, and starts and stops the bundled helper.

### Daily development

```sh
pnpm dev
```

This command quits the app built from this checkout and waits for its helper. Save any work in that copy before restarting it.

When the source, toolchain and build settings match, `pnpm dev` verifies the signature and reopens the existing app. Otherwise, Swift uses its incremental Debug build to recompile affected files. The first Debug build can take longer. The native speech and polish engines still use optimized builds.

Development runs update `output/OpenHoot.app` and leave any existing ZIP untouched. Run `pnpm build:desktop` for a fresh optimized app and archive before running `pnpm check:package`.

Keep the terminal open to see live [runtime events](docs/design/desktop/logging.md) from the app and its bundled helper. Each line shows the UTC time, process, severity and event, with error codes and numeric measurements when available. The terminal omits dictation text, task content and request bodies. A quiet terminal means no new events have arrived.

Press **Ctrl+C**, close the terminal or quit OpenHoot Dev to end the session. The app also quits if the launcher dies unexpectedly. The bundled helper stops its work and releases its port. A separately started helper selected with `OPENHOOT_CORE_PORT` stays running. To run independently of the terminal, use the [first build commands](#first-build).

Local builds normally use **OpenHoot Dev Local Signing** in the default keychain. macOS may ask to use its private key. Keeping the same signing identity helps OpenHoot Dev retain its macOS permissions across builds.

To reuse an existing development certificate across checkouts, find its 40-character SHA-1 fingerprint with `security find-identity -p codesigning`. Save only that fingerprint in `~/Library/Application Support/OpenHoot Dev/signing/identity.sha1` on your Mac. The build stops if the selected identity is missing from the default keychain. Remove the file to restore automatic selection. Changing certificates may require granting macOS permissions again.

For one build, `OPENHOOT_DEV_APP_SIGN_IDENTITY` overrides the selection for the development app. `OPENHOOT_SIGN_IDENTITY` takes precedence for the app and its helpers. Set it to `-` for an ad hoc build.

To test Preview locally, run `bash scripts/build.sh --preview`. This writes `OpenHoot.app` and `openhoot-macos-<arch>.zip` under `output/preview/`. Open the app there or keep it in a separate folder. Each build uses the same local signing certificate by default. Grant Accessibility to **OpenHoot Preview** once. Switching to an ad hoc [Checks artifact](docs/guides/release-install.md#test-a-pull-request-build) or a Developer ID release changes the signing identity and may require a new grant.

| Default | Stable | OpenHoot Preview | OpenHoot Dev |
| --- | --- | --- | --- |
| macOS app identifier | `ai.adastralab.openhoot` | `ai.adastralab.openhoot.preview` | `ai.adastralab.openhoot.dev` |
| Data | `~/.openhoot` | `~/.openhoot-preview` | `~/.openhoot-dev/<hash>`, based on the app path |
| Models and dictation preferences | `~/.openhoot/models/` | `~/.openhoot-preview/models/` | `~/.openhoot-dev/models/`, shared across development builds |
| Local helper port | `47601` | Assigned by macOS | Assigned by macOS |

All builds use the same default shortcut. Quit the other copies before testing. To disable local request logging during development, run the following command.

```sh
OPENHOOT_TRACE_REQUESTS=0 pnpm dev
```

See [desktop settings](.env.example) and [local records](docs/guides/usage.md#local-data). Keep existing data directories intact.

### Combine local features in one Preview

On a development Mac, keep a trusted, dedicated manager checkout. Run the following once from a clean commit containing the Preview controls.

```sh
node scripts/local-preview.mjs init
```

The default application lives at `output/local-preview/live/OpenHoot.app` in the primary worktree. To adopt an existing local build at `output/preview-123/OpenHoot.app`, use `init preview-123` instead. Save ongoing work and quit any unmanaged Preview before the first switch. Only local Preview bundles are eligible. Keep the manager checkout available. The manager stores its own pinned revision, private Git checkout, runtime and backups under `output/local-preview/`.

Follow [Shared local Preview](AGENTS.md#shared-local-preview) from each feature worktree. Only submit trusted commits. The manager will run their build scripts and executables with your local permissions. The first submission starts a per-login worker. Subsequent submissions to the same branch replace its pin. The worker batches requests, builds against the local `origin/main` and checks for updates to that ref. Fetch main normally when appropriate. Features already included in main are retired when their merge adds no changes. No remote push, release or PR merge occurs.

The menu bar's **OpenHoot Local Preview** item lists the active features and commits. Use **Remove from Preview**, **Rebuild Now**, **Roll Back to Previous Build** or **Open Build Log**. A rollback restores the previous selection. After a successful switch the manager retains the previous build and retires the older managed backup. It preserves the original unmanaged app. An older unmanaged build has no menu. Quit it before switching again. The same controls are available from a worktree in Terminal.

```sh
manager="$(git rev-parse --path-format=absolute --git-common-dir)/../output/local-preview/manager.mjs"
node "$manager" status
node "$manager" remove henry-example
node "$manager" rebuild
node "$manager" rollback
```

Use `start` or `stop` for the worker and `open` to relaunch a closed managed Preview. Launching directly from Finder bypasses the menu and automatic quit handshake. Use the manager to reopen it. Build and signature checks happen before requesting a restart. The app waits for its helper connection and two idle observations. If it remains busy for 30 minutes, retry after work finishes. A failed build leaves the live bundle in place. A launch that exits before connecting restores the previous bundle. If a process stops responding, inspect the build log and the backup before intervening.

For a conflict, inspect `status` and `output/local-preview/runtime/build.log`. A conflicting update can keep its previous usable commit. Git records reviewed conflict resolutions only in the private clone. To review a conflict there, stop the worker, reproduce the merge, resolve it, stage and commit the resolution, and rebuild. A compatibility edit needed only for a specific combination can be committed separately in that clone and pinned with a local Git ref. List it in `output/local-preview/fixes.json` as an array of objects with `requires` (the full prerequisite commit IDs) and `commit` (the full compatibility commit ID). Rebuild to apply it. Keep integration commits out of feature branches.

### Test onboarding from the beginning

**This resets permissions and settings for every OpenHoot Dev copy on this Mac under your account.** Save your work and quit Dev copies from other checkouts. For routine development, use `pnpm dev` to keep your setup.

```sh
pnpm dev:onboarding
```

The command stops this checkout’s Dev app, builds or reuses it and verifies the development identity before resetting anything. It opens the app on the first setup step so you can grant permissions again. The [terminal session](#daily-development) continues across **Reopen to apply** without repeating the reset.

As on [first launch](docs/guides/usage.md#first-launch), OpenHoot checks installed and cached models and normally downloads missing recommendations automatically.

The reset preserves partial downloads. If any remain, finish setup and open **Settings → AI models → Dictation → Advanced… → Incomplete installations**. For models still available to download, choose **Resume & use**. OpenHoot can reuse compatible files for the current model revision. A download from an older app build or model revision may start over. [More about model downloads](docs/guides/usage.md#download-in-openhoot)

- macOS forgets privacy decisions and app preferences for `ai.adastralab.openhoot.dev`, including shortcuts, onboarding progress and usage totals. The Dev app removes its previous **Launch OpenHoot at login** registration. The first launch after the reset registers it again by default.
- Under `~/.openhoot-dev/` and its per-build data directories, OpenHoot clears model selections, dictation settings, the download resume marker and saved agent choices. It moves each active `.env` into a private `.before-onboarding.*` directory next to it and prints the backup path.
- Downloaded models, history, tasks, external agent logins and signing keys stay in place. The installed app and older apps keep their own settings and permissions.

The command stops if it finds another running Dev copy, a linked settings path or a custom home or port override. For an inspection that leaves permission decisions intact and disables the microphone, see [manual checks](docs/guides/validation.md#manual-checks).

### Work on one native module

Use the repository wrapper for Swift Package Manager commands. It prepares the native libraries and keeps build products under `output/swift/`.

```sh
bash scripts/check.sh architecture
bash scripts/lib/swift.sh test --filter OnboardingTests
```

Replace `OnboardingTests` with the suite you changed. The [core](packages/core/README.md) and [connectors](packages/connectors/README.md) guides cover individual build targets.

## Website

```sh
pnpm dev:website
```

Open the local URL printed by Next.js. For a production build, run `pnpm build:website`. It writes to `packages/website/.next/`. The root `pnpm build` builds both products and requires macOS.

## Troubleshooting

| Symptom | Next step |
| --- | --- |
| Swift cannot find the SDK | Check `xcode-select -p` and `swift --version`. If the command line tools are missing, run `xcode-select --install`. |
| CMake or `openhoot-transcribe` is missing | Check `cmake --version` and `pkg-config --version`, then retry through `bash scripts/lib/swift.sh`. The wrapper sets up the native library search path. |
| The build reports that the source changed | Let edits and Git operations finish, then rebuild. The packager checks that the source stayed consistent during the build. |
| OpenHoot Dev is running without a main window | Click its Dock icon or choose **Window → Open main window**. The app remembers when you complete onboarding. |

[Contributing](CONTRIBUTING.md) · [Validation](docs/guides/validation.md) · [Release process](docs/guides/release.md)
