import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport
import OpenHootTelemetry

/// Owns admission, revision fences and executor lifetime; capture can end independently.
@MainActor
final class ExecutionWorkflow {
    private let maxConcurrent: Int
    private let ledger: TaskLedger
    private let runner: any TaskExecuting
    private let repository: any TaskRepository
    private let diagnostics: RuntimeDiagnostics
    private let telemetry: CoreTelemetry
    private let context: (TaskRecord) throws -> String
    private let broadcast: (CoreMessage) -> Void
    private let settled: () -> Void
    private let completed: (TaskRecord) -> Void
    /// Which executor ran a finished revision.
    private let executed: (TaskRecord, String) -> Void
    /// Stop admitting work before model shutdown. In-flight results still belong to their
    /// revisions until the runner itself is stopped.
    private enum Phase { case active, quitting, closed }
    private var phase = Phase.active
    private struct ScheduledJob {
        let revision: Int
        var deferredWakeID: String?
        let task: Task<Void, Never>
    }
    private var jobs: [String: ScheduledJob] = [:]
    /// Original in-flight revision whose report the latest presentation amendment is awaiting.
    private var presentationSources: [String: Int] = [:]
    private(set) var runningJobs = 0
    var pendingCount: Int { jobs.count }
    var pendingDispatchWakes: Set<String> {
        Set(jobs.values.compactMap(\.deferredWakeID))
    }

    init(
        maxConcurrent: Int, ledger: TaskLedger, executor: any TaskExecuting,
        repository: any TaskRepository,
        diagnostics: RuntimeDiagnostics, telemetry: CoreTelemetry = .disabled,
        context: @escaping (TaskRecord) throws -> String,
        publish: @escaping (CoreMessage) -> Void, settled: @escaping () -> Void,
        completed: @escaping (TaskRecord) -> Void,
        executed: @escaping (TaskRecord, String) -> Void = { _, _ in }
    ) {
        self.maxConcurrent = maxConcurrent
        self.ledger = ledger
        self.runner = executor
        self.repository = repository
        self.diagnostics = diagnostics
        self.telemetry = telemetry
        self.context = context
        self.broadcast = publish
        self.settled = settled
        self.completed = completed
        self.executed = executed
    }

    func beginShutdown() { phase = .quitting }

    func shutdown() async {
        phase = .closed
        await runner.shutdown()
        for job in Array(jobs.values) { await job.task.value }
    }

    func handle(
        _ effects: [TaskEffect], timing: RuntimeDiagnostics.DetectionTiming? = nil,
        wakeID: String? = nil
    ) {
        for effect in effects {
            switch effect {
            case .cancel(let id):
                presentationSources[id] = nil
                runner.cancel(id)
            case .revisePresentation(let id):
                if presentationSources[id] == nil { presentationSources[id] = jobs[id]?.revision }
                if let task = ledger.task(id) { diagnostics.queued(task, timing: timing) }
                broadcast(.cue(.dispatch, taskId: id, wakeID: wakeID))
                schedule(id, wakeID: wakeID)
            case .start(let id):
                if let task = ledger.task(id) { diagnostics.queued(task, timing: timing) }
                broadcast(.cue(.dispatch, taskId: id, wakeID: wakeID))
                schedule(id, wakeID: wakeID)
            case .restart(let id), .reread(let id):
                presentationSources[id] = nil
                if let task = ledger.task(id) { diagnostics.queued(task, timing: timing) }
                // Words read again were dispatched when first heard; an amend or resume sounds now.
                if case .restart = effect, ledger.task(id)?.continuation?.dispatchState == nil {
                    broadcast(.cue(.dispatch, taskId: id, wakeID: wakeID))
                }
                runner.cancel(id)
                schedule(id, wakeID: wakeID)
            case .answered(let id):
                // Finished as created: the answer is shown like a finished task, with no dispatch.
                broadcast(.cue(.done, taskId: id, wakeID: wakeID))
            case .continued(let id):
                presentationSources[id] = nil
                if let task = ledger.task(id) {
                    diagnostics.queued(task, timing: timing)
                    if let continuation = task.continuation, continuation.reason == .reply,
                        continuation.followUpText != nil, continuation.dispatchState == nil
                    {
                        broadcast(.cue(.dispatch, taskId: id, wakeID: wakeID))
                    }
                }
                schedule(id, wakeID: wakeID)
            }
        }
    }

    private func schedule(_ id: String, wakeID: String?) {
        // An answer never reaches an executor, whatever path asked for it.
        guard phase == .active, let task = ledger.task(id), task.kind != "answer" else { return }
        // An agent may describe a spoken reply only after its capture and detection have ended.
        let deferredWakeID = task.continuation?.dispatchState == nil ? nil : wakeID
        let previous = jobs[id]?.task
        let job = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if jobs[id]?.revision == task.revision { jobs.removeValue(forKey: id) }
            }
            while runningJobs >= maxConcurrent && phase == .active {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard phase == .active, let latest = ledger.task(id), latest.status == "running",
                latest.revision == task.revision
            else {
                diagnostics.finished(task, state: "cancelled")
                return
            }
            presentationSources[id] = nil
            let started = ContinuousClock.now
            let elapsedMS = { Int((ContinuousClock.now - started) / .milliseconds(1)) }
            let executionContext: String
            do {
                try repository.save(latest)
                executionContext = try context(latest)
            } catch {
                if ledger.finish(
                    id, revision: task.revision, status: "failed",
                    text: "任务或上下文未能保存，执行尚未开始，请检查本机存储。\n\(error.localizedDescription)",
                    failure: TaskFailure(.persist, .storage(error)),
                    problem: CoreProblem("task.persist_failed", text: ""))
                {
                    diagnostics.finished(task, state: "failed")
                    if let failed = ledger.task(id) {
                        telemetry.taskFailed(failed, elapsedMS: elapsedMS())
                    }
                    broadcast(.cue(.failed, taskId: id))
                    settled()
                }
                return
            }
            runningJobs += 1
            diagnostics.started(task)
            // Metric questions are answered within seconds; only other work may wait for later.
            let mayDefer = latest.kind != "metric" && latest.cleanup != true
            let result = await runner.run(latest, transcript: executionContext, mayDefer: mayDefer) {
                [weak self] progress in
                guard let self, let current = self.ledger.task(id) else { return }
                if progress.problem == nil, progress.text.hasPrefix(TaskDispatchDescription.progressPrefix) {
                    if let description = TaskDispatchDescription.progress(progress.text),
                        self.ledger.describeReply(id, revision: task.revision, description: description)
                    {
                        self.jobs[id]?.deferredWakeID = nil
                        self.broadcast(.cue(.dispatch, taskId: id, wakeID: deferredWakeID))
                    }
                    return
                }
                let revision = self.presentationSources[id] == task.revision ? current.revision : task.revision
                self.ledger.progress(id, revision: revision, text: progress.text, problem: progress.problem)
            }
            var status = result.status.rawValue
            var text = result.text
            var failure = result.failure
            var problem = result.problem
            runningJobs -= 1
            // A presentation amendment owns the original local outcome even if it advanced several
            // revisions. Ordinary amendments and cancellations still discard superseded results.
            guard let current = ledger.task(id), owns(current, from: task) else {
                diagnostics.finished(
                    task, state: status == "cancelled" || phase == .closed ? "cancelled" : "superseded")
                return
            }
            let awaitingPresentation = presentationSources[id] == task.revision
            // An executor that disappears as the core quits leaves its task interrupted.
            // Keep reported failures, including completed turns with unconfirmed actions.
            let interrupted =
                phase == .quitting && status == "failed"
                && (failure == nil || failure == TaskFailure(.protocol, .executorExitedEarly)
                    || failure == TaskFailure(.running, .executorNoResult))
            if interrupted || phase == .closed || status == "cancelled" {
                if phase != .active, let receipts = result.actionReceipts {
                    ledger.recordActionReceipts(receipts, for: id, revision: current.revision)
                }
                diagnostics.finished(task, state: "cancelled")
                return
            }
            // Publishing the report and the ledger result must share the same revision fence.
            // Keep this path synchronous so an amend/cancel cannot arrive between the two writes.
            // A `WAIT:` or `ASK:` report and a cancelled task's clean-up are not the task's result.
            if TaskLedger.result(status: status, text: text).status == "done",
                TaskReport.parse(text) == nil, current.cleanup != true
            {
                do {
                    try repository.saveResult(text, task: current)
                    if awaitingPresentation {
                        var source = TaskLedger.finishedRecord(latest, status: status, text: text)
                        source.session = result.session ?? source.session
                        source.actionReceipts = result.actionReceipts
                        source.resultMode = .text
                        try repository.save(source)
                        presentationSources[id] = nil
                        ledger.preparePresentation(
                            id, revision: current.revision, report: text, session: result.session,
                            actionReceipts: result.actionReceipts)
                        diagnostics.finished(task, state: "done")
                        if let executor = result.executor { executed(source, executor.rawValue) }
                        return
                    }
                } catch {
                    status = "failed"
                    text = "任务结果未能保存，请检查任务目录权限和可用空间。\n\n执行结果：\n\(text)"
                    failure = TaskFailure(.resultSave, .storage(error))
                    problem = CoreProblem("task.result_unsaved", text: "")
                }
            }
            if awaitingPresentation { presentationSources[id] = nil }
            // The ledger keeps a cause only for a failed task. A "done" reply that it rejects as
            // empty returned no result; a failed run that gave no cause is unknown.
            let cause =
                failure ?? TaskFailure(.running, status == "done" ? .executorNoResult : .executorUnknown)
            if ledger.finish(
                id, revision: current.revision, status: status, text: text, failure: cause,
                problem: problem, session: result.session, actionReceipts: result.actionReceipts)
            {
                diagnostics.finished(task, state: ledger.task(id)?.status ?? status)
                if let finished = ledger.task(id) {
                    if let executor = result.executor { executed(finished, executor.rawValue) }
                }
                if let finished = ledger.task(id), finished.status == "done" {
                    // Archive a stopped capture's pending revision before publishing the completion cue.
                    settled()
                    completed(finished)
                    return
                }
                switch ledger.task(id)?.status {
                case TaskRecord.waiting: broadcast(.cue(.waiting, taskId: id))
                case TaskRecord.asking: broadcast(.cue(.asking, taskId: id))
                // A cancelled task's clean-up turn ended; the cancel was already heard.
                case "cancelled": break
                default:
                    if let failed = ledger.task(id) {
                        telemetry.taskFailed(failed, result: result, elapsedMS: elapsedMS())
                    }
                    broadcast(.cue(.failed, taskId: id))
                }
                settled()
            }
        }
        jobs[id] = ScheduledJob(revision: task.revision, deferredWakeID: deferredWakeID, task: job)
    }

    /// Whether a run started at `task`'s revision still owns the task. Only then is what it reports
    /// kept or learned.
    private func owns(_ current: TaskRecord, from task: TaskRecord) -> Bool {
        current.status == "running"
            && (current.revision == task.revision
                || (presentationSources[task.id] == task.revision && current.allowsLocalConnectors))
    }
}
