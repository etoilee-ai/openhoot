import Foundation
import Testing

@testable import OpenHootContracts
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

    @Test func theSidebarListsTheNewestWithoutGroupsOrCancelledTasks() {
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

    @Test func tasksInTheSidebarOpenThePageOrFoldTheList() {
        let state = MainWindowState()
        #expect(!state.taskListOpen, "the list stays folded until 任务 is clicked")
        state.openTasks()
        #expect(state.selection == .tasks && state.taskListOpen)
        // Folding, by 任务 or by 收起, opens the list again at one page.
        state.taskListShown += TaskList.page
        state.openTasks()
        #expect(state.selection == .tasks && !state.taskListOpen)
        #expect(state.taskListShown == TaskList.page)

        // History's "View task" opens that task with the list shown.
        state.selection = .records
        state.revealTask("t1")
        #expect(state.selection == .tasks && state.taskListOpen && state.taskFocus == .task("t1"))

        // Another page folds the list.
        state.taskListShown += TaskList.page
        state.selection = .settings
        #expect(!state.taskListOpen && state.taskListShown == TaskList.page)
    }
}
