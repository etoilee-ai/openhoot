# OpenHoot for macOS

The desktop app captures audio, shows local settings and history and inserts dictation in the focused app. [Voice Assistant](../../docs/guides/usage.md#voice-assistant) streams model requests directly to OpenAI. Its desktop controller manages one live conversation and calls native Computer Use tools. [First launch](../../docs/design/desktop/onboarding.md) · [Dictation](../../docs/guides/usage.md) · [Build](../../BUILD.md)

| Source | Responsibility |
| --- | --- |
| [OpenHootApp](src/OpenHootApp/) | App lifecycle, menu bar, global shortcut and capture |
| [OpenHootDesktop](src/OpenHootDesktop/) | macOS permissions, model selection and downloads, devices, helper launch and insertion |
| [OpenHootViews](src/OpenHootViews/) and [OpenHootPresentation](src/OpenHootPresentation/) | Window layout, local history and view state |
| [OpenHootInterface](src/OpenHootInterface/) | Shared preferences and localized text |
| [OpenHootClient](src/OpenHootClient/) | [Loopback connection](../../docs/contracts/app-helper.md) and local record reads |
| [OpenHootPageRendering](src/OpenHootPageRendering/) | Display of saved HTML in an isolated web view |
| [app](app/) | Resources, entitlements and bundle metadata |

From the repository root, run `OPENHOOT_SIGN_IDENTITY=- pnpm build:desktop`, then `pnpm check:package`. The [packager](scripts/build.sh) includes `OpenHoot.app`, `OpenHootCore` and `OpenHootPolish`. OpenHoot downloads speech and polish weights separately or hard-links verified files from the Hugging Face cache. The package check runs against a relocated copy with its own data directory.

For development, [OpenHoot Dev](../../BUILD.md#daily-development) uses a separate app identifier and asks macOS for its own permissions. [Validation guide](../../docs/guides/validation.md)
