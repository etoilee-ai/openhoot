# OpenHoot architecture

OpenHoot consists of a macOS application, its bundled `OpenHootCore` helper and a local `OpenHootPolish` executable. All three run on the same Mac. The [public site](../../packages/website/README.md) and [distribution jobs](../guides/release.md) run independently.

## Workspace layout

The [pnpm workspace](../../pnpm-workspace.yaml) coordinates all four packages. One root [Swift package](../../Package.swift) defines native targets and [Package.resolved](../../Package.resolved) pins their dependencies.

| Directory | Responsibility |
| --- | --- |
| [assets/brand](../../assets/brand/) | Shared SVG artwork for the Mac app, local diagnostics, website and README, plus the Mac icons for each channel |
| [packages/desktop](../../packages/desktop/README.md) | Mac windows, system integration, helper client, [bundle assets](../../packages/desktop/app/) and packaging |
| [packages/core](../../packages/core/README.md) | Local speech and polish, capture, storage, agent execution, protocol and helper entry point |
| [packages/connectors](../../packages/connectors/README.md) | Mac control and temporary access for a single task |
| [packages/website](../../packages/website/README.md) | Next.js pages, statistics collector and Mac downloads |
| [scripts](../../scripts/) | Build, validation and distribution tools |
| [tests](../../tests/) | Unit suites, offline fixtures and package checks |

Run [scripts/lib/swift.sh](../../scripts/lib/swift.sh) from the repository root. Keep native products under `output/` and website builds under `packages/website/.next/`. [Build instructions](../../BUILD.md)

### Brand artwork

The [transparent owl](../../assets/brand/svg/mark.svg) and [dark tile](../../assets/brand/svg/icon.svg) share a single path. Keep its geometry identical in both files. The eyes and beak are transparent cutouts. The Mac sidebar uses the dark owl, while the website and diagnostics display it in white. The website builds [static routes](../../packages/website/app/brand/) from these SVG files. The Mac build copies both into the app so it can run away from the checkout.

For the [Mac icons](../../assets/brand/), export the 1024 × 1024 tile with square corners on opaque `#0c0b10`. Apply the macOS mask in Icon Composer and preserve the standard Mac icon margins. Keep the red Preview badge on the [preview and development icon](../../assets/brand/AppIcon-Preview.icns) only. The [package check](../../tests/OpenHootPackageSmoke/main.swift) compares the bundled artwork with the shared files.

## One dictation

1. [AppController](../../packages/desktop/src/OpenHootApp/AppController.swift) connects the selected microphone, shortcut, settings and presentation state. [OpenHootInput](../../packages/desktop/src/OpenHootApp/OpenHootInput.swift) starts dictation and decides how to deliver the result.
2. [CoreProcess](../../packages/desktop/src/OpenHootDesktop/CoreProcess.swift) starts the bundled helper. [CoreClient](../../packages/desktop/src/OpenHootClient/CoreClient.swift) opens a WebSocket, a two-way connection restricted to this Mac. [Local protocol](../contracts/app-helper.md)
3. [CoreAssembly](../../packages/core/src/OpenHootComposition/CoreAssembly.swift) connects the capture workflow to local speech, file storage and diagnostic logs. [ModelInstaller](../../packages/core/src/OpenHootModelLibrary/ModelInstaller.swift) verifies model files before they become available.
4. The helper returns recognized text. If configured, a compatible polish model runs locally. The app inserts text at the cursor or makes it available to paste. [Data and retention](../guides/usage.md#local-data)

<a name="one-spoken-task"></a>
<a name="one-voice-task"></a>

## One Voice Assistant session

Double-tapping the shared shortcut discards provisional dictation and starts listening in the existing task capsule. Results and confirmations use the existing island and task card. [VoiceControls](../../packages/desktop/src/OpenHootApp/VoiceControls.swift) owns the microphone and verified window samples. [VoiceSession](../../packages/core/src/OpenHootApplication/Tasks/VoiceSession.swift) serializes revisable speech, confirmed input and corrections for a single task and conversation. [SpeechProjection](../../packages/core/src/OpenHootApplication/Capture/SpeechProjection.swift) compares overlapping local hypotheses on the audio clock. One replaceable draft can wait behind an in-flight update. Only a confirmed instruction enters task history. The selected ChatGPT model decides how to respond and order work. The application holds unrelated task wake-ups until the session ends and its executor exits.

[DesktopVoiceChannel](../../packages/core/src/OpenHootApplication/Tasks/DesktopVoiceChannel.swift) delivers each revision to the owner. The [desktop voice controller](../../packages/desktop/src/OpenHootDesktop/Voice/VoiceHarness.swift) streams the Responses API, keeps a bounded history and invokes only the native Computer Use manifest. The checklist cannot dispatch workers. Authentication stays in the Mac app. [OpenHootExecution](../../packages/core/src/OpenHootExecution/) handles older agent tasks separately. [Voice session lifecycle](../design/core/voice-tasks.md)

When the user resumes an older agent task through a desktop app’s bundled CLI in Terminal, `OpenHootCoreService` calls [DesktopCLIResume](../../packages/core/src/OpenHootExecution/DesktopCLIResume.swift) directly. This entry point asks macOS to enforce the publisher’s signature on the CLI at launch and exits with the CLI’s status. It does not start the local server.

The desktop owns the Computer Use endpoint and macOS permissions. Live voice calls run in process. For compatible older tasks the private parent pipe supplies the endpoint to the helper. [OpenHootConnectorExecution](../../packages/connectors/src/OpenHootConnectorExecution/) gives each eligible task a temporary loopback relay and closes it when access ends.

## Computer Use interruption

An explicit local start binds the [voice controller](../../packages/desktop/src/OpenHootDesktop/Voice/VoiceHarness.swift) to the current Computer Use connection. The controller uses the native tool policy for ordinary input and reviewed actions. A changed connection invalidates access. A current draft can request a foreground element scroll only after prior device use. Draft and committed input have different interruption tickets. A visible confirmation suspends its mutation while the same microphone receives the reply. Other speech interrupts pending writes. The [local relay](../../packages/connectors/src/OpenHootConnectorExecution/MCPHeaderRelay.swift) remains available to earlier agent tasks.

The desktop serializes writes across task relays. It checks physical input, the current voice request, task access and the target before writing. A takeover invalidates unfinished steps. A fallback click checks the element under the intended point. A reviewed coordinate gesture also checks the front window and its picture against a recent full view. Completed writes remain in effect.

## Boundaries

- Keep window state and rendering in desktop. macOS services handle device access, preferences and text insertion.
- Keep domain decisions in `OpenHootDomain`, interfaces in `OpenHootPorts` and workflow coordination in `OpenHootApplication`. Concrete adapters are chosen in `OpenHootComposition`. `OpenHootPersistence` stores records in local files, including SQLite.
- Treat saved work as history. Loading a workspace or restoring preferences must never start an agent task. Keep Computer Use out of dictation and intent detection.
- Only the desktop [model downloader](../../packages/desktop/src/OpenHootDesktop/ModelDownload.swift) requests missing files from the OpenHoot model bucket on Hugging Face. It handles automatic setup, interrupted setup downloads and manual model choices. The original repository names identify local cache entries. Model verification, capture and inference work offline.
- Only the desktop app checks for [signed updates](../guides/release-signing.md#distribution-feed). Sparkle reads the feed for the installed channel and CPU architecture. The helper and polish executable have no updater dependency.
- The app can send [limited usage events](../guides/posthog.md) while sharing is enabled. Only [UsageSharing](../../packages/desktop/src/OpenHootDesktop/UsageSharing.swift) owns the connection. Never send logs, request text or task identifiers. The helper has no statistics connection.
- Keep diagnostics local. The only app-to-helper destinations are loopback addresses. The helper owns its data directory while running and exits when its parent pipe closes.

[Architecture checks](../../scripts/checks/architecture.swift) verify target dependencies and selected source restrictions. [Naming](naming.md) · [Validation](../guides/validation.md)
