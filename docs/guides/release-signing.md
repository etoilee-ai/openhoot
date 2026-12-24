# Signing and notarizing OpenHoot for macOS

[Documentation](../README.md) · [Release process](release.md) · [Installation and updates](release-install.md)

[Checks](../../.github/workflows/checks.yml) builds ad hoc signed ZIPs with the hardened runtime.
It uses no Apple credentials and submits nothing to Apple. The [Release workflow](../../.github/workflows/release.yml)
can start from a merge to `main`, a manual release on `main` or the promotion of a preview tag.
Preview targets Apple silicon (`arm64`). Stable also targets Intel (`x64`).

Release runs Checks first. After the website, source, tests and packages pass, each signing job enters
the `openhoot-release` environment. Before loading credentials, it [validates](../../scripts/release/metadata.sh)
the event, ref, checked-out commit and its ancestry on `main`. It downloads the named package for
its architecture from the same run. The job accepts no external run IDs or PR artifacts.

[The signing script](../../scripts/release.sh) runs under Bash 3.2. See the [local commands](#local-commands)
for the individual steps. [Offline signing tests](../../tests/release-sign.sh) cover the signing policy.
The Swift migration established the native
`OpenHoot.app`, ZIP and DMG as the distribution products.

## Repository configuration

In **Settings → Environments**, the repository owner configures `openhoot-release` in `etoilee-ai/openhoot`.
Store all signing and publishing credentials as environment secrets.

| Environment secret | Value |
| --- | --- |
| `OPENHOOT_APPLE_CERTIFICATE_P12_BASE64` | Base64-encoded Developer ID Application `.p12`, including its private key |
| `OPENHOOT_APPLE_CERTIFICATE_PASSWORD` | Password used to export the P12 |
| `OPENHOOT_APPLE_API_KEY_P8_BASE64` | Base64-encoded App Store Connect team API key (`.p8`) |
| `OPENHOOT_APPLE_API_KEY_ID` | Ten-character key ID |
| `OPENHOOT_APPLE_API_ISSUER` | Team API key issuer UUID |
| `OPENHOOT_SPARKLE_PRIVATE_KEY` | Private key for signing update archives |
| `OPENHOOT_R2_ACCESS_KEY_ID` | Access key for the distribution buckets |
| `OPENHOOT_R2_SECRET_ACCESS_KEY` | Secret for that access key |
| `OPENHOOT_LARK_WEBHOOK_URL` | Optional bot URL for stable release notifications |
| `OPENHOOT_LARK_WEBHOOK_SECRET` | Optional signing key for the bot |

Under **Deployment branches and tags**, choose **Selected branches and tags**. Allow branch `main` and
tags matching `openhoot-build-*`. Exclude PR refs. GitHub checks the run's `GITHUB_REF` before providing secrets.
For promotion, the workflow also verifies that the tag records a preview of the same commit on `main`.

Only the credential setup step receives the five Apple secrets. [Setup](../../scripts/release/credentials.sh)
requires exactly one Developer ID Application identity for Team `F35A6WMBBN`. A development identity or
a certificate from another team cannot substitute for it. Missing credentials or any failure in signing,
notarization, ticket attachment or package validation stops distribution.

Setup creates a temporary keychain with a random password, prepends it to the runner's search list
for certificate chain lookup and preserves the default keychain and existing entries. The signing and
notarization tools select the temporary keychain explicitly. Setup writes the P12 and P8 with mode
`0600` and removes them after importing the certificate and storing the notarization profile.
The `always()` cleanup step deletes the keychain and its directory, including on failure or cancellation.
Deleting the keychain also removes it from the search list.

## Package and signing order

1. Verify the archive hash, architecture and source revision. Require `ai.adastralab.openhoot` for stable and `ai.adastralab.openhoot.preview` for Preview. Reject mismatched build environments, environment files, unexpected executables and any updater settings in the input archive.
2. Strip debug and local symbols from the staged executables only. Keep matching symbols in the separate workflow artifact for 30 days. For a configured release, write the feed URL, public key and update defaults into the app’s `Info.plist`. [Sign](../../scripts/release/sign.sh) Sparkle’s nested tools, the framework and both helper executables before signing the app with its [entitlements](../../packages/desktop/app/entitlements/app.plist). Verify signature, team, hardened runtime and secure timestamp.
3. Submit the app archive for notarization. Wait for acceptance and staple the ticket to the app. Check the signature, ticket and Gatekeeper.
4. Build the ZIP and LZMA-compressed DMG from that same app. Sign, notarize and staple the DMG. Mount it read-only to check the enclosed app.
5. Run the [package smoke test](../../tests/OpenHootPackageSmoke/main.swift) against a relocated copy. Only verified artifacts pass to the publishing job.

## Distribution feed

The Mac app uses Sparkle 2.10.1 to [check for updates](release-install.md#update-or-switch-channels). Only Developer ID releases configured by CI with a distribution host and public key can check. Dev builds, ad hoc packages, verification runs and releases without a feed stay unconfigured. The public download page reads the stable Apple silicon feed separately for its version label.

The signer sets `SUFeedURL` to `<host>/macos/<arch>/appcast.xml` for stable or `<host>/macos/<arch>/appcast-preview.xml` for Preview and embeds `OPENHOOT_SPARKLE_PUBLIC_KEY` as `SUPublicEDKey`. Leave the former Preview feed unchanged so earlier clients never install an update across bundle identifiers. The private key stays on the release runner. Automatic checks and downloads default to on, with a daily check interval and system profiling disabled.

- [Release](../../.github/workflows/release.yml) selects the channel through `release.sh update-host`. Preview uses `OPENHOOT_UPDATE_DEV_BASE_URL` (`https://updates-dev.openhoot.ai`) and `OPENHOOT_R2_DEV_BUCKET` for arm64. Stable uses `OPENHOOT_UPDATE_PROD_BASE_URL` (`https://updates.openhoot.ai`) and `OPENHOOT_R2_PROD_BUCKET` for arm64 and x64. A merge preview requires a configured preview host because it ships only through the feed. A manual release can skip the feed when its host is unset.
- The [tool setup](../../scripts/release/prepare-tools.sh) verifies the pinned Sparkle archive by SHA-256 and extracts just `sign_update` and `BinaryDelta` for distribution and testing. The [appcast step](../../scripts/release/update.sh) signs the final ZIP with `OPENHOOT_SPARKLE_PRIVATE_KEY` and verifies the signature against `OPENHOOT_SPARKLE_PUBLIC_KEY`. Keep the private key in the protected release environment.
- The distribution job uses `OPENHOOT_R2_ENDPOINT`, `OPENHOOT_R2_ACCESS_KEY_ID` and `OPENHOOT_R2_SECRET_ACCESS_KEY`. It checks the live build number, publishes the archive, optional patch and DMG before the feed, verifies the public files and refuses to move a channel backward. Retain prior archives.
- Per-channel and per-architecture concurrency protects the feed. A retry of the same build and archive leaves the feed unchanged. A different archive with the same build number stops publication. The stable notification job checks live downloads before announcing them.

### Sparkle delta updates

A delta is a patch for one specific old build. The signer reads the current feed for the same channel
and architecture. It accepts only that host's versioned ZIP, verifies its EdDSA signature and filename
digest before extraction, and checks the old app's build number. The previous app must match the feed address and public key. If the previous app had no updater, the signer checks its channel and offers only the full ZIP.

The signer uses Sparkle's BinaryDelta format 4. If the patch is smaller than the full ZIP, the signer
applies it to the old app, verifies the reconstructed app's signature and compares its contents with
the target. It signs and verifies the patch separately, then adds a `sparkle:deltas` entry with
`sparkle:deltaFrom`. The object name includes the architecture, old and new build numbers and digest.
An invalid signature, failed reconstruction or failed public read-back stops the feed update.

The first build after the app rename, first releases and patches without a size benefit use just the ZIP. Installations that skipped builds
or cannot apply a patch can still download that full ZIP. See [Sparkle delta updates](https://sparkle-project.org/documentation/delta-updates/).
Prepare the tools with `bash scripts/release/prepare-tools.sh` or pass the pinned ZIP as its first argument to use a local copy. Build the desktop package and run `bash tests/release-delta.sh`. Test a real
signed upgrade and a clean install separately after an authorized release.

### Rotating the Sparkle key

After replacing the `OPENHOOT_SPARKLE_PUBLIC_KEY` variable and the `OPENHOOT_SPARKLE_PRIVATE_KEY` secret, manually run
**Release** on `main` with `full_only` enabled once for each configured channel. Preview and Stable
share the key but have separate feeds.

For that run, the signer skips fetching the old feed and ZIP. It still signs the new ZIP and verifies
it against the configured release public key. The publisher still checks the live build number and reads back
the uploaded ZIP and DMG before updating the feed. Leave `full_only` off for subsequent releases.
By default a failed signature check stops publication.

Test the full ZIP upgrade from a signed copy using the previous key. If the installed app cannot verify an update, [verify and replace it manually](release-install.md#check-a-stable-download).

## Stable release notifications

After every stable feed is live, the [notification job](../../scripts/release/notify.sh) can announce
the downloads in the team's Lark group. Preview builds skip this step. Add a custom bot in the group
settings, enable signature verification if desired and store its settings in `openhoot-release`.

| Secret | Value |
| --- | --- |
| `OPENHOOT_LARK_WEBHOOK_URL` | Bot webhook on `open.feishu.cn` or `open.larksuite.com` |
| `OPENHOOT_LARK_WEBHOOK_SECRET` | Optional signing key for HMAC-SHA256 when the bot checks signatures |

Without a webhook, the script skips delivery. It passes the URL in a curl configuration file to keep it
out of arguments and logs. Any keyword the bot requires must appear in the message, such as the release channel name.
GitHub-hosted runners lack a fixed source IP for allowlisting. If the webhook leaks, reset it in the
group settings and update the secret.

## Recovering a failed signing run

[The notarization script](../../scripts/release/notarize.sh) records each input hash before submission,
saves the Apple submission ID and status when available, and retrieves the Apple log. The workflow
retains `openhoot-signing-receipts-<arch>-<attempt>` for 30 days. It includes available receipts and logs,
the source commit and the final ZIP and DMG hashes when generated. It excludes credentials and uploads
partial receipts on failure. Signing, Gatekeeper and disk image errors have bounded diagnostics.
Credential setup suppresses arguments and raw output.

- **An interrupted submission may already have reached Apple.** Inspect the previous receipts before
  retrying on a fresh runner. Use `notarytool info`, `wait` or `log` with the submission ID. If there is
  no ID, compare Apple's submission history with the timestamp and input hash. Establish whether Apple
  accepted, rejected or never received the submission before deciding to retry. The script never
  resubmits automatically or overwrites a receipt.
- **Ticket validation can fail after acceptance.** To handle [HTTP/3 interruptions on hosted runners](https://github.com/actions/runner-images/issues/14924#issuecomment-6188826956),
  the disposable signing job uses TCP for Apple ticket requests by blocking outbound UDP port 443.
  The rule affects all HTTP/3 traffic on that runner and ends with the job. It never changes developer
  Macs or the shipped app. The script tries `stapler staple` and `stapler validate` together up to six
  times. Both must pass. Remove the runner workaround when the upstream problem is fixed.
- **Disk image creation can report `Resource busy`.** The signer removes the partial image and waits
  ten seconds between attempts, allowing up to six attempts for this error. Other errors stop the job.
- **Existing assets need inspection.** Preserve published releases. Check any draft and the previous
  Actions results before attempting [publication recovery](release.md#failures-and-retries).

## Verification

Offline tests cover missing credentials, team mismatches, keychain cleanup, signing policy, input
integrity and rejected, interrupted or timed-out submissions. The ad hoc package test checks the
relocated app's resources and helper lifecycle. Record Developer ID signing, real Apple notarization,
Gatekeeper on first download, microphone access and permission continuity after an upgrade separately
using an authorized release. Record upgrade coverage alongside the release checks.

## References

- [GitHub environment branch and tag protection](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#deployment-branches-and-tags)
- [Apple notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Apple custom notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)
- [Apple microphone entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input)

## Local commands

Only run distribution signing with release authorization. Set the five Apple environment variables
listed under [repository configuration](#repository-configuration), then run the following commands.

```sh
bash scripts/build.sh
bash scripts/release.sh
```

With no arguments, the script signs `output/openhoot-macos-<arch>.zip` for this Mac's architecture,
notarizes and staples the app and DMG, verifies the resulting packages and checks a relocated copy.
It writes assets to `output/signed-assets/` and receipts to `output/signing-receipts/`. It cleans up
temporary credentials on exit and leaves GitHub publication to the workflow.

Inspect existing outputs or receipts before retrying. The build creates `<zip>.build.json` to bind
the ZIP checksum to the source commit and worktree state. CI transfers the record with the ZIP.
The signer uses the recorded commit and rejects a missing record, a checksum mismatch, a dirty build
or a conflicting `GITHUB_SHA`. It rejects environment files and templates inside the package.

For separate steps, keep the same `RUNNER_TEMP` for setup, signing and cleanup. Set `INPUT_ZIP`,
`OUTPUT_DIRECTORY` and `RECEIPT_DIRECTORY` to the intended paths before running this example.

```sh
export RUNNER_TEMP="$(mktemp -d)"
export GITHUB_SHA="$(git rev-parse HEAD)"
(
  set -e
  trap 'bash scripts/release.sh cleanup' EXIT
  bash scripts/release.sh setup
  bash scripts/release.sh sign "$INPUT_ZIP" "$OUTPUT_DIRECTORY" "$RECEIPT_DIRECTORY"
)
```

In CI, `bash scripts/release.sh plan` reads the workflow metadata and prints the build plan without
loading signing credentials.
