import OpenHootContracts
import OpenHootInterface

/// This launch only. IDs join live events to the task list in memory. A snapshot alone never
/// starts a count, including when opening History or reconnecting to the helper.
@MainActor
struct OpenHootTaskActivity {
    var onUsage: UsageListener? {
        didSet {
            guard oldValue != nil else { return }
            // Revoking a grant also releases any pending reports outside the Home window.
            requestReports.removeAll()
            let shown = Set(dispatchOrder)
            dispatched = dispatched.filter { shown.contains($0.key) }
            for id in dispatchOrder { dispatched[id]?.report = nil }
        }
    }

    /// Keep only outcome fields. An excluded live copy still shadows its archive.
    private struct Sample {
        enum Executor: String { case codex, claude }
        let status: TaskSnapshot.Status?
        let executor: Executor?
        let revision: Int?
        let failure: UsageEvent.Failure?

        init(_ task: TaskSnapshot) {
            status = task.source == nil && task.remote == nil && task.kind != .answer ? task.status : nil
            revision = task.revision
            failure = status == .failed ? OpenHootTaskActivity.failure(task) : nil
            executor = task.session.flatMap { Executor(rawValue: $0.executor) }
        }
    }

    private struct Dispatch {
        var live: Sample?
        var archived: Sample?
        var report: UsageListener?
        var previousRevision: Int?
        var awaitingStart = false
    }

    private var requestReports: [String: UsageListener] = [:]
    private var requests: [(id: String, handled: Bool)] = []
    private var dispatchOrder: [String] = []
    private var dispatched: [String: Dispatch] = [:]
    private var confirmations: [Bool] = []

    mutating func requestStarted(_ id: String, pendingWakeIDs: [String]) {
        guard let onUsage else { return }
        // Drop finished and interrupted requests independently of the toast and Home windows.
        // Earlier IDs only keep an existing grant. They can never acquire the current one here.
        let pending = Set(pendingWakeIDs)
        requestReports = requestReports.filter { pending.contains($0.key) }
        requestReports[id] = onUsage
    }

    mutating func requestEnded(_ id: String, handled: Bool) {
        guard !requests.contains(where: { $0.id == id }) else { return }
        if requests.count == OpenHootTaskStatistics.limit { requests.removeFirst() }
        requests.append((id, handled))
        // A spoken follow-up can still receive its dispatch cue after detection finishes.
        requestReports[id]?(.request(handled: handled))
    }

    mutating func dispatch(_ id: String, live: TaskSnapshot?, archived: TaskSnapshot?, wakeID: String? = nil) {
        // A follow-up or retry renews the same task's place in the window.
        dispatchOrder.removeAll { $0 == id }
        if dispatchOrder.count == OpenHootTaskStatistics.limit {
            let oldest = dispatchOrder.removeFirst()
            if dispatched[oldest]?.report == nil { dispatched.removeValue(forKey: oldest) }
        }
        dispatchOrder.append(id)
        let prior = live ?? archived
        // A spoken dispatch belongs to its original wake. A standalone retry starts at dispatch.
        let report = if let wakeID { requestReports[wakeID] } else { onUsage }
        dispatched[id] = Dispatch(
            live: live.map(Sample.init), archived: archived.map(Sample.init), report: report,
            previousRevision: prior?.revision,
            awaitingStart: prior.map { [.done, .failed, .cancelled].contains($0.status) } ?? false)
    }

    func tracks(_ id: String) -> Bool { dispatched[id] != nil }

    mutating func replaceLive(_ tasks: [TaskSnapshot]) {
        guard !dispatched.isEmpty else { return }
        // Resolve archives only after replacing the entire live set.
        let tracked = Array(dispatched.keys)
        for id in tracked { dispatched[id]?.live = nil }
        for task in tasks where tracks(task.id) { dispatched[task.id]?.live = Sample(task) }
        for id in tracked { finishIfNeeded(id) }
    }

    mutating func updateLive(_ task: TaskSnapshot) {
        dispatched[task.id]?.live = Sample(task)
        finishIfNeeded(task.id)
    }

    mutating func updateArchive(_ task: TaskSnapshot) {
        dispatched[task.id]?.archived = Sample(task)
        finishIfNeeded(task.id)
    }

    /// Only a fresh dispatch can produce an outcome. Reconnects and archived copies cannot repeat it.
    private mutating func finishIfNeeded(_ id: String) {
        guard let tracked = dispatched[id], let report = tracked.report,
            let sample = tracked.live ?? tracked.archived
        else { return }
        guard let status = sample.status else {
            clearReport(id)
            return
        }
        guard let outcome = UsageEvent.TaskOutcome(rawValue: status.rawValue) else {
            dispatched[id]?.awaitingStart = false
            return
        }
        if tracked.awaitingStart && tracked.previousRevision == sample.revision { return }
        clearReport(id)
        report(.task(outcome, failure: sample.failure))
    }

    private mutating func clearReport(_ id: String) {
        if dispatchOrder.contains(id) {
            dispatched[id]?.report = nil
        } else {
            dispatched.removeValue(forKey: id)
        }
    }

    private nonisolated static func failure(_ task: TaskSnapshot) -> UsageEvent.Failure {
        let codes = [task.summaryProblem, task.dispatchProblem, task.resultProblem, task.progressProblem]
            .compactMap { $0 }.flatMap(\.codesWithin)
        for code in codes {
            switch code {
            case "executor.timed_out", "executor.start_timed_out", "executor.login_timed_out": return .timeout
            case "executor.signed_out", "executor.login_failed": return .account
            case "executor.command_missing", "executor.node_missing", "executor.node_not_found",
                "executor.invalid_model",
                "executor.cannot_run", "executor.not_executable":
                return .setup
            case "executor.offline_unreachable", "executor.offline_refused": return .network
            case "task.persist_failed", "task.result_unsaved", "task.context_unsaved": return .storage
            default: continue
            }
        }
        return codes.contains { $0.hasPrefix("executor.") } ? .agent : .other
    }

    mutating func clearLive(_ ids: [String]) {
        for id in ids {
            dispatched[id]?.live = nil
            finishIfNeeded(id)
        }
    }

    mutating func remove(_ ids: Set<String>) {
        dispatchOrder.removeAll { ids.contains($0) }
        for id in ids { dispatched.removeValue(forKey: id) }
    }

    mutating func confirmComputerUse(_ confirmed: Bool) {
        if confirmations.count == OpenHootTaskStatistics.limit { confirmations.removeFirst() }
        confirmations.append(confirmed)
    }

    func summary() -> OpenHootTaskStatistics {
        var result = OpenHootTaskStatistics()
        result.handled = requests.filter(\.handled).count
        result.noAction = requests.count - result.handled
        result.approved = confirmations.filter { $0 }.count
        result.declined = confirmations.count - result.approved
        // Home always shows its 100 most recent dispatches, regardless of pending reports.
        for id in dispatchOrder {
            guard let dispatch = dispatched[id], let sample = dispatch.live ?? dispatch.archived,
                let status = sample.status
            else { continue }
            switch status {
            case .done: result.done += 1
            case .failed: result.failed += 1
            case .cancelled: result.cancelled += 1
            case .running: result.running += 1
            case .asking, .proposed: result.needsReply += 1
            case .waiting: result.waiting += 1
            }
            switch sample.executor {
            case .codex: result.codex += 1
            case .claude: result.claude += 1
            case nil: break
            }
        }
        return result
    }
}

/// The card receives counts only. One request can hand off text or dispatch several tasks.
package struct OpenHootTaskStatistics {
    package static let limit = 100
    package fileprivate(set) var handled = 0
    package fileprivate(set) var noAction = 0
    package fileprivate(set) var done = 0
    package fileprivate(set) var failed = 0
    package fileprivate(set) var cancelled = 0
    package fileprivate(set) var running = 0
    package fileprivate(set) var needsReply = 0
    package fileprivate(set) var waiting = 0
    package fileprivate(set) var codex = 0
    package fileprivate(set) var claude = 0
    package fileprivate(set) var approved = 0
    package fileprivate(set) var declined = 0

    package var resolved: Int { done + failed }
    package var tasks: Int { resolved + cancelled + running + needsReply + waiting }
    package var isEmpty: Bool { handled + noAction + tasks + approved + declined == 0 }
}

extension ActivityOverlayModel {
    package var onTaskUsage: UsageListener? {
        get { openHootTaskActivity.onUsage }
        set { openHootTaskActivity.onUsage = newValue }
    }

    package var openHootTaskStatistics: OpenHootTaskStatistics {
        openHootTaskActivity.summary()
    }

    package func recordComputerUseDecision(confirmed: Bool) {
        openHootTaskActivity.confirmComputerUse(confirmed)
    }
}
