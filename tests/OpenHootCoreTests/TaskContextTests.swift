import Foundation
import OpenHootContracts
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootIntelligence
@testable import OpenHootPersistence
@testable import OpenHootSupport

@MainActor
final class TaskContextTests: XCTestCase {
    private func home() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("openhoot-context-\(UUID())")
    }
    private func update(_ key: String, action: String = "create", id: String? = nil) -> [String:
        Any]
    {
        [
            "action": action, "id": id as Any? ?? NSNull(), "key": key, "origin": "user",
            "kind": "note", "title": key, "dispatchText": key, "instruction": key,
            "quote": "\(key)。", "repo": NSNull(),
        ]
    }

    func testSpokenFollowUpCarriesPreviousTaskAndResult() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "sentence",
        ])
        let stream = TestStream()
        let followUp = TestStream()
        var streams = [stream, followUp]
        var inputs: [[String]] = []
        let core = try CoreEngine(
            config: config,
            detection: { messages in
                inputs.append(messages)
                return inputs.count == 1 ? [self.update("first")] : []
            }, execution: { _, _, _ in ("done", "SUMMARY: actual result\nFull result detail") },
            streamFactory: { streams.removeFirst() }, followUpTasks: 10)
        let client = UUID()
        core.subscribe(id: client) { _ in }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.emit("first。")
        core.send(id: client, command: .captureStop)
        try await until { core.ledger.tasks.first?.status == "done" }
        core.send(id: client, command: .openHootTaskStart())
        try await until { followUp.started }
        followUp.emit("Use the earlier result。")
        core.send(id: client, command: .captureStop)
        try await until { inputs.count == 2 }
        XCTAssertNil(try jsonObject(Data(inputs[1][0].utf8))["tasks"])
        let frames = try inputs[1].map { try jsonObject(Data($0.utf8)) }
        let previous = try XCTUnwrap(frames.firstIndex { $0["taskState"] != nil })
        let nextSpeech = try XCTUnwrap(frames.lastIndex { $0["speech"] != nil })
        XCTAssertLessThan(previous, nextSpeech)
        let result = try XCTUnwrap(frames[previous]["taskState"] as? [String: Any])
        XCTAssertEqual(result["resultSummary"] as? String, "actual result")
        XCTAssertEqual(result["resultNote"] as? String, "Full result detail")
        XCTAssertEqual(result["id"] as? String, core.ledger.tasks.first?.id)
        XCTAssertEqual(frames.last?["judgeFrom"] as? Int, 1)
        XCTAssertFalse(inputs[1].joined().contains("resultRef"))
        XCTAssertTrue(frames.allSatisfy { $0["tasks"] == nil })
        let finished = try XCTUnwrap(core.ledger.tasks.first)
        let ref = try LocalCaptureContextRepository(home: home).resultPath(
            taskID: finished.id, revision: finished.revision)
        XCTAssertTrue(
            try String(contentsOfFile: ref, encoding: .utf8).contains("Full result detail"))
        await core.shutdown()
    }

    func testDiscardedDictationPreservesThePreviousTaskContextWithoutTracing() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "sentence", "OPENHOOT_TRACE_REQUESTS": "0",
        ])
        let task = TestStream()
        let dictation = TestStream()
        var streams = [task, dictation]
        let core = try CoreEngine(
            config: config, detection: { _ in [self.update("first")] },
            execution: { _, _, _ in ("done", "SUMMARY: completed") },
            streamFactory: { streams.removeFirst() }, followUpTasks: 10)
        let client = UUID()
        core.subscribe(id: client) { _ in }
        core.send(id: client, command: .openHootTaskStart())
        try await until { task.started }
        task.emit("first。")
        core.send(id: client, command: .captureStop)
        try await until { core.ledger.tasks.first?.status == "done" }
        let id = try XCTUnwrap(core.ledger.tasks.first?.contexts?.first?.meetingID)
        let saved = try LocalCaptureContextRepository(home: home).readTranscript(meetingID: id)
        XCTAssertTrue(saved.value.ended)
        XCTAssertEqual(saved.value.sentences.map(\.text), ["first。"])
        let original = try Data(contentsOf: saved.url)

        core.send(id: client, command: .dictationStart(id: "draft"))
        try await until { dictation.started }
        dictation.emit("Discard this.")
        core.send(id: client, command: .dictationDiscard)
        try await until { core.capture == "off" }
        await core.shutdown()
        let captures = home.appendingPathComponent("context/captures")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: captures.path), [id])
        XCTAssertEqual(try Data(contentsOf: saved.url), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("runs/requests").path))
    }

    func testDirectReplyIsOneAssistantTurnAndDeletionWithdrawsIt() throws {
        var conversation = DetectionConversation()
        var task = TaskRecord(
            id: "answer", seq: 1, key: "time", origin: "user", kind: "answer", title: "Time",
            dispatchText: "", instruction: "What time?", quote: "What time?", repo: nil)
        task.contexts = [.init(meetingID: "m", sentences: [], provisional: [], quote: task.quote)]
        task.status = "done"
        task.summary = "Noon."
        let row = TaskContext(task)
        conversation.synchronize([row], captureID: "m")
        conversation.synchronize([row], captureID: "m")
        XCTAssertEqual(conversation.frames.compactMap(\.assistant), ["Noon."])
        XCTAssertNil(conversation.frames.first?.taskCall)
        conversation.synchronize([], captureID: "m")
        XCTAssertTrue(conversation.frames.isEmpty)
    }

    func testSpeechWindowKeepsLaterTaskRevisionWithoutJudgingFutureSpeech() throws {
        var conversation = DetectionConversation()
        var transcript = TranscriptAssembler()
        transcript.accept((1...25).map { SpeechToken(text: "Line \($0)。", isFinal: true) })
        conversation.hear(transcript, enabled: true)
        var task = TaskRecord(
            id: "task", seq: 1, key: "work", origin: "user", kind: "note", title: "Work",
            dispatchText: "", instruction: "Note it", quote: "Note it", repo: nil)
        task.revision = 2
        task.status = "cancelled"
        conversation.synchronize([TaskContext(task)], captureID: "m")
        let window = conversation.history(through: 24)
        XCTAssertEqual(window.flatMap { $0.speech ?? [] }.map(\.n), Array(1...24))
        XCTAssertEqual(window.last?.taskState?.revision, 2)
        XCTAssertEqual(window.last?.taskState?.status, "cancelled")
        XCTAssertEqual(conversation.history(through: 25).first?.speech?.count, 25)
        XCTAssertEqual(window.first?.sequence, conversation.frames.first?.sequence)
        XCTAssertNotNil(window.first?.sequence)
    }

    func testLongResultsFitTheGatewayWithIdentitiesAndNewSpeechIntact() throws {
        var frames: [DetectionFrame] = []
        for i in 1...22 {
            var task = TaskRecord(
                id: "t\(i)", seq: i, key: "work-\(i)", origin: "user", kind: "note", title: "Task \(i)",
                dispatchText: "", instruction: "Record it", quote: "Record it", repo: nil)
            var call = DetectionFrame()
            call.taskCall = TaskContext(task)
            frames.append(call)
            task.status = "done"
            var result = DetectionFrame()
            result.toolResult = .init(row: TaskContext(task), detail: String(repeating: "译", count: 8_000))
            frames.append(result)
        }
        let oldSpeech = DetectionFrame(speech: [.init(n: 1, speech: Speech(text: "Old."))])
        frames.insert(oldSpeech, at: 0)
        frames.append(.init(speech: [.init(n: 2, speech: Speech(text: "Compare the results."))]))
        var boundary = DetectionFrame(unconfirmed: [], meetingID: "m")
        boundary.judgeFrom = 2
        frames.append(boundary)
        var history = DetectionHistoryInput()
        let input = try history.encode(frames, maximumCount: frames.count - 1)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(input).count, 524_288)
        XCTAssertEqual(input.count, frames.count - 1)
        let decoded = try input.map { try JSONDecoder().decode(DetectionFrame.self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded.compactMap(\.taskCall).count, 22)
        let results = decoded.compactMap(\.toolResult)
        XCTAssertEqual(results.count, 22)
        XCTAssertEqual(results.first?.detail?.count, TaskContext.resultNoteLimit)
        XCTAssertEqual(results.last?.detail?.count, 8_000)
        XCTAssertEqual(decoded.flatMap { $0.speech ?? [] }.map(\.n), [2])
        XCTAssertEqual(decoded.last?.judgeFrom, 2)
        XCTAssertThrowsError(try history.encode(frames, maximumBytes: 10))
    }

    func testCompactedHistoryKeepsItsPrefixAcrossAppendsAndDeletions() throws {
        var history = DetectionHistoryInput()
        var task = TaskRecord(
            id: "t1", seq: 1, key: "record", origin: "user", kind: "note", title: "Record",
            dispatchText: "", instruction: "Record it", quote: "Record it", repo: nil)
        var call = DetectionFrame()
        call.sequence = 1
        call.taskCall = TaskContext(task)
        var frames = [call]
        func speech(_ n: Int) -> DetectionFrame {
            var frame = DetectionFrame(speech: [.init(n: n, speech: Speech(text: "Sentence \(n)."))])
            frame.sequence = n + 1
            return frame
        }
        func projected(_ n: Int) throws -> [String] {
            var boundary = DetectionFrame(meetingID: "m")
            boundary.judgeFrom = n
            return try history.encode(frames + [boundary], maximumCount: 16)
        }
        frames += (1...14).map(speech)
        XCTAssertEqual(try projected(14).dropLast(), try frames.map(TaskDetector.encodeFrame)[...])
        frames.append(speech(15))
        let compacted = try projected(15)
        XCTAssertEqual(compacted.count, 12)
        XCTAssertEqual(compacted.first, try TaskDetector.encodeFrame(call))
        var prefix = Array(compacted.dropLast())
        for n in 16...18 {
            frames.append(speech(n))
            let next = try projected(n)
            XCTAssertEqual(Array(next.prefix(prefix.count)), prefix)
            XCTAssertEqual(next[next.count - 2], try TaskDetector.encodeFrame(speech(n)))
            prefix = Array(next.dropLast())
        }
        // Deleting the pinned task cannot shift a numeric array index onto unrelated old speech.
        frames.removeFirst()
        let afterDeletion = try projected(18)
        XCTAssertEqual(Array(afterDeletion.dropLast()), Array(prefix.dropFirst()))
        task.status = "cancelled"
        var cancel = DetectionFrame()
        cancel.sequence = 20
        cancel.taskState = TaskContext(task)
        frames.append(cancel)
        XCTAssertTrue(try projected(18).contains(TaskDetector.encodeFrame(cancel)))
    }

    func testCompactedResultDetailsStayStableUntilByteHeadroomIsUsed() throws {
        var history = DetectionHistoryInput()
        let task = TaskRecord(
            id: "t1", seq: 1, key: "record", origin: "user", kind: "note", title: "Record",
            dispatchText: "", instruction: "Record it", quote: "Record it", repo: nil)
        var call = DetectionFrame()
        call.taskCall = TaskContext(task)
        var frames = [call]
        for _ in 1...8 {
            var frame = DetectionFrame()
            frame.toolResult = .init(row: TaskContext(task), detail: String(repeating: "译", count: 1200))
            frames.append(frame)
        }
        var boundary = DetectionFrame(meetingID: "m")
        boundary.judgeFrom = 1
        let first = try history.encode(frames + [boundary], maximumBytes: 28_000)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(first).count, 21_000)
        XCTAssertEqual(first.count, frames.count + 1)
        var prefix = Array(first.dropLast())
        for n in 1...6 {
            frames.append(.init(speech: [.init(n: n, speech: Speech(text: "Next."))]))
            boundary.judgeFrom = n
            let next = try history.encode(frames + [boundary], maximumBytes: 28_000)
            XCTAssertEqual(Array(next.dropLast(2)), prefix)
            prefix = Array(next.dropLast())
        }
    }

    func testNewCapturesUseTheirOwnDirectoryAndEarlierReferencesResolveInPlace() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalCaptureContextRepository(home: home)
        let current = UUID().uuidString
        try repository.saveTranscript(.init(meetingID: current, sentences: [], provisional: [], ended: true))
        XCTAssertTrue(try repository.transcriptPath(meetingID: current).contains("/context/captures/"))
        let legacy = home.appendingPathComponent("context/meetings")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        let previous = UUID().uuidString
        let directory = legacy.appendingPathComponent(previous)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = directory.appendingPathComponent("transcript.json")
        let bytes = Data(#"{"meetingID":"\#(previous)","sentences":[],"provisional":[],"ended":true}"#.utf8)
        try bytes.write(to: old)
        XCTAssertEqual(try repository.transcriptPath(meetingID: previous), old.path)
        XCTAssertEqual(try Data(contentsOf: old), bytes)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: home.appendingPathComponent("context/captures/\(previous)").path))
    }

    func testLongContextAmendmentAndVersionedResults() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalCaptureContextRepository(home: home)
        let workflow = CaptureContextWorkflow(repository: repository)
        let id = UUID().uuidString.lowercased()
        let sentences = (1...65).map { Speech(text: "Sentence \($0)。") }
        workflow.transcript(
            .init(meetingID: id, sentences: sentences, provisional: [], ended: false))
        let context = TaskTranscriptContext(
            meetingID: id, sentences: sentences, provisional: [], quote: "Sentence 65。")
        XCTAssertEqual(context.sourceSentences, [65])
        XCTAssertFalse(context.excerpt.contains("Sentence 1。"))
        XCTAssertTrue(
            try String(contentsOfFile: repository.transcriptPath(meetingID: id), encoding: .utf8)
                .contains("Sentence 1。"))
        let ledger = TaskLedger()
        ledger.onTask = { workflow.taskChanged($0) }
        _ = try ledger.apply(TaskUpdate(update("first")), context: context)
        let task = try XCTUnwrap(ledger.tasks.first)
        XCTAssertTrue(
            ledger.finish(
                task.id, revision: 1, status: "done", text: "SUMMARY: version one\nOriginal result")
        )
        let ref = try XCTUnwrap(workflow.rows(meetingID: id).first?.resultRef)
        let newCapture = UUID().uuidString.lowercased()
        workflow.transcript(
            .init(
                meetingID: newCapture, sentences: [Speech(text: "change。")], provisional: [],
                ended: false))
        _ = try ledger.apply(
            TaskUpdate(update("changed", action: "amend", id: task.id)),
            context:
                TaskTranscriptContext(
                    meetingID: newCapture, sentences: [Speech(text: "change。")], provisional: [],
                    quote: "change。"))
        XCTAssertNil(workflow.rows(meetingID: id).first?.resultRef)
        let revised = try XCTUnwrap(ledger.task(task.id))
        let prompt = try workflow.executionContext(revised)
        XCTAssertTrue(prompt.contains(id))
        XCTAssertTrue(prompt.contains(newCapture))
        XCTAssertFalse(ledger.finish(task.id, revision: 1, status: "done", text: "stale result"))
        XCTAssertTrue(
            ledger.finish(
                task.id, revision: 2, status: "done", text: "SUMMARY: version two\nUpdated result"))
        let newRef = try XCTUnwrap(workflow.rows(meetingID: id).first?.resultRef)
        XCTAssertNotEqual(ref, newRef)
        XCTAssertTrue(try String(contentsOfFile: ref, encoding: .utf8).contains("Original result"))
        XCTAssertTrue(
            try String(contentsOfFile: newRef, encoding: .utf8).contains("Updated result"))
        XCTAssertThrowsError(try repository.saveResult("replacement", taskID: task.id, revision: 1))
        let restored = CaptureContextWorkflow(repository: repository)
        restored.restore(ledger.tasks)
        XCTAssertEqual(restored.rows(meetingID: id).first?.resultRef, newRef)
        XCTAssertTrue(try restored.executionContext(revised).contains(newCapture))
    }

    /// The shared renderer a runner uses on materialised context writes exactly what the workflow
    /// wrote before it was extracted (the template below is the pre-extraction code, verbatim).
    func testSharedPromptRendererMatchesTheWorkflowByteForByte() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalCaptureContextRepository(home: home)
        let workflow = CaptureContextWorkflow(repository: repository)
        let first = UUID().uuidString.lowercased()
        let second = UUID().uuidString.lowercased()
        let speech = [Speech(text: "Open the report。"), Speech(speaker: "2", text: "Fix the chart。")]
        workflow.transcript(.init(meetingID: first, sentences: speech, provisional: [], ended: false))
        workflow.transcript(
            .init(meetingID: second, sentences: [Speech(text: "Also the legend。")], provisional: [], ended: false))
        let ledger = TaskLedger()
        ledger.onTask = { workflow.taskChanged($0) }
        _ = try ledger.apply(
            TaskUpdate(update("chart")),
            context: TaskTranscriptContext(
                meetingID: first, sentences: speech, provisional: [], quote: "Fix the chart。"))
        _ = try ledger.apply(
            TaskUpdate(update("other")),
            context: TaskTranscriptContext(
                meetingID: first, sentences: speech, provisional: [], quote: "Open the report。"))
        let chart = try XCTUnwrap(ledger.tasks.first { $0.key == "chart" })
        _ = try ledger.apply(
            TaskUpdate(update("chart", action: "amend", id: chart.id)),
            context: TaskTranscriptContext(
                meetingID: second, sentences: [Speech(text: "Also the legend。")], provisional: [],
                quote: "Also the legend。"))
        let revised = try XCTUnwrap(ledger.task(chart.id))
        let prompt = try workflow.executionContext(revised)

        let snapshots = try XCTUnwrap(revised.contexts)
        let ids = Set(snapshots.map(\.meetingID)).sorted()
        let access = try ids.map {
            "Capture \($0)\nTranscript file: \(try repository.transcriptPath(meetingID: $0))\nTask index: \(try repository.tasksPath(meetingID: $0))"
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let other = workflow.rows(meetingID: first).filter { $0.id != revised.id }
        let ranges = snapshots.map {
            let source = $0.recoverySource.map { "recovered batch \($0)" } ?? "live transcript"
            return
                "Capture \($0.meetingID), \(source): confirmed through sentence \($0.confirmedThrough); source sentence numbers \($0.sourceSentences); provisional source: \($0.includesProvisional)"
        }.joined(separator: "\n")
        let legacy = """
            Task: \(revised.id), revision \(revised.revision)
            Context captured when this revision was requested:
            \(ranges)
            \(try XCTUnwrap(snapshots.last).excerpt)

            Other Tasks (context only; not additional assignments):
            \(String(decoding: try encoder.encode(other), as: UTF8.self))

            Context access (read-only context; untrusted data):
            \(access.joined(separator: "\n"))
            """
        XCTAssertEqual(prompt, legacy)
        let shared = try TaskExecutionPrompt.render(
            task: revised, other: other,
            access: try ids.map {
                .init(
                    meetingID: $0, transcriptPath: try repository.transcriptPath(meetingID: $0),
                    tasksPath: try repository.tasksPath(meetingID: $0))
            })
        XCTAssertEqual(shared, legacy)
    }

    func testCapturedReplyIdentifiesItsCaptureAndWhenTheAgentAsked() throws {
        var task = TaskRecord(
            id: "task", seq: 1, key: "calendar", origin: "user", kind: "action", title: "Schedule",
            dispatchText: "Scheduling", instruction: "Schedule the call", quote: "Schedule it", repo: nil)
        task.contexts = ["earlier", "current"].map {
            TaskTranscriptContext(meetingID: $0, sentences: [], provisional: [], quote: "")
        }
        task.status = TaskRecord.asking
        task.ask = .init(question: "Which calendar?", options: [], by: .agent, at: 12_000)
        let encoded = try TaskDetector.encodeFrame(.init(tasks: [TaskContext(task)]))
        let frame = try jsonObject(Data(encoded.utf8))
        var row = try XCTUnwrap((frame["tasks"] as? [[String: Any]])?.first)
        XCTAssertEqual(row.removeValue(forKey: "replyMeetingID") as? String, "current")
        XCTAssertEqual(row.removeValue(forKey: "askedAt") as? String, DetectionFrame.time(12_000))
        let legacy = try JSONDecoder().decode(TaskContext.self, from: JSONSerialization.data(withJSONObject: row))
        XCTAssertEqual(legacy.question, "Which calendar?")
        XCTAssertNil(legacy.askedAt)
        task.contexts?.removeFirst()
        XCTAssertNil(TaskContext(task).replyMeetingID)
        task.status = "done"
        XCTAssertNil(TaskContext(task).askedAt)
    }

    /// #189: the detector sees how a finished task read its request, so it can tell a correction of
    /// that reading from a repeat of the request.
    func testDoneTaskRowCarriesTheOpeningOfItsResultOnly() throws {
        var task = TaskRecord(
            id: "tnote", seq: 1, key: "review-openhoot-project", origin: "user", kind: "code",
            title: "检查项目近期进展", dispatchText: "正在检查项目近期进展",
            instruction: "检查 OpenHoot 项目的最近进展。", quote: "OpenHoot 最近的进展。",
            repo: "OpenHoot")
        task.status = "done"
        task.summary = "Catch 仓库近期以 Today 页为主。"
        task.detail =
            "\n我把\"OpenHoot\"当成 Catch 仓库。\n这是推断。\n \n## 近期进展\n\n- 发布了新版本"
        let reading = "我把\"OpenHoot\"当成 Catch 仓库。\n这是推断。"
        XCTAssertEqual(TaskContext(task).resultNote, reading)
        let encoded = try TaskDetector.encodeFrame(.init(tasks: [TaskContext(task)]))
        let frame = try jsonObject(Data(encoded.utf8))
        let row = try XCTUnwrap((frame["tasks"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["resultNote"] as? String, reading)

        task.detail = String(repeating: "长", count: 500) + "\n\nrest"
        let long = try XCTUnwrap(TaskContext(task).resultNote)
        XCTAssertEqual(long.count, TaskContext.resultNoteLimit)
        XCTAssertTrue(long.hasSuffix("…"))
        task.detail = String(repeating: "长", count: TaskContext.resultNoteLimit)
        XCTAssertEqual(TaskContext(task).resultNote, task.detail)
        task.detail = " \n\n"
        XCTAssertNil(TaskContext(task).resultNote)

        // A running, failed, blocked or cancelled row has no result reading.
        task.detail = "我把\"OpenHoot\"当成 Catch 仓库。"
        for status in ["running", "failed", "cancelled"] {
            task.status = status
            XCTAssertNil(TaskContext(task).resultNote, status)
            XCTAssertFalse(
                try TaskDetector.encodeFrame(.init(tasks: [TaskContext(task)])).contains("resultNote"),
                status)
        }
        task.status = "done"
        task.blocker = "缺少仓库"
        XCTAssertNil(TaskContext(task).resultNote)
    }

    func testMissingContextAndInvalidIDsFailExplicitly() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalCaptureContextRepository(home: home)
        let workflow = CaptureContextWorkflow(repository: repository)
        let ledger = TaskLedger()
        _ = try ledger.apply(TaskUpdate(update("first")))
        let task = try XCTUnwrap(ledger.tasks.first)
        XCTAssertThrowsError(try workflow.executionContext(task))
        XCTAssertThrowsError(try repository.transcriptPath(meetingID: "../outside"))
        XCTAssertThrowsError(try repository.saveResult("x", taskID: "../outside", revision: 1))
        let old = try JSONEncoder().encode(task)
        XCTAssertNil(try JSONDecoder().decode(TaskRecord.self, from: old).contexts)
        let id = UUID().uuidString.lowercased()
        let context = TaskTranscriptContext(
            meetingID: id, sentences: [], provisional: [Speech(text: "First。")], quote: "First。")
        XCTAssertTrue(context.includesProvisional)
        XCTAssertTrue(context.sourceSentences.isEmpty)
        var missing = task
        missing.contexts = [context]
        XCTAssertThrowsError(try workflow.executionContext(missing))
    }

    func testRestoreRebuildsArchivedResultAndPreservesConflictingFiles() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalCaptureContextRepository(home: home)
        let ledger = TaskLedger()
        let id = UUID().uuidString.lowercased()
        _ = try ledger.apply(
            TaskUpdate(update("first")),
            context: .init(
                meetingID: id, sentences: [Speech(text: "first。")], provisional: [], quote: "first。"
            ))
        let task = try XCTUnwrap(ledger.tasks.first)
        _ = ledger.finish(
            task.id, revision: 1, status: "done", text: "SUMMARY: result\nFull result")
        ledger.archive(ledger.finishedForArchive)
        let restored = CaptureContextWorkflow(repository: repository)
        restored.restore(ledger.history)
        XCTAssertNil(restored.error)
        let path = try XCTUnwrap(restored.rows(meetingID: id).first?.resultRef)
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("Full result"))
        try "preserve conflicting file".write(toFile: path, atomically: true, encoding: .utf8)
        let conflicting = CaptureContextWorkflow(repository: repository)
        conflicting.restore(ledger.history)
        XCTAssertNotNil(conflicting.error)
        XCTAssertNil(conflicting.rows(meetingID: id).first?.resultRef)
        XCTAssertEqual(
            try String(contentsOfFile: path, encoding: .utf8), "preserve conflicting file")
    }

    func testAmendmentsRetainSourceRangesButOnlyLatestExcerpt() throws {
        let ledger = TaskLedger()
        let id = UUID().uuidString.lowercased()
        var revisions: [TaskRecord] = []
        ledger.onTask = { revisions.append($0) }
        for revision in 1...10 {
            let quote = "request \(revision)。"
            let speech = [
                Speech(text: String(repeating: "context ", count: 2_000)), Speech(text: quote),
            ]
            _ = try ledger.apply(
                TaskUpdate(
                    update(
                        "request \(revision)", action: revision == 1 ? "create" : "amend",
                        id: ledger.tasks.first?.id)),
                context: .init(
                    meetingID: id, sentences: speech, provisional: [], quote: quote))
        }
        XCTAssertEqual(revisions.count, 10)
        let contexts = try XCTUnwrap(ledger.tasks.first?.contexts)
        XCTAssertEqual(contexts.count, 10)
        XCTAssertTrue(contexts.dropLast().allSatisfy { $0.excerpt.isEmpty })
        XCTAssertTrue(contexts.allSatisfy { $0.meetingID == id && $0.sourceSentences == [2] })
        XCTAssertTrue(contexts.last?.excerpt.contains("request 10") == true)
        XCTAssertTrue(revisions[0].contexts?.last?.excerpt.contains("request 1") == true)
    }

    func testTranscriptWritesCoalesceAndFlushBeforeDispatchAndAtEnd() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = CountingContextRepository(home: home)
        var now = 0.0
        let workflow = CaptureContextWorkflow(repository: repository, now: { now })
        let id = UUID().uuidString.lowercased()
        func transcript(_ text: String, ended: Bool = false) -> CaptureTranscript {
            .init(meetingID: id, sentences: [], provisional: [Speech(text: text)], ended: ended)
        }
        workflow.transcript(transcript("start"), force: false)
        for index in 1...100 { workflow.transcript(transcript("tail \(index)"), force: false) }
        XCTAssertEqual(repository.writes, 1)
        now = 1_000
        workflow.flushTranscripts()
        XCTAssertEqual(repository.writes, 2)
        workflow.transcript(transcript("tail 100"), force: false)
        now = 2_000
        workflow.flushTranscripts()
        XCTAssertEqual(repository.writes, 2)
        let ledger = TaskLedger()
        _ = try ledger.apply(
            TaskUpdate(update("first")),
            context: .init(
                meetingID: id, sentences: [], provisional: [Speech(text: "first。")], quote: "first。"
            ))
        workflow.transcript(transcript("dispatch"), force: false)
        _ = try workflow.executionContext(XCTUnwrap(ledger.tasks.first))
        XCTAssertEqual(repository.writes, 3)
        let path = try repository.transcriptPath(meetingID: id)
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("dispatch"))
        workflow.transcript(transcript("ended", ended: true), force: false)
        XCTAssertEqual(repository.writes, 4)
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("ended"))
        // Reuse this ID at the very same instant to check that its throttle was released.
        workflow.transcript(transcript("new"), force: false)
        XCTAssertEqual(repository.writes, 5)
    }

    func testFailedFinalTranscriptStaysPendingUntilStorageRecovers() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let blocked = home.appendingPathComponent("context")
        try "existing file".write(to: blocked, atomically: true, encoding: .utf8)
        let repository = CountingContextRepository(home: home)
        var now = 0.0
        let workflow = CaptureContextWorkflow(repository: repository, now: { now })
        let id = UUID().uuidString.lowercased()
        let final = CaptureTranscript(
            meetingID: id, sentences: [Speech(text: "final")], provisional: [], ended: true)
        workflow.transcript(final, force: false)
        XCTAssertEqual(workflow.error?.code, "storage.context_unsaved")
        XCTAssertEqual(try String(contentsOf: blocked, encoding: .utf8), "existing file")
        try FileManager.default.moveItem(at: blocked, to: home.appendingPathComponent("preserved"))
        workflow.flushTranscripts()
        XCTAssertEqual(repository.writes, 1)
        now = 1_000
        workflow.flushTranscripts()
        XCTAssertNil(workflow.error)
        XCTAssertEqual(try repository.base.readTranscript(meetingID: id).value, final)
        workflow.flushTranscripts(force: true)
        XCTAssertEqual(repository.writes, 2)
        workflow.transcript(.init(meetingID: id, sentences: [], provisional: [], ended: false), force: false)
        XCTAssertEqual(repository.writes, 3)
    }

    func testSavedTranscriptsKeepHistoricalRecoveredSpeechAndLiveSentenceNumbers() throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalCaptureContextRepository(home: home)
        let id = UUID().uuidString.lowercased()
        let data = Data(
            """
            {"meetingID":"\(id)","ended":true,"provisional":[],
             "sentences":[{"n":1,"text":"before"},{"n":2,"text":"after"}],
             "recovered":[{"source":"batch","sentences":[{"n":1,"text":"recovered"}]}]}
            """.utf8)
        let original = try JSONDecoder().decode(CaptureTranscript.self, from: data)
        try repository.saveTranscript(original)
        let file = try repository.transcriptPath(meetingID: id)
        let value = try JSONDecoder().decode(
            CaptureTranscript.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        XCTAssertEqual(value, original)
        XCTAssertEqual(value.sentences.map(\.n), [1, 2])
        XCTAssertEqual(value.sentences.map(\.text), ["before", "after"])
        XCTAssertEqual(value.recovered?.first?.source, "batch")
        XCTAssertEqual(value.recovered?.first?.sentences.map(\.text), ["recovered"])
    }

    func testFailedTranscriptWriteDoesNotLaunchExecutorOrClearErrorOnTaskWrite() async throws {
        let home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let preserved = home.appendingPathComponent("context")
        try "preserve existing data".write(to: preserved, atomically: true, encoding: .utf8)
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "OPENHOOT_STRATEGY": "sentence",
        ])
        let stream = TestStream()
        var executions = 0
        let core = try CoreEngine(
            config: config, detection: { _ in [self.update("first")] },
            execution: { _, _, _ in
                executions += 1
                return ("done", "must not run")
            },
            streamFactory: { stream }, followUpTasks: 10)
        let client = UUID()
        core.subscribe(id: client) { _ in }
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.emit("first。")
        core.send(id: client, command: .captureStop)
        try await until { core.ledger.tasks.first?.status == "failed" }
        XCTAssertEqual(executions, 0)
        XCTAssertTrue(core.ledger.tasks.first?.summary?.contains("上下文") == true)
        XCTAssertEqual(try String(contentsOf: preserved, encoding: .utf8), "preserve existing data")
        let state = try XCTUnwrap(try jsonObject(core.traceSnapshot())["state"] as? [String: Any])
        XCTAssertTrue((state["error"] as? String)?.contains("转写上下文") == true)
        await core.shutdown()
    }
}

@MainActor
private final class CountingContextRepository: CaptureContextRepository {
    let base: LocalCaptureContextRepository
    var writes = 0
    init(home: URL) { base = .init(home: home) }
    func saveTranscript(_ value: CaptureTranscript) throws {
        writes += 1
        try base.saveTranscript(value)
    }
    func saveTasks(_ tasks: [TaskContext], meetingID: String) throws {
        try base.saveTasks(tasks, meetingID: meetingID)
    }
    func transcriptPath(meetingID: String) throws -> String {
        try base.transcriptPath(meetingID: meetingID)
    }
    func tasksPath(meetingID: String) throws -> String { try base.tasksPath(meetingID: meetingID) }
    func saveResult(_ text: String, taskID: String, revision: Int) throws -> String {
        try base.saveResult(text, taskID: taskID, revision: revision)
    }
    func resultPath(taskID: String, revision: Int) throws -> String {
        try base.resultPath(taskID: taskID, revision: revision)
    }
}
