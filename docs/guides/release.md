# Releasing OpenHoot for macOS

[Documentation](../README.md) · [Checks and caching](ci.md) · [Signing and notarization](release-signing.md) · [Installation](release-install.md)

[Release](../../.github/workflows/release.yml) distributes the Mac app built by the
[desktop build script](../../packages/desktop/scripts/build.sh). The public website deploys separately.
Configured releases [check for updates](release-install.md#update-or-switch-channels) on their own channel. Earlier builds without an updater need one manual upgrade.

## Triggers and channels

| Trigger | Channel | Source | GitHub Release |
| --- | --- | --- | --- |
| Push to `main` that changes app paths | Preview | Merged commit | None. Publishes to the configured preview feed. |
| Daily promotion at 10:00 UTC (18:00 in Beijing) | Stable | Eligible preview's `openhoot-build-<N>` tag | Latest |
| Manual release on `main` | Preview or stable | Selected main revision | Preview is a pre-release. Stable is Latest. |

Preview builds target Apple silicon (`arm64`). Stable builds also target Intel (`x64`).
Pull requests and tag pushes cannot publish a release. The `push.paths` filter matches
`RELEASE_APP_PATHS` in [metadata.sh](../../scripts/release/metadata.sh). It covers the shared [brand assets](../../assets/brand/), the core,
connectors and desktop packages except their top-level READMEs, `LICENSE`, the Swift package manifest and lockfile,
`scripts/build.sh`, `scripts/release.sh`, `scripts/lib/`, `scripts/release/` and the Release workflow itself.
Website files, guides under `docs/`, package READMEs and files under `tests/` do not trigger
a preview or count as app changes for stable promotion.

Stable uses `AppIcon-Stable.icns`. Preview and local builds use `AppIcon-Preview.icns` with the
red Preview label. The build copies the selected [asset](../../assets/brand/) as
`AppIcon.icns`. The package check verifies the choice.

**Authorization.** Approval to merge app changes to `main` authorizes signing, notarizing and
distributing that preview and the configured promotion path. Obtain release authorization for
manual publication. The owner can pause scheduled promotion independently.

### Merge previews

A merge preview skips GitHub publication. The preview feed delivers the Apple silicon package
to installations with the Preview bundle identifier. Previews that shared the stable identifier
need a [one-time manual install](release-install.md#update-or-switch-channels) to join the new
`appcast-preview.xml` feed. The public website serves the stable Apple silicon DMG
and reads the stable feed for its version label. Only stable releases trigger the team notification.

Release runs use one lock per channel. Each lock is shared with retries of earlier workflows
because a retry uses the workflow from its original commit.
Each channel finishes its active run and keeps only the newest pending request, including manual
requests. A request cancelled before it starts consumes no version. The two channels can run
concurrently. Checks has its own groups so a new PR commit can cancel superseded checks.

### Daily stable promotion

[Promote stable](../../.github/workflows/promote-stable.yml) runs daily or by manual dispatch.
The scheduled run can start late. Set the repository variable `OPENHOOT_AUTO_STABLE=on` to enable
scheduled promotion. An unset variable or `off` keeps it paused. A manual promotion still runs the
[selection script](../../scripts/release/promote.sh).

1. Skip promotion if a stable release is queued or running.
2. Select the newest schema 2 preview whose release run succeeded at least `OPENHOOT_STABLE_SOAK_HOURS`
   hours ago. The default is two hours. Failed previews are ineligible.
3. If a successful stable release exists, require a newer candidate and at least one changed
   app path since that stable commit. A failed stable run never becomes the baseline.
4. Dispatch Release with `channel=stable` on the selected preview's `openhoot-build-<N>` tag.
   Build both architectures from that commit, sign and notarize them, publish to GitHub and
   update the configured stable feed.

Selection prints a reason if it skips promotion. The [release environment](release-signing.md#repository-configuration)
must allow `openhoot-build-*` tags. The promoted commit supplies its own workflows and scripts, so
later fixes only apply to previews built with them. For example, preview builds through 237 predate
the fix that restores an annotated reservation tag from the remote after checkout.

### Verify signing without publishing

With signing and notarization authorization, run **Actions → Release → Run workflow** on
`main`. Select **verify_only** and choose a channel. Stable checks both Apple silicon and Intel.
The Apple silicon job also checks the Dev app and its helpers with Developer ID. Only the
distribution app and DMG go to Apple for notarization. The run uses version `2000.1.1`, build
`1`, without reserving a version. It verifies full archive signatures for configured feeds,
retains signing receipts and skips signed package uploads, publication and notifications.

### Manual releases

In **Actions → Release → Run workflow**, select `main` and a channel. Alternatively, with a GitHub
CLI session that can write to the repository, run one of these commands from the repository root.

```sh
pnpm release:preview
pnpm release:stable
```

These commands dispatch Actions remotely. The local machine needs no Apple credentials. To select
the channel directly, use the following example.

```sh
gh workflow run release.yml --repo etoilee-ai/openhoot --ref main -f channel=preview
```

When [rotating the Sparkle key](release-signing.md#rotating-the-sparkle-key), add `-f full_only=true`
to the first manual run for each configured channel. The default is `false`.

To promote a specific preview, substitute its reservation number for `N` in the first command.
Use the second command instead to run the normal eligibility check immediately.

```sh
gh workflow run release.yml --repo etoilee-ai/openhoot --ref "openhoot-build-N" -f channel=stable
gh workflow run promote-stable.yml --repo etoilee-ai/openhoot
```

Manual [Checks](ci.md#final-verification) verify the specified commit on Apple silicon without
distribution signing or publication. Only stable Release also verifies Intel packages.

## Versions and build identity

| Field | Rule | Example |
| --- | --- | --- |
| `CFBundleShortVersionString` | Year, month and monthly sequence without leading zeros | `2026.11.3` |
| `CFBundleVersion` | Increasing integer shared across months, channels and runs | `218` |
| Preview release tag | `preview-<version>` | `preview-2026.11.3` |
| Stable release tag | `v<version>` | `v2026.11.4` |
| Reservation | Annotated `openhoot-build-<build>` tag | `openhoot-build-218` |
| Provenance | UTC timestamp, full commit hash and Actions run ID | `release.json` |

The final `.3` means the third reservation that month across both channels. At the beginning of a
UTC month, the monthly sequence restarts at one and the build number keeps increasing. Times use
the `Z` suffix. Failed and cancelled runs keep their reservations, so gaps are expected.

All architectures share one reservation. The build writes the product version to the packaged
`Info.plist` and leaves the versions in source and `package.json` unchanged. Check the protocol
and local file format contracts independently of the calendar version.

[The allocator](../../scripts/release/allocate.sh) creates a new annotated tag atomically without
force-pushing. The record includes channel, version, build, source, run, time and trigger.
A reservation alone creates no release or assets. If the remote already has the same number,
the allocator fetches the latest records and retries up to five times. Permission, tag protection
and network errors stop allocation. A newer reservation blocks older runs on the same channel only.

### Build numbers in this repository

The [build floor](../../scripts/release/build-floor) records the last reservation before the
repository moved. The allocator starts above that build and continues the monthly sequence
without importing old tags. Keep every new reservation, including failed release attempts.

## Release checks and outputs

1. Verify the trigger, checked-out commit and ancestry on `main`. For a promotion, fetch the original
   annotated tag again and confirm it records a preview for this source. Reserve a schema 2 build
   with `trigger` and, for promotions, `promoted_from`.
2. Run [Checks](ci.md) in the same workflow run. Source and release contracts, the website,
   native tests, the helper protocol and all planned package checks must pass.
3. Recheck the source before loading credentials in `openhoot-release`. Download only this run's
   verified packages. Follow the [signing and notarization process](release-signing.md).
4. For manual releases and promotions, [verify](../../scripts/release/publish.sh) the reservation,
   run ID, source, channel order and checksums for every ZIP and DMG. Create the release tag at the
   source commit or confirm an existing tag points there. Upload all assets to a draft before
   publishing it. Merge previews skip GitHub publication.
5. For configured hosts, the signer prepares a full ZIP and any smaller verified
   [patch](release-signing.md#sparkle-delta-updates). The `update-feed` job follows GitHub
   publication or, for a merge preview, signing. It uploads and verifies the ZIP, optional patch
   and DMG before advancing the [distribution feed](release-signing.md#distribution-feed) in R2.
   The first release after the app rename offers a full ZIP. Later releases can include a patch again.
   The fixed installer URL `<host>/macos/<arch>/openhoot-macos-<arch>.dmg` changes only for a newer build.
6. After the stable feeds go live, [notify](../../scripts/release/notify.sh) checks each feed
   before sending version, build, trigger, commit, change summary, DMG links and GitHub release
   link to [Lark](release-signing.md#stable-release-notifications). It skips superseded downloads
   or an unconfigured webhook. Unreadable or inconsistent feeds and rejected messages fail
   notification without changing the published packages.

Each GitHub Release includes `openhoot-macos-<arch>.zip` and `openhoot-macos-<arch>.dmg`, their `.sha256`
checksums and one `release.json`. Notes include the channel, version, build, commit, reservation
time, installation instructions and first-parent commit summaries since the previous GitHub Release
on that channel. The first release lists the current commit. Record user acceptance separately.

## Failures and retries

| Situation | Action |
| --- | --- |
| Checks fail or the run stops after reservation | Keep the reservation. Start a new release for a source change. |
| Retrying the same run | Require the same commit, channel and trigger. Reuse its reservation even in a new month. |
| A newer build exists on the same channel | Stop the older run and start a new release. |
| The release is already public | Preserve the original assets and source tag. |
| A draft exists | Inspect the assets and Actions results before continuing. |
| The tag points to another commit | Stop. Never move it. |
| A GitHub query, permission or network check fails | Resolve the error before deciding whether a release exists. |
| Apple submission times out or the connection drops | [Inspect the receipts](release-signing.md#recovering-a-failed-signing-run) before any resubmission. |
| Lark delivery fails | Fix the webhook or signing key and use **Re-run failed jobs** for the notification. |

Prefer **Re-run failed jobs** when continuing a run. A full rerun can collide with existing artifacts.
Dispatch a new release if a rebuild is needed. Preserve published content. Deleting previews requires
separate authorization and never includes installed apps, local data or existing workspaces.

## Verification

[PR checks](ci.md#pull-request-checks) select jobs by changed file. Pushes to `main`, manual Checks
and Release run all fast Swift tests. Follow the [validation guide](validation.md) for focused local
checks, including any affected [local-only tests](../../tests/local-only-tests.txt).

The release script tests use Bash 3.2, Git, jq, temporary repositories, synthetic archives and command substitutes. They cover
allocation across months and channels, trigger and trust checks, retries, promotion, publication,
checksums, drafts and notifications. The live workflow also requires the GitHub CLI.

Record real merge triggers, scheduled promotion, branch and tag restrictions, Apple signing and
notarization, Gatekeeper on first download, microphone access and permission continuity after an
upgrade separately during an authorized release. PR checks do not verify those steps.

## References

- [Apple version and build numbers](https://developer.apple.com/documentation/xcode/preparing-your-app-for-distribution)
- [CalVer](https://calver.org/)
- [GitHub workflow dispatch](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
- [GitHub concurrency](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency)
  and [scheduled events](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)
- [GitHub run numbers and retries](https://docs.github.com/en/actions/reference/workflows-and-actions/variables)
- [Sparkle builds and channels](https://sparkle-project.org/documentation/publishing/)
