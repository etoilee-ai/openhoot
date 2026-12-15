import Foundation
import OpenHootContracts
import OpenHootInterface

/// App-only completion gate. The core's execution result stays unchanged on disk and on the wire.
@MainActor
package struct TaskResultLifecycle {
    package init() {}
    private struct Entry {
        let task: TaskSnapshot
        var status: ResultPage.Status = .running
        var cleared = false
    }
    private var entries: [String: Entry] = [:]

    package var phases: [String: ResultPage.Status] { entries.mapValues(\.status) }

    package mutating func begin(_ task: TaskSnapshot, cleared: Bool = false) {
        entries[task.id] = Entry(task: task, cleared: cleared)
    }

    package func original(_ task: TaskSnapshot) -> TaskSnapshot {
        guard let entry = entries[task.id], entry.task.startedAt == task.startedAt else {
            return task
        }
        return entry.task
    }

    package mutating func receive(_ message: CoreMessage) -> CoreMessage? {
        switch message {
        case .snapshot(let state, let transcript, let tasks):
            let ids = Set(tasks.map(\.id))
            entries = entries.filter { ids.contains($0.key) || $0.value.cleared }
            return .snapshot(state: state, transcript: transcript, tasks: tasks.map { project($0) })
        case .task(let task): return .task(project(task))
        case .tasksCleared(let ids):
            for id in ids {
                // Keep the pending page cue without keeping the archived task on the island.
                if entries[id]?.status == .running || entries[id]?.status == .failed {
                    entries[id]?.cleared = true
                } else {
                    entries.removeValue(forKey: id)
                }
            }
            return message
        case .cue(.done, let id, _) where entries[id] != nil:
            // The surface owns this completion cue, including when the core cue arrives late.
            return nil
        default: return message
        }
    }

    package mutating func finish(_ id: TaskResultID, status: ResultPage.Status) -> [CoreMessage] {
        guard var entry = entries[id.taskID], TaskResultID(entry.task) == id,
            entry.status != status, entry.status != .cancelled,
            status != .done || entry.status == .running
        else { return [] }
        let announces = entry.status == .running && (status == .done || status == .failed)
        entry.status = status
        entries[id.taskID] = entry
        let update = CoreMessage.task(project(entry.task))
        var messages = [update]
        // A failed page is silent: the task completes as its text result, with the usual cue.
        // A page that fails after it appeared already announced the completion; it only stops
        // being offered.
        if announces { messages.append(.cue(.done, taskId: id.taskID)) }
        if entry.cleared, status != .running {
            // These messages are applied synchronously: supply the cue snapshot, then remove it
            // before the UI renders. A late page callback must not resurrect an archived task.
            // A failed entry stays so the archived task never offers the page that failed.
            if status != .failed { entries.removeValue(forKey: id.taskID) }
            messages.append(.tasksCleared(ids: [id.taskID]))
        }
        return messages
    }

    /// A page opened by hand failed: there is no completion to announce, only a page to stop
    /// offering. An entry the completion flow already owns is left to it.
    package mutating func markFailed(_ task: TaskSnapshot) {
        guard entries[task.id] == nil else { return }
        entries[task.id] = Entry(task: task, status: .failed, cleared: true)
    }

    /// Releases a closed page's entry. A failed one stays, so the page is never offered again.
    package mutating func discard(_ id: TaskResultID) {
        guard let entry = entries[id.taskID], TaskResultID(entry.task) == id,
            entry.status != .failed
        else { return }
        entries.removeValue(forKey: id.taskID)
    }

    package func pending(_ taskID: String) -> TaskResultID? {
        guard let entry = entries[taskID], entry.status == .running else { return nil }
        return TaskResultID(entry.task)
    }

    private mutating func project(_ task: TaskSnapshot) -> TaskSnapshot {
        guard let entry = entries[task.id] else { return task }
        guard task.status == .done, TaskResultID(entry.task) == TaskResultID(task) else {
            entries.removeValue(forKey: task.id)
            return task
        }
        return task
    }
}
