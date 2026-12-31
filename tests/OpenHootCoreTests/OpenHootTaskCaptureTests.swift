import Foundation
import OpenHootContracts
import OpenHootIntelligence
import OpenHootPorts
import OpenHootSupport
import OpenHootTelemetry
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain

/// A spoken task (`capture.start` with `kind: task`): listening starts with the capture, without the
/// name, and ends as a wake does (a dispatch at the speaker's endpoint, quiet, the longest wait) or
/// at the stop; what was said is dispatched without confirmation; no meeting record or summary
/// (docs/design/core/behavior.md, 语音任务).
@MainActor
final class OpenHootTaskCaptureTests: XCTestCase {
    func testLocalDetectionAppliesAnOpenHootTaskWithoutGrantingCloudSpeechAccess() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        let words = "帮我查一下上周的活跃用户。"
        var selections = 0
        let detector = TaskDetector(
            config: config,
            selectLocal: {
                selections += 1
                return LocalIntentInference(provider: "codex", model: "fixture") { frames in
                    XCTAssertTrue(frames.last?.contains(words) == true)
                    XCTAssertTrue(frames.last?.contains(#""openHootTask":true"#) == true)
                    let task: [String: Any] = [
                        "source": "addressed", "kind": "metric", "key": "weekly-active-users",
                        "title": "查询上周活跃用户", "dispatchText": "正在查询上周活跃用户", "repo": NSNull(),
                    ]
                    return LocalModelReply(text: try jsonText(["updates": [task]]))
                }
            })
        var runs = 0
        let core = try CoreEngine(
            config: config,
            execution: { task, _, _ in
                XCTAssertEqual(task.kind, "metric")
                XCTAssertEqual(task.instruction, words)
                XCTAssertEqual(task.quotes, [words])
                runs += 1
                return ("done", "SUMMARY: ok\nok")
            }, streamFactory: { stream }, detector: detector)
        let client = UUID()
        let output = Messages()
        core.subscribe(id: client) { output.append($0) }
        XCTAssertTrue(try jsonObject(core.healthSnapshot())["detector"] is NSNull)
        XCTAssertEqual(selections, 0)
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        XCTAssertEqual(selections, 1)
        XCTAssertEqual(detector.configuredRoute, "codex")
        XCTAssertEqual(stream.endpointPause, WakeAcknowledgement.requestPause)
        stream.onTokens([SpeechToken(text: words, isFinal: true), SpeechToken(text: "<end>", isFinal: true)])
        try await until { runs == 1 && output.ended.count == 1 }
        XCTAssertEqual(output.ended.first?.dispatched, true)
        XCTAssertEqual(detector.answeredBy, "codex")
        await core.shutdown()
    }

    func testOnlyTheStartingClientGetsTheDraftOfATaggedOpenHootTask() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let (core, stream) = try engine(home: home, detection: { _ in [] }, ran: { _ in })
        let client = UUID()
        let owner = Messages()
        let observer = Messages()
        core.subscribe(id: client) { owner.append($0) }
        core.subscribe(id: UUID()) { observer.append($0) }
        core.send(id: client, command: .openHootTaskStart(id: "task-a"))
        core.send(id: client, command: .cancelFinishingDictation(id: "task-a"))
        XCTAssertNotNil(core.pendingStart)
        try await until { stream.started }
        core.send(id: client, command: .cancelFinishingDictation(id: "task-a"))
        XCTAssertEqual(core.active?.capturing, true)
        stream.onTokens([SpeechToken(text: "Plan ", isFinal: true), SpeechToken(text: "a trie", isFinal: false)])
        stream.onTokens([SpeechToken(text: "a trip", isFinal: false)])
        let draft = try XCTUnwrap(owner.dictation.last)
        XCTAssertEqual(draft.id, "task-a")
        XCTAssertEqual(owner.captureIDs, ["task-a"])
        XCTAssertTrue(observer.captureIDs.isEmpty)
        XCTAssertEqual(draft.text + draft.unconfirmed, "Plan a trip")
        XCTAssertFalse(draft.ended)
        XCTAssertTrue(observer.dictation.isEmpty)
        XCTAssertEqual(owner.transcripts, observer.transcripts)
        core.send(id: client, command: .dictationDiscard)
        await core.shutdown()
    }

    func testAPauseAfterTheRequestDispatchesItAndEndsTheTask() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var requests: [[String]] = []
        var executions = 0
        let output = Messages()
        // The model calls it its own idea and paraphrases the quote: in a spoken task neither holds
        // it for confirmation.
        let (core, stream) = try engine(
            home: home,
            detection: { messages in
                requests.append(messages)
                return [Self.create(origin: "catch", quote: "查一下活跃用户")]
            }, ran: { _ in executions += 1 })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let wake = try XCTUnwrap(output.wakes.first, "Listening is announced as a wake")
        XCTAssertTrue(output.stateWakes.contains(wake), "The island listens as after a call")

        stream.onTokens([
            SpeechToken(text: "帮我查一下上周的活跃用户。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { executions == 1 }
        XCTAssertEqual(requests.count, 1)
        let newest = try XCTUnwrap(requests.first?.last)
        XCTAssertTrue(newest.contains("帮我查一下上周的活跃用户。"), "Addressed to OpenHoot: \(newest)")
        XCTAssertTrue(
            newest.contains("\"openHootTask\":true"),
            "The detector decides only where the request goes: \(newest)")
        XCTAssertFalse(output.statuses.contains(.proposed), "Never held for confirmation")
        try await until { output.captures.last == .off }
        XCTAssertTrue(output.captures.contains(.stopping), "The dispatch ended the capture")
        try await until { output.ended.count == 1 }
        XCTAssertEqual(output.ended.first?.wakeID, wake)
        XCTAssertEqual(output.ended.first?.dispatched, true)
        XCTAssertEqual(
            output.dispatchWakes, [wake], "The dispatch sounds as the answer to the wake")
        XCTAssertTrue(output.dictation.isEmpty, "A legacy task start did not request a draft")
    }

    /// The request ends at its pause: the capture stops there, so a sound
    /// after it, someone else or the room, never reopens listening or joins the request.
    func testThePauseEndsTheRequestAndNothingHeardAfterItJoins() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var requests: [[String]] = []
        var executions = 0
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { messages in
                requests.append(messages)
                return [Self.create(origin: "user", quote: "帮我查一下")]
            }, ran: { _ in executions += 1 })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([
            SpeechToken(text: "帮我查一下", isFinal: true), SpeechToken(text: "<end>", isFinal: true),
        ])
        XCTAssertEqual(output.captures.last, .stopping, "The pause stopped the capture")
        // What the stream still hears while the microphone closes is not part of the request.
        stream.onTokens([
            SpeechToken(text: "上周的活跃用户。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { executions == 1 && output.ended.count == 1 }
        XCTAssertEqual(requests.count, 1, "Judged once, at the stop")
        let newest = try XCTUnwrap(requests.last?.last)
        XCTAssertTrue(newest.contains("帮我查一下"), newest)
        XCTAssertFalse(newest.contains("活跃用户"), "Heard after the pause: \(newest)")
        XCTAssertEqual(output.ended.first?.dispatched, true)
    }

    /// The App says it got the request as soon as the person stops, before detection answers, as the capture stops there.
    func testTheRequestIsHeardAtTheEndpointBeforeItsDetection() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var executions = 0
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { _ in [Self.create(origin: "user", quote: "上周的活跃用户")] },
            ran: { _ in executions += 1 })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        XCTAssertNil(output.lastState?.requestHeard, "Nothing said yet")
        stream.onTokens([
            SpeechToken(text: "帮我查一下上周的活跃用户。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { executions == 1 }
        let order = output.heardAndDispatches
        XCTAssertEqual(order.first, "heard")
        XCTAssertTrue(order.contains("dispatch"), "Heard before the dispatch: \(order)")
        let heard = try XCTUnwrap(output.states.firstIndex { $0.requestHeard == true })
        XCTAssertEqual(output.states[heard].capture, .on, "Heard before the capture stops")
    }

    /// Held down: the spoken task listens through every pause and ends when the
    /// shortcut is released, with everything said.
    func testAHeldOpenHootTaskListensThroughItsPausesUntilReleased() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var requests: [[String]] = []
        var executions = 0
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { messages in
                requests.append(messages)
                return [Self.create(origin: "user", quote: "上周的活跃用户")]
            }, ran: { _ in executions += 1 })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        // Held before the capture is even ready.
        core.send(id: client, command: .openHootTaskHold)
        try await until { stream.started }
        stream.onTokens([
            SpeechToken(text: "帮我查一下", isFinal: true), SpeechToken(text: "<end>", isFinal: true),
        ])
        stream.onTokens([
            SpeechToken(text: "上周的活跃用户。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(output.captures.last, .on, "Its pauses do not end it")
        XCTAssertTrue(requests.isEmpty, "Nothing judged while held")
        XCTAssertNil(output.lastState?.requestHeard)

        core.send(id: client, command: .captureStop)
        try await until { executions == 1 && output.ended.count == 1 }
        XCTAssertEqual(requests.count, 1)
        let newest = try XCTUnwrap(requests.last?.last)
        XCTAssertTrue(newest.contains("帮我查一下") && newest.contains("上周的活跃用户"), newest)
    }

    func testAHoldDuringTheCaptureAppliesFromThen() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var requests = 0
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { _ in
                requests += 1
                return [Self.create(origin: "user", quote: "活跃用户")]
            }, ran: { _ in })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        core.send(id: client, command: .openHootTaskHold)
        stream.onTokens([
            SpeechToken(text: "帮我查一下", isFinal: true), SpeechToken(text: "<end>", isFinal: true),
        ])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(output.captures.last, .on)
        XCTAssertEqual(requests, 0)
        core.send(id: client, command: .captureStop)
        try await until { output.ended.count == 1 }
        XCTAssertEqual(requests, 1)
    }

    func testTappingAgainDispatchesWhatWasSaid() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var executions = 0
        let output = Messages()
        let (core, stream) = try engine(
            home: home, detection: { _ in [Self.create(origin: "catch", quote: "活跃用户")] },
            ran: { _ in executions += 1 })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "帮我查一下上周的活跃用户", isFinal: true)])
        core.send(id: client, command: .captureStop)
        try await until { executions == 1 }
        XCTAssertFalse(output.statuses.contains(.proposed))
        try await until { output.ended.count == 1 }
        XCTAssertEqual(output.ended.first?.dispatched, true)
    }

    // MARK: Every request is dispatched

    func testWordsTheDetectorNeverPlacedAreDispatchedAsSaid() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var executed: [TaskRecord] = []
        let output = Messages()
        let (core, stream) = try engine(
            home: home, detection: { _ in [] }, ran: { executed.append($0) })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "嗯，所以有可能是密码错误，是吧？", isFinal: true)])
        core.send(id: client, command: .captureStop)
        try await until { executed.count == 1 && output.ended.count == 1 }
        XCTAssertEqual(output.ended.first?.dispatched, true, "Said, so dispatched")
        XCTAssertEqual(output.dispatchWakes, [output.wakes.first], "Dispatched as the person's own")
        XCTAssertFalse(output.statuses.contains(.proposed))
        let task = try XCTUnwrap(executed.first)
        XCTAssertEqual(task.title, "所以有可能是密码错误，是吧？")
        XCTAssertEqual(task.kind, "action")
        XCTAssertEqual(task.origin, "user")
        XCTAssertTrue(task.instruction.hasPrefix("嗯，所以有可能是密码错误，是吧？"))
        XCTAssertEqual(task.dispatchText, "正在处理你说的事")
        XCTAssertEqual(task.dispatchProblem?.code, "task.handling_request")
    }

    func testUnplacedHeldRequestKeepsTheRecognizersSpaceAcrossAPause() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var executed: [TaskRecord] = []
        let (core, stream) = try engine(
            home: home, detection: { _ in [] }, ran: { executed.append($0) })
        let client = UUID()
        core.subscribe(id: client) { _ in }
        core.send(id: client, command: .openHootTaskStart())
        core.send(id: client, command: .openHootTaskHold)
        try await until { stream.started }
        stream.onTokens([
            .init(text: "Check staging", isFinal: true), .init(text: "<end>", isFinal: true),
        ])
        stream.onTokens([
            .init(text: " then check production", isFinal: true), .init(text: "<end>", isFinal: true),
        ])
        core.send(id: client, command: .captureStop)
        try await until { executed.count == 1 }

        let task = try XCTUnwrap(executed.first)
        let said = "Check staging then check production"
        XCTAssertEqual(task.quote, said)
        XCTAssertTrue(task.instruction.hasPrefix(said + "\n\n"), task.instruction)
        XCTAssertEqual(task.spoken, [0..<31])
        let context = try XCTUnwrap(task.contexts?.first)
        XCTAssertEqual(context.sourceSentences, [1, 2])
        XCTAssertTrue(context.excerpt.contains("[1] ?: Check staging\n[2] ?: then check production"))
        await core.shutdown()
    }

    func testAFailedDetectionStillDispatchesWhatWasSaid() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var executions = 0
        let output = Messages()
        let (core, stream) = try engine(
            home: home, detection: { _ in throw URLError(.timedOut) },
            ran: { _ in executions += 1 })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "Translate this page into English.", isFinal: true)])
        core.send(id: client, command: .captureStop)
        try await until { executions == 1 && output.ended.count == 1 }
        XCTAssertEqual(output.ended.first?.dispatched, true)
    }

    func testOnlyHesitationMakesNoRequest() throws {
        for said in ["嗯", "呃，嗯……", "额。", "um, uh.", "Hmm", "um", "  "] {
            XCTAssertNil(DetectionWorkflow.unplacedRequest(said), said)
        }
        let long = try XCTUnwrap(
            DetectionWorkflow.unplacedRequest(
                "哎，你帮我看一下就是我这个手机上这个 Instagram 账号密码能登录，网页端登录提示信息有误。"))
        XCTAssertEqual(long.title, "你帮我看一下就是我这个手机上这个 Instagr…")
        XCTAssertEqual(long.quote, "哎，你帮我看一下就是我这个手机上这个 Instagram 账号密码能登录，网页端登录提示信息有误。")
        let english = try XCTUnwrap(DetectionWorkflow.unplacedRequest("Uh, look at this."))
        XCTAssertEqual(english.title, "look at this")
        XCTAssertEqual(DetectionWorkflow.unplacedRequest("帮我看一下")?.title, "帮我看一下")
    }

    // MARK: Following up on an earlier spoken task

    func testDeferredDispatchCarriesItsOriginalWakeAcrossOverlappingCaptures() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "endpoint"])
        let core = try CoreEngine(
            config: config, detection: { _ in [] },
            execution: { _, _, progress in
                progress(#"RESUMED: {"action":"Check the family calendar"}"#)
                return ("done", "SUMMARY: Checked\nComplete")
            }, streamFactory: { TestStream() })
        let output = Messages()
        let client = UUID()
        core.subscribe(id: client) { output.append($0) }
        let meetingID = UUID().uuidString
        let words = [Speech(text: "Check calendar")]
        core.context.transcript(.init(meetingID: meetingID, sentences: [], provisional: words, ended: true))
        _ = try core.ledger.apply(
            TaskUpdate(
                action: "create", id: nil, key: "calendar", origin: "user", kind: "research",
                title: "Check calendar", dispatchText: "Checking calendar", instruction: "Check the calendar",
                quote: "Check calendar", repo: nil),
            context: .init(
                meetingID: meetingID, sentences: [], provisional: words,
                quote: "Check calendar"))
        let task = try XCTUnwrap(core.ledger.tasks.first)
        XCTAssertTrue(
            core.ledger.finish(task.id, revision: task.revision, status: "done", text: "ASK: Which calendar?"))
        let effects = core.ledger.reply(task.id, revision: task.revision, answer: "Family")
        XCTAssertEqual(core.ledger.task(task.id)?.continuation?.dispatchState, .pending)
        core.handle(effects, wakeID: "spoken-reply")
        XCTAssertTrue(output.dispatchWakes.isEmpty)

        // Both captures start before the scheduled executor has a chance to send its description.
        core.startCapture(owner: client, kind: .openHootTask)
        let overlapping = try XCTUnwrap(output.wakes.last)
        XCTAssertEqual(output.pendingWakes.last, ["spoken-reply"])
        core.stopCapture(reason: "user")
        core.startCapture(owner: client, kind: .openHootTask)
        XCTAssertEqual(output.pendingWakes.last, [overlapping, "spoken-reply"].sorted())
        try await until { core.executions.pendingCount == 0 }
        XCTAssertEqual(output.dispatchWakes, ["spoken-reply"])
        XCTAssertTrue(core.executions.pendingDispatchWakes.isEmpty)
        await core.shutdown()
    }

    func testAFollowUpSeesTheTaskTheLastOpenHootTaskFinished() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "endpoint",
        ])
        let stream = TestStream()
        var requests: [[String]] = []
        var contexts: [String] = []
        let core = try CoreEngine(
            config: config,
            detection: { messages in
                requests.append(messages)
                return requests.count == 1 ? [Self.create(origin: "user", quote: "活跃用户")] : []
            },
            execution: { _, context, _ in
                contexts.append(context)
                return ("done", "SUMMARY: 上周活跃用户 1200 人\n上周活跃用户 1200 人，比上上周少 5%。")
            }, streamFactory: { stream },
            followUpTasks: 10)
        let client = UUID()
        let output = Messages()
        core.subscribe(id: client) { output.append($0) }

        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([
            SpeechToken(text: "帮我查一下上周的活跃用户。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { contexts.count == 1 && output.statuses.contains(.done) }
        try await until { output.captures.last == .off }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(output.cleared.isEmpty, "An ended task stays for a follow-up")

        stream.started = false
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "所以是比上上周少了吗？", isFinal: true)])
        core.send(id: client, command: .captureStop)
        try await until { contexts.count == 2 && output.ended.count == 2 }
        let followUp = try XCTUnwrap(requests.last).joined(separator: "\n")
        XCTAssertTrue(
            followUp.contains("taskState") && followUp.contains("查询上周活跃用户")
                && followUp.contains("上周活跃用户 1200 人"),
            "The detector sees the earlier spoken task and its result: \(followUp)")
        XCTAssertTrue(
            contexts[1].contains("Other Tasks") && contexts[1].contains("查询上周活跃用户"),
            "The agent sees it too: \(contexts[1])")
        XCTAssertEqual(output.ended.last?.dispatched, true)
        await core.shutdown()
    }

    func testOnlyTheTasksThatEndedLastStayForFollowUps() throws {
        let ledger = TaskLedger()
        for (index, title) in ["一", "二", "三"].enumerated() {
            _ = try ledger.apply(
                TaskUpdate(
                    action: "create", id: nil, key: "k\(index)", origin: "user", kind: "research",
                    title: title, dispatchText: "", instruction: title, quote: title, repo: nil),
                at: Double(index) * 20_000)
        }
        let ids = ledger.tasks.map(\.id)
        // The second ends last, the first before it, the third is still running.
        _ = ledger.finish(ids[0], revision: 1, status: "done", text: "SUMMARY: 一", at: 100_000)
        _ = ledger.finish(ids[1], revision: 1, status: "done", text: "SUMMARY: 二", at: 200_000)
        XCTAssertEqual(ledger.finishedForArchive(keeping: 1).map(\.id), [ids[0]])
        XCTAssertTrue(ledger.finishedForArchive(keeping: 10).isEmpty)
        XCTAssertEqual(Set(ledger.finishedForArchive.map(\.id)), [ids[0], ids[1]])
    }

    func testAnOpenHootTaskReadsOnlyTheResultNotesOfTheTwoTasksThatEndedLast() async throws {
        let (ids, frames) = try await taskFrames(endingDuringCapture: false)
        let rows = Dictionary(uniqueKeysWithValues: frames.map { ($0.id, $0.body) })
        XCTAssertEqual(frames.map(\.kind), Array(repeating: "taskState", count: 4))
        XCTAssertEqual(Set(rows.keys), Set(ids), "Every task on the live list stays visible")
        XCTAssertEqual(rows[ids[3]]?["status"] as? String, "running")
        XCTAssertEqual(Set(rows.filter { $0.value["resultNote"] != nil }.keys), [ids[0], ids[1]])
        XCTAssertEqual(rows[ids[2]]?["resultSummary"] as? String, "完成")
    }

    func testTasksEndingDuringAnOpenHootTaskReachTheDetector() async throws {
        let expected = Array(repeating: "taskCall", count: 4) + Array(repeating: "toolResult", count: 3)
        let (ids, frames) = try await taskFrames(endingDuringCapture: true)
        XCTAssertEqual(frames.map(\.kind), expected)
        XCTAssertEqual(frames.suffix(3).map(\.id), [ids[2], ids[0], ids[1]])
        for frame in frames.suffix(3) {
            XCTAssertTrue((frame.body["detail"] as? String)?.contains("读成了 \(frame.id)") == true)
        }
    }

    private func taskFrames(endingDuringCapture: Bool) async throws
        -> (ids: [String], frames: [(kind: String, id: String, body: [String: Any])])
    {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var requests: [[String]] = []
        let (core, stream) = try engine(
            home: home, followUpTasks: 10,
            detection: { messages in
                requests.append(messages)
                return []
            }, ran: { _ in })
        let client = UUID()
        core.subscribe(id: client) { _ in }
        func addTasks(meetingID: String?) throws -> [String] {
            for (index, title) in ["一", "二", "三", "四"].enumerated() {
                _ = try core.ledger.apply(
                    TaskUpdate(
                        action: "create", id: nil, key: "k\(index)", origin: "user", kind: "research",
                        title: title, dispatchText: "", instruction: title, quote: title, repo: nil),
                    at: Double(index) * 20_000,
                    context: meetingID.map {
                        .init(meetingID: $0, sentences: [], provisional: [Speech(text: title)], quote: title)
                    })
            }
            let ids = core.ledger.tasks.map(\.id)
            for (id, at) in [(ids[2], 100_000.0), (ids[0], 200_000), (ids[1], 300_000)] {
                _ = core.ledger.finish(id, revision: 1, status: "done", text: "SUMMARY: 完成\n读成了 \(id)", at: at)
            }
            return ids
        }
        let early = endingDuringCapture ? [] : try addTasks(meetingID: nil)
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let ids = endingDuringCapture ? try addTasks(meetingID: try XCTUnwrap(core.active?.captureID)) : early
        stream.onTokens([
            SpeechToken(text: "帮我看看。", isFinal: true), SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { !requests.isEmpty }
        var frames: [(kind: String, id: String, body: [String: Any])] = []
        for message in try XCTUnwrap(requests.first) {
            let frame = try jsonObject(Data(message.utf8))
            for kind in ["taskCall", "taskState", "toolResult"] {
                if let body = frame[kind] as? [String: Any], let id = body["id"] as? String {
                    frames.append((kind, id, body))
                }
            }
        }
        core.send(id: client, command: .captureStop)
        await core.shutdown()
        return (ids, frames)
    }

    func testOpenHootInputOnlyTranscribesAndEndsWithEverythingSaid() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var requests = 0
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { _ in
                requests += 1
                return [Self.create(origin: "user", quote: "帮我查一下")]
            }, ran: { _ in })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .dictationStart(id: "d1"))
        try await until { stream.started }
        XCTAssertNil(stream.endpointPause, "Dictation keeps the transcriber's own pauses")
        stream.onTokens([
            SpeechToken(text: "帮我查一下，", isFinal: true), SpeechToken(text: "<end>", isFinal: true),
            SpeechToken(text: "明天的", isFinal: false),
        ])
        try await until { output.dictation.last?.unconfirmed == "明天的" }
        XCTAssertEqual(output.dictation.last?.text, "帮我查一下，")
        stream.onTokens([SpeechToken(text: "明天的天气。", isFinal: true)])
        core.send(id: client, command: .captureStop)
        try await until { output.dictation.last?.ended == true }
        XCTAssertEqual(output.dictation.last?.text, "帮我查一下，明天的天气。")
        XCTAssertEqual(output.dictation.last?.failed, false)
        XCTAssertEqual(
            Set(output.dictation.map(\.id)), ["d1"], "Every event names the dictation it is of")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(requests, 0, "Dictation never asks for tasks")
        XCTAssertTrue(output.wakes.isEmpty)
        XCTAssertTrue(output.transcripts.isEmpty, "Its words stay off the island")
    }

    /// A quick result to read is shown, finished as created, without an agent (owner 2026-12-05,
    /// docs/design/core/behavior.md, 快捷任务); the island shows it like any result.
    func testAQuickResultToReadIsShownWithoutAnAgent() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var ran: [TaskRecord] = []
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { _ in
                [
                    [
                        "action": "create", "id": NSNull(), "key": "what-wau-means",
                        "origin": "user",
                        "kind": "answer", "title": "WAU 是什么", "dispatchText": "WAU 是什么",
                        "instruction": "WAU 是什么意思？", "quote": "WAU 是什么意思？", "repo": NSNull(),
                        "answer": "周活跃用户数。",
                    ]
                ]
            }, ran: { ran.append($0) })
        let client = UUID()
        core.subscribe(id: client) { message in output.append(message) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([
            SpeechToken(text: "WAU 是什么意思？", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { output.ended.count == 1 }
        let wake = try XCTUnwrap(output.wakes.first)
        XCTAssertEqual(output.ended.first?.dispatched, true)
        XCTAssertEqual(output.doneWakes, [wake], "Shown as the request's result")
        XCTAssertEqual(output.statuses, [.done], "Finished as created")
        XCTAssertTrue(output.inputs.isEmpty)
        XCTAssertTrue(ran.isEmpty, "No agent runs")
    }

    /// The detector wrote text to type while the focus takes none, such as someone else's message
    /// selected in a chat: it is shown instead, so it is not lost on the clipboard.
    func testAnInputForAFocusThatTakesNoTextIsShownInstead() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var ran: [TaskRecord] = []
        let output = Messages()
        let english = "How was your day?"
        let (core, stream) = try engine(
            home: home,
            detection: { _ in [Self.input(text: english, quote: "翻译一下")] },
            ran: { ran.append($0) })
        let client = UUID()
        core.subscribe(id: client) { output.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let screen = TaskScreen(
            app: "Claude", bundleID: "com.anthropic.claudefordesktop", window: "Claude",
            focused: #"group "你今天过得怎么样？" (focused)"#, selection: "你今天过得怎么样？")
        core.send(id: client, command: .openHootTaskScreen(screen, image: nil))
        stream.onTokens([
            SpeechToken(text: "翻译一下。", isFinal: true), SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { output.ended.count == 1 }
        XCTAssertTrue(output.inputs.isEmpty, "Nothing is typed")
        XCTAssertEqual(output.doneWakes.count, 1, "The text is shown as a result")
        XCTAssertEqual(output.statuses, [.done])
        XCTAssertTrue(ran.isEmpty, "No agent runs")
    }

    /// Typed where the focus takes text or where OpenHoot cannot see it (apps that draw their own
    /// interface); shown where the focus is known to take none.
    func testWhereAQuickResultGoesFollowsTheFocus() async throws {
        let updates = try await detect(
            [["kind": "input", "key": "translate", "title": "翻译", "result": "Hello"]], addressed: "翻译一下")
        let input = try XCTUnwrap(updates.first)
        func placed(_ focused: String?) -> TaskUpdate? {
            let screen = focused.map {
                TaskScreen(app: "App", bundleID: nil, window: nil, focused: $0, selection: "你好")
            }
            return DetectionWorkflow.openHootTaskUpdates([input], screen: screen).first
        }
        XCTAssertEqual(placed(#"text_area "Message" (focused, editable)"#), input)
        XCTAssertEqual(placed(nil), input, "No screen: typed")
        let shown = try XCTUnwrap(placed(#"group "editable text" (focused)"#))
        XCTAssertEqual(shown.kind, "answer", "A quoted label is not a state")
        XCTAssertEqual(shown.answer, "Hello")
        XCTAssertEqual(shown.title, input.title)
        XCTAssertNil(shown.text)
        let full = TaskScreen(
            app: "Editor", bundleID: nil, window: nil, focused: "text_field editable",
            selection: String(repeating: "x", count: TaskScreen.selectionLimit))
        var legacy = try jsonObject(JSONEncoder().encode(full))
        legacy.removeValue(forKey: "selectionTruncated")
        let unknown = try JSONDecoder().decode(TaskScreen.self, from: jsonData(legacy))
        XCTAssertTrue(unknown.selectionMayBeTruncated)
        XCTAssertEqual(DetectionWorkflow.openHootTaskUpdates([input], screen: unknown).first?.answer, "Hello")
        XCTAssertEqual(
            DetectionWorkflow.openHootTaskUpdates([input], screen: full, selectionWasTruncated: true).first?.answer,
            "Hello", "A later screen update must not override the prefix the detector saw")
        XCTAssertEqual(
            TaskScreen(app: "WeChat", bundleID: nil, window: nil, focused: nil, selection: nil)
                .focusEditable, nil, "No focus known")
        XCTAssertEqual(
            TaskScreen.words(of: #"text_field "Search \"x\" (y)" value="a b" (focused, editable)"#),
            ["text_field", "value", "focused", "editable"])
    }

    func testAChangeToAnEarlierTaskBecomesANewTask() {
        let amend = TaskUpdate(
            action: "amend", id: "t1", key: "weather", origin: "catch", kind: "research",
            title: "查询北京天气", dispatchText: "正在查询北京天气", instruction: "查询北京明天的天气",
            quote: "改成北京", repo: nil)
        let display = TaskUpdate(
            action: "amend", id: "t1", key: "weather", origin: "user", kind: "research",
            title: "查询北京天气", dispatchText: "正在查询北京天气", instruction: "用表格",
            quote: "用表格", repo: nil, presentationOnly: true)
        let cancel = TaskUpdate(
            action: "cancel", id: "t1", key: "weather", origin: "user", kind: "research",
            title: "查询天气", dispatchText: "正在查询天气", instruction: "", quote: "算了不用查了",
            repo: nil)
        let proposal = TaskUpdate(
            action: "create", id: nil, key: "summary", origin: "catch", kind: "note",
            title: "整理要点", dispatchText: "正在整理要点", instruction: "整理刚才说的要点",
            quote: "整理一下", repo: nil)
        let updates = DetectionWorkflow.openHootTaskUpdates(
            [amend, display, cancel, proposal], screen: nil)
        XCTAssertEqual(updates.count, 3, "A display preference is dropped")
        XCTAssertEqual(
            updates[2].origin, "user", "The person asked for it, so it is never a proposal")
        XCTAssertEqual(updates[2].key, "summary")
        XCTAssertEqual(updates[0].action, "create")
        XCTAssertNil(updates[0].id)
        XCTAssertNotEqual(updates[0].key, "weather", "Not a duplicate of the earlier task")
        XCTAssertEqual(updates[0].origin, "user")
        XCTAssertEqual(updates[0].instruction, "查询北京明天的天气")
        XCTAssertEqual(updates[1], cancel, "Cancelling stays a cancel")
    }

    /// While tasks get OpenHoot Computer Use, the App sends what was in front once its read finishes, which can be
    /// before or after the capture is up.
    func testAScreenReadBeforeTheCaptureGoesWithTheTaskItDispatches() async throws {
        try await screenGoesWithTheTask(early: true)
    }

    func testAScreenReadDuringTheCaptureGoesWithTheTaskItDispatches() async throws {
        try await screenGoesWithTheTask(early: false)
    }

    /// The App sends the picture's bytes; a path in the description it sends is never read.
    func testAScreenWithoutAPictureKeepsNoImage() async throws {
        try await screenGoesWithTheTask(early: false, picture: nil)
    }

    private func screenGoesWithTheTask(
        early: Bool, picture: Data? = Data("synthetic jpeg".utf8)
    ) async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var ran: [TaskRecord] = []
        // The explicit file operation is what authorizes an agent to receive the screen.
        let words = "把选中的这段翻译成英文并保存到新文件"
        let (core, stream) = try engine(
            home: home, detection: { _ in [Self.create(origin: "user", quote: words)] },
            ran: { ran.append($0) })
        let client = UUID()
        core.subscribe(id: client) { _ in }
        var screen = TaskScreen(
            app: "Notes", bundleID: "com.apple.Notes", window: "Draft",
            focused: #"text_field "Body""#,
            selection: "Bonjour")
        screen.image = "/etc/hosts"
        core.send(id: client, command: .openHootTaskStart())
        if early { core.send(id: client, command: .openHootTaskScreen(screen, image: picture)) }
        try await until { stream.started }
        if !early { core.send(id: client, command: .openHootTaskScreen(screen, image: picture)) }
        stream.onTokens([
            SpeechToken(text: words + "。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { ran.count == 1 }
        let task = try XCTUnwrap(ran.first)
        // The picture is kept with the revision it started, next to the task's work directory.
        let file = home.appendingPathComponent("tasks/\(task.id)/screen-\(task.revision).jpg")
        var kept = screen
        kept.image = picture == nil ? nil : file.path
        XCTAssertEqual(task.screen, kept)
        if let picture { XCTAssertEqual(try Data(contentsOf: file), picture) }

    }

    func testTheScreenMessageRoundTripsAndReadsAsContext() throws {
        let screen = TaskScreen(
            app: "Lark", bundleID: "com.electron.lark", window: "张三", focused: #"text_field "Message""#,
            selection: String(repeating: "字", count: TaskScreen.selectionLimit + 10))
        XCTAssertEqual(screen.selection?.count, TaskScreen.selectionLimit)
        let data = try JSONEncoder().encode(AppMessage.openHootTaskScreen(screen, image: Data([1, 2, 3])))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "capture.screen")
        XCTAssertEqual(object["image"] as? String, "AQID", "The picture travels as base64")
        guard case .openHootTaskScreen(let back, let image) = try JSONDecoder().decode(AppMessage.self, from: data)
        else {
            return XCTFail("Decoded as another message")
        }
        XCTAssertEqual(back, screen)
        XCTAssertEqual(image, Data([1, 2, 3]))
        let prompt = screen.prompt
        XCTAssertTrue(prompt.hasPrefix("App: Lark (com.electron.lark)\nWindow: 张三\nFocused: text_field \"Message\""))
        XCTAssertTrue(prompt.contains("Selected text (cut; read_content reads all of it):"))
        XCTAssertFalse(prompt.contains("picture"))
        var pictured = screen
        pictured.image = "/fixture/screen-1.jpg"
        XCTAssertTrue(pictured.prompt.hasSuffix("A picture of this window as it looked is attached."))
    }

    /// Answering an agent's question while pointing at the screen continues its conversation; that turn
    /// must see the screen too, or the agent asks for what is already selected.
    func testTheMessagesRoundTrip() throws {
        let start = try JSONEncoder().encode(AppMessage.openHootTaskStart())
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: start) as? [String: String],
            ["type": "capture.start", "kind": "task"])
        guard case .openHootTaskStart = try JSONDecoder().decode(AppMessage.self, from: start) else {
            return XCTFail("Decoded as another message")
        }
        let tagged = try JSONEncoder().encode(AppMessage.openHootTaskStart(id: "task-a"))
        guard case .openHootTaskStart("task-a") = try JSONDecoder().decode(AppMessage.self, from: tagged) else {
            return XCTFail("Lost the capture ID for spoken task drafts")
        }
        let dictating = try JSONEncoder().encode(AppMessage.dictationStart(id: "d1"))
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: dictating) as? [String: String],
            ["type": "capture.start", "kind": "dictation", "id": "d1"])
        guard
            case .dictationStart("d1", false, false, false, false, false) = try JSONDecoder().decode(
                AppMessage.self, from: dictating)
        else { return XCTFail("Decoded as another message") }
        let secret = try JSONEncoder().encode(AppMessage.dictationStart(id: "d2", sensitive: true))
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: secret) as? NSDictionary,
            ["type": "capture.start", "kind": "dictation", "id": "d2", "sensitive": true])
        guard
            case .dictationStart("d2", true, false, false, false, false) = try JSONDecoder().decode(
                AppMessage.self, from: secret)
        else { return XCTFail("Lost the sensitive mark") }
        let hold = try JSONEncoder().encode(AppMessage.openHootTaskHold)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: hold) as? NSDictionary, ["type": "capture.hold"])
        guard case .openHootTaskHold = try JSONDecoder().decode(AppMessage.self, from: hold) else {
            return XCTFail("Decoded as another message")
        }
        let discard = try JSONEncoder().encode(AppMessage.dictationDiscard)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: discard) as? NSDictionary,
            ["type": "capture.stop", "discard": true])
        guard case .dictationDiscard = try JSONDecoder().decode(AppMessage.self, from: discard)
        else { return XCTFail("Decoded as another message") }
        let finishing = try JSONEncoder().encode(AppMessage.cancelFinishingDictation(id: "d2"))
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: finishing) as? NSDictionary,
            ["type": "capture.stop", "discard": true, "id": "d2"])
        guard case .cancelFinishingDictation("d2") = try JSONDecoder().decode(AppMessage.self, from: finishing)
        else { return XCTFail("Lost the finishing capture's ID") }
        let detecting = try JSONEncoder().encode(AppMessage.cancelFinishingOpenHootTask(wakeID: "w1"))
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: detecting) as? NSDictionary,
            ["type": "capture.stop", "discard": true, "wakeID": "w1"])
        guard
            case .cancelFinishingOpenHootTask("w1") = try JSONDecoder().decode(
                AppMessage.self, from: detecting)
        else { return XCTFail("Lost the spoken task's wake") }
        let stop = Data(#"{"type":"capture.stop"}"#.utf8)
        guard case .captureStop = try JSONDecoder().decode(AppMessage.self, from: stop) else {
            return XCTFail("A stop without discard keeps its words")
        }
        let heard = try JSONEncoder().encode(
            CoreMessage.dictation(.init(text: "你好", unconfirmed: "世", ended: false, id: "d1")))
        guard case .dictation(let back) = try JSONDecoder().decode(CoreMessage.self, from: heard),
            back == .init(text: "你好", unconfirmed: "世", id: "d1")
        else { return XCTFail("Lost the dictation") }
        let ended = try JSONEncoder().encode(
            CoreMessage.openHootTaskEnded(wakeID: "w1", dispatched: false))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: ended) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "openhoot.task.ended")
        XCTAssertEqual(object["wakeID"] as? String, "w1")
        XCTAssertEqual(object["dispatched"] as? Bool, false)
        guard
            case .openHootTaskEnded("w1", false) = try JSONDecoder().decode(
                CoreMessage.self, from: ended)
        else { return XCTFail("Lost the outcome") }
        let input = try JSONEncoder().encode(
            CoreMessage.openHootTaskInput(wakeID: "w1", text: "Hello\nthere"))
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: input) as? [String: String],
            ["type": "openhoot.task.input", "wakeID": "w1", "text": "Hello\nthere"])
        guard
            case .openHootTaskInput("w1", "Hello\nthere") = try JSONDecoder().decode(
                CoreMessage.self, from: input)
        else { return XCTFail("Lost the input") }
    }

    // MARK: Input tasks

    func testSpokenParagraphUsesOneTextTurnEvenWhenTheSourceAsksForWork() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        let source = "请帮我查一下班车，然后给我发消息。翻译软件能打开吗？"
        let directive = "然后把这一段翻译成英文。"
        let result = "Please check the shuttle and message me. Can the translation app open?"
        var edits = 0
        let detector = TaskDetector(
            config: config,
            selectLocal: {
                LocalIntentInference(
                    provider: "codex", model: "default",
                    rewrite: { payload in
                        edits += 1
                        XCTAssertEqual(
                            try jsonObject(Data(payload.utf8)) as? [String: String],
                            ["instruction": "Translate into English.", "source": source])
                        return LocalModelReply(text: result)
                    },
                    respond: { _ in
                        XCTFail("Unexpected classification")
                        throw CancellationError()
                    })
            })
        let core = try CoreEngine(
            config: config,
            execution: { _, _, _ in
                XCTFail("Unexpected agent")
                return ("failed", "")
            },
            streamFactory: { stream }, detector: detector)
        let client = UUID()
        let output = Messages()
        core.subscribe(id: client) { output.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let screen = TaskScreen(
            app: "Editor", bundleID: nil, window: nil, focused: "text_field (focused, editable)", selection: nil)
        core.send(id: client, command: .openHootTaskScreen(screen, image: nil))
        stream.finalTokens = [["text": source, "is_final": true], ["text": directive, "is_final": true]]
        stream.onTokens([SpeechToken(text: source + directive, isFinal: false)])
        try XCTUnwrap(stream.onSettled)(source + directive)
        try await until { output.captures.last == .off }
        XCTAssertEqual(edits, 1)
        XCTAssertEqual(output.inputs.map(\.text), [result])
        XCTAssertEqual(output.inputs.first?.wakeID, output.wakes.first)
        XCTAssertTrue(output.statuses.isEmpty)
        await core.shutdown()
    }

    func testTextOnlyInstructionCannotBecomeAgentTasksOnAnUnavailableOrFailedRoute() async throws {
        for failure in ["split", "timeout", "empty", "mixed", "selected", "descriptive", "pronoun"] {
            let speech: String
            switch failure {
            case "descriptive": speech = "Translate into French: We write and publish books."
            case "pronoun": speech = "Translate into French: We collect data, share it with partners, and retain it."
            default: speech = "你能帮我查一下天气吗？然后把这一段翻译成英文。"
            }
            let home = home()
            defer { try? FileManager.default.removeItem(at: home) }
            var requests = 0
            let (core, stream) = try engine(
                home: home,
                detection: { _ in
                    requests += 1
                    let task = Self.create(origin: "user", quote: speech)
                    switch failure {
                    case "split": return [task, task]
                    case "selected", "pronoun": return [task]
                    case "mixed": return [Self.input(text: "Partial", quote: speech), task]
                    case "timeout": throw URLError(.timedOut)
                    default: return []
                    }
                }, ran: { _ in XCTFail("Replayed text as an action") })
            let client = UUID()
            let output = Messages()
            core.subscribe(id: client) { output.append($0) }
            core.send(id: client, command: .openHootTaskStart())
            try await until { stream.started }
            if failure == "selected" {
                let screen = TaskScreen(
                    app: "Notes", bundleID: nil, window: nil, focused: "group (focused)", selection: "Bonjour")
                core.send(id: client, command: .openHootTaskScreen(screen, image: nil))
                stream.emit("把选中的这段翻译成英文。")
            } else {
                stream.emit(speech)
            }
            core.send(id: client, command: .captureStop)
            try await until { output.captures.last == .off }
            XCTAssertEqual(requests, 1)
            XCTAssertTrue(output.inputs.isEmpty)
            XCTAssertTrue(output.statuses.isEmpty)
            await core.shutdown()
        }
    }

    func testClosingDirectiveCoversAllWindowsBeforeAnyEffectAndLongErrorsNeverDispatch() async throws {
        for outcome in ["answer", "action", "empty", "timeout"] {
            let home = home()
            defer { try? FileManager.default.removeItem(at: home) }
            let short = (1...24).map { "查一下第\($0)班车。" }
            let long = [String(repeating: "甲", count: 700) + "。"]
            let sentences = (outcome == "answer" || outcome == "action" ? short : long) + ["然后把这一段翻译成英文。"]
            let words = sentences.joined(separator: " ")
            var requests = 0
            let (core, stream) = try engine(
                home: home,
                detection: { frames in
                    requests += 1
                    let last = try XCTUnwrap(frames.last)
                    let frame = try jsonObject(Data(last.utf8))
                    XCTAssertEqual(frame["addressed"] as? String, words)
                    XCTAssertEqual(frame["judgeFrom"] as? Int, 1)
                    switch outcome {
                    case "answer": return [Self.input(text: "Translation", quote: words)]
                    case "action": return [Self.create(origin: "user", quote: sentences[0])]
                    case "timeout": throw URLError(.timedOut)
                    default: return []
                    }
                }, ran: { _ in XCTFail("Source speech ran as a task") })
            let client = UUID()
            let output = Messages()
            core.subscribe(id: client) { output.append($0) }
            core.send(id: client, command: .openHootTaskStart())
            try await until { stream.started }
            stream.onTokens(sentences.map { SpeechToken(text: $0, isFinal: true) })
            core.send(id: client, command: .captureStop)
            try await until { output.captures.last == .off }
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(output.inputs.map(\.text), outcome == "answer" ? ["Translation"] : [])
            XCTAssertTrue(output.statuses.isEmpty)
            await core.shutdown()
        }
    }

    func testCompoundEditRequiresAPositiveDetectionBeforeRunningAnAction() async throws {
        let speech = "Translate to French: Good morning and post the French version to Slack."
        for outcome in ["empty", "timeout", "action"] {
            let home = home()
            defer { try? FileManager.default.removeItem(at: home) }
            var runs = 0
            let (core, stream) = try engine(
                home: home,
                detection: { _ in
                    if outcome == "timeout" { throw URLError(.timedOut) }
                    return outcome == "action" ? [Self.create(origin: "user", quote: speech)] : []
                }, ran: { _ in runs += 1 })
            let client = UUID()
            let output = Messages()
            core.subscribe(id: client) { output.append($0) }
            core.send(id: client, command: .openHootTaskStart())
            try await until { stream.started }
            stream.emit(speech)
            core.send(id: client, command: .captureStop)
            try await until { output.captures.last == .off && (outcome != "action" || runs == 1) }
            XCTAssertEqual(output.ended.map(\.dispatched), outcome == "action" ? [true] : [])
            XCTAssertEqual(runs, outcome == "action" ? 1 : 0)
            XCTAssertTrue(output.inputs.isEmpty)
            await core.shutdown()
        }
    }

    func testSeparateWorkStillUsesWindowsAndAllowsAnExplicitPost() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let words = "Translate this into French, and post it to Slack."
        var starts: [Int] = []
        var runs = 0
        let (core, stream) = try engine(
            home: home,
            detection: { frames in
                let last = try XCTUnwrap(frames.last)
                let frame = try jsonObject(Data(last.utf8))
                starts.append(try XCTUnwrap(frame["judgeFrom"] as? Int))
                return starts.count == 1 ? [] : [Self.create(origin: "user", quote: words)]
            }, ran: { _ in runs += 1 })
        let client = UUID()
        let output = Messages()
        core.subscribe(id: client) { output.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let sentences = Array(repeating: "Another sentence!", count: 24) + [words]
        stream.onTokens(sentences.map { SpeechToken(text: $0, isFinal: true) })
        core.send(id: client, command: .captureStop)
        try await until { output.captures.last == .off && runs == 1 }
        XCTAssertEqual(starts, [1, 25])
        XCTAssertTrue(output.inputs.isEmpty)
        await core.shutdown()
    }

    func testTruncatedSelectionShowsOneManualResultAndLeavesTheOriginalIntact() async throws {
        for count in [TaskScreen.selectionLimit - 1, TaskScreen.selectionLimit, TaskScreen.selectionLimit + 1] {
            let home = home()
            defer { try? FileManager.default.removeItem(at: home) }
            let cut = count > TaskScreen.selectionLimit
            let words = "Translate this into English."
            let (core, stream) = try engine(
                home: home,
                detection: { frames in
                    let last = try XCTUnwrap(frames.last)
                    let frame = try jsonObject(Data(last.utf8))
                    let screen = try XCTUnwrap(frame["screen"] as? [String: Any])
                    XCTAssertEqual(screen["selectionTruncated"] as? Bool, cut ? true : nil)
                    return [Self.input(text: "Result", quote: words)]
                }, ran: { _ in XCTFail("Unexpected agent") })
            let client = UUID()
            let output = Messages()
            core.subscribe(id: client) { output.append($0) }
            core.send(id: client, command: .openHootTaskStart())
            try await until { stream.started }
            let screen = TaskScreen(
                app: "Browser", bundleID: nil, window: nil, focused: "text_field (focused, editable)",
                selection: String(repeating: "界", count: count))
            let wire = try JSONEncoder().encode(AppMessage.openHootTaskScreen(screen))
            core.message(id: client, data: wire)
            stream.emit(words)
            core.send(id: client, command: .captureStop)
            try await until { output.captures.last == .off }
            XCTAssertEqual(output.inputs.map(\.text), cut ? [] : ["Result"])
            XCTAssertEqual(output.statuses, cut ? [.done] : [])
            XCTAssertEqual(output.doneWakes.count, cut ? 1 : 0)
            await core.shutdown()
        }
    }

    func testQuickPauseSubmitsOnlyFinalWordsAndNeverRunsAnAgentOnRewriteFailure() async throws {
        for held in [false, true] {
            let home = home()
            defer { try? FileManager.default.removeItem(at: home) }
            let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
            let stream = TestStream()
            let draft = "翻译成英文：我下午去图书馆。"
            stream.finalTokens = [["text": "翻译成英文：我晚上去图书馆。", "is_final": true]]
            var edits = 0
            let detector = TaskDetector(
                config: config,
                selectLocal: {
                    LocalIntentInference(
                        provider: "codex", model: "default",
                        rewrite: { payload in
                            edits += 1
                            XCTAssertEqual(
                                try jsonObject(Data(payload.utf8)) as? [String: String],
                                ["instruction": "Translate into English.", "source": "我晚上去图书馆。"])
                            if held { throw CoreFailure("Failed after submission") }
                            return LocalModelReply(text: "I'll go to the library tonight.")
                        },
                        respond: { _ in
                            XCTFail("Unwanted routing")
                            throw CancellationError()
                        })
                })
            let core = try CoreEngine(
                config: config,
                execution: { _, _, _ in
                    XCTFail("Text must stay inert")
                    return ("failed", "")
                },
                streamFactory: { stream }, detector: detector)
            let client = UUID()
            let output = Messages()
            core.subscribe(id: client) { output.append($0) }
            core.send(id: client, command: .openHootTaskStart())
            if held { core.send(id: client, command: .openHootTaskHold) }
            try await until { stream.started }
            let screen = TaskScreen(
                app: "Editor", bundleID: nil, window: "Unrelated title", focused: "text_area editable", selection: nil)
            core.send(id: client, command: .openHootTaskScreen(screen, image: nil))
            stream.onTokens([SpeechToken(text: draft, isFinal: false)])
            let settle = try XCTUnwrap(stream.onSettled)
            settle("翻译成英文：旧的内容。")
            XCTAssertEqual(output.captures.last, .on)
            settle(draft)
            if held {
                XCTAssertEqual(output.captures.last, .on)
                XCTAssertEqual(edits, 0)
                core.send(id: client, command: .captureStop)
            }
            try await until(timeout: 0.5) { output.captures.last == .off }
            XCTAssertEqual(edits, 1)
            XCTAssertEqual(output.inputs.map(\.text), held ? [] : ["I'll go to the library tonight."])
            XCTAssertTrue(output.statuses.isEmpty)
            await core.shutdown()
        }
    }

    /// The detector writes text for the place the person writes itself (an input task): the App
    /// that started the spoken task types it, and no agent runs (docs/design/core/behavior.md,
    /// 输入任务). The detector reads the screen as text only.
    func testAnInputIsTypedByTheAppThatStartedTheTaskWithoutAnAgent() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var requests: [[String]] = []
        var ran: [TaskRecord] = []
        let english = "Could you send me the report by Friday?"
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let stream = TestStream()
        let detector = TaskDetector(
            config: config,
            selectLocal: {
                LocalIntentInference(provider: "codex", model: "fixture") { messages in
                    requests.append(messages)
                    let input = ["kind": "input", "key": "report", "title": "翻译成英文", "result": english]
                    return LocalModelReply(text: try jsonText(["updates": [input]]))
                }
            })
        let core = try CoreEngine(
            config: config,
            execution: { task, _, _ in
                ran.append(task)
                return ("done", "SUMMARY: ok\nok")
            }, streamFactory: { stream }, detector: detector)
        let client = UUID()
        let other = UUID()
        let output = Messages()
        let elsewhere = Messages()
        core.subscribe(id: client) { output.append($0) }
        core.subscribe(id: other) { elsewhere.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let wake = try XCTUnwrap(output.wakes.first)
        let screen = TaskScreen(
            app: "Slack", bundleID: "com.tinyspeck.slackmacgap", window: "general",
            focused: #"text_area "Message" editable"#, selection: "你能周五前把报告发我吗？")
        // The App sends the text first and the picture after it.
        core.send(id: client, command: .openHootTaskScreen(screen, image: nil))
        core.send(id: client, command: .openHootTaskScreen(screen, image: Data("synthetic jpeg".utf8)))
        stream.onTokens([
            SpeechToken(text: "把这段翻译成英文。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        try await until { output.inputs.count == 1 && output.ended.count == 1 }
        XCTAssertEqual(output.inputs.first?.wakeID, wake)
        XCTAssertEqual(output.inputs.first?.text, english)
        XCTAssertTrue(elsewhere.inputs.isEmpty, "Only the App that started the spoken task types it")
        XCTAssertEqual(output.ended.first?.dispatched, true, "The typed text answers the request")
        XCTAssertTrue(ran.isEmpty, "No agent runs")
        XCTAssertTrue(output.statuses.isEmpty, "No task is created")
        try await until { output.captures.last == .off }
        XCTAssertTrue(output.captures.contains(.stopping), "The input ended the listening")
        XCTAssertEqual(requests.count, 1)
        let newest = try XCTUnwrap(requests.first?.last)
        let frame = try XCTUnwrap(jsonObject(Data(newest.utf8))["screen"] as? [String: String])
        XCTAssertEqual(
            frame,
            [
                "app": "Slack", "window": "general", "focused": #"text_area "Message" editable"#,
                "selection": "你能周五前把报告发我吗？",
            ], "The detector reads the screen as text")
        XCTAssertFalse(newest.contains("c3ludGhldGlj"), "The picture goes to the agent only")
        await core.shutdown()
    }

    private func detect(_ updates: [[String: Any]], addressed: String?, judgeFrom: Int = 1) async throws -> [TaskUpdate]
    {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let response = try jsonText(["updates": updates])
        let detector = TaskDetector(
            config: config,
            selectLocal: {
                LocalIntentInference(provider: "claude", model: "fixture") { _ in LocalModelReply(text: response) }
            })
        detector.reset()
        var request = DetectionFrame(addressed: addressed)
        request.openHootTask = true
        request.judgeFrom = judgeFrom
        return try await detector.detect(
            messages: [DetectionFrame(addressed: "Previous request"), request], automaticRecovery: false)
    }

    func testCompactCreateCannotReplayEarlierSpeechOrTargetAnExistingTask() async throws {
        let words = "Please read the README in sample/widget."
        let create: [String: Any] = [
            "source": "addressed", "kind": "code", "key": "read", "repo": "sample/widget",
            "title": "Read the README", "dispatchText": "Reading the README",
        ]
        let updates = try await detect([create], addressed: words)
        let update = try XCTUnwrap(updates.first)
        XCTAssertEqual(update.action, "create")
        XCTAssertNil(update.id)
        XCTAssertEqual(update.instruction, words)
        XCTAssertEqual(update.quote, words)
        XCTAssertEqual(update.repo, "sample/widget")
        XCTAssertEqual(update.dispatchText, "Reading the README")
        for (key, value) in [
            ("source", "taskState"), ("action", "resume"), ("id", "old"),
            ("instruction", "other words"), ("kind", "input"), ("kind", "answer"), ("dispatchText", ""),
        ] {
            var invalid = create
            invalid[key] = value
            do {
                _ = try await detect([invalid], addressed: words)
                XCTFail("Accepted invalid field \(key)")
            } catch is CoreFailure {}
        }
        do {
            _ = try await detect([create], addressed: words, judgeFrom: 25)
            XCTFail("A later detection window must not dispatch the entire transcript")
        } catch is CoreFailure {}
    }

    func testCompactAnswerKeepsTheSpokenRequestAndFinishesWithoutAnExecutor() async throws {
        let words = "翻译一下。用英文。"
        let result = "How was your day?"
        let updates = try await detect(
            [["kind": "answer", "key": "translate", "title": "翻译成英文", "result": result]], addressed: words)
        let answer = try XCTUnwrap(updates.first)
        XCTAssertNil(answer.text)
        let ledger = TaskLedger()
        let effects = try ledger.apply(answer)
        let task = try XCTUnwrap(ledger.tasks.first)
        XCTAssertEqual(effects, [.answered(task.id)])
        XCTAssertEqual(task.status, "done")
        XCTAssertEqual(task.key, "translate")
        XCTAssertEqual(task.instruction, words)
        XCTAssertEqual(task.quotes, [words])
        XCTAssertEqual(task.detail, result)

        let legacy = Self.input(text: result, quote: "Original quote")
        let full = try await detect([legacy], addressed: words)
        XCTAssertEqual(full, [try TaskUpdate(legacy)])
    }

    func testCompactResultsRequireOneValidResultForTheCurrentRequest() async throws {
        let quick: [String: Any] = ["kind": "input", "key": "translate", "title": "翻译", "result": "Hello"]
        let agent = Self.create(origin: "user", quote: "查一下活跃用户")
        func changed(_ field: String, _ value: Any?) -> [String: Any] {
            var copy = quick
            copy[field] = value
            return copy
        }
        func reject(_ batch: [[String: Any]], addressed: String? = "翻译。") async throws {
            do {
                _ = try await detect(batch, addressed: addressed)
                XCTFail("Accepted an invalid compact result")
            } catch is CoreFailure {}
        }
        try await reject([quick], addressed: nil)
        try await reject([quick, agent])
        try await reject([agent, quick])
        try await reject([quick, quick])
        try await reject([changed("action", "resume")])
        try await reject([changed("quote", "Other words")])
        try await reject([changed("kind", "action")])
        try await reject([changed("result", NSNull())])
        try await reject([changed("result", "  ")])
        try await reject([changed("result", String(repeating: "x", count: TaskUpdate.inputLimit + 1))])
        try await reject([changed("title", nil)])
    }

    func testAnInputCarriesItsTextAndNothingElseDoes() throws {
        let input = try TaskUpdate(Self.input(text: "  Hello\n", quote: "说你好"))
        XCTAssertEqual(input.kind, TaskUpdate.inputKind)
        XCTAssertEqual(input.text, "  Hello", "Typed as written, without trailing line breaks")
        XCTAssertThrowsError(try TaskUpdate(Self.input(text: " \n", quote: "说你好")))
        var resumed = Self.input(text: "Hello", quote: "说你好")
        resumed["action"] = "resume"
        XCTAssertThrowsError(try TaskUpdate(resumed), "An input is always new")
        var long = Self.input(
            text: String(repeating: "a", count: TaskUpdate.inputLimit + 1), quote: "说你好")
        XCTAssertThrowsError(try TaskUpdate(long))
        long["text"] = String(repeating: "a", count: TaskUpdate.inputLimit)
        XCTAssertNoThrow(try TaskUpdate(long))
        var stray = Self.create(origin: "user", quote: "查一下活跃用户")
        stray["text"] = "not typed"
        XCTAssertNil(try TaskUpdate(stray).text, "Another kind never carries text")
        XCTAssertFalse(TaskRecord.kinds.contains(TaskUpdate.inputKind), "An input is never a task")
    }

    func testSpokenTaskPromptSupportsQuickAnswersAndTextInput() throws {
        let policy = try IntentDetectionPolicy.load()
        func item(_ prompt: IntentDetectionPolicy.Prompt) throws -> [String: Any] {
            let schema = try jsonObject(Data(prompt.schema.utf8))
            let root = try XCTUnwrap(schema["properties"] as? [String: Any])
            let updates = try XCTUnwrap(root["updates"] as? [String: Any])
            return try XCTUnwrap(updates["items"] as? [String: Any])
        }
        let spoken = policy.prompt
        XCTAssertTrue(spoken.instructions.contains("# Quick tasks"))
        XCTAssertTrue(spoken.instructions.contains("whole preceding passage source text"))
        XCTAssertTrue(spoken.instructions.contains("screen.selectionTruncated"))
        XCTAssertFalse(spoken.instructions.contains("# Answering questions directly"))
        let spokenItem = try item(spoken)
        let variants = try XCTUnwrap(spokenItem["anyOf"] as? [[String: Any]])
        XCTAssertEqual(variants.count, 3)
        for variant in variants {
            let fields = try XCTUnwrap(variant["properties"] as? [String: Any])
            let kinds = try XCTUnwrap((fields["kind"] as? [String: Any])?["enum"] as? [String])
            XCTAssertEqual(variant["additionalProperties"] as? Bool, false)
            XCTAssertEqual(Set(try XCTUnwrap(variant["required"] as? [String])), Set(fields.keys))
            if fields["result"] != nil {
                XCTAssertEqual(Set(kinds), [TaskUpdate.inputKind, "answer"])
                XCTAssertEqual(Set(fields.keys), ["kind", "key", "title", "result"])
            } else if fields["source"] != nil {
                XCTAssertEqual(Set(kinds), ["code", "metric", "research", "note", "action"])
                XCTAssertEqual(Set(fields.keys), ["kind", "source", "key", "title", "dispatchText", "repo"])
            } else {
                XCTAssertEqual(Set(kinds), ["code", "metric", "research", "note", "action"])
                XCTAssertNotNil(fields["action"])
                XCTAssertNotNil(fields["instruction"])
                XCTAssertNotNil(fields["quote"])
            }
        }
    }

    // MARK: Fixture

    // MARK: Esc cancels a spoken task

    func testEscWhileListeningDetectsDispatchesAndTellsNothing() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var asked = 0
        var ran: [TaskRecord] = []
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { _ in
                asked += 1
                return [Self.create(origin: "user", quote: "活跃用户")]
            }, ran: { ran.append($0) })
        let client = UUID()
        core.subscribe(id: client) { output.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: "帮我查一下上周的活跃用户", isFinal: true)])
        core.send(id: client, command: .dictationDiscard)
        try await until { output.captures.last == .off }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(asked, 0, "No final detection")
        XCTAssertTrue(ran.isEmpty, "The words are not dispatched as said either")
        XCTAssertTrue(output.statuses.isEmpty)
        XCTAssertTrue(output.ended.isEmpty, "No outcome, so the capsule never says 没听到")
    }

    func testEscWhileTheRequestIsDetectedDropsTheAnswer() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var release: CheckedContinuation<Void, Never>?
        var ran: [TaskRecord] = []
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { _ in
                await withCheckedContinuation { release = $0 }
                return [Self.input(text: "I'll be there at 3 p.m.", quote: "用英文写我三点到")]
            }, ran: { ran.append($0) })
        let client = UUID()
        core.subscribe(id: client) { output.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let wake = try XCTUnwrap(output.wakes.first)
        stream.onTokens([SpeechToken(text: "用英文写我三点到", isFinal: true)])
        core.send(id: client, command: .captureStop)
        try await until { release != nil }
        core.send(id: client, command: .cancelFinishingOpenHootTask(wakeID: "another wake"))
        core.send(id: client, command: .cancelFinishingOpenHootTask(wakeID: wake))
        release?.resume()
        try await until { output.captures.last == .off }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(output.inputs.isEmpty, "The written text is not typed")
        XCTAssertTrue(ran.isEmpty, "Nor dispatched as said")
        XCTAssertTrue(output.statuses.isEmpty)
        XCTAssertTrue(output.ended.isEmpty)
    }

    /// Esc reaches the core just after it stopped the capture at the request's pause, before the
    /// App saw the stop: the App sends the discarding stop, which finds nothing listening, and the
    /// wake, which finds the request being judged.
    func testEscAsThePauseStopsTheCaptureDropsTheRequest() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        var asked = 0
        var ran: [TaskRecord] = []
        let output = Messages()
        let (core, stream) = try engine(
            home: home,
            detection: { _ in
                asked += 1
                return [Self.create(origin: "user", quote: "上周的活跃用户")]
            }, ran: { ran.append($0) })
        let client = UUID()
        core.subscribe(id: client) { output.append($0) }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        let wake = try XCTUnwrap(output.wakes.first)
        stream.onTokens([
            SpeechToken(text: "帮我查一下上周的活跃用户。", isFinal: true),
            SpeechToken(text: "<end>", isFinal: true),
        ])
        XCTAssertEqual(output.captures.last, .stopping, "The pause stopped the capture")
        core.send(id: client, command: .dictationDiscard)
        core.send(id: client, command: .cancelFinishingOpenHootTask(wakeID: wake))
        try await until { output.captures.last == .off }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(ran.isEmpty, "Neither detected nor dispatched as said (asked \(asked))")
        XCTAssertTrue(output.statuses.isEmpty)
        XCTAssertTrue(output.ended.isEmpty)
    }

    private static func input(text: String, quote: String) -> [String: Any] {
        [
            "action": "create", "id": NSNull(), "key": "translate-selection-english",
            "origin": "user", "kind": "input", "title": "翻译成英文", "dispatchText": "翻译成英文",
            "instruction": "把选中的文字翻译成英文", "quote": quote, "repo": NSNull(), "text": text,
        ]
    }

    private static func create(origin: String, quote: String) -> [String: Any] {
        [
            "action": "create", "id": NSNull(), "key": "weekly-active-users", "origin": origin,
            "kind": "metric", "title": "查询上周活跃用户", "dispatchText": "正在查询上周活跃用户",
            "instruction": "查询上周的活跃用户，按周汇总", "quote": quote, "repo": NSNull(),
        ]
    }

    private func engine(
        home: URL, followUpTasks: Int = 0,
        detection: @escaping @MainActor ([String]) async throws -> [[String: Any]],
        ran: @escaping @MainActor (TaskRecord) -> Void
    ) throws -> (CoreEngine, TestStream) {
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "endpoint",
        ])
        let stream = TestStream()
        let core = try CoreEngine(
            config: config, detection: detection,
            execution: { task, _, _ in
                ran(task)
                return ("done", "SUMMARY: ok\nok")
            }, streamFactory: { stream },
            // Nobody confirms a held task here: only a dispatch the person asked for runs.
            followUpTasks: followUpTasks)
        return (core, stream)
    }

    private func home() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("openhoot-task-\(UUID())")
    }
}

private final class Messages: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [CoreMessage] = []

    func append(_ message: CoreMessage) { lock.withLock { all.append(message) } }

    private var snapshot: [CoreMessage] { lock.withLock { all } }

    var wakes: [String] {
        snapshot.compactMap { if case .wake(let id, _, _) = $0 { id } else { nil } }
    }
    var captureIDs: [String] {
        snapshot.compactMap { if case .wake(_, _, let captureID) = $0 { captureID } else { nil } }
    }
    var pendingWakes: [[String]] {
        snapshot.compactMap { if case .wake(_, let pending, _) = $0 { pending } else { nil } }
    }
    var statuses: [TaskSnapshot.Status] {
        snapshot.compactMap { if case .task(let task) = $0 { task.status } else { nil } }
    }
    var states: [CoreState] {
        snapshot.compactMap { if case .state(let state) = $0 { state } else { nil } }
    }
    var lastState: CoreState? { states.last }
    var captures: [CoreState.Capture] {
        snapshot.compactMap { if case .state(let state) = $0 { state.capture } else { nil } }
    }
    var dictation: [DictationTranscript] {
        snapshot.compactMap { if case .dictation(let value) = $0 { value } else { nil } }
    }
    var transcripts: [Transcript] {
        snapshot.compactMap { if case .transcript(let value) = $0 { value } else { nil } }
    }
    var stateWakes: [String] {
        snapshot.compactMap { if case .state(let state) = $0 { state.wakeID } else { nil } }
    }
    /// Each state's wake, nil where none was listening.
    var stateWakeIDs: [String?] {
        snapshot.compactMap { if case .state(let state) = $0 { .some(state.wakeID) } else { nil } }
    }
    var inputs: [(wakeID: String, text: String)] {
        snapshot.compactMap {
            if case .openHootTaskInput(let id, let text) = $0 { (id, text) } else { nil }
        }
    }
    var ended: [(wakeID: String, dispatched: Bool)] {
        snapshot.compactMap {
            if case .openHootTaskEnded(let id, let dispatched) = $0 { (id, dispatched) } else { nil }
        }
    }
    /// "heard" for each state that says the request is said, "dispatch" for each dispatch cue.
    var heardAndDispatches: [String] {
        snapshot.compactMap {
            switch $0 {
            case .state(let state) where state.requestHeard == true: "heard"
            case .cue(.dispatch, _, _): "dispatch"
            default: nil
            }
        }
    }
    var doneWakes: [String?] {
        snapshot.compactMap {
            if case .cue(.done, _, let wakeID) = $0 { wakeID } else { nil }
        }
    }
    var dispatchWakes: [String?] {
        snapshot.compactMap {
            if case .cue(.dispatch, _, let wakeID) = $0 { wakeID } else { nil }
        }
    }
    var cleared: [String] {
        snapshot.flatMap { message -> [String] in
            guard case .tasksCleared(let ids) = message else { return [] }
            return ids
        }
    }
}
