import AppKit
import SwiftUI
import Synchronization
import XCTest

@testable import OpenHootClient
@testable import OpenHootConnectorContracts
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Answers the page's reads with invented calls and earlier results, by path.
private final class TaskReplies: URLProtocol, @unchecked Sendable {
    static let bodies = Mutex<[String: Data]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.bodies.withLock { $0[request.url!.path] }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The tasks page and the card under a sentence, drawn offscreen with invented tasks.
@MainActor
final class TasksPageTests: XCTestCase {
    private var model: ActivityOverlayModel!
    private var state: MainWindowState!
    private var details: CaptureDetailStore!
    private var recordActions: RecordActions!
    private var hotkey: HotkeyMonitor!
    private var defaults: UserDefaults!
    private let suite = "openhoot.tasks.\(UUID().uuidString)"
    private var arguments: [String: Any] = [:]

    override func setUp() async throws {
        _ = NSApplication.shared
        arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        use(.english)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        TaskReplies.bodies.withLock { $0 = [:] }
        model = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720, topY: 900,
                screenWidth: 1440))
        model.setConnected(true)
        state = MainWindowState(defaults: defaults)
        state.selection = .tasks
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TaskReplies.self]
        details = CaptureDetailStore(port: 47999, session: URLSession(configuration: configuration))
        recordActions = RecordActions()
        recordActions.available = true
        hotkey = HotkeyMonitor(defaults: defaults)
    }

    override func tearDown() async throws {
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defaults.removePersistentDomain(forName: suite)
    }

    func testThePageOpensOnTheQuestion() async throws {
        try addBoardTasks()
        try await draw("tasks-asking") { page() }
        XCTAssertEqual(state.taskFocus, .task("review"))
    }

    func testAResultAndARunningTask() async throws { try await drawBoardTasks("schedule", "rename") }
    func testAWaitingAndAFailedTask() async throws { try await drawBoardTasks("summary", "booking") }

    private func drawBoardTasks(_ ids: String...) async throws {
        try addBoardTasks()
        for id in ids {
            state.taskFocus = .task(id)
            try await draw("tasks-\(id)") { page() }
            XCTAssertEqual(state.taskFocus, .task(id))
        }
    }

    func testTheSmallestWindow() async throws {
        try addBoardTasks()
        state.taskFocus = .task("schedule")
        try await draw("tasks-small", size: MainWindowPlacement.minimum) { page() }
        state.taskFocus = .task("review")
        try await draw("tasks-small-asking", size: MainWindowPlacement.minimum) { page() }
    }

    func testChinese() async throws {
        use(.chinese)
        try addBoardTasks(chinese: true)
        try await draw("tasks-chinese") { page() }
        state.taskFocus = .task("schedule")
        try await draw("tasks-chinese-small", size: MainWindowPlacement.minimum) { page() }
    }

    func testAChangedTaskShowsEachTurnAndACancelledOneStays() async throws {
        try addBoardTasks()
        var changed = task("plan", seq: 9, "Plan the team lunch", .done, at: (16, 58), said: "Plan a team lunch.")
        changed.revision = 2
        changed.sources = [
            source("Plan a team lunch.", at: (16, 40), revision: 1),
            source("Make it vegetarian, and Thursday instead.", at: (16, 58), revision: 2),
        ]
        changed.summary = "Booked for Thursday at 12:30."
        changed.detail =
            "The Green Table has room for **nine**.\n\n- Everything on the menu is vegetarian\n- Ten minutes on foot"
        changed.feedback = TaskFeedbackChoice(rating: .notUseful, reason: .tooSlow)
        changed.finishedAt = changed.startedAt + 42_000
        model.apply(.task(changed))
        try answer("plan", calls: [("Search the web", .done), ("Read the calendar", .done)])
        state.taskFocus = .task("plan")
        try await draw("tasks-changed") { page() }

        // Cancelled while open: it stays in the list beside its own page.
        var cancelled = try XCTUnwrap(model.allTasks.first { $0.id == "rename" })
        cancelled.status = .cancelled
        cancelled.progress = nil
        model.apply(.task(cancelled))
        state.taskFocus = .task("rename")
        try await draw("tasks-cancelled") { page() }
        XCTAssertEqual(state.taskFocus, .task("rename"))
    }

    func testAnotherDevicesTaskAndALateResult() async throws {
        try addBoardTasks()
        var late = task("export", seq: 8, "Export the report", .cancelled, at: (16, 55), said: "Export the report.")
        late.remote = TaskRemoteSnapshot(
            deviceId: "d", deviceName: "Mac mini", phase: nil,
            late: .init(status: "done", summary: "Exported 12 pages.", at: late.startedAt))
        late.source = RecordSource(deviceId: "d", deviceName: "Mac mini")
        late.actionReceipts = nil
        model.apply(.task(late))
        state.taskFocus = .task("export")
        try await draw("tasks-late") { page() }
        XCTAssertFalse(recordActions.canDelete(late))
    }

    func testWithoutTasksThePageSaysHowToStartOne() async throws {
        try await draw("tasks-empty") { page() }
        XCTAssertNil(state.taskFocus)
        let host = try await draw("tasks-empty-shortcut", size: CGSize(width: 784, height: 200)) {
            VStack(alignment: .trailing, spacing: 20) {
                TaskShortcutHint(gesture: nil, state: self.state)
                TasksEmptyView(gesture: nil, state: self.state).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        try press("Open Settings", in: host)
        XCTAssertEqual(state.selection, .settings)
    }

    func testARowOpensItsTaskAndIsReadWithTimeAndStatus() async throws {
        let done = task("a", seq: 1, "Check tomorrow’s schedule", .done, at: (16, 21), said: "Check.")
        var opened = 0
        let host = try await draw("tasks-row", size: CGSize(width: 324, height: 67)) {
            TaskListRow(task: done, selected: true, now: Date()) { opened += 1 }
        }
        try press("Check tomorrow’s schedule, 16:21, Completed", in: host)
        XCTAssertEqual(opened, 1)
    }

    /// The list has the keyboard as soon as the page opens.
    func testTheArrowKeysOpenTheTaskAboveOrBelow() async throws {
        try addBoardTasks()
        var opened = 0
        model.onTaskDetailOpened = { _ in opened += 1 }
        let host = try await draw("tasks-keys") { page() }
        let (up, down): ((String, UInt16), (String, UInt16)) = (("\u{F700}", 126), ("\u{F701}", 125))
        for (key, id) in [(up, "review"), (down, "schedule"), (down, "rename"), (up, "schedule")] {
            let window = try XCTUnwrap(host.window)
            window.sendEvent(
                try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: key.0,
                        charactersIgnoringModifiers: key.0, isARepeat: false, keyCode: key.1)))
            try await settle(host)
            XCTAssertEqual(state.taskFocus, .task(id))
        }
        XCTAssertEqual(opened, 3)
    }

    /// The steps open to every call, equal ones on one line.
    func testStepsOpenToTheirCallsAndTheLog() async throws {
        let running = task("rename", seq: 3, "Rename the screenshots", .running, at: (15, 47), said: "Rename.")
        try answer(
            "rename",
            calls: Array(repeating: ("Rename a file", .done), count: 13) + [("Rename a file", .started)])
        TaskReplies.bodies.withLock {
            $0["/api/trace"] = Data(
                #"{"sentences":[],"tail":[],"events":[{"at":1767084420000,"taskId":"rename","kind":"start","text":"Started"},{"at":1767084480000,"taskId":"rename","kind":"step","text":"Reading the desktop folder"}]}"#
                    .utf8)
        }
        await details.refresh()
        let host = try await draw("tasks-steps-closed", size: CGSize(width: 555, height: 300)) {
            TaskProcessView(task: running, details: self.details, state: self.state)
        }
        try press("Steps · 14 tool calls", in: host)
        try press("Log entries: 2", in: host)
        XCTAssertEqual(state.expandedSteps, ["rename"])
        try await settle(host)
        XCTAssertNotNil(element("Rename a file, 13 completed", in: host))
        try renderPreview("tasks-steps", in: host)
        try press("Rename a file, 13 completed", in: host)
        try await settle(host)
        try renderPreview("tasks-steps-group", in: host)
    }

    /// Home shows the card under the sentence that started the task.
    func testTheCardUnderASentence() async throws {
        try addBoardTasks()
        state.expandedTasks = ["live:schedule", "live:summary"]
        try await draw("tasks-cards", size: CGSize(width: 784, height: 900)) {
            VStack(spacing: 8) {
                ForEach(self.model.allTasks.sorted(by: TaskList.newerFirst)) { task in
                    MainTaskCard(
                        task: task, model: self.model, state: self.state, details: self.details,
                        recordActions: self.recordActions, amended: task.id == "booking", placement: "live")
                }
            }
        }
    }

    /// What an earlier turn returned is read when it is opened; a late result opens in place.
    func testAnEarlierTurnAndALateResultOpen() async throws {
        let plan = task("plan", seq: 1, "Plan the team lunch", .done, at: (16, 58), said: "Plan a team lunch.")
        let result = TaskRevisionResult(
            revision: 1, status: .done, summary: "Booked for Wednesday.", detail: "The Corner Grill has room for nine.",
            resultMode: .text, finishedAt: nil,
            late: .init(status: "done", summary: "Exported 12 pages.", at: plan.startedAt))
        let body = try JSONEncoder().encode(result)
        TaskReplies.bodies.withLock { $0["/api/tasks/plan/revisions/1"] = body }
        let host = try await draw("tasks-earlier-closed", size: CGSize(width: 555, height: 260)) {
            VStack(alignment: .leading, spacing: 20) {
                TaskEarlierTurn(task: plan, revision: 1, details: self.details)
                TaskEarlierTurn(task: plan, revision: 2, details: self.details)
            }
        }
        XCTAssertNil(element("Copy this result", in: host))
        for _ in 0..<2 { try press("View this result ›", in: host) }
        try await settle(host)
        XCTAssertNotNil(element("Copy this result", in: host))
        XCTAssertTrue(texts(in: host).contains("This result is not available."))
        try press("View result", in: host)
        try await settle(host)
        XCTAssertTrue(texts(in: host).contains("Exported 12 pages."))
        try renderPreview("tasks-earlier", in: host)
        try press("Hide this result", in: host)
        XCTAssertNil(element("Copy this result", in: host))
    }

    /// The card leads back to the sentence while that is live, and rates and runs what it shows.
    func testTheCardsActions() async throws {
        try addBoardTasks()
        TaskReplies.bodies.withLock {
            $0["/api/trace"] = Data(
                #"{"captureID":"capture","sentences":[{"n":3,"text":"Check tomorrow’s schedule."}],"tail":[]}"#.utf8)
        }
        await details.refresh()
        var schedule = try XCTUnwrap(model.allTasks.first { $0.id == "schedule" })
        schedule.sources?[0].sentences = [3]
        let summary = try XCTUnwrap(model.allTasks.first { $0.id == "summary" })
        state.expandedTasks = ["live:schedule", "live:summary"]
        var sent: [String] = []
        model.onFeedback = { sent.append("\($0.id)/\($1.rating.rawValue)") }
        model.onReply = {
            if case .taskReply(let id, _, let answer, _, _) = $0 { sent.append("\(id)/\(answer ?? "now")") }
        }
        model.onCancel = { sent.append("\($0)/cancel") }
        model.capturing = true
        let host = try await draw("tasks-card-actions", size: CGSize(width: 784, height: 480)) {
            VStack(spacing: 8) {
                ForEach([schedule, summary]) { task in
                    MainTaskCard(
                        task: task, model: self.model, state: self.state, details: self.details,
                        recordActions: self.recordActions, placement: "live", sourceLink: true)
                }
            }
        }
        for name in ["Useful", "Run now", "Cancel task"] { try press(name, in: host) }
        XCTAssertEqual(sent, ["schedule/useful", "summary/now", "summary/cancel"])
        try press("View in record →", in: host)
        XCTAssertEqual(state.selection, .home)
        XCTAssertEqual(state.highlightedSource, SentenceRef(meetingID: "capture", n: 3))
    }

    func testAnsweringSendsTheTypedWordsOrTheOption() async throws {
        try addBoardTasks()
        var sent: [String] = []
        model.onReply = {
            if case .taskReply(let id, _, let answer, _, let kind) = $0 {
                sent.append([id, answer ?? "", kind?.rawValue ?? ""].joined(separator: "/"))
            }
        }
        let asking = try XCTUnwrap(model.allTasks.first { $0.id == "review" })
        let host = try await draw("tasks-question", size: CGSize(width: 555, height: 170)) {
            VStack(alignment: .leading, spacing: 20) {
                TaskQuestionView(task: asking, model: self.model)
                TaskReplyField(task: asking, model: self.model)
            }
        }
        try press("Keep 10:00", in: host)
        model.setReplyDraft("Tuesday at nine", for: asking.questionReference)
        try await settle(host)
        try renderPreview("tasks-question-typed", in: host)
        try press("Send answer", in: host)
        XCTAssertEqual(sent, ["review/Keep 10:00/option", "review/Tuesday at nine/text"])
    }

    // MARK: Invented tasks

    private func addBoardTasks(chinese: Bool = false) throws {
        func text(_ english: String, _ translation: String) -> String { chinese ? translation : english }
        var review = task(
            "review", seq: 6, text("Move the design review to Monday", "把设计评审改到周一"), .asking, at: (16, 52),
            said: text("Move the design review to Monday and tell everyone.", "把设计评审改到周一，并通知大家。"))
        review.ask = TaskAskSnapshot(
            question: text(
                "Two people can’t make Monday at ten. Which time should I use?", "有两个人周一十点来不了。用哪个时间？"),
            options: [text("Monday 14:00", "周一 14:00"), text("Keep 10:00", "还是 10:00")], by: "agent")
        var schedule = task(
            "schedule", seq: 5, text("Check tomorrow’s schedule", "查一下明天的日程"), .done, at: (16, 21),
            said: text("Check tomorrow’s schedule and tell me what clashes.", "查一下明天的日程，看看有没有冲突。"))
        schedule.summary = text("Two things clash tomorrow, Friday January 15:", "明天有两处冲突：")
        schedule.detail = text(
            "- 10:00 Design review and 10:30 Vendor call overlap by 30 minutes.\n- 15:00 and 16:00 are in different buildings, with no time between them.",
            "- 10:00 的设计评审和 10:30 的供应商电话重叠了 30 分钟。\n- 15:00 和 16:00 在两栋楼里，中间没有时间。")
        schedule.finishedAt = schedule.startedAt + 9_000
        var rename = task(
            "rename", seq: 4, text("Rename the screenshots on the desktop", "给桌面上的截图改名"), .running, at: (15, 47),
            said: text("Rename the screenshots on my desktop by date.", "把桌面上的截图按日期改名。"))
        rename.progress = text("Renamed 14 of 31 files", "31 个文件已改名 14 个")
        var summary = task(
            "summary", seq: 3, text("Send the weekly summary", "发送每周总结"), .waiting, at: (18, 20), daysAgo: 1,
            said: text("Send the weekly summary to the team on Friday at nine.", "周五九点把每周总结发给大家。"))
        summary.wait = TaskWaitSnapshot(note: "", wakeAt: moment((9, 0), daysAgo: -3))
        let draft = task(
            "draft", seq: 2, text("Draft a reply to Sophie that Thursday works and keep it short", "给苏菲写一封回信"),
            .done, at: (18, 5), daysAgo: 1, said: text("Reply to Sophie.", "给苏菲回信。"))
        var booking = task(
            "booking", seq: 1, text("Find the 12th floor booking", "查 12 楼的会议室是谁订的"), .failed, at: (10, 30),
            daysAgo: 5, said: text("Find who booked the room on the 12th floor.", "查一下 12 楼那间会议室是谁订的。"))
        booking.summary = text(
            "The calendar connection expired, so the booking could not be read. Sign in again, then ask once more.",
            "日历的登录过期了，读不到预订。重新登录后再问一次。")
        for task in [draft, booking, summary, rename, schedule, review] { model.apply(.task(task)) }
        let calls =
            chinese
            ? ["读取日历", "读取参加的人", "问用哪个时间"] : ["Read the calendar", "Read the attendees", "Ask which time to use"]
        try answer("review", calls: calls.map { ($0, .done) })
        try answer("schedule", calls: calls.prefix(2).map { ($0, .done) })
        try answer("booking", calls: [(calls[0], .failed)])
        try answer("rename", calls: [(calls[0], .done), (calls[1], .started)])
        try answer("summary", calls: [])
    }

    private func task(
        _ id: String, seq: Int, _ title: String, _ status: TaskSnapshot.Status, at: (Int, Int), daysAgo: Int = 0,
        said: String
    ) -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .action, title: title, dispatchText: said, status: status,
            startedAt: moment(at, daysAgo: daysAgo), revision: 1,
            sources: [source(said, at: at, daysAgo: daysAgo, revision: 1)])
    }

    private func source(_ quote: String, at: (Int, Int), daysAgo: Int = 0, revision: Int) -> TaskSnapshot.Source {
        .init(meetingID: "capture", quote: quote, sentences: [], at: moment(at, daysAgo: daysAgo), revision: revision)
    }

    private func moment(_ time: (Int, Int), daysAgo: Int) -> Double {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())!
        return Calendar.current.date(bySettingHour: time.0, minute: time.1, second: 0, of: day)!
            .timeIntervalSince1970 * 1000
    }

    private func answer(_ id: String, calls: [(tool: String, state: ExecutorToolCall.State)]) throws {
        let summaries = calls.map { call in
            var summary = ExecutorToolCall.Summary(
                revision: 1, executionID: "e", executor: "codex", kind: .command, tool: call.tool)
            summary.state = call.state
            return summary
        }
        let body = try JSONEncoder().encode(summaries)
        TaskReplies.bodies.withLock { $0["/api/tasks/\(id)/calls"] = body }
    }

    // MARK: Drawing

    private func use(_ language: AppLanguage) {
        var localized = arguments
        localized[AppPreferences.languageKey] = language.rawValue
        UserDefaults.standard.setVolatileDomain(localized, forName: UserDefaults.argumentDomain)
    }

    private func page() -> some View {
        VStack(spacing: 0) {
            MainTopBar(model: model, state: state)
            TasksPage(model: model, state: state, details: details, recordActions: recordActions, hotkey: hotkey)
        }
    }

    @discardableResult private func draw(
        _ name: String, size: CGSize = CGSize(width: 1040, height: 720), @ViewBuilder _ view: () -> some View
    ) async throws -> NSView {
        let host = NSHostingView(
            rootView: view().frame(width: size.width, height: size.height, alignment: .top)
                .font(.system(size: 14)).foregroundStyle(MainTheme.text).background(MainTheme.panel)
                .tint(MainTheme.accent).environment(\.colorScheme, .light)
                .environment(\.locale, AppPreferences.language().locale)
                .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        windows.append(window)
        try await settle(host)
        try renderPreview(name, in: host)
        return host
    }
    private var windows: [NSWindow] = []

    /// Reads finish and their views are laid out.
    private func settle(_ host: NSView) async throws {
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
        }
        host.layoutSubtreeIfNeeded()
    }

    private func element(_ label: String, in node: AnyObject) -> AnyObject? {
        if node.accessibilityLabel?() == label { return node }
        return (node.accessibilityChildren?() ?? []).lazy.compactMap { self.element(label, in: $0 as AnyObject) }.first
    }

    /// Every text on the view, as VoiceOver reads it.
    private func texts(in node: AnyObject) -> [String] {
        let label: String? = node.accessibilityLabel?()
        let value: Any? = node.accessibilityValue?()
        let own = [label, value as? String ?? (value as? NSAttributedString)?.string].compactMap { $0 }
        return own + (node.accessibilityChildren?() ?? []).flatMap { texts(in: $0 as AnyObject) }
    }

    private func press(_ label: String, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws {
        let button = try XCTUnwrap(element(label, in: host), label, file: file, line: line)
        XCTAssertEqual(button.accessibilityPerformPress?(), true, label, file: file, line: line)
        host.layoutSubtreeIfNeeded()
    }
}
