import XCTest

@testable import OpenHootDomain

@MainActor
final class DuplicateWindowTests: XCTestCase {
    private func weather(
        key: String = "shanghai-weather", quote: String, instruction: String = "查询明天上海天气",
        title: String = "查询天气"
    ) -> TaskUpdate {
        TaskUpdate(
            action: "create", id: nil, key: key, origin: "user", kind: "research",
            title: title, dispatchText: "正在查询天气", instruction: instruction,
            quote: quote, repo: nil)
    }

    func testOneUtteranceCreatesDistinctSiblingTasksAndReplaysNeither() throws {
        let quote = "Compare the weather in Paris and London."
        let paris = weather(key: "paris", quote: quote, instruction: "Check Paris")
        let london = weather(key: "london", quote: quote, instruction: "Check London")
        let duplicate = weather(key: "paris-again", quote: quote, instruction: "Check Paris")
        let ledger = TaskLedger()
        // An earlier read may already have dispatched one of the tasks.
        XCTAssertEqual(try ledger.apply(paris, at: 0, spoken: 0..<20).count, 1)
        let proposals = [london, paris, duplicate]
        let batch = ledger.detectionBatch(proposals)
        for update in proposals {
            _ = try ledger.apply(update, at: 1_000, spoken: 0..<20, batch: batch)
        }
        XCTAssertEqual(ledger.tasks.map(\.key), ["paris", "london"])
        let replay = ledger.detectionBatch(proposals)
        for update in proposals.reversed() {
            XCTAssertTrue(try ledger.apply(update, at: 20_000, spoken: 0..<20, batch: replay).isEmpty)
        }
        XCTAssertTrue(try ledger.apply(duplicate, at: 20_000, spoken: 0..<20).isEmpty)
    }

    func testRewordingTheSameDeliverableDoesNotDispatchItAgain() throws {
        let quote = "Check the weather in Paris."
        let copy = weather(
            key: "weather-paris", quote: quote, instruction: "Check the weather in Paris",
            title: "Paris forecast")
        for key in ["paris", "check-paris"] {
            let original = weather(key: key, quote: quote, instruction: "Check Paris")
            for reread in [[original, copy], [copy, original]] {
                let ledger = TaskLedger()
                _ = try ledger.apply(original, at: 100, spoken: 0..<18)
                let batch = ledger.detectionBatch(reread)
                for update in reread {
                    XCTAssertTrue(try ledger.apply(update, at: 15_000, spoken: 0..<18, batch: batch).isEmpty)
                }
                XCTAssertEqual(ledger.tasks.map(\.key), [key])
            }
        }
    }

    func testTwoNumberedDeliverablesInANewBatchKeepTheirOwnKeys() throws {
        let quote = "请创建两个测试任务。"
        let proposals = ["one", "two"].enumerated().map { index, word in
            weather(
                key: "test-task-" + word, quote: quote, instruction: "执行测试 \(index + 1)",
                title: "测试 \(index + 1)")
        }
        let ledger = TaskLedger()
        let batch = ledger.detectionBatch(proposals)
        for update in proposals {
            XCTAssertEqual(try ledger.apply(update, at: 0, spoken: 0..<9, batch: batch).count, 1)
        }
        let replay = ledger.detectionBatch(proposals)
        for update in proposals.reversed() {
            XCTAssertTrue(try ledger.apply(update, at: 20_000, spoken: 0..<9, batch: replay).isEmpty)
        }
        XCTAssertEqual(ledger.tasks.map(\.key), ["test-task-one", "test-task-two"])
    }

    func testOnlyARecentTaskOrTheSameWordsSwallowARepeatedRequest() throws {
        let ledger = TaskLedger()
        let quote = "嘿 Catch，帮我看一下明天上海的天气"
        let first = try ledger.apply(weather(quote: quote), at: 0, spoken: 0..<16)
        guard first.count == 1, case .start(let id) = first[0] else { return XCTFail("\(first)") }
        // Inside the window the same key, or the same words under another key, is the same request.
        XCTAssertTrue(try ledger.apply(weather(quote: quote), at: 9_999).isEmpty)
        XCTAssertTrue(
            try ledger.apply(weather(key: "weather-tomorrow", quote: quote), at: 9_999).isEmpty)
        // The very words read again later are still that request.
        XCTAssertTrue(
            try ledger.apply(
                weather(key: "weather-tomorrow", quote: quote), at: 60_000, spoken: 0..<16
            ).isEmpty)
        // Said again once the window has passed: a new task, under the same key or another.
        let again = try ledger.apply(
            weather(quote: quote), at: TaskLedger.duplicateWindow, spoken: 30..<46)
        guard again.count == 1, case .start(let second) = again[0] else {
            return XCTFail("\(again)")
        }
        XCTAssertNotEqual(second, id)
        let third = try ledger.apply(
            weather(key: "weather-tomorrow", quote: quote), at: 40_000, spoken: 60..<76)
        guard third.count == 1, case .start = third[0] else { return XCTFail("\(third)") }
        XCTAssertEqual(ledger.tasks.count, 3)
    }

    func testAnOlderTaskOfTheKeyDoesNotHideANewerOneTheRequestRepeats() throws {
        let ledger = TaskLedger()
        _ = try ledger.apply(weather(quote: "帮我看一下明天上海的天气"), at: 0)
        let again = try ledger.apply(weather(quote: "再查一次明天上海天气"), at: 20_000)
        guard again.count == 1, case .start(let second) = again[0] else {
            return XCTFail("\(again)")
        }
        // Reworded, so only the key ties it to the second task, dispatched a second ago.
        XCTAssertTrue(try ledger.apply(weather(quote: "上海明天会下雨吗"), at: 21_000).isEmpty)
        XCTAssertEqual(ledger.tasks.count, 2)
        XCTAssertEqual(ledger.tasks.last?.id, second)
    }

    func testWordsReadAgainWithMoreOfThemRestartTheTaskWithoutANewDispatch() throws {
        let ledger = TaskLedger()
        let first = try ledger.apply(
            weather(quote: "嘿 Catch，帮我看一下明天", instruction: "查询明天天气"), at: 0)
        guard first.count == 1, case .start(let id) = first[0] else { return XCTFail("\(first)") }
        // The detector answered before the sentence was finished; the rest arrives under another key.
        let fuller = try ledger.apply(
            weather(key: "weather-tomorrow", quote: "嘿 Catch，帮我看一下明天上海的天气"), at: 2_000)
        XCTAssertEqual(fuller, [.reread(id)])
        XCTAssertEqual(ledger.tasks.count, 1)
        XCTAssertEqual(ledger.task(id)?.revision, 2)
        XCTAssertEqual(ledger.task(id)?.instruction, "查询明天上海天气")
    }

    func testAWithdrawalHoldsOnlyInsideTheWindow() throws {
        let ledger = TaskLedger()
        let quote = "帮我看一下明天上海的天气"
        guard case .start(let id) = try ledger.apply(weather(quote: quote), at: 0).first else {
            return XCTFail("no task")
        }
        _ = ledger.cancel(id, at: 1_000)
        XCTAssertTrue(try ledger.apply(weather(quote: quote), at: 5_000).isEmpty)
        guard case .start = try ledger.apply(weather(quote: quote), at: 20_000).first else {
            return XCTFail("A later request after a withdrawal is new work")
        }
    }

    func testAnotherMeetingsTaskNeverSwallowsARequest() throws {
        let ledger = TaskLedger()
        let quote = "帮我看一下明天上海的天气"
        func context(_ meetingID: String) -> TaskTranscriptContext {
            TaskTranscriptContext(
                meetingID: meetingID, sentences: [], provisional: [], quote: quote)
        }
        guard
            case .start(let first) = try ledger.apply(
                weather(quote: quote), at: 0, context: context("earlier")
            ).first
        else { return XCTFail("no task") }
        // Within the window, the same meeting's repeat is the same request.
        XCTAssertTrue(
            try ledger.apply(weather(quote: quote), at: 1_000, context: context("earlier")).isEmpty)
        // A new meeting asking the same thing, under the same key or the same words, is new work,
        // while the earlier meeting's task still runs.
        guard
            case .start(let second) = try ledger.apply(
                weather(quote: quote), at: 2_000, context: context("now")
            ).first
        else { return XCTFail("the earlier meeting's task swallowed the request") }
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(ledger.tasks.map(\.status), ["running", "running"])
    }
}
