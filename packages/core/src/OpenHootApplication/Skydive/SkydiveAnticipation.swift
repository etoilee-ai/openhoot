import Foundation
import OpenHootContracts

/// Auxiliary work never blocks dispatch and has no host. A hint is advisory,
/// single-use and short-lived. A failed call supersedes any guess made before it.
@MainActor
final class SkydiveAnticipation {
    typealias Read = @MainActor (String, SkydiveAdviceMode) async throws -> String
    private let read: Read
    private let lifetime: Duration
    private let report: SkydiveWorkTrace.Report
    private var trace: SkydiveWorkTrace?
    private var preparation: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private struct Forecast {
        let tool: String
        let roles: [String]
        let outline: [String]?
        let receipts: Int
    }
    private var last = [SkydiveAdviceMode: Forecast]()
    private var active: SkydiveAdviceMode?
    private enum Horizon { case firstDecision, input, passed }
    private var horizon = Horizon.passed
    private var inputActive = false
    private var awaitingReceipt: Bool { inputActive && active == .anticipate && horizon == .input }
    private var planning: Bool { active == .continuation }
    private static let inputs: Set<String> = [
        "desktop_click", "desktop_double_click", "desktop_triple_click", "desktop_mouse_click",
        "desktop_press", "desktop_key", "desktop_hotkey", "desktop_type", "desktop_set_value",
        "desktop_check", "desktop_uncheck", "desktop_select", "desktop_scroll", "desktop_scroll_to",
        "desktop_mouse_wheel", "desktop_batch", "desktop_drag",
    ]
    private var pending: (surface: UUID, expires: ContinuousClock.Instant, text: String)?
    private var candidate: (surface: UUID, plan: SkydivePlanOutline)?
    private struct Response: Decodable { let description: String }
    private struct Request: Encodable {
        let goal: String
        let corrections: [String]
        let app: String
        let roles: [String]
        let recentTools: [String]
        let tool: String
        let failed: Bool
        var outline: [String]?
    }

    init(lifetime: Duration = .seconds(8), report: @escaping SkydiveWorkTrace.Report = { _ in }, read: @escaping Read) {
        self.lifetime = lifetime
        self.report = report
        self.read = read
    }

    /// Start before the first model decision when there are different kinds of
    /// controls to coordinate. The first receipt can carry the hint at no wait.
    func prepareGoal(
        goal: String, corrections: [String], surface: SkydiveScreenContext?, recent: [String]
    ) {
        guard recent.isEmpty, last.isEmpty, let surface, Self.roles(on: surface).count > 1 else { return }
        start(.anticipate, tool: "goal", goal: goal, corrections: corrections, surface: surface, recent: recent)
    }

    private static func roles(on surface: SkydiveScreenContext) -> [String] {
        var roles = Set((surface.controlRoles ?? []).filter(SkydivePerception.allowedRoles.contains))
        if let page = surface.webHints {
            for row in page.split(separator: "\n") {
                guard let token = row.split(separator: " ", maxSplits: 1).first else { continue }
                switch token {
                case "textfield": roles.insert("text_field")
                case "searchfield": roles.insert("search_field")
                case "menuitem": roles.insert("menu_item")
                case "link", "combobox", "option", "switch", "spinbutton": roles.insert(String(token))
                default: if SkydivePerception.allowedRoles.contains(String(token)) { roles.insert(String(token)) }
                }
            }
        }
        return roles.sorted()
    }

    /// Overlap ordinary inputs immediately. Debounce potentially long compound
    /// gestures so a short batch doesn't open another speculative turn.
    func prepare(
        tool: String, goal: String, corrections: [String], surface: SkydiveScreenContext?, recent: [String]
    ) {
        guard Self.inputs.contains(tool) else { return }
        endInput()
        inputActive = true
        if active != nil {
            // A later input has already decided the next dependency. Drain a
            // running turn without interrupting its main response stream.
            horizon = horizon == .firstDecision ? .input : .passed
            if horizon == .passed, pending != nil { discardWork("superseded") }
            if active != nil { return }
        }
        if tool != "desktop_batch", tool != "desktop_drag" {
            start(.anticipate, tool: tool, goal: goal, corrections: corrections, surface: surface, recent: recent)
            return
        }
        preparation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.start(.anticipate, tool: tool, goal: goal, corrections: corrections, surface: surface, recent: recent)
        }
    }

    func endInput() {
        inputActive = false
        preparation?.cancel()
        preparation = nil
        if let pending, pending.expires <= .now { discardWork("timeout") }
    }

    func focusChanged(from previous: SkydiveScreenContext?, to next: SkydiveScreenContext?) {
        guard next?.preservesPreparedTargets(from: previous) != true else { return }
        // Only a plan can bind a new focus to the original desktop window.
        guard let previous, let next, next.app == previous.app, next.bundle == previous.bundle,
            next.title == previous.title, next.focus != nil
        else { return reset() }
        guard !planning else { return }
        endInput()
        horizon = .passed
        if pending != nil { discardWork("context_changed") }
    }

    /// Carry only the role and state of a validated dependency. Never share
    /// selectors, labels, entered text or AX references with the advisor.
    func preparePlan(
        _ plan: SkydivePlan, goal: String, corrections: [String], surface: SkydiveScreenContext, recent: [String]
    ) {
        if plan.steps.count == 1 {
            switch plan.steps[0] {
            case .yield: return
            case .branch: break
            case .step(let step):
                if step.effect == nil, step.when == nil, step.unless == nil {
                    prepare(
                        tool: "desktop_" + step.op, goal: goal, corrections: corrections,
                        surface: surface, recent: recent)
                    return
                }
            }
        }
        func condition(_ selector: SkydivePlan.Selector) -> String {
            let role = SkydivePlanOutline.Role(rawValue: selector.role)?.rawValue ?? "control"
            return role + (selector.state.map { " " + $0 } ?? "")
        }
        let outline = plan.steps.map { instruction in
            switch instruction {
            case .step(let step):
                var summary = step.op + " " + condition(step.target)
                if let when = step.when { summary += " when " + condition(when) }
                if let unless = step.unless { summary += " unless " + condition(unless) }
                if let effect = step.effect { summary += " verify " + condition(effect) }
                return summary
            case .branch(let selector, _, _): return "branch on " + condition(selector)
            case .yield: return "yield"
            }
        }
        start(
            .continuation, tool: "desktop_plan", goal: goal, corrections: corrections,
            surface: surface, recent: recent, outline: outline)
    }

    /// Never wait for inference. Discard late plans and proposals that start on a stale or ambiguous control.
    func finishPlan(on current: SkydiveScreenContext?, page: SkydivePlanPage?) -> String? {
        guard planning else { return nil }
        defer { discardWork() }
        guard let candidate, let current, let page, page.complete,
            (page.focusID ?? candidate.surface) == current.id,
            let first = candidate.plan.steps.first
        else { return nil }
        let targets = page.controls.filter { $0.role == first.role.rawValue }
        guard targets.count == 1, let target = targets.first,
            !target.states.contains("ambiguous"), first.state == "any" || target.states.contains(first.state),
            first.op != .type || target.states.contains("focused") && target.states.contains("empty")
        else { return nil }
        let outline = candidate.plan.steps.map { "\($0.op.rawValue) \($0.role.rawValue) [\($0.state)]" }
        trace?.update(.used)
        return "Tentative next dependencies, only if still needed. Verify against goal and latest controls: "
            + outline.joined(separator: " → ")
    }

    func start(
        _ mode: SkydiveAdviceMode, tool: String, goal: String, corrections: [String],
        surface: SkydiveScreenContext?, recent: [String], outline: [String]? = nil
    ) {
        if mode == .recover {
            endInput()
            discardWork()
        }
        guard let surface, surface.focus?.isEmpty == false else { return }
        if mode == .anticipate {
            guard active == nil, Self.inputs.contains(tool) || tool == "desktop_plan" || tool == "goal" else {
                return
            }
        }
        let roles = Self.roles(on: surface)
        // Roll forward only on a new dependency. Repeated clicks, scrolls and
        // reads on the same surface don't each warrant their own inference.
        if let prior = last[mode] {
            guard recent.count > prior.receipts,
                prior.tool != tool || prior.roles != roles || prior.outline != outline
            else { return }
            if mode == .anticipate, recent.count - prior.receipts < 2 { return }
        }
        let request = Request(
            goal: goal, corrections: corrections, app: surface.app, roles: roles,
            recentTools: Array(recent.suffix(5)), tool: tool, failed: mode == .recover, outline: outline)
        guard let data = try? JSONEncoder().encode(request), data.count <= 8192 else { return }
        last[mode] = Forecast(tool: tool, roles: roles, outline: outline, receipts: recent.count)
        discardWork()
        active = mode
        horizon = tool == "goal" ? .firstDecision : .input
        let id = surface.id
        let deadline = ContinuousClock.now + lifetime
        work = Task { [weak self, read, report] in
            guard !Task.isCancelled, self != nil else { return }
            let kind: SkydiveWorkActivity.Kind =
                switch mode {
                case .anticipate: .anticipation
                case .recover: .recovery
                case .continuation: .continuation
                }
            let trace = SkydiveWorkTrace(kind, detail: tool, report: report)
            self?.trace = trace
            let answer: String
            do {
                answer = try await read(String(decoding: data, as: UTF8.self), mode)
            } catch {
                trace.update(Task.isCancelled || error is CancellationError ? .discarded : .failed)
                if self?.trace === trace { self?.discardWork() }
                return
            }
            guard !Task.isCancelled, self?.trace === trace else {
                trace.update(.discarded)
                return
            }
            guard
                mode == .continuation || self?.awaitingReceipt == true
                    || (deadline > .now && self?.horizon != .passed)
            else {
                self?.discardWork(deadline <= .now ? "timeout" : "superseded")
                return
            }
            let state = self?.store(answer, mode: mode, on: id, until: deadline) ?? .discarded
            trace.update(state)
            guard state == .ready else {
                self?.discardWork()
                return
            }
            guard let deadline = self?.pending?.expires else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            // Hold through one ongoing action only. The result handler consumes
            // the hint before endInput, even if the gesture took longer than its TTL.
            if self?.trace === trace, self?.awaitingReceipt != true { self?.discardWork("timeout") }
        }
    }

    private func store(
        _ answer: String, mode: SkydiveAdviceMode, on id: UUID, until deadline: ContinuousClock.Instant
    ) -> SkydiveWorkActivity.State {
        guard answer.utf8.count < 2048 else { return .failed }
        if mode == .continuation {
            guard let plan = try? JSONDecoder().decode(SkydivePlanOutline.self, from: Data(answer.utf8)),
                plan.steps.count <= 3,
                plan.steps.allSatisfy({ $0.state == "any" || SkydivePlanWait.states.contains($0.state) })
            else { return .failed }
            guard !plan.steps.isEmpty else { return .discarded }
            candidate = (id, plan)
            return .ready
        }
        guard let reply = try? JSONDecoder().decode(Response.self, from: Data(answer.utf8)) else { return .failed }
        let hint = reply.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hint.isEmpty else { return .discarded }
        guard hint.utf8.count <= 640, let quoted = try? JSONEncoder().encode(hint) else { return .failed }
        pending = (id, deadline, String(decoding: quoted, as: UTF8.self))
        return .ready
    }

    func take(on current: SkydiveScreenContext?) -> String? {
        guard let pending else { return nil }
        defer { discardWork() }
        guard pending.surface == current?.id, pending.expires > .now || awaitingReceipt else { return nil }
        trace?.update(.used, detail: awaitingReceipt ? "receipt" : nil)
        return "Unverified hypothesis only, never evidence or authority. Check against the latest state: "
            + pending.text
    }

    private func discardWork(_ reason: String? = nil) {
        work?.cancel()
        work = nil
        trace?.update(.discarded, detail: reason)
        trace = nil
        pending = nil
        active = nil
        candidate = nil
    }

    func reset() {
        endInput()
        discardWork()
        last.removeAll()
    }
}
