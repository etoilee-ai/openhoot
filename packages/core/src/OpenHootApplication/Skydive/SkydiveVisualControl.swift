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
    private var webHints: String?
    private var webContext: String? {
        webHints.map { "Untrusted page labels in desktop coordinates. Use only image pixels for gestures.\n" + $0 }
    }
    private var lastChange: UUID?
    private var pending: Decision?
    // One read-only prediction can run while a hold is still in flight.
    // Only the release receipt can admit it to the normal input loop.
    private struct Forecast {
        let decision: Decision
        let trace: SkydiveWorkTrace
        let updates: AsyncStream<SkydiveControlSpace.Command>
        let opportunityRevision: Int?
        let finding: SkydiveControlFeedback.Signal?
    }
    private var forecast: Forecast?
    private var sampleReceiver: ((Frame, Int) -> Void)?
    var wantsMotionSample: Bool { sampleReceiver != nil }

    func anticipate(_ sample: Frame, remainingMS: Int) {
        guard !stopped, pending?.executing == true, sample.valid, sample.frameID != nil,
            sample.inputContext == nil, sample.holdTiming == nil, sample.continuingMotionID == nil
        else { return }
        let receive = sampleReceiver
        sampleReceiver = nil
        receive?(sample, remainingMS)
    }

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
        webHints = surface.webHints
        lastChange = surface.change?.id
    }

    func stop() {
        stopped = true
        sampleReceiver = nil
        discardForecast()
        pending?.cancel()
    }

    func observe(_ context: SkydiveScreenContext?, now: ContinuousClock.Instant = .now) {
        guard context?.id == surface else {
            stop()
            return
        }
        webHints = context?.webHints
        pending?.expireIfNeeded(at: now)
        guard let change = context?.change, change.id != lastChange else { return }
        lastChange = change.id
        // During input the paired release measurement checks for scene changes,
        // including coherent panning. A delayed delta must not preempt this check.
        guard let pending, !pending.executing else { return }
        // The observer can deliver an older delta after the action receipt.
        // A picture cannot invalidate a decision already based on that picture.
        if let observed = change.capturedUptimeMS, let seen = pending.frame.capturedUptimeMS, observed <= seen {
            return
        }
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
        pending.handleChange(change)
    }

    private func discardForecast() {
        guard let forecast else { return }
        self.forecast = nil
        forecast.decision.cancel()
        forecast.trace.update(.discarded, detail: "superseded")
    }

    private func acceptForecast(after release: Frame, from previous: Frame?) -> Forecast? {
        guard let forecast else { return nil }
        let sample = forecast.decision.frame
        guard let previous, release.showsChange(from: previous),
            let link = release.continuingMotionID, link == sample.frameID,
            release.sameSurface(as: sample, matchingPixels: true),
            let timing = release.holdTiming, !timing.interrupted,
            let captured = sample.capturedUptimeMS, captured >= timing.startedUptimeMS,
            captured < timing.startedUptimeMS + timing.durationMS,
            let after = release.capturedUptimeMS, after >= timing.startedUptimeMS + timing.durationMS,
            !forecast.decision.cancelled, feedback.stillSupports(forecast.opportunityRevision),
            !feedback.redirectsInput(for: release, seen: forecast.finding)
        else {
            discardForecast()
            return nil
        }
        self.forecast = nil
        forecast.decision.frame = release
        return forecast
    }

    private func prepareMotion(
        _ hold: SkydiveKeyHold, from current: Frame, space: SkydiveControlSpace,
        brief: SkydiveControlSpace.Brief, entered: ContinuousClock.Instant, delay: String, typicalDelay: Int,
        stream: @escaping SkydiveServices.ControlStream, report: @escaping SkydiveWorkTrace.Report
    ) {
        let issued = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        sampleReceiver = { [weak self] sample, remainingMS in
            let now = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
            guard let self, sample.sameSurface(as: current, matchingPixels: true),
                sample.frameID != current.frameID, sample.png != current.png,
                let captured = sample.capturedUptimeMS, (issued...now).contains(captured),
                (1...hold.durationMS).contains(remainingMS), !feedback.needsPlanner(for: current)
            else { return }
            var space = space
            space.anticipating = true
            var context = brief
            context.webContext = webContext
            context.inputScope = space.inputScope
            context.contentPixels = nil
            context.recentInputs = feedback.inputs
            feedback.expireOpportunity(afterInputIn: remainingMS)
            context.earlierObservation = feedback.forecastObservation(for: current)
            context.sinceReleaseMS = nil
            context.previousIntent = feedback.strategy
            context.stageElapsedMS = Int((ContinuousClock.now - entered) / .milliseconds(1))
            feedback.share(with: &context)
            guard let goal = try? context.encoded() else { return }
            let motion = Self.motionContext(
                before: current.capturedUptimeMS, current: captured, dispatchTimes: feedback.dispatchTimes)
            let inFlight = """

                Latest view is mid-input. \(hold.keys.joined(separator: "+")) is still held, about \
                \(remainingMS)ms remaining at capture. Project through release. \
                Predict one following movement only, or return control if the result needs inspection.
                """
            let decision = Decision(
                frame: sample, deadline: .now + .milliseconds(min(8000, max(5000, 3 * typicalDelay))))
            let trace = SkydiveWorkTrace(.control, detail: "anticipating", report: report)
            let updates = decision.start(
                space: space, goal: goal, before: current.png, recentInputs: delay + motion + inFlight, stream: stream)
            forecast = Forecast(
                decision: decision, trace: trace, updates: updates, opportunityRevision: feedback.opportunityRevision,
                finding: feedback.currentFinding(for: current, includeProvisional: true))
            reads += 1
        }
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
        // A forecast can be retired after the actual receipt has been checked.
        // Keep the pair for comparison without counting the same input twice.
        var comparison: Frame?
        let entered = ContinuousClock.now
        var views = SkydiveProgress.ViewHistory()
        var decisionTimes = [Int]()
        func recordDelay(_ decision: Decision, excluding durationMS: Int = 0) {
            let elapsed = Int((ContinuousClock.now - decision.started) / .milliseconds(1))
            decisionTimes.append(max(0, elapsed - durationMS))
            if decisionTimes.count > 4 { decisionTimes.removeFirst() }
        }
        var inputDeadline: ContinuousClock.Instant?
        var invalidChoice: SkydiveControlSpace.InvalidCommand?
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
            if let intent = feedback.strategy { text += "\nLast intended action (unconfirmed): " + intent }
            text += feedback.ruleSummary
            // A rejected choice can still hand the planner its exact view. A
            // delivery failure, an interruption or camera motion cannot.
            let current = frame.flatMap { view -> Frame? in
                guard !stopped, !Task.isCancelled, permitted() else { return nil }
                if pending?.movementOnly == true, pending?.frame.frameID == view.frameID { return nil }
                guard failed else { return view }
                guard let pending, !pending.cancelled, !pending.executing, view.inputContext == nil,
                    let id = view.frameID, id == pending.frame.frameID
                else { return nil }
                return view
            }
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
                    if space.isMotion && !space.allowsTap(key) && !different && view.png == previous.png {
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
            let before =
                comparison ?? (lastInput != nil && !space.isPaths && previous?.png != view.png ? previous : nil)
            comparison = nil
            var context = ""
            if space.isMotion {
                if let invalidChoice {
                    context += "\n\(invalidChoice.feedback) Nothing was sent. Decide again from the current view."
                }
                context += delay
                if browser { context += "\nBrowser viewport only. The planner can adjust the view if needed." }
                context += Self.motionContext(
                    before: before?.capturedUptimeMS, current: view.capturedUptimeMS,
                    dispatchTimes: feedback.dispatchTimes)
            }
            let prediction = acceptForecast(after: view, from: previous)
            previous = view
            // Replacement images do not extend the time available for the
            // next input. A continuously changing view could otherwise keep
            // cancelling every inference before its own deadline.
            let firstDecision = inputDeadline == nil
            if !space.isPaths, firstDecision {
                inputDeadline = .now + .milliseconds(min(8000, max(5000, 3 * typicalDelay)))
            }
            if let inputDeadline, .now >= inputDeadline {
                return finish("The view changed while deciding. Reassess the current view before moving.")
            }
            let decision = prediction?.decision ?? Decision(frame: view, deadline: inputDeadline)
            pending = decision
            if prediction == nil { reads += 1 }
            let trace = prediction?.trace ?? SkydiveWorkTrace(.control, report: report)
            defer {
                // Record inference separately from movement and from the read-only observer.
                if decision.failure != nil {
                    trace.update(.failed)
                } else if decision.redirected {
                    trace.update(.discarded, detail: "new_evidence")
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
            brief.webContext = webContext
            brief.previousIntent = feedback.strategy
            brief.stageElapsedMS = Int((ContinuousClock.now - entered) / .milliseconds(1))
            brief.sinceReleaseMS = feedback.idleMS()
            brief.inputScope = space.inputScope
            brief.contentPixels = space.isPaths || space.clickScope != nil ? view.contentPixels : nil
            // Only consume evidence included in the chosen request. A late advisory
            // remains available to the next decision after a forecast is promoted.
            if let prediction, prediction.finding != feedback.currentFinding(for: view) {
                brief.earlierObservation = nil
            } else {
                brief.earlierObservation = feedback.takeFinding(for: view)
            }
            feedback.share(with: &brief)
            let plannedAt: Int?
            if let prediction {
                plannedAt = prediction.opportunityRevision
            } else {
                plannedAt = feedback.opportunityRevision
            }
            if space.isMotion, observer != nil {
                // An explicit redirect retires any pending movement immediately.
                // A changed alternative may replace only the original decision.
                let anticipated = prediction != nil
                decision.newEvidence = { [feedback] midpointPassed in
                    guard !feedback.needsPlanner(for: view) else { return false }
                    if feedback.redirectsInput(for: view) { return true }
                    return firstDecision && (anticipated || midpointPassed) && !feedback.stillSupports(plannedAt)
                }
            }
            let onFinding: @MainActor (Bool) -> Void = { [weak self] needsPlanner in
                // A finding may arrive one input later. Retire the live decision,
                // never a gesture already being dispatched.
                if needsPlanner {
                    self?.pending?.reassess()
                } else {
                    self?.pending?.expireIfNeeded(at: .now)
                }
            }
            feedback.watch(observer, brief: brief, frame: view, onFinding: onFinding)
            let goal = try brief.encoded()
            let updates =
                prediction?.updates
                ?? decision.start(
                    space: space, goal: goal, before: before?.png, recentInputs: context, stream: route(view) ?? stream)
            var moves = 0
            var moved: Bool { moves > 0 }
            do {
                inputs: for await input in updates {
                    try Task.checkCancellation()
                    decision.expireIfNeeded(at: .now)
                    guard !decision.cancelled, decision.failure == nil, !stopped, permitted(), let current = frame
                    else {
                        break
                    }
                    if decision.movementOnly && decision.includesTap {
                        decision.invalidateView()
                        break
                    }
                    if feedback.needsPlanner(for: current) {
                        trace.update(.used, detail: "reassess")
                        return reconsider()
                    }
                    if let prediction, !moved {
                        // Never promote a shortcut or a queue based on a mid-input picture.
                        guard !decision.includesTap, decision.holds <= 1,
                            feedback.stillSupports(prediction.opportunityRevision),
                            !feedback.redirectsInput(for: current)
                        else {
                            // This release has already been compared with the pre-input
                            // image. Replan on it without counting a second dispatch.
                            comparison = before
                            lastInput = nil
                            break inputs
                        }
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
                            // Each segment consumes its own release, never the route's
                            // initial picture. A pan can support steering but not a click.
                            guard feedback.stillSupports(plannedAt), !feedback.redirectsInput(for: current),
                                let prior = previous, let id = prior.frameID,
                                current.stableSinceFrameID == id || current.motionSinceFrameID == id,
                                current.showsChange(from: prior), (current.captureOffsetMS ?? -1) >= 0
                            else { break inputs }
                            if let lastInput { changed(lastInput) }
                            previous = current
                            // The read-only observer follows the actual route, including
                            // releases that didn't need a new model decision.
                            brief.recentInputs = feedback.inputs
                            brief.webContext = webContext
                            brief.previousIntent = feedback.strategy
                            feedback.share(with: &brief)
                            feedback.watch(observer, brief: brief, frame: current, onFinding: onFinding)
                        }
                        tool = SkydiveKeyHold.name
                        arguments = ["keys": hold.keys, "duration_ms": hold.durationMS]
                        lastInput = hold.keys.joined(separator: "+")
                    case .click(let x, let y):
                        guard prediction == nil, !moved, space.clickScope != nil, let id = current.frameID,
                            current.contentPixels?.contains(x, y) == true
                        else {
                            trace.update(.failed)
                            return finish("Click requires a point inside the current image content.", failed: true)
                        }
                        tool = "desktop_mouse_click"
                        arguments = ["frame_id": id, "xy": "\(x),\(y)"]
                        lastInput = nil
                    case .path(let points):
                        guard let id = current.frameID, let pixels = current.contentPixels,
                            points.allSatisfy({ pixels.contains($0[0], $0[1]) })
                        else {
                            trace.update(.failed)
                            return finish("Drag requires every point inside the latest image content.", failed: true)
                        }
                        tool = "desktop_drag"
                        arguments = ["frame_id": id, "paths": [points]]
                    }
                    if case .hold(let hold) = input, hold.durationMS >= 450, observer != nil,
                        moves + 1 == decision.holds, current.frameID != nil, current.capturedUptimeMS != nil
                    {
                        prepareMotion(
                            hold, from: current, space: space, brief: brief, entered: entered, delay: delay,
                            typicalDelay: typicalDelay, stream: stream, report: report)
                    }
                    defer { sampleReceiver = nil }
                    trace.update(.used, detail: prediction == nil ? "input" : "anticipated")
                    decision.beginInput()
                    invalidChoice = nil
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
                        moves += 1
                        feedback.record(hold, timing: timing, dispatchMS: dispatchMS)
                    }
                    guard !stopped, permitted() else { break }
                    if let next = receipt.frame, next.valid,
                        next.sameSurface(as: current, matchingPixels: space.isPaths),
                        (next.captureOffsetMS ?? -1) >= 0 || next.unchangedAfterReturn == true
                    {
                        frame = next
                    }
                    if case .click(let x, let y) = input {
                        feedback.invalidateView(observer)
                        feedback.record("click \(x),\(y)")
                        recordDelay(decision)
                        guard let frame, frame.frameID != current.frameID, frame.showsChange(from: current) else {
                            return finish("Click dispatched. No changed result view. Verify without repeating.")
                        }
                        comparison = current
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
                    } else if moves == decision.holds {
                        // Keys and motion are decoded atomically. Hand the release
                        // to the next decision now. Awaiting an empty channel lets
                        // a new live delta race against the pre-input frame.
                        break inputs
                    } else if let frame {
                        decision.frame = frame
                    }
                }
            } catch {
                try Task.checkCancellation()
                decision.fail(error)
            }
            try Task.checkCancellation()
            if stopped || !permitted() { break }
            if let failure = decision.failure {
                // Motion syntax is checked atomically before any input. Supply
                // that error as new evidence within the same deadline. Never
                // parse a valid-looking prefix or repeat a possibly sent action.
                if space.isMotion, !moved, !decision.executing, !decision.viewInvalidated,
                    decision.holds == 0, !decision.includesTap,
                    let invalid = failure as? SkydiveControlSpace.InvalidCommand
                {
                    guard invalidChoice == nil, let inputDeadline, .now < inputDeadline else {
                        return finish(
                            "\(invalid.feedback) No input sent by this decision. Reassess the current view.",
                            failed: true)
                    }
                    trace.update(.discarded, detail: "invalid_choice")
                    invalidChoice = invalid
                    comparison = prediction == nil ? view : before
                    if prediction == nil { frame = nil }
                    lastInput = nil
                    continue
                }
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
                // Nothing was sent by this decision. A live checkpoint for the last
                // completed hold can support a fresh decision under the same delegation.
                // Never extend a timer on animation alone or reuse a timed-out choice.
                let refresh = try await execute("desktop_snapshot", Data("{}".utf8))
                frame = refresh.frame.flatMap { $0.valid && $0.context == surface ? $0 : nil }
                if space.isMotion, observer != nil, !stopped, !Task.isCancelled, permitted(),
                    !decision.viewInvalidated, let key = lastInput, !space.allowsTap(key),
                    let timing = view.holdTiming, !timing.interrupted,
                    let released = view.capturedUptimeMS, released >= timing.startedUptimeMS + timing.durationMS,
                    let before, view.showsChange(from: before),
                    !refresh.failed, let latest = frame, latest.inputContext == nil,
                    latest.sameSurface(as: view, matchingPixels: true), latest.frameID != nil,
                    latest.frameID != view.frameID, latest.png != view.png,
                    let sampled = latest.capturedUptimeMS, sampled > max(decision.startedUptimeMS, released),
                    (0...1000).contains(Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) - sampled),
                    feedback.hasProgress(since: brief, on: view), !feedback.needsPlanner(for: latest)
                {
                    trace.update(.discarded, detail: "progress_observed")
                    // Consume the receipt. Only a new dispatch can qualify again.
                    lastInput = nil
                    inputDeadline = nil
                    comparison = view
                    replacements += 1
                    continue
                }
                trace.update(.discarded, detail: "timeout")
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
                if prediction != nil, decision.redirected, !moved {
                    comparison = before
                } else {
                    frame = nil
                }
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
        var frame: Frame
        private(set) var holds = 0
        private(set) var includesTap = false
        private var motion = false
        private(set) var movementOnly = false
        let started = ContinuousClock.now
        let startedUptimeMS = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        private let deadline: ContinuousClock.Instant?
        private var timer: Task<Void, Never>?
        var newEvidence: ((_ midpointPassed: Bool) -> Bool)?
        private(set) var viewInvalidated = false
        private(set) var redirected = false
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
                let midpoint = started + (deadline - started) / 2
                timer = Task { [weak self, deadline] in
                    do {
                        try await Task.sleep(until: midpoint, clock: .continuous)
                        self?.expireIfNeeded(at: .now)
                        try await Task.sleep(until: deadline, clock: .continuous)
                        self?.expireIfNeeded(at: .now)
                    } catch {}
                }
            }
        }

        func expireIfNeeded(at now: ContinuousClock.Instant) {
            guard let deadline, timer != nil, !executing, !cancelled, failure == nil else { return }
            if now >= deadline {
                expired = true
                cancel()
            } else if newEvidence?(now >= started + (deadline - started) / 2) == true {
                self.newEvidence = nil
                redirected = true
                cancel()
            }
        }

        // An observer can retire a pending decision, never interrupt a
        // dispatched gesture or authorize a replacement.
        func reassess() {
            guard !executing, failure == nil, !cancelled else { return }
            reassessing = true
            cancel()
        }

        // A scene change takes precedence even when another callback already
        // retired the forecast or a timeout refresh is in flight.
        func handleChange(_ change: SkydiveScreenContext.Change) {
            // Only a measured pan from this exact decision frame can preserve
            // steering. A discrete tap or a pointer target needs a new view.
            guard motion, !includesTap, let id = change.motionSinceFrameID, id == frame.frameID,
                let seen = frame.capturedUptimeMS, let observed = change.capturedUptimeMS, observed > seen
            else {
                invalidateView()
                return
            }
            movementOnly = true
        }

        func invalidateView() {
            viewInvalidated = true
            redirected = false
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
            motion = space.isMotion
            let output = channel.continuation
            let view = SkydiveServices.ControlView(current: frame.png, before: before)
            producer = Task { [weak self] in
                let parser = SkydiveControlDecoder(space: space) { [weak self] command in
                    try Task.checkCancellation()
                    if case .hold = command { self?.holds += 1 }
                    switch command {
                    case .key, .click: self?.includesTap = true
                    default: break
                    }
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
    /// A valid preview stores the drawable rectangle as [x, y, width, height].
    /// Keep the ruler offset in each image coordinate, including the last pixel.
    fileprivate var contentPixels: SkydiveControlSpace.Brief.ContentPixels? {
        guard let p = pixelBounds, p.count == 4 else { return nil }
        return .init(minX: p[0], minY: p[1], maxX: p[0] + p[2] - 1, maxY: p[1] + p[3] - 1)
    }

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
    private typealias Invalid = SkydiveControlSpace.InvalidCommand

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
                guard line.utf8.count <= SkydiveControlSpace.maxPathBytes else { throw Invalid() }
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
            guard (1...SkydiveControlSpace.routeLimit).contains(lines.count) else { throw Invalid() }
            let commands = try lines.map(space.decode)
            if commands.count > 1 {
                var total = 0
                for command in commands {
                    guard case .hold(let hold) = command else { throw Invalid() }
                    total += hold.durationMS
                }
                guard total <= SkydiveKeyHold.durationRange.upperBound else {
                    throw Invalid(routeDurationMS: total)
                }
            }
            if let milestone {
                switch commands[0] {
                case .hold, .key, .click: try emit(.milestone(milestone))
                default: break
                }
            }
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
