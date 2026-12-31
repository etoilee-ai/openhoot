# Working in OpenHoot

Read the [README and limitations](README.md), [contributing guide](CONTRIBUTING.md) and [open pull requests](https://github.com/etoilee-ai/openhoot/pulls) before starting. Coordinate overlapping work. Use a branch and a pull request (PR) for changes to `main`. Maintain instructions here. [CLAUDE.md](CLAUDE.md) imports this file.

## Shared local Preview

Check for a configured manager at `$(git rev-parse --path-format=absolute --git-common-dir)/../output/local-preview/manager.mjs`. When present, use one feature branch and worktree per session. Leave the running Preview and other sessions’ worktrees alone. Never copy other branches into a feature PR or run separate Preview launchers.

After focused checks pass and a Mac feature is ready to try, commit it on its own branch. From that clean worktree run the following commands unless the user opted out of local integration.

```sh
manager="$(git rev-parse --path-format=absolute --git-common-dir)/../output/local-preview/manager.mjs"
node "$manager" ready "Short feature name"
node "$manager" status
```

Submit only trusted local changes intended for this Mac. Skip drafts, website-only changes, documentation, CI and release work. Check the final status for the exact commit and build before reporting it live. Report conflicts or failed builds in the originating session. Keep the previous build running and resolve compatibility in the private integration checkout when appropriate. A local handoff never authorizes pushing, merging to main or publishing.

## Project boundaries

- Use the [documentation index](docs/README.md) and [workspace map](docs/architecture/system.md#workspace-layout) to find the relevant package. Check documented behavior against the source. Follow the [website instructions](packages/website/AGENTS.md) for public site changes. Write docs in English with English UI labels and sample images. The app follows the system language by default.
- One root [Swift package](Package.swift) builds the Mac app and its single backend. Build independently of Catch. Never import Catch modules or rely on a sibling checkout, Catch’s changelog or release process.
- Respect [module and I/O boundaries](docs/architecture/system.md#boundaries). Declare direct dependencies and keep the [architecture check](scripts/checks/architecture.sh) current. Keep test doubles, fixtures and harnesses in `tests/` and out of production executables. Never seed personal data or add a product test mode.
- Change app, helper and [protocol](docs/contracts/app-helper.md) together. Edit [policy.json](packages/core/src/OpenHootConfiguration/Resources/policy.json) directly and update parser and ledger tests. Surface errors, preserve the last known good data and document missing capabilities in [core behavior](docs/design/core/behavior.md) and their issues. Never invent fallback data.
- Follow the [naming guide](docs/architecture/naming.md). Preserve wake names, protocol values, bundle identities, the default port and WebSocket path unless asked to change them. Package every build as `OpenHoot.app`.

## Privacy and compatibility

Keep dictation, polish and the helper offline. Use local models and loopback communication. Only the desktop downloads models. On first launch, start downloading missing recommendations for the system language while the user chooses a dictation language. Switch downloads only when **Next** confirms a different language. Keep the interface language independent. Users can cancel, resume or choose another model. [Optional usage sharing](docs/guides/posthog.md) through the production site is the sole statistics connection. Preselect sharing on the last step of first-time setup in preview and stable builds. Apply the choice only when setup finishes or the user defers subscription setup. Preserve existing choices and keep sharing unavailable in development builds. Keep the random installation ID across changes to this setting. Turning sharing off stops reports and cancels pending requests. Never send content, logs or activity from a period when sharing was off. For spoken tasks, use local pipes to the selected installed agent, which manages its own login and provider connection. Keep Mac control scoped to that task. Opening history must never start saved work.

Keep [app updates](docs/guides/release-signing.md#distribution-feed) in the desktop app. Only enable them for Developer ID releases with a configured feed and public key. Verify signed downloads and keep channels and architectures separate. Keep Sparkle system profiling off. Dev builds and PR artifacts must never check for updates.

Treat `~/.openhoot`, previous installations and their records as personal data. Never reset, migrate or delete them without explicit instructions. Leave `~/.island-demo`, old apps, maps, caches, preferences, tasks and published releases intact. Never commit credentials, `.env`, real meetings, task workspaces, repository maps, logs or build output.

## Validation

- From the repository root, follow the [build guide](BUILD.md) and [focused checks](CONTRIBUTING.md#run-focused-checks). Check the change before committing. Avoid repeating full CI locally. Run `pnpm lint` for affected languages with the [pinned tools](CONTRIBUTING.md#lint-and-formatting). Format only changed files. Never add formatter runtime dependencies. Keep shell entry points compatible with macOS Bash 3.2.
- Use `bash scripts/lib/swift.sh` for Swift Package Manager and `bash scripts/build.sh` for a local app. Keep native output under `output/` and update `Package.resolved` when dependencies change. Run `bash scripts/lib/swift.sh test --filter SuiteName`. The core and desktop package checks run the full native suite.
- Keep automated UI tests offscreen. Verify visible windows manually. Report microphone, inference, UI and Gatekeeper checks separately. CI and Release skip [local-only tests](tests/local-only-tests.txt) and reject other Swift tests over one second. List tests that must wait. Never change production behavior to speed up a test.
- For the website, run `pnpm --filter @openhoot/website check`, then `pnpm build:website`, then `node --test tests/website/*.test.mjs`. The tests start the built site.
- Use no paid requests in offline checks. Report actual results and distinguish queued work from completed checks.

## Review and release

Explain what changed and why in each commit. Include `Agent: Codex`, `Agent: Claude` or the human author. Keep PR descriptions current and address review findings. Link each PR to its related issue when applicable. A merge alone does not complete acceptance.

Let [Checks](.github/workflows/checks.yml) run automatically. Once merging is authorized, the PR is approved and automatic Checks pass, run `bash scripts/ci/pre-merge.sh <pr-number>` once for the final revision. Use the PR branch for same-repository changes. Verify forks from clean, current `main`. Native fork PRs run all fast tests and arm64 package checks without secrets. If a fork changes verification inputs, a maintainer must review the changes before preparing a trusted branch here for [full verification](docs/guides/ci.md#final-verification). Wait for any requested checks to pass.

Merge only with authorization. Merging app changes publishes a preview and authorizes daily promotion to stable. Publishing, Developer ID signing and notarization require [release authorization](docs/guides/release.md). Local ad hoc builds are for development. Ask before adding paid services, running paid evaluations, changing legal terms, sending messages in the owner’s name or irreversibly deleting data.
