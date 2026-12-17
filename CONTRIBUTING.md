# Contributing to OpenHoot

You can help by reproducing a bug, improving a guide, testing a Mac setup or sending a code change. Start with [Build OpenHoot from source](BUILD.md), [known limitations](README.md#known-limitations) and [manual Mac checks](docs/guides/validation.md#manual-checks).

## Report a problem or suggest a feature

Search [open issues](https://github.com/etoilee-ai/openhoot/issues) first. Add a reproducible example to an existing report, or [open an issue](https://github.com/etoilee-ai/openhoot/issues/new/choose).

- For Mac problems, include the OpenHoot version and channel, macOS version, chip, receiving app and relevant permissions. For dictation, include the language and model.
- For website problems, include the page, browser and version.
- List the steps, expected and actual results, and how often the problem occurs. For a feature, explain the task you want to finish and where you get stuck.

Use invented text. For example, “In a new TextEdit document, I dictated ‘Meet at three.’ History showed the sentence, but the document stayed empty.” Remove private details from screenshots and errors. Never share real recordings, task folders, raw logs or credentials. [Report vulnerabilities privately](SECURITY.md).

## Make a change

1. Check [open pull requests](https://github.com/etoilee-ai/openhoot/pulls) for related work. A pull request (PR) proposes changes from a branch for review.
2. If you do not have write access, fork the repository and clone your fork. Start a branch from the latest `main`, for example `git switch -c fix/dictation-paste`.
3. Find the relevant [package and guide](docs/README.md). Keep the change focused. Include a regression test for a bug when practical.
4. Run the checks below that apply to your change. Review the diff, including new files, for private data and unrelated formatting.
5. Open a PR against `main` using the [template](.github/pull_request_template.md). Link any related issue, describe the user-visible effect, and list what you ran, the results and anything left to verify.

Keep your fork branch up to date with `main`. For a Mac change, automatic Checks run all fast Swift tests and verify the Apple silicon package. A maintainer [verifies the results](docs/guides/ci.md#final-verification) before merging. Changes to workflows, build scripts or verification settings need a maintainer's review and full checks on a trusted branch in this repository. Contributors need no signing credentials or release permissions.

### Project conventions

- Write documentation in English. Use the exact English labels from the app and English UI screenshots with sample data. Check relative links and section anchors after renaming a heading.
- Keep fixtures and test doubles under `tests/`. Use synthetic audio and temporary directories. Core tests can use [TestStream](tests/OpenHootCoreTests/TestStream.swift) for transcription and [CoreEventLog](tests/OpenHootCoreTests/CoreEventLog.swift) for emitted events.
- If you change an app-to-helper message, update both processes, the [protocol](docs/contracts/app-helper.md) and compatibility tests together. Keep the dependency lockfiles in sync when you change dependencies.
- Keep personal configuration, keys, recordings, repository maps, task workspaces, logs and build outputs out of Git. Offline checks must not use paid services.

## Run focused checks

Run commands from the repository root. Use the [Swift wrapper](scripts/lib/swift.sh) to prepare native dependencies and keep build products in `output/`. Run `bash tests/voice/check.sh` for the [headless voice checks](tests/voice/README.md).

| Change | Local checks |
| --- | --- |
| Documentation | Preview the rendered Markdown. Check links, images, UI labels and any changed commands. Run `git diff --check`. |
| Swift | Run `bash scripts/check.sh architecture`, then `bash scripts/lib/swift.sh test --filter OnboardingTests`. Replace the example suite with the relevant one. |
| App and helper protocol | Build with `bash scripts/lib/swift.sh build --product OpenHootCore`, then run `bash scripts/check.sh transport "$(bash scripts/lib/swift.sh build --show-bin-path)/OpenHootCore"`. |
| Mac packaging | Run `OPENHOOT_SIGN_IDENTITY=- pnpm build:desktop`, then `pnpm check:package`. |
| Release scripts | Install `jq`. Run `bash scripts/check.sh contracts` for release planning and publishing logic or `bash scripts/check.sh release` for offline signing and update tests. |
| Website | Run `pnpm --filter @openhoot/website check`, `pnpm build:website`, then `node --test tests/website/*.test.mjs`. The tests start the built site. |

Continuous integration (CI) [selects checks by changed file](docs/guides/ci.md#pull-request-checks) on each PR. Mac checks run affected fast Swift suites and skip [local-only tests](tests/local-only-tests.txt). Run relevant skipped tests locally. The desktop and core package `check` commands run the full native suite, so use a filter during development. Maintainers handle [final verification](docs/guides/ci.md#final-verification) before merging.

Keep [automated Mac tests](docs/guides/validation.md#offline-app) offscreen. Run [physical input and local inference checks](docs/guides/validation.md#test-physical-input-and-local-inference) only when relevant. Report hardware, visible UI, local inference and signed installation checks separately.

## Lint and formatting

Run `pnpm lint` with the affected languages, for example `pnpm lint swift shell` or `pnpm lint web`. It checks files tracked by Git, so add new source files before running it. Format only files you changed.

| Scope | Tools |
| --- | --- |
| `web` | ESLint and Prettier, installed with the workspace |
| `swift` | `swift format` from Swift 6.2.3 in CI. To format one file, run `swift format format --in-place path/to/File.swift`. |
| `clang` | clang-format 19.1.7 for native bridge code |
| `shell` | ShellCheck 0.11.0 and Bash syntax checks. Keep scripts compatible with macOS Bash 3.2. |

To install the last two tools in an active Python virtual environment, run `python -m pip install clang-format==19.1.7 shellcheck-py==0.11.0.1`. Keep pinned third-party assets and ported patches unchanged when formatting.

## Commit and review

Explain what changed and why. End the commit message with an `Agent:` line naming the human author or the coding agent, such as `Agent: Codex` or `Agent: Claude`.

Keep the PR description current, address review feedback and wait for [checks](.github/workflows/checks.yml) to pass. Use `Closes #123` only when the change completes the issue. Call out any acceptance work still open. Maintainers handle merging and releases. See [AGENTS.md](AGENTS.md) for the full repository rules.
