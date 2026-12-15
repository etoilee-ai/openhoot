import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

/// Keeps the live projections separate from the immutable context attached to each task revision.
@MainActor
final class CaptureContextWorkflow {
    private let repository: any CaptureContextRepository
    private var tasks: [String: TaskRecord] = [:]
    private var resultRefs: [String: String] = [:]
    private var pendingTranscripts: [String: CaptureTranscript] = [:]
    private var transcriptWrites: [String: (at: Double, saved: CaptureTranscript?)] = [:]
    private let now: () -> Double
    private var transcriptErrors: Set<String> = []
    private var taskErrors: Set<String> = []
    var error: CoreProblem? {
        if !transcriptErrors.isEmpty {
            return CoreProblem(
                "storage.context_unsaved", text: "转写上下文尚未保存，已有文件保留；相关任务将在执行前报告错误。")
        }
        if !taskErrors.isEmpty {
            return CoreProblem("storage.task_context_unsaved", text: "任务上下文尚未保存，请检查本机存储；已有结果保留。")
        }
        return nil
    }

    init(repository: any CaptureContextRepository, now: @escaping () -> Double = nowMS) {
        self.repository = repository
        self.now = now
    }

    func restore(_ saved: [TaskRecord]) {
        for task in saved where task.contexts != nil {
            tasks[task.id] = task
            if task.status == "done" {
                do {
                    try saveResult(task)
                    taskErrors.remove(task.id)
                } catch { taskErrors.insert(task.id) }
            }
        }
    }

    func transcript(_ value: CaptureTranscript, force: Bool = true) {
        pendingTranscripts[value.meetingID] = value
        flushTranscripts(force: force || value.ended)
    }

    /// Capture coalesces writes to once per second; dispatch and finalization force a flush.
    func flushTranscripts(force: Bool = false) {
        for (id, value) in pendingTranscripts {
            let previous = transcriptWrites[id]
            let at = now()
            guard force || at - (previous?.at ?? -.infinity) >= 1_000 else { continue }
            do {
                if previous?.saved != value { try repository.saveTranscript(value) }
                // Only live captures need a cached copy to skip unchanged writes.
                transcriptWrites[id] = value.ended ? nil : (at, value)
                pendingTranscripts.removeValue(forKey: id)
                transcriptErrors.remove(id)
            } catch {
                transcriptWrites[id] = (at, previous?.saved)
                transcriptErrors.insert(id)
            }
        }
    }

    func taskChanged(_ task: TaskRecord) {
        tasks[task.id] = task
        do {
            if task.status == "done" { try saveResult(task) }
            for id in Set((task.contexts ?? []).map(\.meetingID)) {
                try repository.saveTasks(rows(meetingID: id), meetingID: id)
            }
            taskErrors.remove(task.id)
        } catch {
            taskErrors.insert(task.id)
        }
    }

    func forget(taskIDs: [String]) {
        let ids = Set(taskIDs)
        let affected = Set(tasks.values.filter { ids.contains($0.id) }.flatMap { ($0.contexts ?? []).map(\.meetingID) })
        for id in ids {
            tasks[id] = nil
            try? repository.removeResults(taskID: id)
        }
        resultRefs = resultRefs.filter { key, _ in !ids.contains(String(key.split(separator: ":").first ?? "")) }
        taskErrors.subtract(ids)
        for capture in affected {
            try? repository.saveTasks(rows(meetingID: capture), meetingID: capture)
        }
    }

    func rows(meetingID: String, including live: [TaskRecord] = []) -> [TaskContext] {
        var selected = tasks.filter {
            $0.value.contexts?.contains { $0.meetingID == meetingID } == true
        }
        for task in live { selected[task.id] = task }
        return selected.values.sorted { $0.seq < $1.seq }.map {
            TaskContext($0, resultRef: resultRefs[key($0)])
        }
    }

    /// The agent can also see live tasks from other captures.
    func executionContext(_ task: TaskRecord, alsoShowing live: [TaskRecord] = []) throws -> String {
        guard task.contexts?.last != nil else {
            throw CoreFailure(CoreProblem("task.context_missing", text: "任务缺少转写上下文，执行尚未开始；请重新明确提出请求。"))
        }
        let ids = TaskExecutionPrompt.captureIDs(task)
        flushTranscripts(force: true)
        var access: [TaskExecutionPrompt.Access] = []
        for id in ids {
            guard !transcriptErrors.contains(id) else {
                throw CoreFailure(CoreProblem("task.context_unsaved", text: "转写上下文尚未保存，执行尚未开始，请检查本机存储。"))
            }
            try repository.saveTasks(rows(meetingID: id), meetingID: id)
            access.append(
                .init(
                    meetingID: id, transcriptPath: try repository.transcriptPath(meetingID: id),
                    tasksPath: try repository.tasksPath(meetingID: id)))
        }
        var shown = tasks.filter {
            $0.key != task.id
                && !Set(ids).isDisjoint(with: ($0.value.contexts ?? []).map(\.meetingID))
        }
        for other in live where other.id != task.id {
            shown[other.id] = other
        }
        let other = shown.values.sorted { $0.seq < $1.seq }.map {
            TaskContext($0, resultRef: resultRefs[key($0)])
        }
        guard let prompt = try TaskExecutionPrompt.render(task: task, other: other, access: access) else {
            throw CoreFailure(CoreProblem("task.context_missing", text: "任务缺少转写上下文，执行尚未开始；请重新明确提出请求。"))
        }
        return prompt
    }

    private func key(_ task: TaskRecord) -> String { "\(task.id):\(task.revision)" }

    private func saveResult(_ task: TaskRecord) throws {
        // SQLite is authoritative. Missing projections are rebuilt; conflicting files are preserved.
        if let detail = task.detail {
            resultRefs[key(task)] = try repository.saveResult(
                "SUMMARY: \(task.summary ?? "")\n\n\(detail)", taskID: task.id,
                revision: task.revision)
        } else {
            resultRefs[key(task)] = try repository.resultPath(
                taskID: task.id, revision: task.revision)
        }
    }
}
