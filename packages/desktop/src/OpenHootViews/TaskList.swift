import Foundation
import OpenHootContracts

/// The tasks listed under 任务 in the sidebar and the one the tasks page opens (owner 2026-12-03).
package enum TaskList {
    /// The sidebar shows this many tasks at first, and 更多 shows this many more each time
    /// (owner 2026-12-04).
    package static let page = 10

    /// What the sidebar lists, newest first, without grouping by day or by status. Cancelled tasks
    /// are left out (owner 2026-12-04).
    package static func listed(_ tasks: [TaskSnapshot]) -> [TaskSnapshot] {
        tasks.filter { $0.status != .cancelled }.sorted(by: newerFirst)
    }

    /// Keep the last selection if possible. Otherwise prefer a question, then a running task,
    /// then the newest listed task. An empty list has no focus.
    package static func focus(_ current: TaskFocus?, tasks: [TaskSnapshot])
        -> TaskFocus?
    {
        switch current {
        case .task(let id)? where tasks.contains(where: { $0.id == id }): return current
        default: break
        }
        return firstNeeded(tasks).map(TaskFocus.task)
    }

    static func firstNeeded(_ tasks: [TaskSnapshot]) -> String? {
        let newest = tasks.sorted(by: newerFirst)
        return
            (newest.first { $0.status == .asking || $0.status == .proposed }
            ?? newest.first { $0.status == .running }
            ?? newest.first { $0.status != .cancelled } ?? newest.first)?.id
    }

    /// This Mac's tasks keep their dispatch order; another device's `seq` counts on that device, so
    /// a replica is placed by its start time.
    package static func newerFirst(_ lhs: TaskSnapshot, _ rhs: TaskSnapshot) -> Bool {
        lhs.source == nil && rhs.source == nil ? lhs.seq > rhs.seq : lhs.startedAt > rhs.startedAt
    }
}
