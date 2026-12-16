import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootSupport
import OpenHootTelemetry

/// Keeps the task ledger, durable records and events in step as a task changes.
extension CoreEngine {

    /// Remove the durable records together before updating the open windows.
    @discardableResult
    func deleteTask(id: String) -> Bool {
        guard !closing, voiceSession?.state.taskID != id else { return false }
        // Only this session can own a running task. A saved status can predate an interruption.
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
            ledger.resultTask(id) != nil, ledger.task(id)?.status != "running"
        else { return false }
        let taskIDs = [id]
        do { try taskRepository.delete(id: id) } catch {
            deleteError = CoreProblem("storage.delete_failed", text: "记录未能删除，本机数据已保留")
            publishState()
            return false
        }
        context.forget(taskIDs: taskIDs)
        ledger.forget(Set(taskIDs))
        for run in runs { run.detection.ledgerChanged() }
        broadcast(.tasksCleared(ids: taskIDs))
        broadcast(.recordRemoved(id: id))
        if deleteError != nil {
            deleteError = nil
            publishState()
        }
        return true
    }

    /// Save feedback locally before publishing the change.
    func saveFeedback(taskID: String, revision: Int, choice: TaskFeedbackChoice) {
        let previous = ledger.resultTask(taskID)?.feedback
        let feedback = TaskFeedback(
            rating: choice.rating == .useful ? .useful : .notUseful,
            reason: choice.reason.flatMap { TaskFeedback.Reason(rawValue: $0.rawValue) },
            at: nowMS())
        // Choosing the saved choice again is not new feedback.
        guard previous?.rating != feedback.rating || previous?.reason != feedback.reason else {
            return
        }
        guard let rated = ledger.rated(taskID, revision: revision, feedback: feedback) else {
            return
        }
        do {
            try taskRepository.save(rated)
        } catch {
            taskStorageError = CoreProblem("storage.feedback_unsaved", text: "反馈尚未保存，请检查本机存储")
            publishState()
            return
        }
        ledger.keep(rated: rated)
        if ledger.task(taskID) != nil {
            broadcast(.task(wire(rated)))
        } else {
            let quotes = taskRepository.makeQuoteLookup(for: rated.sources)
            broadcast(.taskArchived(WireMapping.history(rated, savedQuote: quotes)))
        }
    }

    /// Finished tasks are archived when capture is off, except the `followUpTasks` that ended last.
    /// A capture that finishes behind a newer one archives too, as it would have at `off`; tasks of
    /// a capture still recording or finishing stay until that capture ends.
    func archiveFinishedTasks(afterPreviousCapture: Bool = false) {
        guard capture == "off" || afterPreviousCapture, !closing else { return }
        let open = Set(runs.filter { $0.phase != .off }.map(\.captureID))
        do {
            let finished = ledger.finishedForArchive(keeping: followUpTasks).filter { task in
                task.id != voiceSession?.state.taskID && !(task.contexts ?? []).contains { open.contains($0.meetingID) }
            }
            for task in finished { try taskRepository.save(task) }
            ledger.archive(finished)
            let cleared = finished.map(\.id)
            // Archived copies go out first, so the tasks page never loses a task in between.
            for task in finished { broadcast(.taskArchived(wire(task))) }
            if !cleared.isEmpty { broadcast(.tasksCleared(ids: cleared)) }
            if archiveError != nil {
                archiveError = nil
                publishState()
            }
        } catch {
            archiveError = CoreProblem(
                "storage.archive_unsaved", text: "任务归档尚未保存，当前任务已保留，请检查本机存储。")
            publishState()
        }
    }

    func handle(
        _ effects: [TaskEffect], timing: RuntimeDiagnostics.DetectionTiming? = nil,
        wakeID: String? = nil
    ) {
        executions.handle(effects, timing: timing, wakeID: wakeID)
    }

}
