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

1. The [desktop controller](../../packages/desktop/src/OpenHootApp/Skydive.swift) owns the shortcut, microphone, permissions and status display. It streams audio to the [helper](../contracts/app-helper.md#skydive-beta). [Local recognition](../../packages/core/src/OpenHootLocalSpeech/LocalSpeechStream.swift) uses Qwen3-ASR-1.7B Q4_K_M independently of dictation. Microphone audio stays on the Mac.
2. [SkydiveSession](../../packages/core/src/OpenHootApplication/Skydive/SkydiveSession.swift) coordinates speech, foreground context, tool results and cancellation. The [Swift agent](../../packages/core/src/OpenHootApplication/Skydive/SkydiveResponsesAgent.swift) owns the tool loop and response history. Its [bridge](../../packages/core/src/OpenHootApplication/Skydive/SkydiveInferenceBridge.swift) requests inference through the desktop over the private app-helper connection.
3. The [desktop](../../packages/desktop/src/OpenHootDesktop/SkydiveSubscription/SkydiveInferenceTransport.swift) authenticates with the user's [ChatGPT plan](../../packages/desktop/src/OpenHootDesktop/SkydiveSubscription/ChatGPTPlan.swift) and opens reusable [Responses WebSockets](../../packages/desktop/src/OpenHootDesktop/SkydiveSubscription/SkydiveResponseLane.swift) as needed. The desktop [keeps credentials](../../packages/desktop/src/OpenHootDesktop/SkydiveSubscription/VoiceCredentials.swift) in an owner-only file under Application Support. It replaces the complete record atomically on refresh. The helper receives no credentials. Skydive defaults to GPT-6.1 Terra, Fast and None reasoning where available. Development builds can instead use the [OpenRouter adapter](../../packages/desktop/src/OpenHootDesktop/SkydiveSubscription/SkydiveOpenRouter.swift). It streams over HTTP and maps web search to `openrouter:web_search`. A local development key selects this provider by default.
4. [SkydiveDesktop](../../packages/desktop/src/OpenHootDesktop/SkydiveDesktop.swift) checks active command ownership. Its [MCP client](../../packages/desktop/src/OpenHootDesktop/SkydiveMCPClient.swift) runs [agent-desktop](../../scripts/lib/prepare-agent-desktop.cmake) over private pipes. Foreground input can take focus without confirmation. For continuous control, the desktop can resolve a frame ID locally and [stream a visual observation](../../packages/desktop/src/OpenHootDesktop/SkydiveSubscription/SkydiveResponsesSocket.swift) from the approved preview.
5. [Live chat](../../packages/desktop/src/OpenHootPresentation/SkydiveLiveChat.swift) fills the panel until listening ends. During a command, the island shows the task or current speech above the latest activity. Cancellation leaves a reason in chat. Stopping clears the live conversation and restores settings. In **Chat History**, [Analysis](../../packages/desktop/src/OpenHootViews/SkydiveAnalysisView.swift) shows model decisions, visual observations and desktop events. Zoom the timeline and select a step to inspect its timing and details. **Learned** lists observations made during that session. Opening a record cannot resume work or teach a new session.

### Responses and tool results

The [response policy](../../packages/core/src/OpenHootApplication/Skydive/SkydiveResponsePolicy.swift) builds instructions and tool definitions from the native catalog. The main connection offers desktop functions and Shell in the `desktop` namespace, plus `web_search` on supported accounts. The [local Shell](../../packages/desktop/src/OpenHootDesktop/SkydiveSubscription/SkydiveShell.swift) runs each command with the user's macOS permissions in a fresh temporary directory. Skydive inherits no CLI skills, MCP registrations or repository instructions.

The [session timeline](../../packages/core/src/OpenHootApplication/Skydive/SkydiveSignals.swift) groups work by responsibility. These four roles share one command and surface revision. They can overlap without competing for the pointer.

- **Ear** orders speech and corrections. A correction can suspend pending input and supersede an earlier instruction.
- **Eye** reads Accessibility (AX) controls, Chrome page elements (DOM), windows, search results and approved images. Only the tool-free visual observer receives image pixels.
- **Brain** owns the goal, chooses tools and judges outcomes. It receives structured text evidence, coordinates, frame references and short-term memory. It can request another observation or authorize a gesture.
- **Hand** is the only input writer. It carries out authorized gestures, app operations and Shell commands. Moving the pointer to reveal a tooltip requires Brain approval. A dispatch receipt records delivery. Brain uses later observations to decide what changed.

Once a task has a public milestone, a change from the previous visual observation can trigger a [background evidence check](../../packages/core/src/OpenHootApplication/Skydive/SkydiveReflection.swift) in Brain. This separate text request uses additional provider quota. It can supply a short question, answer and supporting evidence without seeing images, calling tools or holding up input. A newer observation supersedes a pending check. Corrections and surface changes invalidate it. Live Chat and **Analysis → Strategy** show public checks with their frame numbers when available.

The [capability catalog](../../packages/core/src/OpenHootContracts/SkydiveMCPCatalog.swift) limits the main agent to reviewed desktop tools available on this Mac. The same selection applies inside batches. The helper checks arguments before dispatch because a capture or clipboard request can also write a file. Only a smaller set of reads can start during generation.

With ChatGPT, when listening starts, the [stream](../../packages/core/src/OpenHootApplication/Skydive/SkydiveResponsesStream.swift) can warm the main connection with an empty `input` and `generate: false`. On that connection the agent sends `store: false` and reuses a previous response ID only on its original connection while the reported context is below 32,768 tokens. After a reset it can rebuild the request from recent dialogue and bounded text receipts. It never resends an uncertain action to reconstruct history.

[SkydiveHearing](../../packages/core/src/OpenHootApplication/Skydive/SkydiveHearing.swift) tracks recent surface, turn and input changes on the audio clock. Speaking can hold a proposed input before the first transcript appears. Speech recognition and read-only observations continue independently. When the final text arrives, the helper can distinguish a reminder spoken before a switch from an instruction spoken on a new surface. Only relative changes reach the model.

A finalized phrase and [foreground context](../../packages/core/src/OpenHootApplication/Skydive/SkydivePerception.swift) start a turn. With **Share window labels automatically** enabled, speech can trigger a local Accessibility read. If the final request matches a control on the same surface, the first decision can use its reference. A pending read never delays inference. Draft text stays local.

A finalized correction can reach an active response through `response.steer`. During tool execution the agent queues the new instruction with the next results and skips remaining calls from the old revision. A [short dialogue summary](../../packages/core/src/OpenHootApplication/Skydive/SkydiveDialogue.swift) restores speech, corrections and outcomes across app switches after a reset. Separately, the main agent can recall [findings and attempts](../../packages/core/src/OpenHootApplication/Skydive/SkydiveWorkingMemory.swift) for the current app or page on return or reconnection. It keeps those summaries only while listening and treats them as historical evidence. It must use current observations to choose targets.

The helper checks every function name and call ID in the completed response before running calls in order. Each `function_call_output` carries the corresponding `call_id` and text. The main agent receives frame references and visual facts. Only a tool-free observation request can include an approved image. A turn can finish with a progress checkpoint while the spoken task remains active. The helper can continue in the same conversation to resolve an outstanding requirement, verify the result or reconsider a stalled approach. After an unverified operation on an observed control, the helper can attach a fresh control tree to the same receipt. A rejected input can also carry replacement references. Both use a short read bound to the original window. The next model decision uses that evidence without an extra round to request it. A checkpoint can inspect a remaining gap if there was no inline check. New speech takes priority. [Progress tracking](../../packages/core/src/OpenHootApplication/Skydive/SkydiveProgress.swift) survives checkpoints and prevents replay of uncertain input. There is no fixed turn or action count.

The model can send a [conditional plan](../../packages/core/src/OpenHootApplication/Skydive/SkydivePlan.swift) for dependent actions in one foreground window. Swift checks conditions, picks a branch and verifies results locally. It skips waiting for a control already present, while still renewing its reference. The desktop counts matching controls before shortening the view sent to the helper. After an input, [SkydiveWorldState](../../packages/desktop/src/OpenHootDesktop/SkydiveWorldState.swift) can listen for Accessibility notifications and check nearby controls until a target is ready. It also checks for changes when notifications are missing. A fresh agent-desktop snapshot supplies the next reference. The desktop checks the window and current focus again before input.

For a continuing task the main agent can delegate a bounded set of gestures to [visual control](../../packages/core/src/OpenHootApplication/Skydive/SkydiveVisualControl.swift). The observer describes the approved frame or compares two frames. A separate text-only decision uses those facts, the goal, control limits and recent inputs. Neither request has tools. Swift checks each proposed gesture against the delegated scope. Frame IDs and ages let the decision account for observation latency. A new sample during a timed key hold can inform one following movement. Swift checks the release view before admitting it.

### Screen context and observation

The [desktop observer](../../packages/desktop/src/OpenHootDesktop/SkydiveLiveObserver.swift) samples focus before reading controls. During speech or a command it can prepare the latest frame locally, discard intermediate frames and [compare regions](../../packages/desktop/src/OpenHootDesktop/SkydiveFrameChange.swift). It never streams video to the provider. A change of foreground app invalidates the previous surface.

All five **Screenshots & vision** settings default on and respect saved choices. Shared images normally contain a [verified crop](../../packages/desktop/src/OpenHootDesktop/SkydiveWorkspaceImage.swift) of the front document. **Share the active native app window** also requires screenshots, live window context and preview sharing. During a command a signed native app without a focused control or with a verified custom-drawn view can share the foreground window. The desktop masks overlapping areas and excludes browsers and sensitive inputs.

For a specific question about an image, the main agent can call [desktop_vision](../../packages/core/src/OpenHootApplication/Skydive/SkydiveVision.swift). The same tool-free observer handles these questions, automatically selected result checks and continuous control. A matching question for unchanged pixels and the same comparison frame can reuse a recent answer. Omitting a reference requests a current authorized screenshot. A frame number or frame ID selects an earlier image from the same surface. The in-memory cache allows up to eight images within 12 MiB. References expire after 60 seconds or a surface change. A historical answer cannot authorize a new click. History stores labels and timing without the image bytes.

When sharing is off or no authorized image is available, the screenshot tool reports the limitation. Eye can still read AX or DOM controls and their positions. Turning off **Share window labels automatically** leaves explicit control reads available.

### Session learning

Each listening session starts with empty guides and action history. Stopping clears working knowledge. Legacy learning files stay untouched. When chat saving is enabled, descriptive summaries remain available for inspection in that chat.

While listening, the [desktop](../../packages/desktop/src/OpenHootDesktop/SkydiveSurfaceInventory.swift) reads static controls and menu shortcuts through Accessibility. Its [identity check](../../packages/desktop/src/OpenHootDesktop/SkydiveSurfaceIdentity.swift) separates signed apps, browser controls and web content. A native scope combines the publisher and bundle ID. Window type identifies the page and the app build identifies its revision. A rechecked native window without a focused element can supply app-wide shortcuts on the `menu` page or visual hints on the `visual` page. Neither page can run a skill.

A web scope uses the origin, including the port. Page hashes use normalized routes without query strings. A confirmed HTTPS origin, a nonprivate window and a verified browser profile allow practice within that profile. If the native document and focused web area agree on a public HTTPS origin but the profile or browsing mode is unknown, a shared `public.` page can hold static capabilities only. Unverified origins can provide temporary hints for that window. Detected private windows, secure fields and conflicting origins are excluded.

With **Allow screenshots** and **Live window context** on, [visual discovery](../../packages/desktop/src/OpenHootDesktop/SkydiveVisualInventory.swift) reads the top strip of the native window or verified web area locally, up to 72 points or a quarter of its height, whichever is smaller. It masks known fields and controls before local label recognition. This inventory supplies hints only. It cannot answer a visual question or replace a missing screenshot. Only unique command labels from a fixed vocabulary or known menu shortcuts qualify. The guide can retain an 8×8 grid cell and a 64-bit fingerprint of the label’s appearance. Model hints can include the current cell after a live match. The fingerprint stays local. Preview sharing is a separate choice.

The [desktop session](../../packages/desktop/src/OpenHootPresentation/SkydiveSessionLearning.swift) holds up to 32 app and website scopes in memory. Each scope keeps up to 128 records within 480 KiB, favoring practiced and verified skills. Guides can contain app and site names, static labels, roles, regions, shortcuts, step descriptions and outcome counts. They exclude raw URLs, field values, transcripts, images and exact pointer positions.

The [helper](../../packages/core/src/OpenHootApplication/Skydive/SkydiveGuidebook.swift) merges new observations with the current guide. Partial reads cannot erase unseen controls. It can attach up to five relevant hints to a command. On reconnect the main agent can include up to four findings and four previous attempts for the current app or page. Only a verified goal can teach an executable [skill](../../packages/core/src/OpenHootApplication/Skydive/SkydiveSkill.swift). The [execution rules](../design/core/behavior.md#execution-limits) restrict when Swift may use one locally.

The helper can learn [page-specific wait estimates](../../packages/core/src/OpenHootApplication/Skydive/SkydiveLearning.swift) within the session. Public and transient pages cannot teach wait times. After two verified commands with the same transition, the helper can adjust the usual 750 ms wait limit to 100–1,500 ms. Explicit `until` steps keep their two-second limit. A ready control can proceed immediately. A complete snapshot that fails the check invalidates the estimate. See [behavior and limits](../design/core/behavior.md#skydive-beta).

## Boundaries

- Keep window state and rendering in desktop. macOS services handle device access, preferences and text insertion.
- Keep domain decisions in `OpenHootDomain`, interfaces in `OpenHootPorts` and workflow coordination in `OpenHootApplication`. Concrete adapters are chosen in `OpenHootComposition`. `OpenHootPersistence` stores records in local files, including SQLite.
- Treat saved work as history. Loading a workspace or restoring preferences must never start an agent task. Keep Computer Use out of dictation and intent detection.
- Only the desktop [model downloader](../../packages/desktop/src/OpenHootDesktop/ModelDownload.swift) requests missing files from the OpenHoot model bucket on Hugging Face. It handles automatic setup, interrupted setup downloads and manual model choices. The original repository names identify local cache entries. Model verification, capture and local speech inference work offline. Skydive's desktop adapter connects to ChatGPT or, in development, OpenRouter for command processing.
- Only the desktop app checks for [signed updates](../guides/release-signing.md#distribution-feed). Sparkle reads the feed for the installed channel and CPU architecture. The helper and polish executable have no updater dependency.
- The app can send [limited usage events](../guides/posthog.md) while sharing is enabled. Only [UsageSharing](../../packages/desktop/src/OpenHootDesktop/UsageSharing.swift) owns the connection. Never send logs, request text or task identifiers. The helper has no statistics connection.
- Keep diagnostics local. The only app-to-helper destinations are loopback addresses. The helper owns its data directory while running and exits when its parent pipe closes.

[Architecture checks](../../scripts/checks/architecture.swift) verify target dependencies and selected source restrictions. [Naming](naming.md) · [Validation](../guides/validation.md)
