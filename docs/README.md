# OpenHoot documentation

Start with [your first sentence](../README.md#dictate-your-first-sentence) or check the [known limitations](../README.md#known-limitations). OpenHoot stays available from the Dock and global shortcuts. Closing the main window leaves dictation available in other apps.

## Use OpenHoot

| Goal | Guide |
| --- | --- |
| Install a package or build a particular revision | [Installation and updates](guides/release-install.md) · [Build from source](../BUILD.md) |
| Set up a new Mac | [First launch](guides/usage.md#first-launch) · [Permissions](guides/usage.md#permissions) · [Speech models](guides/usage.md#speech-models) |
| Dictate in another app | [Shortcuts](guides/usage.md#shortcuts) · [System audio](guides/usage.md#microphone-and-system-audio) · [Polish](guides/usage.md#polish) |
| Give continuous voice commands | [Experiment → Skydive Beta](guides/usage.md#skydive-beta) · [Architecture](architecture/system.md#skydive-beta) · [Validation](guides/validation.md#check-skydive-beta) |
| Give a spoken task to Codex or Claude Code | [Voice Assistant and Computer Use](guides/usage.md#voice-assistant) |
| Check what OpenHoot keeps | [Local data](guides/usage.md#local-data) · [Request logging](guides/usage.md#request-logging) |
| Get help | [Troubleshooting](guides/usage.md#troubleshooting) · [Contributing](../CONTRIBUTING.md) · [Security reports](../SECURITY.md) |

## Develop OpenHoot

| Area | Reference |
| --- | --- |
| Workspace | [Architecture and packages](architecture/system.md) · [Naming and compatibility](architecture/naming.md) · [Repository instructions](../AGENTS.md) |
| Mac app | [First launch](design/desktop/onboarding.md) · [Permissions and text insertion](design/desktop/accessibility.md) · [Desktop source](../packages/desktop/README.md) |
| Local helper | [Processing and saved work](design/core/behavior.md) · [App and helper protocol](contracts/app-helper.md) · [Computer Use](../packages/connectors/README.md) |
| Debugging | [Local diagnostics](design/desktop/diagnostics.md) · [Runtime logs](design/desktop/logging.md) · [Build metadata](contracts/build-source.md) |
| Public website | [Demo and downloads](design/homepage.md) · [Development and deployment](../packages/website/README.md) · [Usage statistics](guides/posthog.md) |
| Testing | [Focused checks](../CONTRIBUTING.md#run-focused-checks) · [Offline app tests](guides/validation.md#offline-app) · [Manual Mac checks](guides/validation.md#manual-checks) · [Continuous integration](guides/ci.md) |
| Distribution | [Release process](guides/release.md) · [Signing and packaging](guides/release-signing.md) · [Third-party notices](../THIRD_PARTY.md) |
