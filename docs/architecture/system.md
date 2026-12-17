# OpenHoot architecture

The macOS app bundles the `OpenHootCore` helper, `OpenHootPolish` for local inference and two native `agent-desktop` executables for Skydive. All run on the same Mac. The [public site](../../packages/website/README.md) and [distribution jobs](../guides/release.md) run independently.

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

## One Voice Assistant request

Double-tapping the shared shortcut discards the provisional dictation and switches the microphone to task capture. After local recognition, [OpenHootExecution](../../packages/core/src/OpenHootExecution/) asks the configured agent to interpret the request and runs the task with the selected executor. Each agent is a local command-line process using its own account. Its provider connection is outside the offline dictation path.

When the user resumes a session through a desktop app’s bundled CLI in Terminal, `OpenHootCoreService` calls [DesktopCLIResume](../../packages/core/src/OpenHootExecution/DesktopCLIResume.swift) directly. This entry point asks macOS to enforce the publisher’s signature on the CLI at launch and exits with the CLI’s status. It does not start the local server.

The desktop owns the Computer Use endpoint and macOS permissions. The private parent pipe supplies the endpoint to the helper. [OpenHootConnectorExecution](../../packages/connectors/src/OpenHootConnectorExecution/) gives each eligible task a temporary loopback relay and closes it when access ends.

## Skydive Beta

1. The [desktop controller](../../packages/desktop/src/OpenHootApp/Skydive.swift) owns the shortcut, microphone, permissions and status display. It streams audio to the [helper](../contracts/app-helper.md#skydive-beta). [Local recognition](../../packages/core/src/OpenHootLocalSpeech/LocalSpeechStream.swift) uses Qwen3-ASR-1.7B Q4_K_M independently of dictation. No microphone audio goes to Codex.
2. [SkydiveSession](../../packages/core/src/OpenHootApplication/Skydive/SkydiveSession.swift) coordinates speech, foreground context, tool results and cancellation. [Codex app-server](../../packages/core/src/OpenHootExecution/SkydiveCodexSession.swift) owns the tool loop, conversation history and compaction. The helper prepares one temporary execution thread using the selected Codex model, service tier and reasoning effort. GPT-6.1 Terra · Fast is the default model and tier. Low is the default. Medium, High and Extra high depend on account support.
3. [SkydiveDesktop](../../packages/desktop/src/OpenHootDesktop/SkydiveDesktop.swift) checks that each call still belongs to the active command. The [MCP client](../../packages/desktop/src/OpenHootDesktop/SkydiveMCPClient.swift) runs the [bundled agent-desktop server and macOS helper](../../scripts/lib/prepare-agent-desktop.cmake) over private pipes in foreground mode. Desktop input can take focus and change other apps without confirmation.
4. [Live chat](../../packages/desktop/src/OpenHootPresentation/SkydiveLiveChat.swift) fills the panel until listening ends. During a command, the island shows the task or current speech above the latest activity. Cancellation leaves a reason in chat. Stopping clears the live conversation and restores settings.

### Codex instructions and tool results

The helper warms the thread without sending speech. [Base instructions](../../packages/core/src/OpenHootExecution/IntentAgentConnection.swift) keep work in the chosen app. [Developer instructions](../../packages/core/src/OpenHootExecution/SkydiveCodexPolicy.swift) cover exploration, missing speech and verification. The helper registers [desktop schemas](../../packages/core/src/OpenHootExecution/SkydiveNativeTools.swift) as `dynamicTools`. For models with native tool search, the initial prompt keeps inspection, common input, app activation, window selection and batch tools. This set stays stable across foreground changes. Codex can load the remaining functions from the private `desktop_extras` namespace. The batch tool describes groups of commands with matching argument signatures once. The host checks both the namespace and tool name. Other models receive all schemas up front. Codex also has unrestricted Shell and live `web_search`. The desktop sees their status through `codexActivity`. Inherited MCP servers, skills, repository instructions, plugins and Codex computer use are disabled.

A finalized phrase and [foreground context](../../packages/core/src/OpenHootApplication/Skydive/SkydivePerception.swift) start a turn. The helper attaches the latest matching observation when it submits the request. With parallel observation enabled, the desktop warms the Accessibility worker once on a nonsecure foreground window while listening. It discards those controls. A speech draft can then start a separate local Accessibility snapshot. When the final request matches a nearby control on the same surface, the first decision can use those references immediately. Planning never waits for the read. With **Plan while I speak** enabled, an [isolated prediction](../../packages/core/src/OpenHootApplication/Skydive/SkydiveDraft.swift) can propose a first call from a draft that matches controls on the current surface. It receives only a compact subset of the desktop schemas. Only the final utterance can authorize execution through the ordinary host. The main thread receives the actual receipt and continues from there. A [read-only advisor](../../packages/core/src/OpenHootApplication/Skydive/SkydiveAnticipation.swift) can check dependencies during slow actions or suggest evidence to resolve a failure. It cannot run tools or change the main goal. As soon as the server identifies the turn, `turn/steer` can deliver a finalized correction with untrusted context, including speech that arrived during startup. Fresh interpretations also travel with tool results and at checkpoints. They never interrupt inference on their own. An explicitly rejected correction stays queued for the next turn and prevents the old turn from starting further desktop actions. The helper never replays speech whose delivery is uncertain. A [short dialogue summary](../../packages/core/src/OpenHootApplication/Skydive/SkydiveDialogue.swift) can restore context after a thread reset.

For each `item/tool/call`, the [connection](../../packages/core/src/OpenHootExecution/IntentAgentConnection.swift) passes the tool name, arguments and a fresh token to the Swift host. Desktop calls run in order. The native batch schema lists compatible command arguments, local conditions and the final read that can supply new controls in the same call. Each matching text or image receipt resumes the same turn. A turn can finish with a progress checkpoint while the spoken task remains active. The helper can continue in the same thread to resolve an outstanding requirement, verify the result or reconsider a stalled approach. After an unverified operation on an observed control, the helper can attach a fresh control tree to the same receipt. A rejected input can also carry replacement references. Both use a short read bound to the original window. The next model decision uses that evidence without an extra round to request it. A checkpoint can inspect a remaining gap if there was no inline check. New speech takes priority. [Progress tracking](../../packages/core/src/OpenHootApplication/Skydive/SkydiveProgress.swift) survives checkpoints and prevents replay of uncertain input. There is no fixed turn or action count.

Codex can send a [conditional plan](../../packages/core/src/OpenHootApplication/Skydive/SkydivePlan.swift) for dependent actions in one foreground window. Swift checks conditions, picks a branch and verifies results locally. After an input, [SkydiveWorldState](../../packages/desktop/src/OpenHootDesktop/SkydiveWorldState.swift) can listen for Accessibility notifications and check nearby controls until a target is ready. It also checks for changes when notifications are missing. A fresh agent-desktop snapshot supplies the next reference. The desktop checks the window and current focus again before input.

With **Parallel observation** and **Plan while I speak** enabled, a read-only Codex thread can suggest follow-up steps while Swift runs a multi-step plan. Its outline contains operations and control types. A focus change within the same window can be part of the plan. The helper checks the first suggested step against the complete final snapshot and current focus. It passes a matching suggestion back to the main thread with that plan’s receipt and discards late suggestions. Execution never waits for this check.

### Screen context and observation

The [desktop observer](../../packages/desktop/src/OpenHootDesktop/SkydiveLiveObserver.swift) samples focus before reading nearby Accessibility labels and roles. During speech it can prepare an approved crop locally for a future read. Reuse requires the same live frame, document and focus within three seconds. Switching apps invalidates the previous surface. With capture enabled, the desktop can recognize text in explicit screenshots and [compare regions](../../packages/desktop/src/OpenHootDesktop/SkydiveFrameChange.swift) across frames. The three screenshot preferences default on and respect previous opt-outs. Authorized image results contain only a [verified crop](../../packages/desktop/src/OpenHootDesktop/SkydiveWorkspaceImage.swift) of the front document. Without a crop, Codex can use text and geometry.

**Parallel observation** is on by default. A [second read-only Codex thread](../../packages/core/src/OpenHootExecution/SkydiveObserverPolicy.swift) uses the same model and tier with Low effort when supported. It consumes extra quota. It can analyze Accessibility text, including the app name, window title, focus role and nearby labels with control roles. During speech, local label matching can give the selected model tentative role names to anticipate control dependencies in the pending read. With preview sharing enabled, a separate read-only thread can simultaneously compare the finalized instruction with the same authorized crop the main thread receives. Both reuse the main app-server process. Each observer has its own four-second interval and keeps only the latest pending input. Neither observer has tools or receives draft words, audio, live video or full-window images. The [coordinator](../../packages/core/src/OpenHootApplication/Skydive/SkydiveObservation.swift) discards stale assessments. Tool execution proceeds independently. At completion only, a matching review already in flight gets up to 120 ms to flag missing evidence or an observable discrepancy.

[Session experience](../../packages/core/src/OpenHootApplication/Skydive/SkydiveExperience.swift) ranks tools that revealed controls or preceded focus changes. These hints expire after five minutes.

With **Remember successful actions** enabled, the [helper](../../packages/core/src/OpenHootApplication/Skydive/SkydiveLearning.swift) also learns sequences of up to three observed actions from successful commands. It matches the app build, focused control type and nearby control types. A rejected action or a spoken correction lowers confidence. The [desktop](../../packages/desktop/src/OpenHootDesktop/SkydiveMemoryStore.swift) owns the optional file at `~/.openhoot/skydive/memory.json`, separate from chat history. It stores up to 48 sequences using salted app and build hashes, control types, tool names, observed effects, scores and day numbers. Codex can receive relevant action hints. A hint cannot authorize an action or identify a live control.

The same archive holds up to 32 estimates of how quickly a new control or state becomes available. After two verified commands with the same transition, the helper can adjust the usual 750 ms wait limit to 100–1,500 ms. Explicit `until` steps keep their two-second limit. A ready control can proceed immediately. A complete snapshot that fails the check invalidates the estimate. See [behavior and limits](../design/core/behavior.md#skydive-beta).

## Boundaries

- Keep window state and rendering in desktop. macOS services handle device access, preferences and text insertion.
- Keep domain decisions in `OpenHootDomain`, interfaces in `OpenHootPorts` and workflow coordination in `OpenHootApplication`. Concrete adapters are chosen in `OpenHootComposition`. `OpenHootPersistence` stores records in local files, including SQLite.
- Treat saved work as history. Loading a workspace or restoring preferences must never start an agent task. Keep Computer Use out of dictation and intent detection.
- Only the desktop [model downloader](../../packages/desktop/src/OpenHootDesktop/ModelDownload.swift) requests missing files from the OpenHoot model bucket on Hugging Face. It handles automatic setup, interrupted setup downloads and manual model choices. The original repository names identify local cache entries. Model verification, capture and inference work offline.
- Only the desktop app checks for [signed updates](../guides/release-signing.md#distribution-feed). Sparkle reads the feed for the installed channel and CPU architecture. The helper and polish executable have no updater dependency.
- The app can send [limited usage events](../guides/posthog.md) while sharing is enabled. Only [UsageSharing](../../packages/desktop/src/OpenHootDesktop/UsageSharing.swift) owns the connection. Never send logs, request text or task identifiers. The helper has no statistics connection.
- Keep diagnostics local. The only app-to-helper destinations are loopback addresses. The helper owns its data directory while running and exits when its parent pipe closes.

[Architecture checks](../../scripts/checks/architecture.swift) verify target dependencies and selected source restrictions. [Naming](naming.md) · [Validation](../guides/validation.md)
