import Foundation
import SwiftUI
import Testing

@testable import OpenHootContracts
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct TaskListTests {
    private static func task(_ id: String, seq: Int, _ status: TaskSnapshot.Status = .done)
        -> TaskSnapshot
    {
        TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .note, title: id, dispatchText: "正在整理",
            status: status, startedAt: Double(seq) * 1000, revision: 1)
    }

    @Test func thePageListsTheNewestWithoutGroupsOrCancelledTasks() {
        let tasks = (1...12).map { seq in
            Self.task(
                "t\(seq)", seq: seq,
                seq == 1 ? .asking : seq == 2 ? .waiting : seq == 5 ? .cancelled : .done)
        }
        // Neither the day nor a question or a wait moves a task up the list.
        #expect(
            TaskList.listed(tasks).map(\.id)
                == [12, 11, 10, 9, 8, 7, 6, 4, 3, 2, 1].map { "t\($0)" })
        // With nothing else to open, the page opens the newest task the list shows.
        let cancelled = Self.task("cancelled", seq: 2, .cancelled)
        // History can still open the detail with no visible row on the left.
        #expect(TaskList.listed([cancelled]).isEmpty)
        #expect(TaskList.focus(.task("cancelled"), tasks: [cancelled]) == .task("cancelled"))
        #expect(
            TaskList.focus(nil, tasks: [Self.task("done", seq: 1), cancelled])
                == .task("done"))
    }

    @Test func thePageKeepsTheTaskLastOpenedWhileItIsThere() {
        let tasks = [Self.task("a", seq: 1), Self.task("b", seq: 2)]
        #expect(TaskList.focus(.task("a"), tasks: tasks) == .task("a"))
    }

    @Test func otherwiseItOpensWhatMostNeedsThePerson() {
        let done = Self.task("done", seq: 3)
        let running = Self.task("running", seq: 1, .running)
        let asking = Self.task("asking", seq: 2, .asking)
        // A deleted task, or nothing opened yet: asking, then running, then the newest.
        #expect(
            TaskList.focus(.task("gone"), tasks: [done, running, asking])
                == .task("asking"))
        #expect(TaskList.focus(nil, tasks: [done, running]) == .task("running"))
        #expect(TaskList.focus(nil, tasks: [done]) == .task("done"))
        // Runs for other devices ended: back to the tasks, or to nothing.
        #expect(TaskList.focus(nil, tasks: []) == nil)
    }

    @Test func aSpokenRecordOpensItsTaskOnTheTasksPage() {
        let state = MainWindowState()
        state.selection = .records
        state.revealTask("t1")
        #expect(state.selection == .tasks && state.taskFocus == .task("t1"))
    }

    @Test func theListsGroupTheirRowsByDayNewestFirst() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000))
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        func item(_ id: String, _ date: Date) -> OpenHootInputHistory.Item {
            .init(id: id, text: id, at: date.timeIntervalSince1970 * 1000)
        }
        let items = [
            item("late", today.addingTimeInterval(7200)), item("early", today.addingTimeInterval(60)),
            item("before", yesterday.addingTimeInterval(3600)),
        ]
        let days = MainDayList<OpenHootInputHistory.Item, EmptyView>.days(items, at: \.at)
        #expect(days.map(\.id) == [today, yesterday])
        #expect(days.map { $0.items.map(\.id) } == [["late", "early"], ["before"]])
    }

    @Test func historyKeepsTheRecordLastOpenedWhileItIsThere() {
        let entries = OpenHootHistory.entries(
            [], inputs: [.init(id: "b", text: "b", at: 2000), .init(id: "a", text: "a", at: 1000)])
        #expect(OpenHootHistoryView.shown("a", in: entries)?.id == "a")
        #expect(OpenHootHistoryView.shown("gone", in: entries)?.id == entries.first?.id)
        #expect(OpenHootHistoryView.shown(nil, in: []) == nil)
    }
}
