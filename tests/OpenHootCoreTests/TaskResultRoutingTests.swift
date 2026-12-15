import Foundation
import OpenHootContracts
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootIntelligence
@testable import OpenHootSupport

@MainActor
final class TaskResultRoutingTests: XCTestCase {
    private func completed(_ ledger: TaskLedger) throws -> TaskRecord {
        _ = try ledger.apply(
            .init(
                action: "create", id: nil, key: "weather", origin: "user",
                kind: "research", title: "Weather", dispatchText: "Checking",
                instruction: "Check weather",
                quote: "Check weather", repo: nil))
        let task = ledger.tasks[0]
        XCTAssertTrue(
            ledger.finish(
                task.id, revision: 1, status: "done",
                text: "SUMMARY: Original summary\nOriginal facts"))
        return ledger.tasks[0]
    }

    func testArchivedCompletionPersistsOnlyTextOncePerRevision() async throws {
        let ledger = TaskLedger()
        let task = try completed(ledger)
        let repository = ResultTaskRepository()
        var cues = 0
        let workflow = TaskResultWorkflow(ledger: ledger, repository: repository, publish: { _ in cues += 1 })
        ledger.archive(ledger.finishedForArchive)
        workflow.submit(task)
        workflow.submit(task)
        XCTAssertEqual(repository.saved.count, 1)
        XCTAssertNil(repository.saved.last?.resultPageInput)
        XCTAssertEqual(cues, 1)
        XCTAssertEqual(repository.saved.last?.resultMode, .text)
        XCTAssertEqual(ledger.resultTask(task.id)?.detail, "Original facts")
        XCTAssertEqual(ledger.resultTask(task.id)?.archived, true)
        XCTAssertTrue(ledger.tasks.isEmpty)
    }

    func testSavedSummaryChoiceShowsTheExecutorTextAndKeepsTheOldRouterWording() throws {
        let ledger = TaskLedger()
        var task = try completed(ledger)
        task.resultMode = .text
        task.resultSummary = "Router wording"
        var saved = try jsonObject(JSONEncoder().encode(task))
        XCTAssertEqual(saved["resultMode"] as? String, "text")
        saved["resultMode"] = "summary"
        let legacy = try JSONDecoder().decode(TaskRecord.self, from: jsonData(saved))
        XCTAssertEqual(legacy.resultMode, .text)
        XCTAssertEqual(legacy.resultSummary, "Router wording")
        let snapshot = WireMapping.task(legacy)
        XCTAssertEqual(snapshot.resultMode, .text)
        XCTAssertEqual(snapshot.summary, "Original summary")
        XCTAssertEqual(snapshot.detail, "Original facts")
        XCTAssertEqual(TaskContext(legacy).resultSummary, "Original summary")
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                TaskRecord.self,
                from: jsonData(saved.merging(["resultMode": "brief"]) { $1 })))
    }

    func testLateDecisionCannotPresentAnAmendedTask() async throws {
        let ledger = TaskLedger()
        let task = try completed(ledger)
        let repository = ResultTaskRepository()
        var cues = 0
        let workflow = TaskResultWorkflow(ledger: ledger, repository: repository, publish: { _ in cues += 1 })
        _ = try ledger.apply(
            .init(
                action: "amend", id: task.id, key: task.key, origin: "user",
                kind: "research", title: "New city", dispatchText: "Checking",
                instruction: "Check another city",
                quote: "Use another city", repo: nil))
        workflow.submit(task)
        XCTAssertEqual(ledger.task(task.id)?.revision, 2)
        XCTAssertNil(ledger.task(task.id)?.resultMode)
        XCTAssertEqual(cues, 0)
    }

    func testRestartKeepsPendingResultIntactWithoutAnActivePresentation() throws {
        let ledger = TaskLedger()
        let task = try completed(ledger)
        let restarted = TaskLedger()
        restarted.restore([task])
        XCTAssertNil(restarted.task(task.id))
        XCTAssertEqual(restarted.history, [task])
        let archived = WireMapping.history(try XCTUnwrap(restarted.resultTask(task.id)))
        XCTAssertEqual(archived.status, .done)
        XCTAssertEqual(archived.resultMode, .failed)
        XCTAssertEqual(archived.detail, "Original facts")
    }

    func testRatingHistoryCannotPutAnEarlierResultBackOnTheLiveList() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = ResultTaskRepository()
        let task = try completed(TaskLedger())
        XCTAssertEqual(task.archived, false)
        try repository.save(task)
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let core = try CoreEngine(config: config, taskRepository: repository)
        let events = CoreEventLog()
        let client = UUID()
        core.connect(id: client) { events.append($0) }
        core.send(id: client, command: .taskFeedback(id: task.id, revision: task.revision, .init(rating: .useful)))
        XCTAssertTrue(core.ledger.tasks.isEmpty)
        XCTAssertTrue(events.typed("task").isEmpty)
        XCTAssertEqual(events.typed("task.archived").count, 2)
        let rated = try XCTUnwrap(events.typed("task.archived").last?["task"] as? [String: Any])
        XCTAssertEqual(rated["resultMode"] as? String, "failed")
        XCTAssertEqual(repository.saved.last?.feedback?.rating, .useful)
        XCTAssertEqual(repository.saved.last?.resultMode, .pending)
        XCTAssertEqual(repository.saved.last?.revision, task.revision)
        await core.shutdown()
    }

    func testDecisionSaveFailureEndsPendingWithoutPublishingTheUnsavedChoiceAndRecovers()
        async throws
    {
        for archived in [false, true] {
            let ledger = TaskLedger()
            let task = try completed(ledger)
            let repository = ResultTaskRepository()
            var changes: [TaskRecord] = []
            ledger.onTask = { changes.append($0) }
            var errors: [String?] = []
            var workflow: TaskResultWorkflow!
            workflow = TaskResultWorkflow(
                ledger: ledger, repository: repository,
                publish: { _ in },
                errorChanged: { errors.append(workflow.error?.legacyText) })
            if archived { ledger.archive(ledger.finishedForArchive) }
            repository.reject = true
            workflow.submit(task)
            let failed = try XCTUnwrap(ledger.resultTask(task.id))
            XCTAssertEqual(failed.resultMode, .failed)
            XCTAssertNil(failed.resultSummary)
            XCTAssertEqual(failed.detail, "Original facts")
            XCTAssertEqual(failed.status, "done")
            XCTAssertNotNil(failed.resultError)
            XCTAssertNotNil(workflow.error)
            XCTAssertFalse(changes.contains { $0.resultMode == .text })
            XCTAssertTrue(repository.saved.isEmpty)

            ledger.archive(ledger.finishedForArchive)
            repository.reject = false
            let next = try completed(ledger)
            workflow.submit(next)
            XCTAssertEqual(ledger.resultTask(next.id)?.resultMode, .text)
            XCTAssertNil(workflow.error)
            XCTAssertEqual(errors.count, 2)
            XCTAssertNil(errors.last!)
        }
    }

    func testStorageRecoveryClearsStorageError() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = ResultTaskRepository()
        repository.reject = true
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        let core = try CoreEngine(config: config, taskRepository: repository)
        _ = try completed(core.ledger)
        func error() throws -> String {
            let state = try XCTUnwrap(
                try jsonObject(core.traceSnapshot())["state"] as? [String: Any])
            return state["error"] as? String ?? ""
        }
        XCTAssertTrue(try error().contains("任务状态尚未保存"))
        repository.reject = false
        var result = try XCTUnwrap(core.ledger.tasks.first)
        result.resultMode = .failed
        core.ledger.present(result)
        XCTAssertFalse(try error().contains("任务状态尚未保存"))
        await core.shutdown()
    }

    func testRequestTracingDefaultsOnAndRedactsEscapedSecrets() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let secret = "quoted\"secret\\value"
        let payload: [String: Any] = ["body": ["text": "Keep transcript; \(secret)"]]
        XCTAssertNil(
            try RequestTrace.write(
                home: home, environment: ["OPENHOOT_TRACE_REQUESTS": "0"], name: "fixture",
                payload: payload))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
        let file = try XCTUnwrap(
            RequestTrace.write(
                home: home, environment: ["OPENAI_API_KEY": secret],
                name: "fixture", payload: payload))
        let saved = try jsonObject(Data(contentsOf: URL(fileURLWithPath: file)))
        XCTAssertEqual(
            (saved["body"] as? [String: Any])?["text"] as? String, "Keep transcript; [redacted]")
        let status = RequestTrace.status(home: home, environment: [:])
        XCTAssertEqual(status["enabled"] as? Bool, true)
        XCTAssertEqual(status["eventsWritten"] as? Int, 1)
        let journal = try XCTUnwrap(status["path"] as? String)
        let event = try jsonObject(Data(contentsOf: URL(fileURLWithPath: journal)))
        XCTAssertEqual(event["runID"] as? String, RequestTrace.runID)
        XCTAssertEqual(event["event"] as? String, "fixture")
        XCTAssertEqual((event["payload"] as? NSDictionary), saved as NSDictionary)
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: journal)[.posixPermissions] as? Int,
            0o600)
    }

    func testJournalKeepsFullBodiesInOrderedJSONLLinesAndReportsWriteFailure() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let text = String(repeating: "长会议🙂\n", count: 20_000)
        for (index, name) in ["intent-request", "intent-response", "codex-receive"].enumerated() {
            XCTAssertNotNil(
                RequestTrace.record(
                    home: home, environment: [:], name: name,
                    payload: ["requestID": "same-request", "index": index, "rawBody": text]))
        }
        let status = RequestTrace.status(home: home, environment: [:])
        let path = try XCTUnwrap(status["path"] as? String)
        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        for (index, line) in lines.enumerated() {
            let event = try jsonObject(Data(line.utf8))
            XCTAssertEqual(event["sequence"] as? Int, index + 1)
            XCTAssertEqual((event["payload"] as? [String: Any])?["rawBody"] as? String, text)
        }
        let blocked = home.appendingPathComponent("not-a-directory")
        try Data("keep".utf8).write(to: blocked)
        XCTAssertNil(
            RequestTrace.record(home: blocked, environment: [:], name: "fixture", payload: [:]))
        let failed = RequestTrace.status(home: blocked, environment: [:])
        XCTAssertEqual(failed["failedWrites"] as? Int, 1)
        XCTAssertNotNil(failed["error"] as? String)
        XCTAssertEqual(try String(contentsOf: blocked, encoding: .utf8), "keep")
    }

    func testConcurrentJournalWritersDoNotInterleaveJSONL() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            RequestTrace.record(
                home: home, environment: [:], name: "stream-event", payload: ["index": index])
        }
        let status = RequestTrace.status(home: home, environment: [:])
        XCTAssertEqual(status["eventsWritten"] as? Int, 24)
        XCTAssertEqual(status["failedWrites"] as? Int, 0)
        let path = try XCTUnwrap(status["path"] as? String)
        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
        let records = try lines.map { try jsonObject(Data($0.utf8)) }
        XCTAssertEqual(records.compactMap { $0["sequence"] as? Int }, Array(1...24))
        XCTAssertEqual(
            Set(records.compactMap { ($0["payload"] as? [String: Any])?["index"] as? Int }),
            Set(0..<24))
    }

    func testJournalCapacityIncludesOlderRunsAndSnapshotsWithoutDeletingOrPartialEvents() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let oldRun = home.appendingPathComponent("runs/requests/older-run")
        try FileManager.default.createDirectory(at: oldRun, withIntermediateDirectories: true)
        let oldJournal = oldRun.appendingPathComponent("events.jsonl")
        let oldSnapshot = oldRun.appendingPathComponent("intent-request.json")
        let original = Data(String(repeating: "x", count: 1000).utf8)
        try original.write(to: oldJournal)
        try original.write(to: oldSnapshot)
        let snapshot = try XCTUnwrap(
            RequestTrace.record(
                home: home, environment: [:], name: "fixture", payload: [:], snapshot: true))
        let initial = RequestTrace.status(home: home, environment: [:])
        let journal = URL(fileURLWithPath: try XCTUnwrap(initial["path"] as? String))
        let first = try Data(contentsOf: journal)
        let retained = try XCTUnwrap(initial["reservedBytes"] as? Int)
        XCTAssertEqual(
            retained,
            original.count * 2 + first.count
                + (try Data(contentsOf: URL(fileURLWithPath: snapshot))).count)
        // A 1,000-character payload fits the remaining journal capacity alone, but its required
        // JSON snapshot would exceed it. Neither file may be partially appended or truncated.
        let environment = ["OPENHOOT_TRACE_MAX_BYTES": String(retained + 1800)]
        XCTAssertNil(
            RequestTrace.record(
                home: home, environment: environment, name: "fixture",
                payload: ["text": String(repeating: "y", count: 1000)], snapshot: true))
        XCTAssertNil(
            RequestTrace.record(
                home: home, environment: environment, name: "later", payload: [:]))
        let full = RequestTrace.status(home: home, environment: environment)
        XCTAssertEqual(full["capacityReached"] as? Bool, true)
        XCTAssertEqual(full["eventsWritten"] as? Int, 1)
        XCTAssertEqual(full["failedWrites"] as? Int, 1)
        XCTAssertNotNil(full["error"] as? String)
        XCTAssertEqual(try Data(contentsOf: journal), first)
        XCTAssertEqual(try Data(contentsOf: oldJournal), original)
        XCTAssertEqual(try Data(contentsOf: oldSnapshot), original)
    }

    func testJournalHonorsCapacityReservedByAnotherWriter() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["OPENHOOT_TRACE_MAX_BYTES": "10000"]
        XCTAssertNotNil(
            RequestTrace.record(
                home: home, environment: environment, name: "first", payload: [:]))
        let usage = home.appendingPathComponent("runs/requests/.usage-v1")
        // A second process reserves bytes in the shared counter; this process must reread it,
        // not overwrite the newer reservation with its own in-memory count.
        try Data("10000".utf8).write(to: usage)
        XCTAssertNil(
            RequestTrace.record(
                home: home, environment: environment, name: "second", payload: [:]))
        let full = RequestTrace.status(home: home, environment: environment)
        XCTAssertEqual(full["reservedBytes"] as? Int, 10000)
        XCTAssertEqual(full["capacityReached"] as? Bool, true)
    }

    func testUnreadableHistoryStopsMeasurementWithoutRetryingEveryEvent() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let oldRun = home.appendingPathComponent("runs/requests/unreadable")
        try FileManager.default.createDirectory(at: oldRun, withIntermediateDirectories: true)
        let original = Data("retained personal data".utf8)
        let oldJournal = oldRun.appendingPathComponent("events.jsonl")
        try original.write(to: oldJournal)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: oldRun.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: oldRun.path)
        }
        XCTAssertNil(RequestTrace.record(home: home, environment: [:], name: "first", payload: [:]))
        let failed = RequestTrace.status(home: home, environment: [:])
        XCTAssertEqual(failed["measurementFailed"] as? Bool, true)
        XCTAssertNotNil(failed["error"] as? String)
        // Even after access recovers, this run remains stopped and does not retry the scan.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: oldRun.path)
        for _ in 0..<10 {
            XCTAssertNil(
                RequestTrace.record(home: home, environment: [:], name: "later", payload: [:]))
        }
        let stopped = RequestTrace.status(home: home, environment: [:])
        XCTAssertEqual(stopped["failedWrites"] as? Int, 1)
        XCTAssertEqual(stopped["eventsWritten"] as? Int, 0)
        XCTAssertEqual(try Data(contentsOf: oldJournal), original)
    }
}

@MainActor
private final class ResultTaskRepository: TaskRepository {
    var saved: [TaskRecord] = []
    var reject = false
    func save(_ task: TaskRecord) throws {
        if reject { throw CoreFailure("fixture storage failure") }
        saved.append(task)
    }
    func loadTasks() throws -> [TaskRecord] { saved }
    func find(id: String, revision: Int) throws -> TaskRecord? {
        saved.last { $0.id == id && $0.revision == revision }
    }
    func saveResult(_ text: String, task: TaskRecord) throws {}
}
