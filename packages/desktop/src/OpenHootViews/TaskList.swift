import Foundation
import OpenHootContracts
import OpenHootInterface

/// Which tasks the tasks page lists, in which order, and which one it opens.
package enum TaskList {
    /// Newest first, without grouping by day or by status. Cancelled tasks are left out (owner
    /// 2026-12-04), except the open one: it stays until another is chosen.
    package static func listed(_ tasks: [TaskSnapshot], open: TaskFocus? = nil) -> [TaskSnapshot] {
        tasks.filter { $0.status != .cancelled || open == .task($0.id) }.sorted(by: newerFirst)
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

    /// The task `step` rows below the chosen one; the ends of the list hold.
    static func moved(_ step: Int, from focus: TaskFocus?, in listed: [TaskSnapshot]) -> TaskFocus? {
        guard !listed.isEmpty else { return nil }
        guard case .task(let id)? = focus, let current = listed.firstIndex(where: { $0.id == id }) else {
            return .task(listed[0].id)
        }
        return .task(listed[min(max(current + step, 0), listed.count - 1)].id)
    }

    /// This Mac's tasks keep their dispatch order; another device's `seq` counts on that device, so
    /// a replica is placed by its start time.
    package static func newerFirst(_ lhs: TaskSnapshot, _ rhs: TaskSnapshot) -> Bool {
        lhs.source == nil && rhs.source == nil ? lhs.seq > rhs.seq : lhs.startedAt > rhs.startedAt
    }

    /// When a task started: `16:52` today, `Yesterday 18:20`, or `Dec 3 18:20`.
    static func time(_ startedAt: Double, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: startedAt / 1000)
        let time = PageText.time(date, calendar: calendar)
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day
        switch days {
        case 0: return time
        case 1: return L10n.text("昨天 \(time)", "Yesterday \(time)")
        default: return "\(PageText.day(date, now: now, calendar: calendar)) \(time)"
        }
    }
}
