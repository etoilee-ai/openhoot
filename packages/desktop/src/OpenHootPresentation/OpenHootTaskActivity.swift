import OpenHootContracts
import OpenHootInterface

/// Pending usage events for a single sharing grant. A snapshot alone never starts a report.
@MainActor
struct OpenHootTaskActivity {
    var onUsage: UsageListener? {
        didSet {
            // Neither a delayed cue nor a retry in progress can inherit a new grant.
            requests.removeAll()
            dispatched.removeAll()
        }
    }

    /// Keep only outcome fields. An excluded live copy still shadows its archive.
    private struct Sample {
        let status: TaskSnapshot.Status?
        let revision: Int?
        let failure: UsageEvent.Failure?

        init(_ task: TaskSnapshot) {
            status = task.source == nil && task.remote == nil && task.kind != .answer ? task.status : nil
            revision = task.revision
            failure = status == .failed ? OpenHootTaskActivity.failure(task) : nil
        }
    }

    private struct Dispatch {
        var live: Sample?
        var archived: Sample?
        var previousRevision: Int?
        var awaitingStart = false
    }

    private enum Request { case pending, ended }
    private var requests: [String: Request] = [:]
    private var dispatched: [String: Dispatch] = [:]

    mutating func requestStarted(_ id: String, pendingWakeIDs: [String]) {
        guard onUsage != nil, requests[id] == nil else { return }
        // An earlier wake can retain its eligibility, but never acquire it here.
        let pending = Set(pendingWakeIDs)
        requests = requests.filter { pending.contains($0.key) }
        requests[id] = .pending
    }

    mutating func requestEnded(_ id: String, handled: Bool) {
        guard requests[id] == .pending else { return }
        // Keep the wake eligible for a deferred follow-up without reporting a second end.
        requests[id] = .ended
        onUsage?(.request(handled: handled))
    }

    mutating func dispatch(_ id: String, live: TaskSnapshot?, archived: TaskSnapshot?, wakeID: String? = nil) {
        let prior = live ?? archived
        // The helper publishes the running reply before its cue, even for a delayed description.
        // Leave the original dispatch intact. A later grant cannot start tracking it again.
        if wakeID == nil, prior?.clarificationAnswer != nil { return }

        // A spoken dispatch belongs to its original wake. A standalone retry starts at dispatch.
        guard onUsage != nil, wakeID.map({ requests[$0] != nil }) ?? true else {
            dispatched.removeValue(forKey: id)
            return
        }
        dispatched[id] = Dispatch(
            live: live.map(Sample.init), archived: archived.map(Sample.init),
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
        guard let onUsage, let tracked = dispatched[id],
            let sample = tracked.live ?? tracked.archived
        else { return }
        guard let status = sample.status else {
            dispatched.removeValue(forKey: id)
            return
        }
        guard let outcome = UsageEvent.TaskOutcome(rawValue: status.rawValue) else {
            dispatched[id]?.awaitingStart = false
            return
        }
        if tracked.awaitingStart && tracked.previousRevision == sample.revision { return }
        dispatched.removeValue(forKey: id)
        onUsage(.task(outcome, failure: sample.failure))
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
        for id in ids { dispatched.removeValue(forKey: id) }
    }
}

extension ActivityOverlayModel {
    package var onTaskUsage: UsageListener? {
        get { openHootTaskActivity.onUsage }
        set { openHootTaskActivity.onUsage = newValue }
    }
}
