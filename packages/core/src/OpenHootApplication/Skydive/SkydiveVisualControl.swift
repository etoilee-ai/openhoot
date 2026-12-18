import Foundation
import OpenHootContracts

/// A single foreground lease. The planner owns the goal. A tool-free inference
/// can only choose within its menu, never call an arbitrary desktop tool.
@MainActor
final class SkydiveVisualControl {
    typealias Frame = SkydiveActionPreview
    typealias Execute = @MainActor (_ tool: String, _ arguments: Data) async throws -> Receipt

    struct Receipt {
        let text: String
        let failed: Bool
        let frame: Frame?
    }

    private let surface: UUID
    private let browser: Bool
    private var lastChange: UUID?
    private var pending: Decision?
    private var stopped = false
    private var sent = 0
    private var reads = 0
    private var replacements = 0
    private var lastInput: String?
    private let feedback: SkydiveControlFeedback

    init(surface: SkydiveScreenContext, feedback: SkydiveControlFeedback = .init()) {
        self.feedback = feedback
        self.surface = surface.id
        browser = surface.isBrowser == true
        lastChange = surface.change?.id
    }

    func stop() {
        stopped = true
        pending?.cancel()
    }

    func observe(_ context: SkydiveScreenContext?, now: ContinuousClock.Instant = .now) {
        guard context?.id == surface else {
            stop()
            return
        }
        pending?.expireIfNeeded(at: now)
        guard let change = context?.change, change.id != lastChange else { return }
        lastChange = change.id
        guard let pending, !pending.executing else { return }
        let b = pending.frame.bounds
        let x = Double(change.x)
        let y = Double(change.y)
        let width = min(x + Double(change.width), b[0] + b[2]) - max(x, b[0])
        let height = min(y + Double(change.height), b[1] + b[3]) - max(y, b[1])
        guard width > 0, height > 0 else { return }
        // Retire stale decisions on a scene change, even during an otherwise
        // continuous gesture. Sparse animation never becomes a scene change
        // just because inference took longer. The deadline handles late replies.
        if let percent = change.changedPercent, percent < 35 { return }
        guard width * height >= b[2] * b[3] / 6 else { return }
        pending.cancel()
    }

    func run(
        _ original: SkydiveControlSpace, initial: Frame? = nil, stream: @escaping SkydiveServices.ControlStream,
        request: String? = nil, corrections: [String] = [], observer: SkydiveObservation? = nil,
        route: (Frame) -> SkydiveServices.ControlStream? = { _ in nil },
        milestone: (String) -> Void = { _ in }, report: @escaping SkydiveWorkTrace.Report = { _ in },
        permitted: @MainActor () -> Bool, changed: (String) -> Void = { _ in }, execute: Execute
    ) async throws -> Receipt {
        var space = original
        var brief = SkydiveControlSpace.Brief(
            finalizedRequest: request ?? original.goal, laterInstructions: corrections, stage: original.goal)
        brief.evidence = space.evidence
        defer { stop() }
        var frame = initial
        var previous: Frame?
        let entered = ContinuousClock.now
        var views = SkydiveProgress.ViewHistory()
        var decisionTimes = [Int]()
        func recordDelay(_ decision: Decision, excluding durationMS: Int = 0) {
            let elapsed = Int((ContinuousClock.now - decision.started) / .milliseconds(1))
            decisionTimes.append(max(0, elapsed - durationMS))
            if decisionTimes.count > 4 { decisionTimes.removeFirst() }
        }
        var inputDeadline: ContinuousClock.Instant?
        var typicalDelay: Int { Self.median(decisionTimes) }
        var delay: String {
            guard space.isMotion, !decisionTimes.isEmpty else { return "" }
            return
                "\nMedian time per decision and feedback: \(typicalDelay)ms excluding the hold. The scene may advance during this gap."
        }
        var recentInputs: String {
            guard !feedback.inputs.isEmpty else { return "" }
            return "\nRecent inputs, oldest first: " + feedback.inputs.joined(separator: ", ") + delay
        }
        func finish(_ reason: String, failed: Bool = false) -> Receipt {
            var text =
                "Control returned. Inputs dispatched: \(sent), visual decisions: \(reads), superseded: \(replacements). "
                + "Dispatch does not establish success. " + reason + recentInputs
            let current = failed || stopped || !permitted() ? nil : frame
            if let current, let clue = feedback.takeFinding(for: current, forPlanner: true) {
                text += "\nEarlier untrusted observation. Recheck in the current view: " + clue
            }
            return Receipt(text: text, failed: failed, frame: current)
        }
        func reconsider() -> Receipt {
            finish(
                "A parallel observation suggests the current controls may be insufficient. Check the evidence against the goal using the full interface."
            )
        }
        while !stopped && permitted() {
            try Task.checkCancellation()
            if frame == nil {
                let result = try await execute("desktop_snapshot", Data("{}".utf8))
                guard !result.failed, let view = result.frame else {
                    return finish("No current shared view. " + String(result.text.prefix(512)), failed: true)
                }
                frame = view
            }
            guard let view = frame, view.context == surface, !stopped, permitted() else { break }
            guard view.valid else {
                return finish(
                    "Invalid workspace preview. Reassess from a fresh view without replaying inputs.", failed: true)
            }
            feedback.bind(view, corrections: corrections, observer: observer)
            if let previous {
                guard view.sameSurface(as: previous, matchingPixels: space.isPaths) else {
                    return finish("The visible area changed.")
                }
                if let key = lastInput {
                    let different = view.showsChange(from: previous)
                    if space.isMotion && !different && view.png == previous.png {
                        return finish("No visible change after timed input. Check focus and controls before resuming.")
                    }
                    space.record(key: key, changed: different)
                    if different { changed(key) }
                }
                if space.exhausted { return finish("No remaining key changed this view. Reassess the surface.") }
            }
            if feedback.needsPlanner(for: view) { return reconsider() }
            // A navigation key may change a status indicator without moving the
            // selection. Give the decision both views, even when pixels changed.
            let before = lastInput != nil && !space.isPaths && previous?.png != view.png ? previous : nil
            var context = ""
            if space.isMotion {
                context += delay
                if browser { context += "\nBrowser viewport only. The planner can adjust the view if needed." }
                context += Self.motionContext(
                    before: before?.capturedUptimeMS, current: view.capturedUptimeMS,
                    dispatchTimes: feedback.dispatchTimes)
            }
            previous = view
            // Replacement images do not extend the time available for the
            // next input. A continuously changing view could otherwise keep
            // cancelling every inference before its own deadline.
            if !space.isPaths, inputDeadline == nil {
                inputDeadline = .now + .milliseconds(min(8000, max(5000, 3 * typicalDelay)))
            }
            if let inputDeadline, .now >= inputDeadline {
                return finish("The view changed while deciding. Reassess the current view before moving.")
            }
            let decision = Decision(frame: view, deadline: inputDeadline)
            pending = decision
            reads += 1
            let trace = SkydiveWorkTrace(.control, report: report)
            defer {
                // Record inference separately from movement and from the read-only observer.
                if decision.failure != nil {
                    trace.update(.failed)
                } else {
                    trace.update(.discarded, detail: decision.expired ? "timeout" : stopped ? nil : "superseded")
                }
                decision.cancel()
                pending = nil
            }
            if !space.isPaths {
                views.record(SkydiveProgress.fingerprint(view.png))
                brief.repeatedTransition = views.repeatedTransition ? true : nil
            }
            brief.recentInputs = feedback.inputs
            brief.previousIntent = feedback.strategy
            brief.stageElapsedMS = Int((ContinuousClock.now - entered) / .milliseconds(1))
            brief.sinceReleaseMS = feedback.idleMS()
            brief.earlierObservation = nil
            brief.inputScope = space.inputScope
            feedback.watch(observer, brief: brief, frame: view) { [weak self] in
                self?.pending?.reassess()
            }
            brief.earlierObservation = feedback.takeFinding(for: view)
            let goal = try brief.encoded()
            let updates = decision.start(
                space: space, goal: goal, before: before?.png, recentInputs: context, stream: route(view) ?? stream)
            var moved = false
            do {
                inputs: for await input in updates {
                    try Task.checkCancellation()
                    decision.expireIfNeeded(at: .now)
                    guard !decision.cancelled, decision.failure == nil, !stopped, permitted(), let current = frame
                    else {
                        break
                    }
                    if feedback.needsPlanner(for: current) {
                        trace.update(.used, detail: "reassess")
                        return reconsider()
                    }
                    let tool: String
                    let arguments: [String: Any]
                    switch input {
                    case .milestone(let text):
                        feedback.updateStrategy(text)
                        milestone(text)
                        continue
                    case .stop:
                        trace.update(.used, detail: "handoff")
                        return finish("The visual decision returned control. Inspect the result against the goal.")
                    case .reassess(let note):
                        trace.update(.used, detail: "reassess")
                        return finish("Reassess the view and strategy. Untrusted visual observation: " + note)
                    case .key(let key):
                        tool = "desktop_press"
                        arguments = ["combo": key]
                        lastInput = key
                    case .hold(let hold):
                        if moved {
                            // Continue only over a small, observed change on the
                            // exact same surface. Replan on a pan or overlay.
                            // New evidence cannot initiate input. It can retire a speculative
                            // follow-up so the next decision sees it alongside the actual result.
                            guard !feedback.hasFinding(for: current),
                                let id = view.frameID, current.stableSinceFrameID == id,
                                current.showsChange(from: view), (current.captureOffsetMS ?? -1) >= 0
                            else { break inputs }
                            if let lastInput { changed(lastInput) }
                            previous = current
                        }
                        tool = SkydiveKeyHold.name
                        arguments = ["keys": hold.keys, "duration_ms": hold.durationMS]
                        lastInput = hold.keys.joined(separator: "+")
                    case .path(let points):
                        guard let id = current.frameID, let pixels = current.pixelBounds else {
                            return finish("Missing coordinate binding. Reinspect before dragging.", failed: true)
                        }
                        tool = "desktop_drag"
                        func pixel(_ value: Int, _ axis: Int) -> Int {
                            pixels[axis] + (value * (pixels[axis + 2] - 1) + 500) / 1000
                        }
                        let path: [[Int]] = points.map { [pixel($0[0], 0), pixel($0[1], 1)] }
                        arguments = ["frame_id": id, "paths": [path]]
                    }
                    trace.update(.used, detail: "input")
                    decision.beginInput()
                    inputDeadline = nil
                    let requestedAt = ContinuousClock.now
                    frame = nil
                    let receipt = try await execute(tool, JSONSerialization.data(withJSONObject: arguments))
                    decision.executing = false
                    if !receipt.failed { sent += 1 }
                    if decision.failure != nil { break }
                    guard !receipt.failed else { return finish(String(receipt.text.prefix(1500)), failed: true) }
                    if case .key(let key) = input {
                        feedback.record(key)
                        recordDelay(decision)
                    }
                    if case .hold(let hold) = input {
                        let timing = receipt.frame.flatMap { $0.valid ? $0.holdTiming : nil }
                        var dispatchMS: Int?
                        if !moved {
                            let requested = Int((requestedAt - decision.started) / .milliseconds(1))
                            let dispatch = timing.map { $0.startedUptimeMS - decision.startedUptimeMS } ?? requested
                            dispatchMS = max(requested, dispatch)
                            if let timing {
                                recordDelay(decision, excluding: timing.durationMS)
                            }
                        }
                        moved = true
                        feedback.record(hold, timing: timing, dispatchMS: dispatchMS)
                    }
                    guard !stopped, permitted() else { break }
                    if let next = receipt.frame, next.valid,
                        next.sameSurface(as: current, matchingPixels: space.isPaths),
                        (next.captureOffsetMS ?? -1) >= 0 || next.unchangedAfterReturn == true
                    {
                        frame = next
                    }
                    if space.isMotion, receipt.frame?.holdTiming?.interrupted == true {
                        return finish("Keys released early. Dropped queued input. Reassess the current view.")
                    }
                    if space.isPaths {
                        guard let next = frame, let id = current.frameID, next.stableSinceFrameID == id else {
                            return finish(
                                "Surface continuity not established. Discarded queued paths. Inspect before continuing."
                            )
                        }
                    }
                }
            } catch {
                try Task.checkCancellation()
                decision.fail(error)
            }
            try Task.checkCancellation()
            if stopped || !permitted() { break }
            if let failure = decision.failure {
                if let issue = failure as? SkydiveCodexIssue, issue.failureNotice != nil { throw issue }
                return finish(
                    "Invalid decision stream. Discarded queued input. Reassess without replaying delivered input.",
                    failed: true)
            }
            if decision.reassessing {
                trace.update(.used, detail: "reassess")
                return reconsider()
            }
            if decision.expired {
                trace.update(.discarded, detail: "timeout")
                // The old command never reached the desktop. Let the planner
                // decide how to proceed with a current, read-only observation.
                let refresh = try await execute("desktop_snapshot", Data("{}".utf8))
                frame = refresh.frame.flatMap { $0.valid && $0.context == surface ? $0 : nil }
                return finish(
                    "The key decision arrived too late. No keys were sent for it. Reassess the goal.",
                    failed: refresh.failed || frame == nil)
            }
            if decision.cancelled {
                if space.isPaths && sent > 0 {
                    return finish(
                        "View changed between gestures. Dropped pending paths. Inspect before continuing.", failed: true
                    )
                }
                replacements += 1
                frame = nil
                lastInput = nil
                continue
            }
            if space.isPaths { return finish("Path stream ended. Compare the latest view with the goal.") }
        }
        return finish("Speech, focus or permission changed. Reassess before any further input.", failed: true)
    }

    private static func median(_ samples: [Int]) -> Int {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    static func motionContext(
        before: Int?, current: Int?, dispatchTimes: [Int],
        now: Int = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    ) -> String {
        guard let current, current >= 0, current <= now else { return "" }
        var context = ""
        if let before, before >= 0, before < current {
            context += "\nViews sampled \(current - before)ms apart. Other activity may also have changed the view."
        }
        if !dispatchTimes.isEmpty {
            let dispatch = median(dispatchTimes)
            context += "\nEstimated current view to next input: \(now - current + dispatch)ms before the action starts."
        }
        return context
    }

    /// Invalidating a generation wakes the consumer immediately, even if a
    /// transport ignores cancellation or still has buffered tokens in flight.
    @MainActor
    private final class Decision {
        let frame: Frame
        let started = ContinuousClock.now
        let startedUptimeMS = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        private let deadline: ContinuousClock.Instant?
        private var timer: Task<Void, Never>?
        private(set) var reassessing = false
        private(set) var expired = false
        var executing = false
        private(set) var failure: Error?
        private(set) var cancelled = false
        private var producer: Task<Void, Never>?
        private let channel = AsyncStream<SkydiveControlSpace.Command>.makeStream(
            bufferingPolicy: .bufferingOldest(64))

        init(frame: Frame, deadline: ContinuousClock.Instant?) {
            self.frame = frame
            self.deadline = deadline
            // An idle picture emits no change notifications. Bound a stalled
            // inference independently of the much longer network timeout.
            if let deadline {
                timer = Task { [weak self, deadline] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    self?.expireIfNeeded(at: .now)
                }
            }
        }

        func expireIfNeeded(at now: ContinuousClock.Instant) {
            guard let deadline, timer != nil, !executing, !cancelled, now >= deadline else { return }
            expired = true
            cancel()
        }

        // An observer can retire a pending decision, never interrupt a
        // dispatched gesture or authorize a replacement.
        func reassess() {
            guard !executing, failure == nil, !cancelled else { return }
            reassessing = true
            cancel()
        }

        func beginInput() {
            timer?.cancel()
            timer = nil
            executing = true
        }

        func cancel() {
            timer?.cancel()
            timer = nil
            cancelled = true
            channel.continuation.finish()
            producer?.cancel()
            producer = nil
        }

        // A stream's terminal error arrives after its buffered gestures. Keep
        // the cause on the decision so we can drop those gestures immediately.
        func fail(_ error: Error) {
            guard !cancelled, failure == nil else { return }
            failure = error
            channel.continuation.finish()
        }

        func start(
            space: SkydiveControlSpace, goal: String, before: Data?, recentInputs: String,
            stream: @escaping SkydiveServices.ControlStream
        )
            -> AsyncStream<SkydiveControlSpace.Command>
        {
            let output = channel.continuation
            let view = SkydiveServices.ControlView(current: frame.png, before: before)
            producer = Task { [weak self] in
                let parser = SkydiveControlDecoder(space: space) { command in
                    try Task.checkCancellation()
                    guard case .enqueued = output.yield(command) else { throw CancellationError() }
                }
                do {
                    let result = try await stream(space.instructions + recentInputs, goal, view, parser.append)
                    try Task.checkCancellation()
                    try parser.finish(result)
                    output.finish()
                } catch {
                    self?.fail(error)
                }
            }
            return channel.stream
        }
    }
}

extension SkydiveActionPreview {
    /// Only the paired, masked tile measurement can re-arm a navigation input.
    /// Different PNG encodings, timestamps or a blinking caret are insufficient.
    func showsChange(from previous: Self) -> Bool {
        guard let id = previous.frameID, changedSinceFrameID == id,
            sameSurface(as: previous, matchingPixels: true),
            captureOffsetMS.map({ $0 >= 0 }) ?? true, png != previous.png
        else { return false }
        return true
    }

    /// Compression can change the raster size without moving the document.
    /// Only gestures reuse pixel coordinates across views.
    func sameSurface(as other: Self, matchingPixels: Bool) -> Bool {
        context == other.context && window == other.window && bounds == other.bounds
            && (!matchingPixels || pixelBounds == other.pixelBounds)
    }
}

@MainActor
final class SkydiveControlDecoder {
    private let space: SkydiveControlSpace
    private let emit: (SkydiveControlSpace.Command) throws -> Void
    private var received = ""
    private var line = ""
    private var stopped = false
    private var started = false
    private struct Invalid: Error {}

    init(space: SkydiveControlSpace, emit: @escaping (SkydiveControlSpace.Command) throws -> Void) {
        self.space = space
        self.emit = emit
    }

    func append(_ delta: String) throws {
        received += delta
        guard space.isPaths else { return }
        for character in delta {
            if character == "\n" {
                try flush()
            } else {
                line.append(character)
                guard line.utf8.count <= 10241 else { throw Invalid() }
            }
        }
    }

    func finish(_ answer: String) throws {
        if received.isEmpty { try append(answer) }
        guard received == answer else { throw Invalid() }
        if space.isMotion {
            var lines = answer.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
            var milestone: String?
            if let last = lines.last, last.hasPrefix("@ ") {
                milestone = SkydiveResponsesAgent.Response.caption(
                    String(last.dropFirst(2)), limit: SkydiveResponsePolicy.progressLimit)
                lines.removeLast()
            }
            guard (1...2).contains(lines.count) else { throw Invalid() }
            let commands = try lines.map(space.decode)
            if commands.count == 2 {
                guard case .hold(let first) = commands[0], case .hold(let second) = commands[1],
                    first.durationMS + second.durationMS <= SkydiveKeyHold.durationRange.upperBound
                else { throw Invalid() }
            }
            if let milestone, case .hold = commands[0] { try emit(.milestone(milestone)) }
            for command in commands { try emit(command) }
            return
        }
        if !space.isPaths {
            try emit(space.decode(answer.trimmingCharacters(in: .newlines)))
            return
        }
        if !line.isEmpty { try flush() }
        guard started else { throw Invalid() }
    }

    private func flush() throws {
        guard !stopped else { throw Invalid() }
        let command = try space.decode(line)
        if command == .stop { stopped = true }
        if case .reassess = command { stopped = true }
        try emit(command)
        started = true
        line = ""
    }
}
