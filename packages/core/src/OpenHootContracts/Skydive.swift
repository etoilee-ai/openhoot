import Foundation

/// One model turn can end while its spoken task is still running.
package enum SkydivePlanResult: Equatable, Sendable {
    case answer(String)
    case inProgress(String)
}

/// The planner finished a valid turn but could not reach the requested state.
package struct SkydivePlannerBlocked: Error {
    package let message: String
    package init(_ message: String) { self.message = message }
}

/// One immutable choice for preparation, listening and every turn in that session.
package struct SkydiveCodexSelection: Equatable, Sendable {
    package static let defaultModel = "gpt-6.1-terra"
    package let model: String
    package let effort: SkydiveReasoningEffort
    package let fast: Bool

    package init(model: String? = nil, effort: SkydiveReasoningEffort = .none, fast: Bool? = nil) {
        self.model = model ?? Self.defaultModel
        self.effort = effort
        self.fast = fast ?? true
    }

    package var title: String { model == Self.defaultModel ? "GPT-6.1 Terra" : model }
}

/// The main thread keeps the selected level. Auxiliary threads prefer None, then Low.
package enum SkydiveReasoningEffort: String, Codable, CaseIterable, Sendable {
    case none, low, medium, high, xhigh

    package static func available(for model: IntentModelOption) -> [Self] {
        guard let efforts = model.efforts else { return [] }
        // Preserve the Terra None option for cached catalogs that list Low as the minimum.
        let terra = model.id == SkydiveCodexSelection.defaultModel && efforts.contains("low")
        return allCases.filter { efforts.contains($0.rawValue) || ($0 == .none && terra) }
    }
}

/// The WebSocket is authenticated by the parent's private token. These messages are unicast.
/// An epoch change revokes every outstanding operation while leaving the microphone session alive.
/// Built-in feedback has an English fallback on the wire. The app localizes it at presentation time.
package enum SkydiveNotice: String, Sendable {
    case incompleteScreenshot = "Incomplete screenshot."
    case unconfirmedFollowUp = "Couldn’t confirm the follow-up. Stopped."
    case repeatRequest = "Please repeat the full request."
    case stopped = "Stopped. Still listening."
    case following = "Following along in this window. Say “stop” to finish."
    case usageLimit = "ChatGPT plan usage limit reached. Check usage or wait for the limit to reset."
    case codexSignIn = "Sign in to ChatGPT in Skydive settings."
    case modelUnavailable = "The selected model or reasoning effort is unavailable."
    case invalidResponse = "Couldn’t validate the model response or tool call."
    case requestRejected = "The provider rejected this request. Check model and tool support."
    case codexUnavailable = "ChatGPT is unavailable. Check your connection."
    case routerCredits = "OpenRouter declined the request. Check account credits and key spending limits."
    case routerRateLimit = "OpenRouter is rate limiting requests. Try again shortly."
    case routerKey = "Check the OpenRouter key and its permissions in Skydive settings."
    case routerUnavailable = "OpenRouter is unavailable. Check your connection or try again later."
    case failed = "Couldn’t finish the command."
    case checkingCorrection = "Checking the latest instruction"
    case checkingResult = "Checking the result against the request"
    case checkingAction = "Checking what actually ran"
    case unconfirmedText = "Couldn’t verify the text in the original field. Stopped to avoid typing it twice."
    case noEvidence = "No new evidence confirmed the requested result."
    case unconfirmedInput = "Couldn't verify the last input. Stopped without repeating it."
    case unconfirmedRequirements = "Couldn't verify the latest requirements."
    case newApproach = "Trying a different approach"
    case screenshotsOff = "Screenshots are off."
}

package enum SkydiveRequest: Codable, Sendable {
    case inferenceReply(UUID, epoch: UInt64, ticket: UUID, part: SkydiveWireReply)
    case prepare(
        UUID, catalog: Data? = nil, screenshots: Bool = false, codexVision: Bool = false,
        effort: SkydiveReasoningEffort = .none, model: String? = nil, fast: Bool? = nil)
    case release
    case start(
        UUID, catalog: Data? = nil, screenshots: Bool = false, codexVision: Bool = false,
        windowLabels: Bool = false, effort: SkydiveReasoningEffort = .none, model: String? = nil, fast: Bool? = nil,
        memory: Data? = nil, directVision: Bool? = nil)
    case visualReply(UUID, epoch: UInt64, command: UUID, ticket: UUID, part: SkydiveVisualPart)
    case vision(UUID, screenshots: Bool)
    /// Transient front-window observations. A nil value invalidates the previous surface.
    case context(UUID, epoch: UInt64, value: SkydiveScreenContext?)
    /// One changed workspace sample relative to an already shared view. No input reference.
    case scene(UUID, epoch: UInt64, command: UUID, after: String, capturedUptimeMS: Int, context: UUID, png: Data)
    case guides(UUID, epoch: UInt64, ticket: UUID, records: [SkydiveGuideRecord]?)
    /// A read-only snapshot reserved for a possible next command. Never a tool completion.
    case preparedControls(UUID, epoch: UInt64, command: UUID, text: String)
    case audio(UUID, epoch: UInt64, pcm: Data)
    /// Replace a stalled recognizer without cancelling or replaying a desktop turn.
    case restartSpeech(UUID, epoch: UInt64)
    case cancel(UUID, epoch: UInt64)
    case stop(UUID)
    /// Read-only evidence during a timed input. Does not finish or authorize a call.
    case motionSample(UUID, command: UUID, call: UUID, remainingMS: Int, preview: SkydiveActionPreview)
    case reply(
        UUID, command: UUID, call: UUID, result: SkydiveOutcome, preview: SkydiveActionPreview? = nil,
        control: SkydiveAffordance? = nil, recovery: SkydiveTargetRecovery? = nil)
    /// Keep the existing 1 MiB transport limit. Only a pending screenshot call can receive chunks.
    case screenshotPart(
        UUID, command: UUID, call: UUID, offset: Int, total: Int, bytes: Data, evidence: String? = nil,
        workspace: Bool? = nil)

    package static let maximumControlBriefBytes = 32 * 1024
    package static let maximumWorkspaceBytes = 1024 * 1024
    package static let maximumScreenshotBytes = 16 * 1024 * 1024
    package static let screenshotChunkBytes = 320 * 1024
}

package enum SkydiveCodexIssue: String, Error, Sendable, Codable {
    case installation, signIn, model, isolation, connection, usageLimit
    case routerCredits, routerRateLimit, routerKey, invalidResponse, rejected

    /// Preserve the stage that failed without revealing raw provider messages.
    package var turnFailure: SkydiveNotice {
        switch self {
        case .installation, .signIn: .codexSignIn
        case .model: .modelUnavailable
        case .isolation, .invalidResponse: .invalidResponse
        case .rejected: .requestRejected
        default: failureNotice ?? .codexUnavailable
        }
    }

    /// A different action or another call on the same account cannot fix these failures.
    package var failureNotice: SkydiveNotice? {
        switch self {
        case .usageLimit: .usageLimit
        case .routerCredits: .routerCredits
        case .routerRateLimit: .routerRateLimit
        case .routerKey: .routerKey
        default: nil
        }
    }
}

/// Only bounded argument previews and typed receipts cross into Live Chat.
/// Never forward command output, search results or provider messages.
package struct SkydiveCodexActivity: Codable, Sendable, Equatable {
    package enum Tool: String, Codable, Sendable {
        case shell = "Shell"
        case search = "web_search"
    }
    package enum State: String, Codable, Sendable { case started, returned, failed }
    package enum Receipt: Codable, Sendable, Equatable {
        package enum Termination: Codable, Sendable, Equatable {
            case exit(Int)
            case signal(Int)
            case timeout
        }
        case shell(termination: Termination, outputBytes: Int, truncated: Bool)
        case search(sources: Int?)

        /// SkydiveShell prefixes the bounded command output with its own status
        /// line. A command printing another such line must not change its receipt.
        package init?(shellResult text: String) {
            guard let newline = text.firstIndex(of: "\n") else { return nil }
            let header = text[..<newline]
            let suffix = " (output truncated)"
            let truncated = header.hasSuffix(suffix)
            let status = truncated ? header.dropLast(suffix.count) : header
            let termination: Termination
            if status == "Timed out. Process group stopped." {
                termination = .timeout
            } else if let match = status.wholeMatch(of: #/(Exit code |Signal )([0-9]{1,3})/#),
                let code = Int(match.2)
            {
                termination = match.1 == "Exit code " ? .exit(code) : .signal(code)
            } else {
                return nil
            }
            self = .shell(
                termination: termination, outputBytes: text[newline...].utf8.count - 1, truncated: truncated)
        }
    }
    package let id: UUID
    package let tool: Tool
    package let state: State
    package let arguments: String?
    package let receipt: Receipt?

    package init(id: UUID, tool: Tool, state: State, arguments: String? = nil, receipt: Receipt? = nil) {
        self.id = id
        self.tool = tool
        self.state = state
        self.arguments = arguments
        self.receipt = receipt
    }
}

/// Choose history after acquiring the actual planning thread. A warm process
/// may have exited while the next utterance was being transcribed.
package typealias SkydivePlanPrompt = @MainActor (_ hasHistory: Bool) throws -> String

/// Lookahead within one ordered model response. This never authorizes an input.
package enum SkydiveQueuedStep: Sendable { case none, input, snapshot }

/// The planner can request a typed operation. The only visual data crossing back
/// is a public observation and its local reference. No pixel payload exists here.
package typealias SkydiveHost =
    @MainActor (_ key: String, _ name: String, _ arguments: Data, _ next: SkydiveQueuedStep) async throws -> (
        text: String, frame: Int?, failed: Bool
    )

/// The process-local signature is for progress detection only. It never reaches the desktop or storage.
package typealias SkydiveCodexReporter = @MainActor (SkydiveCodexActivity, _ signature: Int?) -> Void

/// Ephemeral turn lifecycle and public display updates, never tool calls.
package enum SkydiveCodexPreview: Equatable, Sendable {
    case readyForSpeech
    /// A public milestone, independent of the current request's streamed reply.
    case reflection(question: String, answer: String, evidence: String, milliseconds: Int, frame: Int?)
    case learning(String)
    case decision(milliseconds: Int, images: Int, calls: [String], failed: Bool)
    case progress(String)
    case thinking(String)
    case reply(String)
}

package typealias SkydivePreviewHandler = @MainActor (SkydiveCodexPreview) -> Void

/// Auxiliary work never carries a tool request, a draft transcript or provider output.
package struct SkydiveWorkActivity: Codable, Sendable, Equatable {
    package enum Kind: String, Codable, Sendable {
        case prefetch, surface, review, control, prediction, anticipation, recovery, continuation
        case guide, skill, learn, repair
    }
    package enum State: String, Codable, Sendable { case started, ready, used, discarded, failed }
    package let id: UUID
    package let kind: Kind
    package let state: State
    package let detail: String?
    package let milliseconds: Int?

    package init(id: UUID, kind: Kind, state: State, detail: String? = nil, milliseconds: Int? = nil) {
        self.id = id
        self.kind = kind
        self.state = state
        self.detail = detail
        self.milliseconds = milliseconds
    }
}

/// The helper evaluates conditions locally. The desktop otherwise only sees the
/// resulting low-level actions and cannot explain the selected path.
package enum SkydivePlanProgress: Codable, Sendable, Equatable {
    case started(arguments: String?)
    case step(number: Int, operation: String)
    case finished(failed: Bool)
}

package enum SkydiveVisualPart: Codable, Sendable, Equatable {
    case delta(String)
    case completed
    case usageLimit
    case unavailable
    case interrupted
}

package enum SkydiveEvent: Codable, Sendable {
    case inferenceIO(UUID, epoch: UInt64, ticket: UUID, lane: SkydiveLane, command: SkydiveWireCommand)
    case visualDecision(
        UUID, epoch: UInt64, command: UUID, ticket: UUID, frameID: String, instructions: String, goal: String)
    case cancelVisualDecision(UUID, epoch: UInt64, ticket: UUID)
    case planProgress(UUID, command: UUID, plan: UUID, update: SkydivePlanProgress)
    case parallel(UUID, epoch: UInt64, activity: SkydiveWorkActivity)
    case codexActivity(UUID, command: UUID, activity: SkydiveCodexActivity)
    case codexIssue(UUID, issue: SkydiveCodexIssue?)
    case prepared(UUID, ready: Bool)
    case listening(UUID, epoch: UInt64)
    case memory(UUID, Data)
    case loadGuides(UUID, epoch: UInt64, ticket: UUID, scope: String)
    case saveGuides(UUID, epoch: UInt64, records: [SkydiveGuideRecord])
    case audioProgress(UUID, epoch: UInt64)
    case began(UUID, epoch: UInt64, command: UUID, continuing: UUID? = nil)
    /// Only a later began with the same command can activate the reserved references.
    case prepareControls(UUID, epoch: UInt64, command: UUID, focus: UUID)
    /// Voice activity only. There may be no usable transcription yet.
    case speechBegan(UUID, epoch: UInt64)
    /// Release parked desktop input only when the utterance left this command intact.
    case inputSettled(UUID, command: UUID, changed: Bool)
    case transcribing(UUID, epoch: UInt64, text: String)
    /// One finalized utterance, independent of the command queue and model acknowledgements.
    case transcribed(UUID, epoch: UInt64, text: String)
    case speechMissed(UUID, epoch: UInt64)
    /// Associates accepted speech with a command. Never append this text to the transcript twice.
    case recognized(UUID, command: UUID, text: String)
    case inference(UUID, command: UUID, model: String)
    case frame(UUID, command: UUID, number: Int, frameID: String?, stamp: String, source: String)
    package enum VisualDelivery: Codable, Sendable, Equatable {
        case progressive(firstTargetsMS: Int)
        case background
        case contextOnly
        case superseded
    }
    case visualAnswer(
        UUID, command: UUID, number: Int, question: String, answer: String, milliseconds: Int, failed: Bool,
        delivery: VisualDelivery? = nil)
    case reflection(
        UUID, command: UUID, question: String, answer: String, evidence: String, milliseconds: Int, frame: Int?)
    case learning(UUID, command: UUID, text: String)
    case decision(UUID, command: UUID, milliseconds: Int, images: Int, calls: [String], failed: Bool)
    case progress(UUID, command: UUID, text: String)
    case thinking(UUID, command: UUID, text: String)
    case response(UUID, command: UUID, text: String)
    case busy(UUID, epoch: UInt64)
    case perform(UUID, command: UUID, call: UUID, action: SkydiveAction)
    case result(UUID, command: UUID, text: String)
    case failed(UUID, command: UUID, text: String)
    case waitingForSpeech(UUID, command: UUID, message: Bool? = nil)
    package static let continuationSeconds = 12
    package static let questionSeconds = 45
    case stopped(UUID, reason: Problem?)

    package enum Problem: String, Codable, Sendable {
        case busy, speech, codex, unavailable
    }
}

/// A refused input can consume its targets without changing the screen.
/// Only the desktop knows whether the original window is still bound for one read.
package enum SkydiveTargetRecovery: String, Codable, Sendable {
    case expired, refresh
}

package enum SkydiveOutcome: Codable, Sendable, Equatable {
    /// Only issued by local preflight before dispatch, with the original focus still current.
    package static let displacedPointer = Self.retryableObservation(
        "Visual target changed before pointer dispatch. No input sent. Discard the old coordinates.")

    case verified(String)
    case blocked(String)
    /// No usable observation or a proposal certified as never delivered.
    /// The planner can reconsider the goal, without replaying a delivered action.
    case retryableObservation(String)
    /// The provider confirmed dispatch. The effect is unverified. Never replay it.
    case delivered(String)
    /// Only the focus request was dispatched. No physical input started.
    case focusOnly(String)
    /// Text echo stopped or the native postcondition failed. Counts are UTF-16 units.
    /// A missing confirmed count means the editor returned a different value.
    case partialInput(confirmed: Int?, requested: Int)
    /// The local player released the button after a known prefix. These are
    /// posted paths, not verified effects. Recovery requires a bound observation.
    case partialGesture(completed: Int, started: Int, total: Int)
    /// A native batch posted a complete prefix, then released the mouse during
    /// the next drag. Its effect is unknown. None of the following steps ran.
    case interruptedBatch(completed: Int, total: Int)
    /// A fresh snapshot verified the requested text in the previously empty, same focused editor.
    /// The string is the ordinary controls summary, never the editor value.
    case inputObserved(String)
    case uncertain(String)
    case screenshot(Data)

    package var keyFocusRefused: Bool {
        guard case .retryableObservation(let reason) = self else { return false }
        return reason.hasPrefix("PROCESS_FOCUS ") || reason.hasPrefix("KEY_DISPATCH_BLOCKED ")
            || reason.hasPrefix("KEY_TARGET_CHANGED ")
    }
}

/// Local key-down and key-up times for one delivered chord. Never includes the keys themselves.
package struct SkydiveHoldTiming: Codable, Sendable, Equatable {
    package let startedUptimeMS: Int
    package let durationMS: Int
    package let interrupted: Bool

    package init(startedUptimeMS: Int, durationMS: Int, interrupted: Bool) {
        self.startedUptimeMS = startedUptimeMS
        self.durationMS = durationMS
        self.interrupted = interrupted
    }
}

/// A single cropped document frame paired with the operation that observed it.
package struct SkydiveActionPreview: Codable, Sendable, Equatable {
    package let png: Data
    package let context: UUID
    /// Present only when focus moved inside the same verified document during input.
    package let inputContext: UUID?
    package let window: UInt32
    package let bounds: [Double]

    package let frameID: String?
    package let pixelBounds: [Int]?
    /// Monotonic sample time on this Mac. Only elapsed intervals enter model requests.
    package let capturedUptimeMS: Int?
    package var holdTiming: SkydiveHoldTiming? = nil
    /// The release frame still matches the scene sampled during this exact hold.
    package var continuingMotionID: String? = nil
    /// Only for steering. Never an anchor for a click or a path.
    package var motionSinceFrameID: String? = nil
    /// Relative to the native input receipt. Negative values are mid-action observations.
    package let captureOffsetMS: Int?
    /// A later stream heartbeat confirmed the same pixels. Never redate a frame.
    package let unchangedAfterReturn: Bool?
    /// The observer sampled a UI transition, not a settled destination.
    package var transitioning: Bool? = nil
    /// The immediately preceding preview had the same geometry and few changed tiles.
    /// This neither verifies an input nor renews the prior frame's authority.
    package let stableSinceFrameID: String?
    /// Multiple fully visible tiles changed since this exact preview. Animation
    /// can also produce this signal. It is not a receipt of a successful action.
    package let changedSinceFrameID: String?

    package init(
        png: Data, context: UUID, window: UInt32, bounds: [Double],
        frameID: String? = nil, pixelBounds: [Int]? = nil, captureOffsetMS: Int? = nil, inputContext: UUID? = nil,
        unchangedAfterReturn: Bool? = nil, stableSinceFrameID: String? = nil, changedSinceFrameID: String? = nil,
        capturedUptimeMS: Int? = nil
    ) {
        self.inputContext = inputContext
        self.capturedUptimeMS = capturedUptimeMS
        self.frameID = frameID
        self.pixelBounds = pixelBounds
        self.captureOffsetMS = captureOffsetMS
        self.unchangedAfterReturn = unchangedAfterReturn
        self.stableSinceFrameID = stableSinceFrameID
        self.changedSinceFrameID = changedSinceFrameID
        self.png = png
        self.context = context
        self.window = window
        self.bounds = bounds
    }

    package var valid: Bool {
        if let holdTiming {
            // The scheduler can deliver key-up late. Bound the measured interval independently of the request.
            let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
            guard (0...30_000).contains(holdTiming.durationMS), holdTiming.startedUptimeMS >= 0,
                holdTiming.startedUptimeMS <= now - holdTiming.durationMS
            else { return false }
        }
        if let motionSinceFrameID {
            guard motionSinceFrameID == changedSinceFrameID, let captureOffsetMS, captureOffsetMS >= 0,
                let holdTiming, !holdTiming.interrupted, let capturedUptimeMS,
                capturedUptimeMS >= holdTiming.startedUptimeMS + holdTiming.durationMS
            else { return false }
        }
        if let continuingMotionID {
            guard Self.validID(continuingMotionID), let frameID, frameID != continuingMotionID,
                inputContext == nil, holdTiming?.interrupted == false, let captureOffsetMS, captureOffsetMS >= 0
            else { return false }
        }
        if let previous = stableSinceFrameID ?? changedSinceFrameID {
            if let changedSinceFrameID, changedSinceFrameID != previous { return false }
            guard Self.validID(previous), let frameID, previous != frameID, inputContext == nil else { return false }
        }
        if let frameID {
            guard Self.validID(frameID), let pixelBounds, pixelBounds.count == 4,
                pixelBounds.allSatisfy({ (0...1280).contains($0) }),
                pixelBounds[2] > 0, pixelBounds[3] > 0,
                pixelBounds[0] + pixelBounds[2] <= 1280, pixelBounds[1] + pixelBounds[3] <= 1280
            else { return false }
        } else if pixelBounds != nil {
            return false
        }
        return window != 0 && bounds.count == 4 && bounds.allSatisfy(\.isFinite)
            && bounds[2] > 0 && bounds[3] > 0 && png.count <= SkydiveRequest.screenshotChunkBytes
            && png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
    }

    package static func validID(_ id: String) -> Bool {
        id.utf8.count == 12 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    package static let pixelTools: Set<String> = [
        "desktop_mouse_click", "desktop_mouse_move", "desktop_drag", "desktop_batch",
    ]

    package static let tools: Set<String> = [
        "desktop_snapshot", "desktop_click", "desktop_double_click", "desktop_triple_click", "desktop_drag",
        "desktop_mouse_click", "desktop_mouse_move", "desktop_hover", "desktop_mouse_up", "desktop_mouse_wheel",
        "desktop_scroll",
        "desktop_batch", "desktop_press", SkydiveKeyHold.name,
    ]
}

/// Native MCP arguments are JSON, never a command-line string.
package struct SkydiveAction: Codable, Sendable, Equatable {
    package static func isDesktopTool(_ name: String) -> Bool {
        name.wholeMatch(of: #/desktop_[a-z0-9_]{1,56}/#) != nil
    }

    package let target: String
    /// Only an active command with sharing enabled may request a verified workspace preview.
    package var prefersWorkspace: Bool?
    /// Only the internal visual controller may substitute a current preview for an unscoped read.
    package var previewOnly: Bool?
    /// Opt in to one read-only intermediate observation during a timed gesture.
    package var anticipateMotion: Bool?
    /// The last input before a model decision may return a local equality check.
    package var checkInsertion: Bool?
    /// A spoken app name can only activate a uniquely resolved installation.
    /// This is a host constraint, never a model or MCP argument.
    package var exactLaunchOnly: Bool?
    package var canUsePreviewOnly: Bool {
        target == "desktop_snapshot" && arguments == Data("{}".utf8) && prefersWorkspace == true
            && expectedSurface != nil && frameID == nil && planID == nil && planWait == nil && continuousID == nil
            && focusID == nil
    }
    /// Optional preview pixel space. Consumed by the desktop before it calls MCP.
    package var frameID: String?
    package let arguments: Data?
    /// Bind a continuation or a post-input observation to its original focus.
    package let focusID: UUID?
    /// Optional inline feedback has a shorter AX deadline than a requested inspection.
    package static let receiptSnapshot = Data(#"{"timeout_ms":450}"#.utf8)
    /// Issued by the session, never by a model. The desktop binds it to one focused window.
    package let continuousID: UUID?
    /// Desktop-only binding, never forwarded in model or MCP arguments.
    package var expectedSurface: UUID?
    /// Internal lease for a sequence of fresh AX bindings on one foreground window.
    package var planID: UUID?
    package var planWait: SkydivePlanWait?
    /// No file outputs, user input or blocking waits before response.completed.
    package static let streamableReads: Set<String> = ["desktop_snapshot", "desktop_list_windows", "desktop_find"]
    /// These names may proceed while speech is changing. Private reads stay
    /// behind the speech gate even when their arguments have no side effects.
    package static let readOnlyTools: Set<String> = [
        "desktop_vision", "desktop_snapshot", "desktop_find", "desktop_get", "desktop_is", "desktop_list_apps",
        "desktop_list_displays",
        "desktop_list_windows", "desktop_list_surfaces", "desktop_status", "desktop_version", "desktop_skills_list",
        "desktop_skills_get", "desktop_skills_path", "desktop_wait", "desktop_session_list", "desktop_sandbox_list",
        "desktop_sandbox_status", "desktop_trace_show",
    ]
    package var isScreenshot: Bool { target == "desktop_screenshot" }

    package var savesScreenshot: Bool {
        guard isScreenshot, let arguments,
            let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
        else { return false }
        return fields["output_path"] != nil
    }

    package static func isReadOnly(_ name: String, fields: @autoclosure () -> [String: Any]?) -> Bool {
        switch name {
        case "desktop_list_notifications": return true
        case "desktop_permissions": return fields()?.isEmpty == true
        case "desktop_clipboard_get":
            // Image and auto can write a file even without an explicit output path.
            guard let fields = fields() else { return false }
            if fields.isEmpty { return true }
            guard fields.count == 1, let format = fields["format"] as? String else { return false }
            return format == "text" || format == "file-urls"
        default: return readOnlyTools.contains(name)
        }
    }

    package var isObservation: Bool {
        if isScreenshot { return !savesScreenshot }
        return Self.isReadOnly(
            target, fields: arguments.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    }

    package var supportsPreview: Bool {
        guard continuousID == nil, planID == nil else { return false }
        if target == "desktop_type", let arguments,
            let fields = try? JSONDecoder().decode([String: String].self, from: arguments)
        {
            return fields.count == 2 && fields["window_id"] != nil && fields["text"] != nil
        }
        return SkydiveActionPreview.tools.contains(target)
    }

    package func acceptsPreview(_ result: SkydiveOutcome, focusChanged: Bool = false) -> Bool {
        guard supportsPreview else { return false }
        switch result {
        case .verified, .delivered: return true
        case .retryableObservation(let reason):
            guard !focusChanged, focusID == nil else { return false }
            if result == .displacedPointer {
                if target == "desktop_mouse_click" || target == "desktop_mouse_move" { return true }
                // Both endpoints must belong to the same image. A replacement
                // is evidence for a new decision, never permission to replay.
                guard target == "desktop_drag", let frameID, SkydiveActionPreview.validID(frameID),
                    let arguments, let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
                else { return false }
                return fields["from_xy"] is String && fields["to_xy"] is String
                    && Set(fields.keys).isSubset(of: ["from_xy", "to_xy", "duration", "drop_delay"])
            }
            return target == "desktop_press" && frameID == nil && result.keyFocusRefused
                && !reason.hasPrefix("KEY_TARGET_CHANGED ")
        default: return false
        }
    }

    package static let continuousTools: Set<String> = [
        "desktop_snapshot", "desktop_get", "desktop_is",
        "desktop_click", "desktop_type", "desktop_drag", "desktop_scroll_to",
    ]
    package init(
        target: String, arguments: Data? = nil, continuousID: UUID? = nil,
        focusID: UUID? = nil
    ) {
        self.target = target
        self.arguments = arguments
        self.focusID = focusID
        self.continuousID = continuousID
    }

    /// Codable normally ignores unknown keys. Never reinterpret an old command
    /// or shortcut as a native operation, even if its target looks like a tool.
    private enum LegacyKey: CodingKey { case kind }

    package init(from decoder: any Decoder) throws {
        let legacy = try decoder.container(keyedBy: LegacyKey.self)
        guard !legacy.contains(.kind) else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: legacy, debugDescription: "Legacy Skydive action.")
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let name = try values.decode(String.self, forKey: .target)
        guard Self.isDesktopTool(name) else {
            throw DecodingError.dataCorruptedError(
                forKey: .target, in: values, debugDescription: "Expected an agent-desktop tool.")
        }
        target = name
        arguments = try values.decodeIfPresent(Data.self, forKey: .arguments)
        continuousID = try values.decodeIfPresent(UUID.self, forKey: .continuousID)
        expectedSurface = try values.decodeIfPresent(UUID.self, forKey: .expectedSurface)
        planID = try values.decodeIfPresent(UUID.self, forKey: .planID)
        planWait = try values.decodeIfPresent(SkydivePlanWait.self, forKey: .planWait)
        focusID = try values.decodeIfPresent(UUID.self, forKey: .focusID)
        prefersWorkspace = try values.decodeIfPresent(Bool.self, forKey: .prefersWorkspace)
        frameID = try values.decodeIfPresent(String.self, forKey: .frameID)
        previewOnly = try values.decodeIfPresent(Bool.self, forKey: .previewOnly)
        anticipateMotion = try values.decodeIfPresent(Bool.self, forKey: .anticipateMotion)
        checkInsertion = try values.decodeIfPresent(Bool.self, forKey: .checkInsertion)
        if checkInsertion == true && target != "desktop_type" {
            throw DecodingError.dataCorruptedError(
                forKey: .checkInsertion, in: values, debugDescription: "Expected a text insertion.")
        }
        if anticipateMotion == true && target != SkydiveKeyHold.name {
            throw DecodingError.dataCorruptedError(
                forKey: .anticipateMotion, in: values, debugDescription: "Expected a timed gesture.")
        }
        if target == SkydiveKeyHold.name {
            guard expectedSurface != nil, prefersWorkspace == true, continuousID == nil, focusID == nil,
                frameID == nil, planID == nil, planWait == nil,
                let arguments, SkydiveKeyHold(data: arguments) != nil
            else {
                throw DecodingError.dataCorruptedError(
                    forKey: .target, in: values, debugDescription: "Expected a surface-bound timed key gesture.")
            }
        }
        if previewOnly == true && !canUsePreviewOnly {
            throw DecodingError.dataCorruptedError(
                forKey: .previewOnly, in: values, debugDescription: "Expected a surface-bound visual refresh.")
        }
        if let planWait {
            guard target == "desktop_snapshot", planID != nil, continuousID == nil, focusID == nil,
                frameID == nil, prefersWorkspace != true, planWait.isValid
            else {
                throw DecodingError.dataCorruptedError(
                    forKey: .planWait, in: values, debugDescription: "Expected a scoped plan observation.")
            }
        }
    }
}
