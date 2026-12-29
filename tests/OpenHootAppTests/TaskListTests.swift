import Foundation
import Testing

@testable import OpenHootConnectorContracts
@testable import OpenHootContracts
@testable import OpenHootInterface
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

    @Test func theListShowsTheNewestFirstWithoutGroupsOrCancelledTasks() {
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

    @Test func aTaskCancelledWhileOpenStaysListedUntilAnotherIsChosen() {
        let tasks = [Self.task("a", seq: 1), Self.task("b", seq: 2, .cancelled), Self.task("c", seq: 3)]
        #expect(TaskList.listed(tasks, open: .task("b")).map(\.id) == ["c", "b", "a"])
        #expect(TaskList.listed(tasks, open: .task("a")).map(\.id) == ["c", "a"])
        // The arrow keys start from it, although it leaves the list at the next step.
        #expect(TaskList.moved(1, from: .task("b"), in: TaskList.listed(tasks, open: .task("b"))) == .task("a"))
    }

    @Test func theArrowKeysMoveOneTaskAndHoldAtTheEnds() {
        let listed = TaskList.listed((1...3).map { Self.task("t\($0)", seq: $0) })
        #expect(TaskList.moved(1, from: .task("t3"), in: listed) == .task("t2"))
        #expect(TaskList.moved(-1, from: .task("t2"), in: listed) == .task("t3"))
        #expect(TaskList.moved(-1, from: .task("t3"), in: listed) == .task("t3"))
        #expect(TaskList.moved(1, from: .task("t1"), in: listed) == .task("t1"))
        #expect(TaskList.moved(1, from: nil, in: listed) == .task("t3"))
        #expect(TaskList.moved(1, from: nil, in: []) == nil)
    }

    @Test func timesNameYesterdayAndDateOlderTasks() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        func time(_ day: Int, _ hour: Int, _ minute: Int, year: Int = 2026) -> String {
            func date(_ year: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
                calendar.date(from: DateComponents(year: year, month: 1, day: day, hour: hour, minute: minute))!
            }
            return TaskList.time(
                date(year, day, hour, minute).timeIntervalSince1970 * 1000, now: date(2026, 14, 9, 5),
                calendar: calendar)
        }
        withLanguage(.english) {
            #expect(time(14, 0, 1) == "00:01")
            #expect(time(13, 23, 59) == "Yesterday 23:59")
            #expect(time(3, 18, 20) == "Jan 3 18:20")
            #expect(time(3, 18, 20, year: 2025) == "Jan 3, 2025 18:20")
        }
        withLanguage(.chinese) { #expect(time(13, 18, 20) == "昨天 18:20") }
    }

    @Test func blueMarksOnlyWhatWaitsForThePerson() {
        let tones = Dictionary(
            uniqueKeysWithValues: [TaskSnapshot.Status.asking, .proposed, .running, .done, .failed, .waiting].map {
                ($0, TaskStatusLook(task: Self.task("t", seq: 1, $0)).tone)
            })
        #expect(tones[.asking] == MainTheme.accent && tones[.proposed] == MainTheme.accent)
        #expect(tones[.running] == MainTheme.running && tones[.done] == MainTheme.done)
        #expect(tones[.failed] == MainTheme.danger && tones[.waiting] == MainTheme.muted)
    }

    @Test func aResultIsCopiedWholeAndAWaitHasNone() {
        var task = Self.task("t", seq: 1)
        #expect(task.copyableResult == nil && task.ratable)
        // The core keeps an answer's first line as the summary and the rest as the detail.
        task.summary = "Two things clash."
        #expect(task.copyableResult == "Two things clash.")
        task.detail = "10:00 and 10:30 overlap."
        #expect(task.copyableResult == "Two things clash.\n\n10:00 and 10:30 overlap.")
        task.source = RecordSource(deviceId: "d", deviceName: "Mac mini")
        #expect(!task.ratable && task.copyableResult != nil)
        task.source = nil
        task.status = .waiting
        #expect(task.copyableResult == nil && !task.ratable && task.cancellable)
        // OpenHoot's own question offers cancelling among its answers.
        task.status = .asking
        task.ask = TaskAskSnapshot(
            question: "", options: [TaskWaitText.keepWaiting, TaskWaitText.stopWaiting], by: TaskWaitText.openhoot)
        #expect(!task.cancellable)
        task.ask?.by = "agent"
        #expect(task.cancellable)
    }

    @Test func callsOfTheSameToolInARowShareALine() {
        func call(_ tool: String, _ state: ExecutorToolCall.State) -> ExecutorToolCall.Summary {
            var call = ExecutorToolCall.Summary(
                revision: 1, executionID: "e", executor: "codex", kind: .command, tool: tool)
            call.state = state
            return call
        }
        let calls = [
            call("read", .done), call("rename", .done), call("rename", .done), call("rename", .failed),
            call("rename", .done),
        ]
        let groups = TaskCallGroup.groups(calls)
        #expect(groups.map(\.calls.count) == [1, 2, 1, 1])
        #expect(groups.map(\.id) == [0, 1, 3, 4].map { calls[$0].id })
        #expect(TaskCallGroup.groups([]).isEmpty)
        withLanguage(.english) {
            #expect(TaskCallGroup.state(.done, count: 13, running: true) == "13 completed")
            #expect(TaskCallGroup.state(.done, running: false) == "Completed")
            #expect(TaskCallGroup.state(.started, running: true) == "Running")
            #expect(TaskCallGroup.state(.started, running: false) == "Outcome unconfirmed")
        }
    }

    @Test func aLongTitleTakesTheSmallerSize() {
        #expect(TaskDetail.titleIsLarge("Move the design review to Monday"))
        #expect(TaskDetail.titleIsLarge(String(repeating: "会", count: 40)))
        #expect(!TaskDetail.titleIsLarge(String(repeating: "会", count: 41)))
    }

    /// L10n reads the process defaults. Override the language only in memory.
    private func withLanguage(_ language: AppLanguage, _ body: () -> Void) {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var localized = arguments
        localized[AppPreferences.languageKey] = language.rawValue
        defaults.setVolatileDomain(localized, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        body()
    }

    @Test func otherPagesOpenATaskOrARecord() {
        let state = MainWindowState()
        state.revealTask("t1")
        #expect(state.selection == .tasks && state.taskFocus == .task("t1"))
        state.revealRecord("d1")
        #expect(state.selection == .records && state.recordFocus == "d1")
        state.settingsPage = .transcription
        state.open(.settings)
        #expect(state.selection == .settings && state.settingsPage == .main)
    }
}
