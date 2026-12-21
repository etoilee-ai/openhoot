import AppKit
import OpenHootContracts
import OpenHootInterface

/// One local MCP connection per listening session, with a fresh set of observed references per command.
@MainActor
package final class SkydiveDesktopServer {
    package internal(set) var input = SkydiveInputPermit()
    package let client: SkydiveMCPClient
    private var descriptors: Data?
    private var catalog: SkydiveMCPCatalog?
    private var observed: SkydiveMCPControls?
    package var adoptedPreparedControls: Bool { observed?.reservation != nil }
    private var preparing = false
    private var openingRequest: UUID? {
        didSet { if openingRequest != oldValue { openingRead = nil } }
    }
    private var openingRead: (id: CGWindowID, foreground: Bool, task: Task<Void, Never>)?
    private var openingView: SkydiveOpeningView?
    package private(set) var nativeBatchDispatched = false
    private var prepared: SkydiveOpeningView?
    private var observationFocus: UUID?
    private var listedWindow: SkydiveWindowControl?
    private var inspectionWindow: SkydiveLiveFrames.Window?
    package private(set) var targetRecovery: SkydiveTargetRecovery?
    private var planWindow: (id: UUID, window: SkydiveLiveFrames.Window)?
    private var targetRevision = UUID()
    private var controlPoints: SkydiveObservedPoints?
    private struct LastInput {
        let pid: pid_t
        let text: String
        let window: SkydiveLiveFrames.Window?
        var webRef: String?
        var pendingFocus: UUID?
        var keyboard: SkydiveWindowTyping.Draft?
    }
    private var lastInput: LastInput?
    private var windowTyping: SkydiveWindowTyping?
    private var pausedEditor: SkydiveWindowTyping.Pause?
    private var continuous: (id: UUID, pid: pid_t, focus: SkydiveFocus)?
    private let capture = SkydiveScreenshot()
    private var previewWindow: SkydiveLiveFrames.Window?
    private var target: SkydiveFrameTarget?
    private var returnedAt: ContinuousClock.Instant?
    private var hoverPermit: SkydiveInputPermit?
    private var lookAhead = SkydiveKeyPlayer.LookAhead()
    private var holdReceipt:
        (
            timing: SkydiveHoldTiming, began: ContinuousClock.Instant, source: UUID, window: SkydiveLiveFrames.Window,
            interim: SkydiveLiveObserver.MotionSample?, track: SkydiveFrameAlignment.Track?
        )?
    private var feedback = SkydiveInputFeedback()

    func resetInputFeedback() {
        feedback = SkydiveInputFeedback()
    }

    package func permitsVisualDecision(_ preview: SkydiveActionPreview) -> Bool {
        guard live.commandActive, live.current?.id == preview.context,
            let window = previewWindow, window.id == preview.window,
            AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()
        else { return false }
        return SkydiveLiveFrames.isFront(window)
    }

    package func controlPreview(for action: SkydiveAction) async -> SkydiveActionPreview? {
        guard action.previewOnly == true, action.canUsePreviewOnly, live.commandActive,
            let surface = action.expectedSurface, live.current?.id == surface
        else { return nil }
        let revision = targetRevision
        await live.settleTransition()
        guard targetRevision == revision, live.current?.id == surface, live.commandActive, !Task.isCancelled,
            let frame = await actionPreview(since: nil), frame.valid, frame.context == surface,
            live.current?.id == surface, live.commandActive, !Task.isCancelled
        else { return nil }
        // This read returns no AX refs. Never let an older observation authorize a later click.
        beginTool(action.target, observing: true)
        controlPoints = nil
        client.resetPointerTargets([:])
        return frame
    }

    package func actionPreview(
        since: ContinuousClock.Instant?, origin: SkydiveLiveObserver.PreviewOrigin? = nil,
        replacingDisplaced: Bool = false
    ) async
        -> SkydiveActionPreview?
    {
        target = nil
        let hold = holdReceipt
        holdReceipt = nil
        let baseline = hold == nil ? nil : live.motionBaseline
        guard let window = SkydiveLiveFrames.front() else { return nil }
        let revision = targetRevision
        let receipt = returnedAt
        let hover = since == nil ? nil : hoverPermit
        func current() -> Bool {
            if replacingDisplaced, let hover {
                return hover === input && hover.allowsInput && revision == targetRevision && live.commandActive
                    && !Task.isCancelled && origin?.window == window && origin?.id == live.current?.id
            }
            guard hover != nil || origin?.feedback == .hover else { return true }
            guard let hover, hover === input, hover.allowsInput, hoverPermit === hover,
                let receipt, receipt == returnedAt, let since, receipt >= since,
                revision == targetRevision, live.commandActive, !Task.isCancelled,
                let origin, origin.feedback == .hover, origin.window == window, origin.id == live.current?.id
            else { return false }
            return true
        }
        guard current() else { return nil }
        let frame: SkydiveActionPreview?
        if replacingDisplaced {
            guard let origin else { return nil }
            frame = await live.replacementPreview(origin: origin)
        } else if since == nil, origin == nil, let ready = await live.readyPreview() {
            frame = ready
        } else {
            frame = await live.workspacePreview(
                since: since, returnedAt: since == nil ? nil : receipt, origin: origin, current: current)
        }
        guard current(), var preview = frame, window.id == preview.window, window == SkydiveLiveFrames.front()
        else { return nil }
        if let hold, let since, since <= hold.began, hold.source == origin?.id,
            hold.window == window, hold.source == (preview.inputContext ?? preview.context)
        {
            preview.holdTiming = hold.timing
            if !hold.timing.interrupted, preview.inputContext == nil, let interim = hold.interim, let returnedAt {
                let revision = targetRevision
                preview.continuingMotionID = await live.continuingMotionID(
                    from: interim, to: preview, releasedAt: returnedAt, track: hold.track)
                guard revision == targetRevision, !Task.isCancelled, window == SkydiveLiveFrames.front(),
                    live.current?.id == preview.context
                else { return nil }
                lookAhead.record(
                    on: hold.source, duration: hold.timing.durationMS,
                    matched: preview.continuingMotionID != nil)
            } else if !hold.timing.interrupted, let baseline, let latest = live.motionBaseline,
                preview.changedSinceFrameID == baseline.id, preview.stableSinceFrameID == nil,
                preview.frameID == latest.id, (preview.captureOffsetMS ?? -1) >= 0,
                let captured = preview.capturedUptimeMS,
                captured >= hold.timing.startedUptimeMS + hold.timing.durationMS
            {
                let revision = targetRevision
                let aligned: Bool
                if let track = hold.track, await track.connects(from: baseline.id, to: latest.grid, at: latest.time) {
                    aligned = true
                } else {
                    aligned = await baseline.grid.translates(to: latest.grid)
                }
                guard revision == targetRevision, !Task.isCancelled, window == SkydiveLiveFrames.front(),
                    live.current?.id == preview.context, live.motionBaseline?.id == latest.id
                else { return nil }
                if aligned { preview.motionSinceFrameID = baseline.id }
            }
        }
        previewWindow = window
        if let id = preview.frameID, let pixels = preview.pixelBounds, preview.valid {
            let bounds = preview.bounds
            target = SkydiveFrameTarget(
                id: id, window: window, context: preview.context,
                screen: CGRect(x: bounds[0], y: bounds[1], width: bounds[2], height: bounds[3]), pixels: pixels)
        }
        return preview
    }
    package let live = SkydiveLiveObserver()
    private func register(_ image: SkydiveWorkspaceImage.Preview, in source: SkydiveLiveFrames.Window) -> String? {
        let box = image.bounds
        guard image.png.count <= SkydiveRequest.maximumWorkspaceBytes, !box.isEmpty, source.bounds.contains(box),
            box.minY > source.bounds.minY || (box == source.bounds && live.permitsNativePreview(source)),
            image.png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        else { return nil }
        let geometry: [String: Any] = [
            "frame_id": image.id, "image_content_xywh": image.pixels,
            "window_id": "w-\(source.id)",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: geometry, options: .sortedKeys),
            let frame = SkydiveFrameTarget(
                id: image.id, window: source, context: live.current?.id, screen: box, pixels: image.pixels)
        else { return nil }
        previewWindow = source
        target = frame
        return String(decoding: data, as: UTF8.self)
    }

    private func invalidateScreenshotPoints(displaced: Bool = false) {
        targetRevision = UUID()
        listedWindow = nil
        inspectionWindow = nil
        target = nil
        observationFocus = nil
        live.invalidateSample(displaced: displaced)
        controlPoints?.invalidate()
    }

    package func cancelInteraction() {
        live.stop()
        continuous = nil
        resetTurn()
    }

    package init() { client = SkydiveMCPClient() }
    init(client: SkydiveMCPClient) { self.client = client }

    package func discover() async throws -> Data {
        if let descriptors { return descriptors }
        let data = try await client.tools()
        try Task.checkCancellation()
        catalog = try SkydiveMCPCatalog(data)
        descriptors = data
        return data
    }

    package func observeCommand() {
        guard live.commandActive, observed == nil, let surface = live.current else { return }
        primeAccessibility(for: surface)
    }

    /// Warm the local Accessibility worker during speech or an active command.
    /// A matching initial plan or an equivalent foreground snapshot may consume it once.
    package func primeAccessibility(for surface: SkydiveScreenContext) {
        guard live.web.current?.targets.isEmpty != false,
            openingRequest == nil, !preparing, observed == nil, prepared == nil,
            live.current == surface, surface.focus != nil, let window = SkydiveLiveFrames.front(),
            openingView?.matches(window: window, surface: surface, revision: live.sceneRevision) != true
        else { return }
        let keyboard =
            surface.focus?.hasPrefix("text_field") == true || surface.focus?.hasPrefix("search_field") == true
        let destination = keyboard ? SkydiveLiveFrames.keyboardWindow(pid: window.pid) ?? window : window
        guard
            let arguments = try? JSONSerialization.data(withJSONObject: [
                "window_id": "w-\(destination.id)", "timeout_ms": 450, "include_bounds": true,
            ]), catalog?.accepts("desktop_snapshot", arguments: arguments) == true
        else { return }
        let request = UUID()
        openingRequest = request
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if openingRequest == request { openingRequest = nil } }
            guard await live.matches(surface.id), request == openingRequest, !preparing,
                live.current?.id == surface.id, SkydiveLiveFrames.isFront(window)
            else { return }
            let scene = live.sceneRevision
            guard let bytes = await client.primeAccessibility(arguments),
                request == openingRequest, scene == live.sceneRevision
            else { return }
            let received = ContinuousClock.now
            guard
                let controls = await Task.detached(
                    priority: .utility,
                    operation: {
                        try? SkydiveMCPControls(
                            bytes, command: "snapshot", pid: window.pid, frontWindow: window, forPlan: true)
                    }
                ).value,
                request == openingRequest, scene == live.sceneRevision, !preparing,
                live.current?.preservesPreparedTargets(from: surface) == true,
                SkydiveLiveFrames.isFront(window)
            else { return }
            openingView = SkydiveOpeningView(
                surface: surface, window: window, revision: scene, started: received, controls: controls)
        }
        openingRead = (destination.id, destination == window, task)
    }

    /// A speech draft may read only the original foreground window. Never replace
    /// active refs, wait for the read at an endpoint or cancel the shared client.
    package func prepareControls(command: UUID, focus: UUID) async -> String? {
        guard !preparing, let surface = live.current, surface.id == focus, surface.focus != nil,
            !surface.controls.isEmpty, let window = SkydiveLiveFrames.front(),
            let arguments = try? JSONSerialization.data(withJSONObject: [
                "window_id": "w-\(window.id)", "timeout_ms": 450, "include_bounds": true,
            ]), catalog?.accepts("desktop_snapshot", arguments: arguments) == true
        else { return nil }
        openingRequest = command
        openingView = nil
        preparing = true
        defer {
            preparing = false
            if openingRequest == command { openingRequest = nil }
        }
        prepared = nil
        let revision = targetRevision
        let scene = live.sceneRevision
        let reservation = SkydiveMCPControls.Reservation(command: command, focus: focus)
        guard await live.matches(focus), openingRequest == command, revision == targetRevision,
            scene == live.sceneRevision, SkydiveLiveFrames.isFront(window),
            let bytes = try? await client.call("desktop_snapshot", arguments: arguments),
            openingRequest == command, revision == targetRevision, scene == live.sceneRevision, live.current == surface
        else { return nil }
        let result = await Task.detached(priority: .userInitiated) {
            try? SkydiveMCPControls(
                bytes, command: "snapshot", pid: window.pid, frontWindow: window, reservation: reservation,
                forPlan: true)
        }.value
        guard let result, result.targets?.window == window, !result.labels.isEmpty,
            case .verified(let text) = result.outcome, text.utf8.count <= 16 * 1024,
            await live.matches(focus), openingRequest == command, revision == targetRevision,
            scene == live.sceneRevision, live.current == surface,
            reservation.matches(command, focus: focus), SkydiveLiveFrames.isFront(window)
        else { return nil }
        prepared = SkydiveOpeningView(
            surface: surface, window: window, revision: scene, started: reservation.created, controls: result)
        return text
    }

    package func resetTurn(adopting command: UUID? = nil, pausing: UUID? = nil, continuing: UUID? = nil) {
        let previous = pausedEditor
        pausedEditor = nil
        if let pausing, let windowTyping, let context = live.current?.id, input.allowsInput {
            pausedEditor = .init(click: windowTyping, command: pausing, context: context, revision: live.sceneRevision)
        }
        replaceInput(afterSpeech: false)
        if command == nil { live.endFeedback() }
        targetRecovery = nil
        planWindow = nil
        openingRequest = nil
        openingView = nil
        let candidate = prepared
        prepared = nil
        targetRevision = UUID()
        listedWindow = nil
        observationFocus = nil
        inspectionWindow = nil
        lastInput = nil
        windowTyping = previous?.resume(continuing, context: live.current?.id, revision: live.sceneRevision)
        observed = nil
        controlPoints = nil
        previewWindow = nil
        target = nil
        returnedAt = nil
        hoverPermit = nil
        holdReceipt = nil
        lookAhead = .init()
        capture.resetTurn()
        if let command, let candidate,
            candidate.reserved(for: command, surface: live.current, revision: live.sceneRevision),
            SkydiveLiveFrames.isFront(candidate.window)
        {
            openingView = candidate
            observed = candidate.controls
            controlPoints = candidate.controls.targets
            observationFocus = candidate.surface.id
        }
        client.resetPointerTargets(observed?.pointerTargets ?? [:])
    }

    package func close() {
        cancelInteraction()
        descriptors = nil
        catalog = nil
        client.close()
    }

    private static let physical: Set<String> = [
        "desktop_double_click", "desktop_triple_click", "desktop_drag", "desktop_hover", "desktop_mouse_move",
        "desktop_mouse_click", "desktop_mouse_down", "desktop_mouse_up", "desktop_mouse_wheel",
    ]

    /// Do not allow implicit captures via a session or a nested batch. Batch arguments in v1.4.1
    /// use command names without desktop_ and the same typed argument object as standalone calls.
    static func checked(_ name: String, fields: [String: Any]) -> [String: Any]? {
        var args = fields
        if name == "desktop_launch", fields["activate"] == nil { args["activate"] = true }
        if name == "desktop_screenshot", SkydiveScreenshot.Request(fields) == nil { return nil }
        if name == "desktop_session_start" {
            guard fields["screenshots"] == nil || fields["screenshots"] as? Bool == false,
                fields["no_trace"] == nil || fields["no_trace"] is Bool
            else { return nil }
            args["screenshots"] = false
            args["no_trace"] = fields["no_trace"] as? Bool ?? true
        }
        if name == "desktop_permissions", let request = args["request"] as? String,
            request.lowercased().contains("screen")
        {
            return nil
        }
        if name == "desktop_batch" {
            guard let raw = fields["commands_json"] as? String,
                let steps = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]],
                (1...64).contains(steps.count)
            else { return nil }
            // Leave time for the server to return its per-entry receipts before the transport closes.
            args["timeout_ms"] = min(fields["timeout_ms"] as? Int ?? 38_000, 38_000)
            // The native default continues after failure. Independent entries
            // can explicitly opt into that, but a dependent write should stop.
            if fields["stop_on_error"] == nil { args["stop_on_error"] = true }
            for step in steps {
                guard Set(step.keys).isSubset(of: ["command", "args"]), let item = step["command"] as? String,
                    item.wholeMatch(of: #/[a-z]+(?:[-_][a-z]+)*/#) != nil,
                    !["screenshot", "session", "trace", "batch", "sandbox", "permissions"].contains(
                        where: item.hasPrefix),
                    let values = (step["args"] ?? [String: Any]()) as? [String: Any],
                    !values.keys.contains(where: { $0.contains("screenshot") || $0.contains("trace") })
                else { return nil }
            }
        }
        return args
    }

    private func beginTool(_ name: String, observing: Bool) {
        returnedAt = nil
        hoverPermit = SkydiveLiveObserver.PreviewOrigin.feedback(for: name) == .hover ? input : nil
        holdReceipt = nil
        // Any intervening tool, including another read, consumes the opening view.
        // A verification after input or an explicit refresh must observe anew.
        openingRequest = nil
        openingView = nil
        prepared = nil
        inspectionWindow = nil
        targetRecovery = nil
        if observing || name == "desktop_list_windows" { listedWindow = nil }
        // A new observation supersedes the old target even when the new read times out or fails.
        if observing {
            targetRevision = UUID()
            observed = nil
            observationFocus = nil
        }
    }

    func perform(
        _ action: SkydiveAction, workspace: SkydiveDesktop.Workspace? = nil,
        motion: SkydiveDesktop.Motion? = nil, isCurrent: SkydiveDesktop.CurrentTurn
    ) async -> SkydiveOutcome {
        guard !Task.isCancelled, isCurrent() else { return .blocked(L10n.text("已取消", "Cancelled.")) }
        nativeBatchDispatched = false
        // A second AX request would queue behind the identical speculative
        // read. Join only a matching inspection. Writes never wait on this.
        if action.target == "desktop_snapshot", action.focusID == nil, action.planID == nil,
            action.continuousID == nil, let pending = openingRead, let data = action.arguments,
            let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            SkydiveOpeningView.equivalent(fields, to: pending.id, foreground: pending.foreground)
        {
            let revision = targetRevision
            await pending.task.value
            guard revision == targetRevision, isCurrent(), !Task.isCancelled else {
                return .retryableObservation("Observation superseded.")
            }
        }
        let opening = openingView
        let name = action.target
        let permit = input
        let recovery = inspectionWindow
        let previous = observed
        let observing = name == "desktop_find" || name == "desktop_snapshot"
        let typingTarget = SkydiveWindowTyping.take(&windowTyping, for: action)
        beginTool(name, observing: observing)
        let invalid = SkydiveOutcome.blocked(L10n.text("工具参数或目标已失效，请重试", "The tool or target is unavailable."))
        guard let data = action.arguments, let catalog else { return invalid }
        guard catalog.acceptsAction(name, arguments: data) else {
            guard action.continuousID == nil, action.focusID == nil,
                Self.physical.contains(name), catalog.contains(name)
            else { return invalid }
            return .retryableObservation("Invalid pointer arguments for \(name). No input delivered.")
        }
        guard let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            var fields = Self.checked(name, fields: input)
        else { return invalid }
        var readyAt: Int?
        var initialPlan = false
        if let wait = action.planWait {
            guard action.planID != nil, name == "desktop_snapshot", wait.isValid else { return invalid }
        }
        if let id = action.planID {
            guard action.continuousID == nil, action.focusID == nil, action.frameID == nil,
                action.prefersWorkspace != true, let front = SkydiveLiveFrames.front()
            else { return invalid }
            if planWindow?.id != id {
                guard name == "desktop_snapshot" else { return invalid }
                initialPlan = true
                planWindow = (id, front)
            }
            guard planWindow?.window == front else {
                return .retryableObservation("Plan stopped. The foreground window changed.")
            }
            switch name {
            case "desktop_snapshot", "desktop_wait":
                let allowed = name == "desktop_snapshot" ? ["timeout_ms", "include_bounds"] : ["text", "timeout"]
                guard Set(fields.keys).isSubset(of: allowed) else { return invalid }
                fields["window_id"] = "w-\(front.id)"
            case "desktop_click", "desktop_check", "desktop_type", "desktop_scroll":
                let allowed: [String]
                switch name {
                case "desktop_scroll":
                    guard let direction = fields["direction"] as? String,
                        ["up", "down", "left", "right"].contains(direction),
                        let amount = fields["amount"] as? Int, (1...30).contains(amount)
                    else { return invalid }
                    allowed = ["ref_id", "direction", "amount"]
                case "desktop_type": allowed = ["ref_id", "text"]
                default: allowed = ["ref_id"]
                }
                guard Set(fields.keys) == Set(allowed), let ref = fields["ref_id"] as? String,
                    let control = previous?.planPage?.controls.first(where: { $0.ref == ref }),
                    !control.states.contains("ambiguous"),
                    !control.label.isEmpty || name == "desktop_type" || name == "desktop_scroll",
                    name != "desktop_type" || previous?.focusedEditor == ref && previous?.editorValue == .empty
                else { return invalid }
            default: return invalid
            }
            if name == "desktop_snapshot" {
                if let wait = action.planWait {
                    readyAt = await live.waitForPlan(wait, in: front) {
                        self.planWindow?.id == id && isCurrent()
                    }
                }
                guard !Task.isCancelled, isCurrent(), planWindow?.id == id,
                    await live.refreshPlanFocus(in: front), planWindow?.id == id, isCurrent(), !Task.isCancelled
                else { return .retryableObservation("Plan stopped. Window or focus changed before the observation.") }
            }
        } else {
            planWindow = nil
        }
        // Bind the follow-up read to the exact original window, even when another window has its title.
        let boundRead = action.focusID != nil && name == "desktop_snapshot"
        if boundRead {
            guard let recovery, fields.isEmpty || data == SkydiveAction.receiptSnapshot,
                live.current?.id == action.focusID,
                SkydiveLiveFrames.isFront(recovery)
            else { return .blocked("Foreground changed or unavailable.") }
            fields["window_id"] = "w-\(recovery.id)"
        }
        // A control-tree read neither moves the pointer nor replaces the eye's
        // frame. The live window and target patch are still checked at dispatch.
        if name == "desktop_screenshot" { target = nil }
        if let id = action.frameID {
            guard action.continuousID == nil else { return invalid }
            guard let target, target.current(id, front: SkydiveLiveFrames.front(), context: live.current?.id) else {
                return .retryableObservation("Frame or foreground expired. No input delivered.")
            }
            guard let translated = target.translate(name, fields: fields) else {
                let box = target.pixels
                return .retryableObservation(
                    "Invalid image coordinates or mixed spaces. Image pixels x=\(box.minX)..<\(box.maxX), y=\(box.minY)..<\(box.maxY). No input delivered."
                )
            }
            fields = translated
        } else if let window = previewWindow,
            SkydiveObservedPoints.hasUnboundPointer(
                name, fields: fields, window: window, sources: [controlPoints])
        {
            return .retryableObservation(
                "No input sent. Unbound coordinates. Use a current control reference, a visible target's point_id for a single click, or image pixels with their latest frame_id. Never copy image pixels to window_xy."
            )
        }
        if let id = action.continuousID {
            guard Self.inCurrentWindow(name, fields: fields), AXIsProcessTrusted(),
                let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid()
            else { return invalid }
            let pid = front.processIdentifier
            do {
                if continuous?.id != id {
                    guard name == "desktop_snapshot" else { return invalid }
                    let focus = SkydiveFocus(pid: pid)
                    try await focus.bind()
                    try Task.checkCancellation()
                    continuous = (id, pid, focus)
                }
                guard let binding = continuous, binding.pid == pid else { throw SkydiveAccessibility.Problem.stale }
                try await binding.focus.validate()
                guard front.isActive, continuous?.id == id else { throw SkydiveAccessibility.Problem.stale }
            } catch {
                return .blocked(L10n.text("窗口已切换，持续任务已停止", "The window changed. Continuous work stopped."))
            }
        } else {
            continuous = nil
        }
        var activation: SkydiveApplications.Launch?
        if let app = fields["app"] as? String {
            if name == "desktop_launch" {
                let launch = await SkydiveApplications.Launch.prepare(app)
                guard !Task.isCancelled else { return invalid }
                if launch.resolved == nil,
                    SkydiveApplications.requestsDefaultBrowser(app) || SkydiveApplications.Association(app) != nil
                {
                    return .retryableObservation(
                        "No unique registered application for this association. Nothing launched.")
                }
                fields["app"] = launch.argument
                if fields["activate"] as? Bool == true { activation = launch }
            } else {
                fields["app"] = SkydiveApplications.runningName(for: app) ?? app
            }
        }
        if action.exactLaunchOnly == true {
            guard let activation, activation.resolved != nil, fields.count == 2,
                SkydiveApplications.key(activation.requested) != nil
            else {
                return .retryableObservation("No exact application match. Nothing launched.")
            }
        }
        guard
            let args = try? JSONSerialization.data(
                withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return invalid }
        let paths = name == "desktop_drag" ? SkydiveDragPaths(fields) : nil
        let pathWindow = paths == nil ? nil : SkydiveLiveFrames.front()
        if fields["paths"] != nil && name == "desktop_drag" {
            guard action.continuousID == nil else { return invalid }
            guard let paths else {
                return .retryableObservation("Invalid pointer paths. No gesture started.")
            }
            guard let pathWindow else {
                return .retryableObservation("No unobscured foreground window for the gesture. No input delivered.")
            }
            guard SkydiveGesturePlayer.safeStarts(paths.points, in: pathWindow.bounds) else {
                return .retryableObservation(
                    "A path starts outside the window interior or on its 5-point resize border. No gesture started.")
            }
        } else if action.planID != nil, !catalog.accepts(name, arguments: args) {
            return invalid
        } else if action.frameID != nil, !catalog.accepts(name, arguments: args) {
            return .retryableObservation("Mapped coordinates exceeded the tool's argument limits. No input delivered.")
        }
        if name == "desktop_screenshot" {
            var stream: SkydiveScreenshot.LiveRead?
            if action.prefersWorkspace == true, fields.count <= 1 {
                let front = SkydiveLiveFrames.front()
                if fields.isEmpty {
                    guard let front else { return .retryableObservation("Foreground window unavailable.") }
                    fields["window_id"] = "w-\(front.id)"
                }
                let app = fields["app"] as? String
                let context = live.current?.id
                if let workspace, let window = front,
                    fields["window_id"] as? String == "w-\(window.id)"
                        || app.map({ SkydiveLiveFrames.matchesForeground($0, window: window) }) == true
                {
                    stream = SkydiveScreenshot.LiveRead(
                        window: window, current: { [live] in live.current?.id == context },
                        read: { [live] in await live.screenshot(in: window) },
                        deliver: { [self] image in
                            guard let evidence = register(image, in: window) else { return false }
                            workspace(evidence)
                            return true
                        }, app: app, missing: { [live] in live.previewMiss(in: window) })
                }
            }
            guard action.savesScreenshot || stream != nil else {
                return .retryableObservation(
                    "No shared image. Only the verified foreground workspace is available for visual inspection.")
            }
            return await capture.perform(
                fields, isCurrent: isCurrent, temporaryRoot: client.temporaryRoot,
                stream: stream, writePermit: action.savesScreenshot ? permit : nil
            ) {
                [client] name, args in
                try await client.call(name, arguments: args)
            }
        }
        // Session metadata and event traces are independent of any foreground app or AX grant.
        let local = ["desktop_session_start", "desktop_trace_show", "desktop_trace_export", "desktop_version"]
            .contains(name)
        let pid = local ? nil : NSWorkspace.shared.frontmostApplication?.processIdentifier
        let references = ControlReferences(name, fields: fields)
        let referenced = references.all
        if referenced.contains(where: { $0.hasPrefix("@web") }) {
            let stale = SkydiveOutcome.retryableObservation(
                "WEB_STALE The page or target changed. Use a current control or inspect the interface. No input sent.")
            guard action.planID == nil, action.continuousID == nil, action.frameID == nil,
                action.focusID == nil, let ref = fields["ref_id"] as? String, referenced == [ref]
            else {
                return .retryableObservation(
                    "WEB_TARGET Use a standalone page action or read. No input sent.")
            }
            guard let page = live.web.current, let item = page.targets[ref], let surface = live.current,
                surface.webControls == page.controls,
                page.window.pid == pid, lastInput?.pendingFocus == nil
            else { return stale }
            let matched = SkydiveOutcome.verified(
                "The focused field exactly matches your last text input. No submission inferred.")
            if name == "desktop_get", let property = fields["property"] as? String {
                guard SkydiveLiveFrames.isFront(page.window), isCurrent() else { return stale }
                if let value = item.property(property) { return .verified(value) }
                guard property == "value", item.editor, let lastInput, lastInput.webRef == ref,
                    lastInput.window == page.window, lastInput.pid == pid
                else {
                    return .retryableObservation(
                        "WEB_TARGET Only role, states, bounds or your latest edit can be checked.")
                }
                let revision = targetRevision
                let matches = await live.matchesInsertion(lastInput.text, at: item.center, context: surface.id)
                guard revision == targetRevision, isCurrent(), !Task.isCancelled,
                    live.web.current?.preserves(item, from: page) == true, SkydiveLiveFrames.isFront(page.window)
                else { return stale }
                return matches
                    ? matched
                    : .retryableObservation("WEB_VALUE Could not verify an exact match. Inspect before editing.")
            }
            let step: SkydiveNativeInput
            if name == "desktop_click", fields.count == 1,
                let click = SkydiveNativePointer(
                    "desktop_mouse_click",
                    fields: ["xy": "\(Int(item.center.x)),\(Int(item.center.y))"], in: page.window)
            {
                step = .pointer(click)
            } else if item.editor, let text = SkydiveWindowTyping.literal(action, fields: fields, editor: ref) {
                step = .literal(text)
            } else {
                return .retryableObservation(
                    "WEB_TARGET Page refs support click or short text in an already focused editor. No input sent.")
            }
            let before = targetRevision
            guard await permit.wait(), isCurrent(), permit === self.input, live.commandActive,
                SkydiveLiveFrames.isFront(page.window)
            else { return stale }
            switch await live.web.locate(item, on: page) {
            case .confirmed: break
            case .stale: return stale
            case .timeout:
                return .retryableObservation(
                    "WEB_TIMEOUT The browser did not answer the hit test. No input sent.")
            case .missed:
                return .retryableObservation(
                    "WEB_OCCLUDED The element changed or failed the hit test. No input sent. Check current controls.")
            }
            guard before == targetRevision, permit.allowsInput, isCurrent(), !Task.isCancelled,
                live.current?.id == surface.id, permit === self.input
            else { return stale }
            invalidateScreenshotPoints()
            let revision = targetRevision
            observed = nil
            previewWindow = nil
            lastInput = nil
            var result = await step.perform(in: page.window, permit: permit, pointer: client.onPointer) {
                permit === self.input && permit.allowsInput && isCurrent() && !Task.isCancelled
                    && self.targetRevision == revision && self.live.web.current?.preserves(item, from: page) == true
                    && self.live.permitsKey(in: page.window, context: surface.id)
                    && SkydiveLiveFrames.isFront(page.window)
            }
            // The next page event wakes one optional local check. A queued
            // input never waits for it. Late reports leave delivery unverified.
            if action.checkInsertion == true, case .literal(let text) = step, case .delivered = result,
                await live.web.receivedReport(after: page, target: item), isCurrent(), permit === self.input,
                await live.matchesInsertion(text, at: item.center, context: surface.id),
                revision == targetRevision, isCurrent(), permit === self.input,
                live.web.current?.preserves(item, from: page) == true, SkydiveLiveFrames.isFront(page.window)
            {
                result = matched
            }
            if revision == targetRevision, isCurrent(), permit === self.input {
                returnedAt = .now
                trackInput(
                    result, name: name, fields: fields, pid: pid, window: page.window, clickedEditor: false,
                    emptyEditor: nil)
            }
            return result
        }
        guard referenced.allSatisfy({ previous?.labels[$0] != nil && pid != nil && pid == previous?.pid }) else {
            // No MCP call has been sent. A fresh observation can safely replace the target.
            if let window = previous?.targets?.window ?? recovery, window.pid == pid,
                let focus = observationFocus, focus == live.current?.id
            {
                inspectionWindow = window
            }
            targetRecovery = inspectionWindow == nil ? .expired : .refresh
            return .retryableObservation(MCPRefusal.staleRef.rawValue + " " + MCPRefusal.staleRef.message)
        }
        if let previous, !previous.nonTextControls.isDisjoint(with: references.typing) {
            return .retryableObservation(
                L10n.text(
                    "该控件不可输入文字，请先操作控件再查看可编辑区域。",
                    "This control cannot accept text. Activate the control and inspect the resulting editable area."))
        }
        let read = SkydiveAction.isReadOnly(name, fields: fields)
        if name == "desktop_trace_export" {
            return await exportTrace(fields, isCurrent: isCurrent)
        }
        if name == "desktop_focus_window", action.planID == nil, action.continuousID == nil,
            action.focusID == nil, action.frameID == nil,
            let result = SkydiveWindowControl.focused(
                fields, front: SkydiveLiveFrames.front(), focusedBounds: SkydiveLiveFrames.focusedWindowBounds,
                isFront: SkydiveLiveFrames.isFront)
        {
            return result
        }
        if name == "desktop_click", fields["window_control"] != nil {
            guard catalog.supportsWindowClose, action.planID == nil, action.continuousID == nil,
                action.focusID == nil, action.frameID == nil,
                let context = live.current?.id, let front = SkydiveLiveFrames.front(), front.pid == pid,
                lastInput?.pendingFocus == nil
            else { return invalid }
            let seen =
                (observationFocus == context && previous?.targets?.fresh(in: front) == true)
                || listedWindow?.current(in: front, context: context) == true
                || target.map { $0.current($0.id, front: front, context: context) } == true
            guard let window = SkydiveWindowControl.destination(fields, observed: seen, front: front) else {
                return .retryableObservation(
                    "No input delivered. Inspect the current foreground window and verify its ID before closing.")
            }
            invalidateScreenshotPoints()
            let revision = targetRevision
            observed = nil
            previewWindow = nil
            windowTyping = nil
            lastInput = nil
            return await SkydiveWindowControl.close(
                window,
                valid: {
                    permit.allowsInput && isCurrent() && !Task.isCancelled && revision == targetRevision
                        && context == live.current?.id
                }, pointer: client.onPointer)
        }
        // Local keys and literal typing do not consume frame differences.
        // Leave frame sampling to the observer while the input proceeds.
        let nativeEligible = action.continuousID == nil && action.focusID == nil && action.planID == nil
        let entries = nativeEligible && fields["stop_on_error"] as? Bool == true ? references.entries : []
        let first = entries.first?["command"] as? String
        let firstFields = entries.first?["args"] as? [String: Any] ?? [:]
        let key = SkydiveWindowKey(
            first == "press" ? .init(target: "desktop_press") : action,
            fields: first == "press" ? firstFields : fields, foregroundPID: pid, owners: SkydiveApplications.owners)
        let windowText = name == "desktop_type" && catalog.supportsWindowTyping && fields["window_id"] != nil
        let keyboardOnly = previous?.keyboardOnlyEditor
        let literal = SkydiveWindowTyping.literal(
            first == "type" ? .init(target: "desktop_type") : action,
            fields: first == "type" ? firstFields : fields, editor: previous?.focusedEditor ?? keyboardOnly?.ref)
        let measure =
            !read && !local && action.planID == nil && activation == nil && key == nil && !windowText && literal == nil
        var baseline = measure ? await live.inputBaseline() : nil
        guard !Task.isCancelled, isCurrent() else { return invalid }
        guard local || pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            guard action.continuousID == nil, action.focusID == nil else { return invalid }
            return .retryableObservation("Foreground changed before dispatch. Previous window targets expired.")
        }
        let source = live.current?.id
        let sameScope = source != nil && source == observationFocus
        var focusedEditor = false
        var editorWindow: SkydiveLiveFrames.Window?
        let typing = previous?.focusedEditor.map { references.typing.contains($0) } == true || literal != nil
        if let previous,
            (action.planID != nil && !read) || (typing && observationFocus != nil)
                || (previous.reservation != nil && (!referenced.isEmpty || !read && activation == nil))
        {
            let role = live.current?.focus?.split(separator: " ").first
            focusedEditor =
                typing && (name == "desktop_type" || literal != nil) && action.continuousID == nil
                && action.focusID == nil
                && (role == "text_field" || role == "search_field")
            let point =
                focusedEditor && literal != nil
                ? (previous.focusedEditor.flatMap { previous.pointerTargets[$0] } ?? keyboardOnly?.point) : nil
            guard let source, sameScope, await live.matches(source, editorAt: point), source == observationFocus,
                !Task.isCancelled
            else { return .retryableObservation("Focus or window changed. No input delivered.") }
            if let keyboardOnly, literal != nil {
                guard focusedEditor, let pid, let window = SkydiveLiveFrames.keyboardWindow(pid: pid),
                    keyboardOnly.windowID == "w-\(window.id)",
                    keyboardOnly.point.map({ window.bounds.contains($0) }) != false,
                    .now < keyboardOnly.expires
                else { return .retryableObservation("No text delivered. The keyboard target changed.") }
                editorWindow = window
            } else if previous.targets?.fresh(in: SkydiveLiveFrames.front()) != true {
                return .retryableObservation("Focus or window changed. No input delivered.")
            }
        }
        // Reuse the window already measured for this input whenever possible.
        // Never derive the scope of a follow-up from the window open *after* dispatch.
        let inputWindow: SkydiveLiveFrames.Window?
        if read || local || source == nil || activation != nil {
            inputWindow = nil
        } else if let editorWindow {
            inputWindow = editorWindow
        } else if windowText, let typingTarget, typingTarget.window.pid == pid {
            // Keep the observed destination during the click's focus transition.
            // Verify the bound window at dispatch, without retargeting the text.
            inputWindow = typingTarget.window
        } else if !referenced.isEmpty, let window = previous?.targets?.window {
            inputWindow = window
        } else if let key {
            inputWindow = key.candidate(front: SkydiveLiveFrames.front(), following: lastInput?.window)
        } else {
            inputWindow = pathWindow ?? baseline?.before.window ?? SkydiveLiveFrames.front()
        }
        let aim = inputWindow.flatMap {
            SkydiveInputFeedback.Target(
                name, fields: fields, window: $0, controls: sameScope ? previous?.pointerTargets ?? [:] : [:])
        }
        var consumed: UUID?
        var keyWindow: SkydiveLiveFrames.Window?
        var directKey: SkydiveWindowKey?
        let keyboardInput = key == nil ? nil : lastInput
        let clickedEditor: Bool
        if name == "desktop_mouse_click", let inputWindow,
            target.map({ $0.current($0.id, front: inputWindow, context: source) }) == true
        {
            clickedEditor = SkydiveWindowTyping.acceptsClick(fields, in: inputWindow)
        } else {
            clickedEditor = false
        }
        func recordInput(_ outcome: SkydiveOutcome) -> SkydiveOutcome {
            switch outcome {
            case .partialGesture, .interruptedBatch:
                // A correction can replace the writer while mouse-up is in flight.
                // Carry only the original window for one scoped inspection.
                if !Task.isCancelled, consumed == targetRevision, live.commandActive,
                    let source, live.current?.id == source, let inputWindow, inputWindow.pid == pid,
                    isCurrent() || permit.canReportRelease(to: self.input)
                {
                    inspectionWindow = inputWindow
                }
                return outcome
            default: break
            }
            if consumed == targetRevision, isCurrent(), !Task.isCancelled {
                if permit === self.input, case .delivered = outcome, let returnedAt {
                    feedback.delivered(aim, context: source, before: baseline?.before, at: returnedAt)
                } else if permit === self.input, case .verified = outcome {
                    resetInputFeedback()
                }
                trackInput(
                    outcome, name: name, fields: fields, pid: pid, window: inputWindow,
                    clickedEditor: clickedEditor,
                    emptyEditor: focusedEditor && previous?.editorValue == .empty ? source : nil)
                if case .retryableObservation = outcome {
                    // Never restore references or pixels. A single read of the original
                    // window can return replacement controls with the refusal.
                    if let keyWindow, keyWindow == inputWindow, sameScope,
                        previous?.targets?.fresh(in: keyWindow) == true, source == live.current?.id,
                        SkydiveLiveFrames.isFront(keyWindow)
                    {
                        inspectionWindow = keyWindow
                    }
                    targetRecovery = inspectionWindow == nil ? .expired : .refresh
                }
            }
            return outcome
        }
        do {
            if !read {
                if let target, target.screen == target.window.bounds,
                    Self.physical.contains(name) || name == "desktop_batch" || name == "desktop_click"
                        || action.frameID != nil,
                    !live.permitsNativePreview(target.window, input: fields)
                {
                    return .retryableObservation("Window changed or point is obscured. No input delivered.")
                }
                // Image pixels have been translated to screen points above. Recheck
                // their document at dispatch. Ordinary coordinates only need this
                // extra AX read if an older point record would otherwise veto them.
                if action.frameID != nil
                    || controlPoints?.allowsControlInput(fields, front: SkydiveLiveFrames.front) == false
                {
                    guard let target, let document = await live.previewBounds(target),
                        self.target?.id == target.id,
                        capture.canUsePreview(
                            target, requestedID: action.frameID, context: live.current?.id,
                            tool: name, fields: fields, document: document)
                    else {
                        return .retryableObservation(
                            "Coordinates expired or outside the current document. No input delivered.")
                    }
                } else if let window = previewWindow,
                    !SkydiveObservedPoints.insideWindow(window, fields: fields, front: SkydiveLiveFrames.front)
                {
                    let rect = window.bounds
                    return .retryableObservation(
                        "Point outside the observed window or window changed. Observed global bounds x=\(rect.minX)..<\(rect.maxX), y=\(rect.minY)..<\(rect.maxY)."
                    )
                }
                guard await permit.wait(), isCurrent(),
                    action.expectedSurface == nil || action.expectedSurface == live.current?.id
                else {
                    return .retryableObservation("Instruction changed before input. Nothing dispatched.")
                }
                if let aim, let target, name != "desktop_mouse_up", referenced.isEmpty,
                    target.screen.contains(aim.point),
                    action.frameID != nil || target.current(target.id, front: inputWindow, context: source)
                {
                    // Speech or a document lookup may span new display frames.
                    // Reuse the published hashes if the display stayed quiet.
                    baseline = await live.inputBaseline(reusing: baseline)
                    // Only a single frame-bound drag has two independently
                    // comparable endpoints. A path or batch cannot use this.
                    let eligible = action.acceptsPreview(.displacedPointer)
                    let destination = name == "desktop_drag" && eligible ? PointerGeometry.xy(fields["to_xy"]) : nil
                    let displaced = await live.displaced(
                        target.id, at: aim.point, destination: destination, hover: name == "desktop_mouse_move",
                        current: baseline,
                        recheck: eligible && (name != "desktop_drag" || destination != nil))
                    guard permit.allowsInput, !Task.isCancelled, isCurrent() else {
                        return .retryableObservation("Instruction changed before input. Nothing dispatched.")
                    }
                    guard self.target?.id == target.id,
                        target.current(target.id, front: SkydiveLiveFrames.front(), context: live.current?.id)
                    else {
                        invalidateScreenshotPoints()
                        return .retryableObservation(
                            "The visual target changed since the preview. No input sent. Reassess the current view.")
                    }
                    if displaced {
                        let canReplace = action.acceptsPreview(.displacedPointer)
                        invalidateScreenshotPoints(displaced: canReplace)
                        if canReplace, let source, source == live.current?.id, SkydiveLiveFrames.isFront(target.window)
                        {
                            // A moving target revokes all point authority. When no replacement
                            // preview is ready, permit one AX read of the original window.
                            inspectionWindow = target.window
                            targetRecovery = .refresh
                        }
                        return canReplace
                            ? .displacedPointer : .retryableObservation("Visual target changed. No input sent.")
                    }
                }
                if let aim, let baseline, let time = baseline.capturedAt, baseline.context == source,
                    feedback.repeats(aim, context: baseline.context, current: baseline.before, capturedAt: time)
                {
                    return .retryableObservation(
                        "The same spot was clicked and a later frame still looks identical. No second click sent. Check the intended effect or use another approach."
                    )
                }
                if let id = action.planID {
                    guard let lease = planWindow, lease.id == id, source != nil, sameScope,
                        source == live.current?.id, source == observationFocus,
                        previous?.targets?.fresh(in: lease.window) == true, SkydiveLiveFrames.isFront(lease.window)
                    else { return .retryableObservation("Plan focus or window changed. No input delivered.") }
                }
                let keyHold: SkydiveKeyHold?
                if name == SkydiveKeyHold.name {
                    guard let source, let inputWindow, let target, target.window == inputWindow,
                        target.current(target.id, front: inputWindow, context: source)
                    else {
                        return .retryableObservation("No key held. The preview expired. Inspect the current view.")
                    }
                    guard
                        lastInput?.pendingFocus == nil, live.commandActive, await live.matches(source),
                        !Task.isCancelled, isCurrent(), permit === self.input, permit.allowsInput,
                        live.current?.id == source, self.target?.id == target.id,
                        let hold = SkydiveKeyPlayer.binding(
                            action, surface: live.current, target: target, front: SkydiveLiveFrames.front())
                    else {
                        return .retryableObservation(
                            "No key held. Inspect the focused, non-editable workspace before holding an arrow.")
                    }
                    keyHold = hold
                } else {
                    keyHold = nil
                }
                if let key {
                    let route = key.route(
                        front: inputWindow, following: keyboardInput?.window,
                        focused: { pid in
                            if let inputWindow, let source, live.permitsKey(in: inputWindow, context: source),
                                SkydiveWindowKey.canDispatch(
                                    inputWindow, followingInput: keyboardInput?.window == inputWindow)
                            {
                                return inputWindow.bounds
                            }
                            return SkydiveLiveFrames.focusedWindowBounds(pid: pid)
                        })
                    guard route != .changed, keyboardInput?.pendingFocus == nil,
                        keyboardInput?.keyboard.map({ draft in
                            draft.matches(
                                context: source, permit: permit,
                                host: live.opaqueHost(in: draft.target.window, context: source))
                        }) != false
                    else {
                        // Keep the original binding. A refused key cannot make
                        // another window eligible on a subsequent attempt.
                        return .retryableObservation("KEY_TARGET_CHANGED No key sent. Input target changed.")
                    }
                    if route == .direct { directKey = key }
                }
                // The desktop rejects duplicate call IDs at dispatch. Equal
                // arguments can represent distinct actions on a changed surface.
                invalidateScreenshotPoints()
                consumed = targetRevision
                lastInput = nil
                observed = nil
                if let activation,
                    let result = await activation.activateIfExact(
                        fields: fields,
                        valid: {
                            permit === self.input && permit.allowsInput && isCurrent() && !Task.isCancelled
                                && consumed == targetRevision
                        })
                {
                    returnedAt = .now
                    previewWindow = nil
                    return recordInput(result)
                }
                if let keyHold, let inputWindow {
                    let began = ContinuousClock.now
                    var timing: SkydiveHoldTiming?
                    var interim: SkydiveLiveObserver.MotionSample?
                    var sample: SkydiveKeyPlayer.Sample?
                    if action.anticipateMotion == true, let motion,
                        motion.origin.id == source, motion.origin.window == inputWindow
                    {
                        sample = { [weak self, revision = targetRevision] pressedAt in
                            guard let self, self.input === permit, permit.allowsInput, self.targetRevision == revision,
                                let reading = await self.live.motionSample(since: pressedAt, origin: motion.origin),
                                self.input === permit, permit.allowsInput, self.targetRevision == revision,
                                !Task.isCancelled, let captured = reading.signature.sample.capturedAt
                            else { return }
                            let remaining = keyHold.durationMS - Int((captured - pressedAt) / .milliseconds(1))
                            guard remaining > 0, await motion.onSample(reading.preview, remaining), !Task.isCancelled
                            else { return }
                            interim = reading
                        }
                    }
                    let watch = live.watchMotion(on: source, in: inputWindow)
                    let result = await SkydiveKeyPlayer.play(
                        keyHold, window: inputWindow, permit: permit,
                        valid: {
                            permit.allowsInput && isCurrent() && !Task.isCancelled && consumed == targetRevision
                                && live.commandActive && source == live.current?.id && watch?.shouldRelease != true
                        }, pointer: client.onPointer, sample: sample, leadMS: lookAhead.lead(on: source),
                        timing: { timing = $0 })
                    returnedAt = .now
                    if let timing, let source, permit === self.input, consumed == targetRevision,
                        isCurrent(), !Task.isCancelled
                    {
                        holdReceipt = (timing, began, source, inputWindow, interim, watch?.track)
                    }
                    switch result {
                    case .busy:
                        return recordInput(.retryableObservation("No key held. Another keyboard input is active."))
                    case .rejected:
                        return recordInput(
                            .retryableObservation("No key held. Check foreground focus and input access."))
                    case .interrupted, .releasedForSpeech:
                        let current = permit.acceptsKeyRelease(
                            current: self.input, isCurrent: isCurrent(), speechBegan: result == .releasedForSpeech)
                        return recordInput(
                            SkydiveKeyPlayer.interruption(
                                sameTurn: current && !Task.isCancelled && live.commandActive
                                    && consumed == targetRevision,
                                sameWindow: SkydiveLiveFrames.isFront(inputWindow)))
                    case .delivered:
                        let change = await live.inputChange(since: baseline)
                        return recordInput(.delivered("Keys released." + (change.map { " " + $0 } ?? "")))
                    }
                }
                if nativeEligible, let window = inputWindow, window.pid == pid, let source {
                    func current() -> Bool {
                        permit === self.input && permit.allowsInput && isCurrent() && !Task.isCancelled
                            && consumed == targetRevision && live.commandActive && live.current?.id == source
                    }
                    func dispatch(_ step: SkydiveNativeInput, until deadline: ContinuousClock.Instant? = nil) async
                        -> SkydiveOutcome
                    {
                        await step.perform(in: window, permit: permit, pointer: client.onPointer) {
                            guard current(), deadline.map({ .now < $0 }) != false else { return false }
                            if case .pointer = step { return true }
                            return live.permitsKey(in: window, context: source)
                                && keyboardInput?.keyboard?.target.uninterrupted("w-\(window.id)", front: window)
                                    != false
                        }
                    }
                    if let batch = SkydiveNativeBatch(
                        entries, fields: fields, in: window, literal: focusedEditor ? literal : nil, firstKey: directKey
                    ) {
                        let result = await batch.run(
                            valid: current,
                            completed: {
                                if current() { nativeBatchDispatched = true }
                            },
                            dispatch: { await dispatch($0, until: $1) })
                        returnedAt = .now
                        return recordInput(result)
                    }
                    let step: SkydiveNativeInput?
                    if name == "desktop_type", focusedEditor, let literal {
                        step = .literal(literal)
                    } else if name == "desktop_press", let directKey {
                        step = .key(directKey)
                        keyWindow = window
                    } else {
                        step = SkydiveNativePointer(name, fields: fields, in: window).map(SkydiveNativeInput.pointer)
                    }
                    if let step {
                        let result = await dispatch(step)
                        returnedAt = .now
                        return recordInput(result)
                    }
                }
                if windowText, let id = fields["window_id"] as? String {
                    guard action.continuousID == nil, action.planID == nil, action.frameID == nil,
                        action.focusID == nil,
                        let text = fields["text"] as? String, let typingTarget, typingTarget.window == inputWindow
                    else {
                        return .retryableObservation(
                            "EDITOR_CLICK_REQUIRED No text delivered. Click inside the intended text field before typing."
                        )
                    }
                    func validEditor() -> Bool {
                        permit === self.input && permit.allowsInput && isCurrent() && !Task.isCancelled
                            && consumed == targetRevision && source == live.current?.id
                    }
                    let result: SkydiveOutcome
                    if let source, text.utf16.count <= 256,
                        live.permitsClickedEditor(in: typingTarget.window, context: source),
                        SkydiveWindowKey.canDispatch(typingTarget.window, followingInput: true)
                    {
                        result = SkydiveWindowTyping.typeLiteral(text, in: typingTarget.window) {
                            validEditor() && typingTarget.uninterrupted(id, front: typingTarget.window)
                        }
                    } else {
                        result = await typingTarget.insert(text, id: id, valid: validEditor)
                    }
                    returnedAt = .now
                    let receipt = recordInput(result)
                    if case .delivered = result, let returnedAt, consumed == targetRevision, isCurrent() {
                        if let source, source == live.current?.id, permit === self.input, permit.allowsInput,
                            !Task.isCancelled, lastInput != nil
                        {
                            lastInput?.keyboard = .init(
                                target: .init(window: typingTarget.window, clicked: returnedAt),
                                context: source, permit: permit,
                                host: live.opaqueHost(in: typingTarget.window, context: source))
                        }
                        client.onPointer?(.init(.typing))
                    }
                    return receipt
                }
            }
            if let paths, let window = pathWindow {
                return recordInput(await perform(paths, in: window, source: source, baseline: baseline))
            }
            if name == "desktop_press", directKey != nil {
                return recordInput(.retryableObservation("KEY_TARGET_CHANGED No key sent. Input target changed."))
            }
            // Resolve a named key destination once, immediately before dispatch.
            // An explicit destination always wins. Never resend a key on failure.
            var wire = args
            if name == "desktop_press", fields["window_id"] == nil, let app = fields["app"] as? String,
                let window = SkydiveLiveFrames.front().flatMap({
                    SkydiveLiveFrames.matchesForeground(app, window: $0) ? $0 : nil
                }) ?? SkydiveLiveFrames.keyboardWindow(for: app), window.pid == pid,
                let scoped = Self.focusedKeyArguments(fields, window: window, catalog: catalog)
            {
                wire = scoped
                keyWindow = window
            } else if name == "desktop_press", let inputWindow, fields["app"] == nil,
                fields["window_id"] as? String == "w-\(inputWindow.id)"
            {
                keyWindow = inputWindow
            }
            let pushed: SkydiveMCPControls?
            if initialPlan, action.planWait == nil, name == "desktop_snapshot",
                let window = planWindow?.window, window.pid == pid, let opening,
                opening.matches(window: window, surface: live.current, revision: live.sceneRevision)
            {
                pushed = opening.controls
            } else if name == "desktop_snapshot", nativeEligible, lastInput == nil, recovery == nil, let opening,
                let front = SkydiveLiveFrames.front(), front.pid == pid,
                opening.serves(
                    fields, window: front, surface: live.current, revision: live.sceneRevision,
                    keyboard: { SkydiveLiveFrames.keyboardWindow(pid: front.pid) })
            {
                pushed = opening.controls
            } else {
                pushed = nil
            }
            let bytes: Data?
            if pushed == nil {
                let semanticButton =
                    name == "desktop_click" && sameScope && source == live.current?.id
                    && previous?.canPressButton(fields, in: SkydiveLiveFrames.front()) == true
                bytes = try await client.call(
                    name, arguments: wire, semantic: focusedEditor || semanticButton, permit: read ? nil : permit)
            } else {
                bytes = nil
            }
            returnedAt = .now
            if name == "desktop_focus_window" || name == "desktop_launch" { previewWindow = nil }
            if observing {
                let single = fields["first"] as? Bool == true || fields["last"] as? Bool == true || fields["nth"] != nil
                let prior = lastInput
                let front = SkydiveLiveFrames.front()
                let snapshot = name == "desktop_find" ? client.snapshot : nil
                let expected = prior.flatMap { input -> String? in
                    guard input.pid == pid, input.window == nil || input.window == front,
                        input.pendingFocus == nil || input.pendingFocus == source
                    else { return nil }
                    return input.text
                }
                let next: SkydiveMCPControls
                if let pushed {
                    next = pushed
                } else if let bytes {
                    next = try await Task.detached(priority: .userInitiated) {
                        try SkydiveMCPControls(
                            bytes, command: String(name.dropFirst(8)), pid: pid, single: single,
                            expectedInput: expected,
                            frontWindow: front?.pid == pid ? front : nil,
                            forPlan: action.planID != nil, snapshot: snapshot)
                    }.value
                } else {
                    return invalid
                }
                try Task.checkCancellation()
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return invalid }
                if boundRead {
                    guard let focus = action.focusID, let recovery, next.targets?.window == recovery,
                        await live.matches(focus), SkydiveLiveFrames.isFront(recovery), !Task.isCancelled
                    else { return .blocked("Foreground changed during the observation.") }
                }
                // No model-generated text, control name or different editor can
                // release the write barrier. Compare only the native field value.
                var result = next.outcome
                if name == "desktop_snapshot", let pending = prior?.pendingFocus, pending == source, let front,
                    next.targets?.window == front, next.editorValue == .matchesInput,
                    case .verified(let controls) = next.outcome, isCurrent(), !Task.isCancelled
                {
                    let matches = boundRead ? action.focusID == pending : await live.matches(pending)
                    if matches, SkydiveLiveFrames.isFront(front), isCurrent(), !Task.isCancelled {
                        lastInput = nil
                        result = .inputObserved(controls)
                    }
                }
                if action.planID == nil, name == "desktop_snapshot", let front, front.pid == pid,
                    case .verified(let text) = result,
                    let notice = front.obstruction(focused: SkydiveLiveFrames.focusedWindowBounds(pid: front.pid)),
                    text.utf8.count + notice.utf8.count < 64 * 1024
                {
                    result = .verified(notice + "\n" + text)
                }
                if let id = action.planID, let page = next.planPage {
                    guard let lease = planWindow, lease.id == id,
                        next.targets?.window == lease.window,
                        let source, await live.matches(source), planWindow?.id == id,
                        SkydiveLiveFrames.isFront(lease.window), source == live.current?.id,
                        isCurrent(), !Task.isCancelled
                    else { return .retryableObservation("Plan window changed during the observation.") }
                    if pushed != nil {
                        guard
                            opening?.matches(window: lease.window, surface: live.current, revision: live.sceneRevision)
                                == true
                        else { return .retryableObservation("The observed controls changed. No input delivered.") }
                        client.resetPointerTargets(next.pointerTargets)
                    }
                    let response = SkydivePlanPage(
                        text: page.text, controls: page.controls, complete: page.complete, focusID: source,
                        waitMilliseconds: page.verifiedWait(action.planWait, elapsed: readyAt))
                    let data = try JSONEncoder().encode(response)
                    guard data.count <= 64 * 1024 else {
                        return .retryableObservation("The control list was too large to bind safely.")
                    }
                    let encoded = String(decoding: data, as: UTF8.self)
                    if case .inputObserved = result {
                        result = .inputObserved(encoded)
                    } else {
                        result = .verified(encoded)
                    }
                }
                if let targets = next.targets {
                    controlPoints = targets
                    if previewWindow != nil { previewWindow = targets.window }
                }
                observed = next
                if source == live.current?.id { observationFocus = source }
                return result
            }
            guard let bytes else { return invalid }
            if name == "desktop_batch" {
                let commands = fields["commands_json"] as? String
                let read = BatchRead(commands)
                let front = read == nil ? nil : SkydiveLiveFrames.front()
                let receiptTime = returnedAt
                let change = await live.inputChange(since: baseline, at: aim?.point)
                let reply = try await Task.detached(priority: .userInitiated) {
                    guard let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                        result["command"] as? String == "batch", result["ok"] as? Bool == true,
                        let body = result["data"]
                    else { throw SkydiveMCPCatalog.Problem.invalid }
                    return try Self.batchResult(
                        body, change: change, read: read, front: front?.pid == pid ? front : nil, commands: commands)
                }.value
                if !Task.isCancelled, isCurrent(), consumed == targetRevision, returnedAt == receiptTime {
                    for event in reply.inputEvents { client.onPointer?(event) }
                }
                guard let observation = reply.observation, let front, !Task.isCancelled, isCurrent(),
                    consumed == targetRevision, returnedAt == receiptTime
                else { return recordInput(reply.receipt) }
                // A final native snapshot can reveal a newly focused field. Confirm
                // it under the current focus lease, never the one before the batch.
                var snapshotFocus: UUID?
                if observation.controls.focusedEditor != nil, let focus = live.current?.id,
                    observation.controls.targets?.fresh(in: front) == true, await live.matches(focus)
                {
                    snapshotFocus = focus
                }
                guard !Task.isCancelled, isCurrent(), consumed == targetRevision, returnedAt == receiptTime,
                    SkydiveLiveFrames.isFront(front)
                else { return reply.receipt }
                observationFocus = snapshotFocus
                observed = observation.controls
                controlPoints = observation.controls.targets
                if previewWindow != nil, let controlPoints { previewWindow = controlPoints.window }
                return observation.outcome
            }
            guard let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                result["ok"] as? Bool == true, let body = result["data"]
            else { return invalid }
            if name == "desktop_list_windows", let rows = body as? [[String: Any]] {
                let front = SkydiveLiveFrames.front()
                if source == live.current?.id, isCurrent(), !Task.isCancelled {
                    listedWindow = SkydiveWindowControl(listed: rows, front: front, context: source)
                }
                return .verified(try SkydiveWindowControl.summary(rows, front: front))
            }
            if let activation {
                guard let title = try await SkydiveDesktop.waitForActivation(activation.foregroundName) else {
                    return .uncertain(L10n.text("未能确认应用已置前", "Couldn’t verify the foreground app."))
                }
                return try Self.toolResult(body, foreground: title)
            }
            if name == "desktop_trace_show" {
                guard let summary = Self.traceSummary(body) else { return invalid }
                return .verified(summary)
            }
            let change = await live.inputChange(since: baseline, at: aim?.point)
            return try recordInput(Self.toolResult(body, change: change))
        } catch {
            if observing {
                guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    return invalid
                }
            }
            if name == "desktop_trace_show" {
                return .blocked(L10n.text("没有可读取的临时操作记录。", "No temporary event trace is available."))
            }
            if read { return Self.readFailure(error, action: action) }
            // A rejected capability does not invalidate a still-visible control's
            // position. Keep its original expiry. Never restore refs or images.
            if let refusal = error as? MCPRefusal, let previous, sameScope, consumed == targetRevision,
                let source, live.current?.id == source, !Task.isCancelled,
                let points = previous.remainingPoints(after: refusal, action: action, front: SkydiveLiveFrames.front())
            {
                controlPoints = points
            }
            return recordInput(Self.inputFailure(error, action: action))
        }
    }

    static func focusedKeyArguments(
        _ fields: [String: Any], window: SkydiveLiveFrames.Window, catalog: SkydiveMCPCatalog
    ) -> Data? {
        guard fields["window_id"] == nil, fields["app"] is String else { return nil }
        var scoped = fields
        scoped.removeValue(forKey: "app")
        scoped["window_id"] = "w-\(window.id)"
        guard let data = try? JSONSerialization.data(withJSONObject: scoped, options: .sortedKeys),
            catalog.accepts("desktop_press", arguments: data)
        else { return nil }
        return data
    }

    private func trackInput(
        _ outcome: SkydiveOutcome, name: String, fields: [String: Any], pid: pid_t?,
        window: SkydiveLiveFrames.Window?, clickedEditor: Bool, emptyEditor: UUID?
    ) {
        if case .focusOnly = outcome {
            inspectionWindow = window
            return
        }
        if let window, window.pid == pid {
            if clickedEditor, let returnedAt {
                switch outcome {
                case .delivered, .verified:
                    windowTyping = .init(window: window, clicked: returnedAt)
                default: break
                }
            }
            switch outcome {
            case .delivered: inspectionWindow = window
            case .retryableObservation:
                if fields["ref_id"] != nil || name == "desktop_batch" { inspectionWindow = window }
            default: break
            }
        }
        guard let pid, name == "desktop_type" || name == "desktop_set_value",
            let text = (fields["text"] ?? fields["value"]) as? String, !text.isEmpty
        else { return }
        switch outcome {
        case .verified, .delivered:
            lastInput = LastInput(pid: pid, text: text, window: window, webRef: fields["ref_id"] as? String)
        case .partialInput, .uncertain:
            guard name == "desktop_type", let window, window.pid == pid else { return }
            inspectionWindow = window
            guard fields["interval_ms"] == nil, text.rangeOfCharacter(from: .controlCharacters) == nil else { return }
            let pending = emptyEditor == live.current?.id ? emptyEditor : nil
            if case .uncertain = outcome, pending == nil { return }
            lastInput = LastInput(pid: pid, text: text, window: window, pendingFocus: pending)
        default: break
        }
    }

    static func readFailure(_ error: any Error, action: SkydiveAction) -> SkydiveOutcome {
        let reason = SkydiveMCPResponse.readFailure(error)
        guard !Task.isCancelled, action.continuousID == nil, action.focusID == nil,
            SkydiveMCPResponse.canRefineObservation(error)
        else { return .blocked(reason) }
        let code = (error as? MCPRefusal).map { $0.rawValue + " " } ?? ""
        return .retryableObservation(code + reason)
    }

    /// Only a structured refusal certifies that the proposed input never ran.
    /// A transport timeout has no such proof. Leave the next decision to the planner.
    static func inputFailure(_ error: any Error, action: SkydiveAction) -> SkydiveOutcome {
        if error is SkydiveInputPermit.Withdrawn {
            return .retryableObservation("Speech changed before dispatch. No input was sent.")
        }
        let batch = action.target == "desktop_batch"
        if action.target == "desktop_type", let typing = error as? MCPTypingFailure {
            switch typing {
            case .focusOnly:
                return .focusOnly(L10n.text("输入框未获得焦点，未发送文字。", "The field did not take focus. No text was sent."))
            case .incomplete(let confirmed, let requested):
                return .partialInput(confirmed: confirmed, requested: requested)
            }
        }
        if let failure = error as? MCPUnconfirmedFailure, failure.focusOnly, !batch {
            return .focusOnly(
                L10n.text("仅尝试切换焦点，未开始实际输入。", "Only focus was requested. Physical input did not start."))
        }
        if let refusal = error as? MCPRefusal {
            if action.continuousID == nil, refusal.canReviseProposal(batch: batch) {
                return .retryableObservation(refusal.rawValue + " " + refusal.message)
            }
            return .blocked(refusal.message)
        }
        if let code = SkydiveMCPResponse.unconfirmedCode(error) { return .uncertain(code) }
        return .uncertain(L10n.text("无法核实操作结果，未重试", "Could not verify the action. Nothing was retried."))
    }

    /// A delivery receipt can still require a read. Never turn an uncertain mutation
    /// into a retryable lookup or issue another write from the desktop.
    /// The bundled MCP supports endpoint drags only. Keep a multipoint gesture
    /// atomic in the foreground adapter, with the same lifecycle and live evidence.
    private func perform(
        _ paths: SkydiveDragPaths, in window: SkydiveLiveFrames.Window, source: UUID?,
        baseline: SkydiveLiveObserver.InputBaseline?
    ) async -> SkydiveOutcome {
        let points = paths.points.map { $0.map { CGPoint(x: $0[0], y: $0[1]) } }
        let began = ContinuousClock.now
        let finish = client.willCall?("desktop_drag", nil)
        let result = await SkydiveGesturePlayer.play(
            points, durationMS: paths.durationMS, adaptive: paths.adaptive, window: window, permit: input,
            pointer: client.onPointer)
        returnedAt = .now
        let elapsed = Int((ContinuousClock.now - began) / .milliseconds(1))
        switch result {
        case .rejected:
            finish?(false, elapsed, L10n.text("手势未开始。", "No gesture started."))
            return .retryableObservation("No gesture started. Check foreground, points, duration and input access.")
        case .interrupted(let count, let started):
            finish?(
                false, elapsed,
                L10n.text("已完成 \(count)/\(points.count) 段。", "\(count)/\(points.count) paths completed."))
            guard !Task.isCancelled, let source, await live.matches(source), !Task.isCancelled,
                SkydiveLiveFrames.isFront(window), !CGEventSource.buttonState(.combinedSessionState, button: .left)
            else { return .uncertain("Interrupted after \(count) complete gestures. The next gesture may be partial.") }
            return .partialGesture(completed: count, started: started, total: points.count)
        case .delivered(let count):
            finish?(true, elapsed, L10n.text("已下发 \(count) 段。", "\(count) paths dispatched."))
            let change = await live.inputChange(since: baseline)
            return .delivered("\(count) pointer paths released in \(elapsed) ms." + (change.map { " " + $0 } ?? ""))
        }
    }

    static func toolResult(_ body: Any, foreground: String? = nil, change: String? = nil) throws -> SkydiveOutcome {
        if let values = body as? [String: Any], let delivery = values["disposition"] as? [String: Any],
            delivery["delivery"] as? String != "delivered_verified",
            delivery["delivery"] as? String != "delivered_unverified"
        {
            if delivery["delivery"] as? String == "not_delivered", delivery["retry"] as? String == "safe" {
                return .retryableObservation(
                    L10n.text("未发送操作，请查看当前状态。", "No input delivered. Check whether the goal is already satisfied."))
            }
            return .uncertain(
                L10n.text("操作结果待核实，请重新观察，勿重复操作", "Check the result with a fresh read. Do not repeat the action."))
        }
        let evidence: Any = foreground.map { ["foreground": $0, "result": body] } ?? body
        let output = try JSONSerialization.data(withJSONObject: evidence, options: [.fragmentsAllowed, .sortedKeys])
        let prefix = change.map { "Window changes sampled during input (x,y,w,h): " + $0 + "\n" } ?? ""
        let text = String((prefix + String(decoding: output, as: UTF8.self)).prefix(2200))
        if let values = body as? [String: Any], let disposition = values["disposition"] as? [String: Any],
            disposition["delivery"] as? String == "delivered_unverified"
        {
            return .delivered(text)
        }
        return .verified(text)
    }

    /// Ongoing narration can only act on current observations. Prohibit global
    /// shortcuts, absolute mouse positions, and retargeting another surface.
    static func inCurrentWindow(_ name: String, fields: [String: Any]) -> Bool {
        guard SkydiveAction.continuousTools.contains(name),
            fields["surface"] == nil || fields["surface"] as? String == "window",
            Set(fields.keys).isDisjoint(with: ["app", "window_id", "from_xy", "to_xy", "xy", "window_xy"])
        else { return false }
        switch name {
        case "desktop_snapshot": return true
        case "desktop_drag": return fields["from"] is String && fields["to"] is String
        default: return fields["ref_id"] is String
        }
    }

    /// Keep raw arguments, window titles and other event metadata out of model context.
    private static func traceSummary(_ value: Any) -> String? {
        guard let trace = value as? [String: Any], let events = trace["events"] as? [[String: Any]] else { return nil }
        let keys = ["event", "command", "ok", "ts_ms", "duration_ms"]
        let summary: [String: Any] = [
            "events": events.suffix(12).map { event in event.filter { keys.contains($0.key) } },
            "total_events": trace["total_events"] as? Int ?? events.count,
            "truncated": events.count > 12 || trace["truncated"] as? Bool == true,
        ]
        guard let bytes = try? JSONSerialization.data(withJSONObject: summary, options: .sortedKeys) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func traceDestination(_ requested: String?) -> URL? {
        destination(requested ?? "Skydive-\(UUID()).html", suffix: "html")
    }

    static func destination(_ path: String, suffix: String) -> URL? {
        guard !path.isEmpty, path.utf8.count < 4096,
            path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
            !path.split(separator: "/").contains(".."), !path.hasSuffix("/")
        else { return nil }
        let destination: URL
        if path.hasPrefix("/") || path.hasPrefix("~/") {
            destination = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: false)
        } else {
            guard !path.contains("/"),
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            else { return nil }
            destination = downloads.appendingPathComponent(path)
        }
        guard destination.pathExtension.lowercased() == suffix, !destination.lastPathComponent.hasPrefix(".")
        else { return nil }
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        return parent.appendingPathComponent(destination.lastPathComponent)
    }

    private func exportTrace(_ fields: [String: Any], isCurrent: SkydiveDesktop.CurrentTurn) async -> SkydiveOutcome {
        let files = FileManager.default
        let invalid = SkydiveOutcome.blocked(L10n.text("请选择新的 HTML 文件。", "Choose a new HTML file."))
        guard !Task.isCancelled, isCurrent(), let target = Self.traceDestination(fields["out"] as? String),
            !files.fileExists(atPath: target.path)
        else { return invalid }
        // The upstream exporter replaces existing destinations. Stage in a private directory and
        // publish only a verified events-only file, without replacing anything at the chosen path.
        do {
            let directory = try client.temporaryRoot().appending(path: "trace-\(UUID())", directoryHint: .isDirectory)
            try files.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: directory) }
            let temporary = directory.appending(path: "events.html")
            var arguments = fields
            arguments["out"] = temporary.path
            let data = try await client.call(
                "desktop_trace_export", arguments: JSONSerialization.data(withJSONObject: arguments))
            guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                envelope["ok"] as? Bool == true, let body = envelope["data"] as? [String: Any],
                body["path"] as? String == temporary.path, body["screenshots_embedded"] as? Int == 0,
                body["screenshots_skipped"] as? Int == 0, !Task.isCancelled, isCurrent(),
                Self.traceDestination(target.path) == target
            else { return invalid }
            try files.moveItem(at: temporary, to: target)
            return .verified(L10n.text("已导出操作记录", "Event trace exported") + "\n" + target.path)
        } catch {
            return .blocked(
                L10n.text("未能导出临时操作记录，请检查会话和保存位置。", "Could not export events. Check the session and destination."))
        }
    }
}

/// A new result owns exactly the references shown to the model. Never combine two snapshots.
struct SkydiveMCPControls: Sendable {
    struct Reservation: Sendable {
        let command: UUID
        let focus: UUID
        let created = ContinuousClock.now
        var expires: ContinuousClock.Instant { created + .seconds(2) }

        func matches(_ command: UUID, focus: UUID?, now: ContinuousClock.Instant = .now) -> Bool {
            self.command == command && self.focus == focus && created <= now && now < expires
        }
    }

    private enum Priority: Int, CaseIterable {
        case focused, selected, editorInsideFocus, insideFocus, editor, other
    }

    let pid: pid_t?
    let reservation: Reservation?
    private(set) var pointerTargets = [String: CGPoint]()
    let outcome: SkydiveOutcome
    private(set) var targets: SkydiveObservedPoints?
    private(set) var labels = [String: String]()
    private(set) var nonTextControls = Set<String>()
    private var buttons = Set<String>()
    private var buttonWindow: SkydiveLiveFrames.Window?

    /// A single named accessibility button has its own press action. Never
    /// change transport for coordinate clicks, modified clicks or a group.
    func canPressButton(_ fields: [String: Any], in front: SkydiveLiveFrames.Window?) -> Bool {
        guard let front, buttonWindow == front, fields.count == 1, let ref = fields["ref_id"] as? String else {
            return false
        }
        return buttons.contains(ref)
    }
    private(set) var focusedEditor: String?
    // A panel or missing bounds can obscure a focused editor. This is never a click
    // target and requires a separate live keyboard check before insertion.
    private(set) var keyboardOnlyEditor:
        (ref: String, windowID: String, point: CGPoint?, expires: ContinuousClock.Instant)?
    enum EditorValue { case empty, matchesInput, other }
    private(set) var editorValue: EditorValue?
    private(set) var planPage: SkydivePlanPage?

    func remainingPoints(after refusal: MCPRefusal, action: SkydiveAction, front: SkydiveLiveFrames.Window?)
        -> SkydiveObservedPoints?
    {
        guard [.invalidArguments, .targetActionUnsupported, .targetNotEditable, .unsupported].contains(refusal),
            action.target != "desktop_batch", action.continuousID == nil, action.focusID == nil,
            let data = action.arguments, let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let ref = args["ref_id"] as? String, labels[ref] != nil,
            let targets, targets.fresh(in: front)
        else { return nil }
        return targets
    }

    /// Priority sorting flattens the AX tree. Preserve the nearest named container for
    /// ambiguous controls, even through anonymous wrappers. Never inherit field values.
    private static let containers: Set<String> = [
        "group", "radiogroup", "toolbar", "tabgroup", "list", "table", "outline", "menu", "section", "region",
    ]

    private static func container(_ node: SkydiveObservation.Node) -> String? {
        guard containers.contains(node.role), !node.hasAny(["editable"]), let name = node.name else { return nil }
        let title = name.prefix(48).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? nil : title
    }

    init(
        _ bytes: Data, command: String, pid: pid_t?, single: Bool = false, expectedInput: String? = nil,
        frontWindow: SkydiveLiveFrames.Window? = nil, reservation: Reservation? = nil, forPlan: Bool = false,
        snapshot: PointerGeometry.Snapshot? = nil
    ) throws {
        self.pid = pid
        self.reservation = reservation
        let observation: SkydiveObservation
        do {
            observation = try SkydiveObservation.decode(bytes, command: command, allowLimitedFind: true)
        } catch SkydiveAccessibility.Problem.unproven {
            outcome = .blocked(L10n.text("无法确认窗口身份，已停止操作", "Couldn’t confirm the window’s identity."))
            return
        } catch SkydiveAccessibility.Problem.incomplete {
            outcome = .retryableObservation(
                L10n.text("控件树不完整，请缩小查找范围", "Incomplete control tree. Narrow the search."))
            return
        }

        var stack = [(node: SkydiveObservation.Node, insideFocus: Bool, container: String?)]()
        if command == "snapshot", let tree = observation.tree, observation.complete == true {
            stack.append((tree, false, nil))
        } else if command == "find" {
            // count, first/last/nth and list searches return different envelopes in v1.4.1.
            if let count = observation.count, count >= 0 {
                outcome = .verified(L10n.text("匹配数量 \(count)", "Matches \(count)"))
                return
            }
            if let matches = observation.matches, let total = observation.totalMatches,
                total >= matches.count, observation.truncated == true || total == matches.count
            {
                for match in matches.reversed() { stack.append((match, false, nil)) }
            } else if let match = observation.match {
                stack.append((match, false, nil))
            } else if !single {
                throw SkydiveMCPCatalog.Problem.invalid
            }
            if stack.isEmpty {
                var message = L10n.text("未找到匹配控件，请更换查找条件", "No matches. Try different search criteria.")
                let roles = (observation.rolesPresent ?? []).filter {
                    $0.wholeMatch(of: #/[a-zA-Z][a-zA-Z0-9_-]{0,31}/#) != nil
                }
                if !roles.isEmpty {
                    message += L10n.text(" 可用角色 ", " Available roles ") + roles.prefix(12).joined(separator: ", ")
                }
                outcome = .retryableObservation(message)
                return
            }
        } else {
            throw SkydiveMCPCatalog.Problem.invalid
        }

        // A large sidebar can fill the entire budget before the editor is reached.
        // Group by real AX states, retaining traversal order within each group.
        typealias Item = (
            node: SkydiveObservation.Node, ref: String, actions: [String], label: String, container: String?
        )
        var seenLabels = Set<String>()
        var repeatedLabels = Set<String>()
        var planLabels = [String: Int]()
        var planNames = [String: Int]()
        let scrollRoles = SkydivePlanPage.Control.scrollRoles
        var scrollCount = 0
        var planControls = [SkydivePlanPage.Control]()
        var groups = [[Item]](repeating: [], count: Priority.allCases.count)
        let source = frontWindow.flatMap {
            command == "snapshot" && observation.window?.id == "w-\($0.id)" && $0.pid == pid ? $0 : nil
        }
        buttonWindow = command == "find" && frontWindow?.pid == pid ? frontWindow : source
        let pressable = snapshot?.clickableButtons(observation.snapshotId, in: buttonWindow) ?? []
        // Drafts expose only revocable references. Keep their positions local for
        // pointer animation, even if focus changes before the first command.
        var layout = reservation == nil ? source.map { SkydiveLayout(window: $0) } : nil
        var editorCount = 0
        var partial = observation.truncated == true
        var missingSubtree = false
        while let (node, insideFocus, container) = stack.popLast() {
            guard node.visible, !node.hasAny(["disabled", "busy", "invalid"]) else { continue }
            if forPlan, node.subtreeTruncated == true || (node.childrenCount ?? 0) > (node.children?.count ?? 0) {
                missingSubtree = true
            }
            layout?.observe(node)
            // A focused container may have no reference. Carry its scope through
            // passive wrappers, without giving its descendants a focused state.
            let focused = node.hasAny(["focused"])
            if focused, SkydivePlanPage.Control.editorRoles.contains(node.role) {
                editorCount += 1
            }
            let scoped = insideFocus || (focused && node.role != "window" && node.role != "application")
            let childScope = Self.container(node) ?? container
            for child in (node.children ?? []).reversed() { stack.append((child, scoped, childScope)) }
            guard node.interactive != false, !node.hasAny(["readonly"]),
                let ref = node.ref(in: observation.snapshotId)
            else { continue }
            if node.role == "statictext", node.interactive != true, node.availableActions?.contains("Click") != true {
                continue
            }
            let actions = node.capabilities
            let editor =
                node.role == "textfield" || node.hasAny(["editable"])
                || actions.contains("type") || actions.contains("set_value")
            let priority: Priority
            if focused {
                priority = .focused
            } else if node.hasAny(["selected"]) {
                priority = .selected
            } else if insideFocus {
                priority = editor ? .editorInsideFocus : .insideFocus
            } else {
                priority = editor ? .editor : .other
            }
            let title = SkydiveObservation.Node.rowLabel(node) ?? node.name ?? ""
            if forPlan {
                planLabels[node.role + "\0" + title, default: 0] += 1
                if scrollRoles.contains(node.role) { scrollCount += 1 }
                if !title.isEmpty { planNames[title, default: 0] += 1 }
            }
            guard groups[priority.rawValue].count < 60 else {
                partial = true
                continue
            }
            let label = title.prefix(96).split(whereSeparator: \.isNewline).joined(separator: " ")
            if !seenLabels.insert(label).inserted { repeatedLabels.insert(label) }
            groups[priority.rawValue].append((node, ref, actions, label, container))
        }

        var lines = [String]()
        let notice = L10n.text("仅显示部分控件，可缩小查找范围", "Partial list. Narrow the search for other controls.")
        // A modal can be on top even when AX reports the underlying window as focused.
        // Keep the inspected window distinct from the destination of foreground input.
        var header = ""
        if command == "snapshot", let window = observation.window, let id = window.id,
            id.wholeMatch(of: #/w-[0-9]{1,10}/#) != nil
        {
            header = "Window " + id
            if let title = SkydiveFocusContext.Info.brief(window.title, limit: 96) { header += " " + title }
            if let frontWindow, id != "w-\(frontWindow.id)" {
                let box = frontWindow.bounds.integral
                let bounds = [box.minX, box.minY, box.width, box.height].map { String(Int($0)) }.joined(separator: ",")
                header +=
                    "\nFrontmost window is w-\(frontWindow.id), bounds [\(bounds)] (x,y,w,h). The inspected window is behind it."
            }
            header += "\n"
        }
        let regions = layout?.summary ?? ""
        if !regions.isEmpty { header += regions + "\n" }
        var remaining = 2200 - notice.count - header.count
        for (node, ref, actions, label, container) in groups.joined() {
            let scope: String
            if let container, container != label, label.isEmpty || repeatedLabels.contains(label) {
                scope = " [in \(container)]"
            } else {
                scope = ""
            }
            let states = ["focused", "selected", "checked", "expanded", "collapsed"].filter { node.hasAny([$0]) }
            let suffix = states.isEmpty ? "" : " [\(states.joined(separator: ","))]"
            let hints = actions.isEmpty ? "" : " [can \(actions.prefix(4).joined(separator: ","))]"
            // Compare within this turn and process, without exposing any current field value.
            var readback = ""
            if node.hasAny(["focused"]), let value = node.value,
                actions.contains("type") || actions.contains("set_value") || node.hasAny(["editable"])
                    || ["textfield", "textarea", "combobox"].contains(node.role)
            {
                if value.isEmpty {
                    readback = " [empty]"
                } else if let expectedInput {
                    if value == expectedInput {
                        readback = " [value matches last input]"
                    } else if value.contains(expectedInput) {
                        readback = " [value contains last input] [extra text present, not an exact match]"
                    } else if expectedInput.hasPrefix(value) {
                        readback =
                            " [value matches first \(value.utf16.count) of \(expectedInput.utf16.count) UTF-16 units of last input]"
                    } else {
                        readback = " [last input absent]"
                    }
                }
            }
            var xy = ""
            var center: [Int32]?
            let point = source.flatMap { node.screenPoint(in: $0) }
            if reservation == nil, let point, let x = Int32(exactly: point.x), let y = Int32(exactly: point.y) {
                xy = " [xy \(x),\(y)]"
                if forPlan { center = [x, y] }
            }
            let line = "\(ref) \(node.role) \(label)\(scope)\(suffix)\(hints)\(readback)\(xy)"
            guard lines.count < 60, line.count + 1 <= remaining else {
                partial = true
                break
            }
            guard labels[ref] == nil else { throw SkydiveMCPCatalog.Problem.invalid }
            // Only veto unequivocal non-text controls. Custom and unknown roles stay
            // available to the native tool. Labels never determine capabilities.
            if ["button", "menubutton", "checkbox", "radiobutton", "switch", "link"].contains(node.role),
                !node.hasAny(["editable"]), !actions.contains("type")
            {
                nonTextControls.insert(ref)
                if node.role == "button", !label.isEmpty,
                    node.sourceWindowId == nil || node.sourceWindowId == buttonWindow.map({ "w-\($0.id)" }),
                    !node.hasAny(["disabled", "hidden", "offscreen"]),
                    node.interactive == true,
                    command == "find" ? pressable.contains(ref) : actions.contains("click")
                {
                    buttons.insert(ref)
                }
            }
            labels[ref] = label
            pointerTargets[ref] = point
            if editorCount == 1, node.hasAny(["focused"]), SkydivePlanPage.Control.editorRoles.contains(node.role),
                !node.hasAny(["readonly", "read_only"])
            {
                if point != nil {
                    focusedEditor = ref
                    if let value = node.value {
                        editorValue = value.isEmpty ? .empty : value == expectedInput ? .matchesInput : .other
                    }
                } else if command == "snapshot", let pid, frontWindow == nil || frontWindow?.pid == pid,
                    let id = observation.window?.id, node.sourceWindowId == nil || node.sourceWindowId == id
                {
                    let center = node.center(in: id)
                    if center != nil || (node.bounds == nil && actions.contains("type")) {
                        keyboardOnlyEditor = (ref, id, center, .now + SkydiveObservedPoints.lifetime)
                    }
                }
            }
            if forPlan, !label.isEmpty || focusedEditor == ref || scrollRoles.contains(node.role),
                label == (SkydiveObservation.Node.rowLabel(node) ?? node.name ?? ""),
                node.sourceWindowId == nil || node.sourceWindowId == observation.window?.id
            {
                var flags = states
                if planLabels[node.role + "\0" + label] != 1, !label.isEmpty || focusedEditor != ref {
                    flags.append("ambiguous")
                }
                if !missingSubtree, observation.truncated != true {
                    if planNames[label] == 1 { flags.append("uniqueLabel") }
                    if scrollCount == 1, scrollRoles.contains(node.role) { flags.append("uniqueScroll") }
                }
                if focusedEditor == ref {
                    if editorValue == .empty { flags.append("empty") }
                    if editorValue == .matchesInput { flags.append("valueMatched") }
                }
                planControls.append(.init(ref: ref, role: node.role, label: label, states: flags, center: center))
            }
            remaining -= line.count + 1
            lines.append(line)
        }
        if lines.isEmpty && regions.isEmpty {
            outcome = .retryableObservation(
                header
                    + L10n.text(
                        "找到了内容，但没有可操作的控件。请检查周围的控件。",
                        "Content found without actionable references. Inspect the surrounding controls."))
            return
        }
        // The snapshot can identify a new front window even when none of its
        // exposed controls supplied an exact click center.
        if let source { targets = SkydiveObservedPoints(window: source, points: Array(pointerTargets.values)) }
        if partial { lines.append(notice) }
        let text = header + lines.joined(separator: "\n")
        if forPlan {
            planPage = .init(
                text: text, controls: missingSubtree ? [] : planControls, complete: !partial && !missingSubtree)
        }
        outcome = .verified(text)
    }
}
