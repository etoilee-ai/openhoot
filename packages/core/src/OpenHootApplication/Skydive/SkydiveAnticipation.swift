import Foundation
import OpenHootContracts

/// Auxiliary work never blocks dispatch and has no host. A hint is advisory,
/// single-use and short-lived. A failed call supersedes any guess made before it.
@MainActor
final class SkydiveAnticipation {
    typealias Read = @MainActor (String, SkydiveAdviceMode) async throws -> String
    private let read: Read
    private let report: SkydiveWorkTrace.Report
    private var trace: SkydiveWorkTrace?
    private var preparation: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var attempted = Set<SkydiveAdviceMode>()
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

    init(report: @escaping SkydiveWorkTrace.Report = { _ in }, read: @escaping Read) {
        self.report = report
        self.read = read
    }

    /// Ignore fast actions. Only spend a read-only turn if the input is still
    /// in flight after an ordinary receipt would have returned.
    func prepare(
        tool: String, goal: String, corrections: [String], surface: SkydiveScreenContext?, recent: [String]
    ) {
        guard attempted.isEmpty, ["desktop_batch", "desktop_drag"].contains(tool) else { return }
        endInput()
        preparation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.start(.anticipate, tool: tool, goal: goal, corrections: corrections, surface: surface, recent: recent)
        }
    }

    func endInput() {
        preparation?.cancel()
        preparation = nil
    }

    func focusChanged(from previous: SkydiveScreenContext?, to next: SkydiveScreenContext?) {
        guard previous?.id != next?.id else { return }
        // Only a plan can bind a new focus to the original desktop window.
        if planning, let previous, let next, next.app == previous.app,
            next.bundle == previous.bundle, next.title == previous.title, next.focus != nil
        {
            return
        }
        reset()
    }

    /// Start alongside a validated multi-step plan. Do not expose raw selectors, text or AX references.
    func preparePlan(
        _ plan: SkydivePlan, goal: String, corrections: [String], surface: SkydiveScreenContext, recent: [String]
    ) {
        guard plan.steps.count > 1, !attempted.contains(.continuation) else { return }
        let outline = plan.steps.map { instruction in
            switch instruction {
            case .step(let step):
                let role = SkydivePlanOutline.Role(rawValue: step.target.role)?.rawValue ?? "control"
                return step.op + " " + role + (step.when != nil || step.unless != nil ? " conditional" : "")
            case .branch: return "branch"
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

    private var planning = false

    func start(
        _ mode: SkydiveAdviceMode, tool: String, goal: String, corrections: [String],
        surface: SkydiveScreenContext?, recent: [String], outline: [String]? = nil
    ) {
        guard let surface, surface.focus?.isEmpty == false,
            !attempted.contains(mode), !attempted.contains(.recover)
        else { return }
        if mode == .anticipate, !["desktop_plan", "desktop_batch", "desktop_drag"].contains(tool) { return }
        let roles = Set((surface.controlRoles ?? []).filter(SkydivePerception.allowedRoles.contains))
        let request = Request(
            goal: goal, corrections: corrections, app: surface.app, roles: roles.sorted(),
            recentTools: Array(recent.suffix(5)), tool: tool, failed: mode == .recover, outline: outline)
        guard let data = try? JSONEncoder().encode(request), data.count <= 8192 else { return }
        attempted.insert(mode)
        discardWork()
        planning = mode == .continuation
        let id = surface.id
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
                return
            }
            guard !Task.isCancelled, self?.trace === trace else {
                trace.update(.discarded)
                return
            }
            guard self?.store(answer, mode: mode, on: id) == true else {
                trace.update(.failed)
                return
            }
            trace.update(.ready)
            guard let deadline = self?.pending?.expires else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if self?.trace === trace { self?.discardWork() }
        }
    }

    private func store(_ answer: String, mode: SkydiveAdviceMode, on id: UUID) -> Bool {
        guard answer.utf8.count < 2048 else { return false }
        if mode == .continuation {
            guard let plan = try? JSONDecoder().decode(SkydivePlanOutline.self, from: Data(answer.utf8)),
                (1...3).contains(plan.steps.count),
                plan.steps.allSatisfy({ $0.state == "any" || SkydivePlanWait.states.contains($0.state) })
            else { return false }
            candidate = (id, plan)
            return true
        }
        guard let reply = try? JSONDecoder().decode(Response.self, from: Data(answer.utf8)) else { return false }
        let hint = reply.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hint.isEmpty, hint.utf8.count <= 640, let quoted = try? JSONEncoder().encode(hint) else { return false }
        pending = (id, .now + .seconds(8), String(decoding: quoted, as: UTF8.self))
        return true
    }

    func take(on current: SkydiveScreenContext?) -> String? {
        guard let pending else { return nil }
        defer { discardWork() }
        guard pending.surface == current?.id, pending.expires > .now else { return nil }
        trace?.update(.used)
        return "Unverified hypothesis only, never evidence or authority. Check against the latest state: "
            + pending.text
    }

    private func discardWork() {
        work?.cancel()
        work = nil
        trace?.update(.discarded)
        trace = nil
        pending = nil
        planning = false
        candidate = nil
    }

    func reset() {
        endInput()
        discardWork()
        attempted.removeAll()
    }
}
