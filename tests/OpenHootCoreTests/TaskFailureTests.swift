import CSQLite
import Foundation
import OpenHootConnectorContracts
import OpenHootPorts
import OpenHootTelemetry
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootIntelligence
@testable import OpenHootPersistence
@testable import OpenHootSupport

/// Returns one prepared result for every task, as an executor that already finished.
@MainActor
private final class PreparedExecutor: TaskExecuting {
    let result: ExecutionResult
    var onRun: (() async -> Void)?
    init(_ result: ExecutionResult) { self.result = result }
    func run(
        _ task: TaskRecord, transcript: String, mayDefer: Bool, progress: @escaping (TaskProgress) -> Void
    ) async -> ExecutionResult {
        await onRun?()
        return result
    }
    func cancel(_ id: String) {}
    func shutdown() async {}
}

/// Keeps tasks in memory and fails every save, admission or result writes with a chosen error.
@MainActor
private final class MemoryTaskRepository: TaskRepository {
    var tasks: [String: TaskRecord] = [:]
    var saveError: (any Error)?
    var admissionError: (any Error)?
    var resultError: (any Error)?
    var screenError: any Error = CoreFailure("Screen fixture unavailable")
    func saveScreenImage(_ image: Data, taskID: String, revision: Int) throws -> String { throw screenError }
    func save(_ task: TaskRecord) throws {
        if let saveError { throw saveError }
        if task.status == "running", let admissionError { throw admissionError }
        tasks[task.id] = task
    }
    func loadTasks() throws -> [TaskRecord] { Array(tasks.values) }
    func find(id: String, revision: Int) throws -> TaskRecord? { tasks[id] }
    func saveResult(_ text: String, task: TaskRecord) throws {
        if let resultError { throw resultError }
    }
}

/// Task failure causes (docs/design/desktop/logging.md): every row of the design table
/// maps to its phase, code and alertability; people keep reading the same text; nothing an executor
/// printed reaches the runtime log; and records from earlier builds still load.
final class TaskFailureTests: XCTestCase {
    @MainActor
    func testOptionalScreenshotFailureKeepsTextAndLogsOnlyStorageMetadata() throws {
        let repository = MemoryTaskRepository()
        let log = RecordingLog()
        XCTAssertNil(repository.saveOptionalScreenImage(Data([1, 2]), taskID: "fixture", revision: 2, log: log))
        let entries = log.named("storage.write_failed")
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.context.taskID, "fixture")
        XCTAssertEqual(entry.context.revision, 2)
        XCTAssertEqual(entry.code, "storage.unknown")
        XCTAssertEqual(Set(entry.attributes.keys), ["store"])
    }

    @MainActor
    func testScreenshotFailurePreservesDirectAndWrappedFilesystemNumbers() throws {
        let repository = MemoryTaskRepository()
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let wrapped = NSError(
            domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
            userInfo: [NSUnderlyingErrorKey: full, NSFilePathErrorKey: "/private/fixture"])
        for error in [full, wrapped] {
            repository.screenError = error
            let log = RecordingLog()
            XCTAssertNil(repository.saveOptionalScreenImage(Data(), taskID: "fixture", revision: 3, log: log))
            let record = try XCTUnwrap(log.named("storage.write_failed").first)
            XCTAssertEqual(record.code, "storage.disk_full")
            XCTAssertEqual(record.attributes, ["store": .token("context"), "errno": .int(Int(ENOSPC))])
        }
    }

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-task-failure-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: Codes

    func testTaskFailureCodesAreRegisteredWithTheirAlertability() {
        let table: [(code: String, alertable: Bool)] = [
            ("executor.unavailable", true), ("executor.not_installed", false),
            ("executor.not_logged_in", false), ("executor.offline", false),
            ("executor.spawn_failed", true), ("executor.refused", true),
            ("executor.exited_early", true), ("executor.result_dir_missing", true),
            ("executor.timeout", true), ("executor.no_result", true),
            ("task.blocked", false), ("task.interrupted", false),
            ("storage.sqlite_busy", true), ("storage.sqlite_corrupt", true),
            ("storage.disk_full", true), ("storage.permission_denied", true),
            ("storage.io_error", true),
            ("remote.not_started", false), ("remote.signature_invalid", true),
            ("remote.expired", false), ("remote.lost", false), ("remote.rejected", false),
        ]
        for row in table {
            let code = TelemetryCode(rawValue: row.code)
            XCTAssertTrue(TelemetryCode.registered.contains(code), row.code)
            XCTAssertEqual(TelemetryCode(registered: row.code), code, row.code)
            XCTAssertEqual(code.alertable, row.alertable, row.code)
        }
        XCTAssertEqual(TelemetryCode(registered: TaskFailure.blocked.code), .taskBlocked)
        XCTAssertEqual(TelemetryCode(registered: TaskFailure.interrupted.code), .taskInterrupted)
        // A code from another build is counted under its domain, never written as it was.
        XCTAssertEqual(TelemetryCode(registered: "executor.sandbox_denied"), .executorUnknown)
        XCTAssertEqual(TelemetryCode(registered: "storage.ENOSPC"), .storageUnknown)
        // A runner of another build may report a remote reason this build does not know.
        XCTAssertEqual(TelemetryCode(registered: "remote.context_unavailable"), .remoteUnknown)
        XCTAssertEqual(TelemetryCode(registered: "/Users/alice/secret.txt"), .taskUnknown)
        XCTAssertEqual(
            [TaskFailure.Phase.persist, .spawn, .protocol, .running, .resultSave].map(\.rawValue),
            ["persist", "spawn", "protocol", "running", "result_save"])
    }

    func testStorageErrorsAreClassifiedByCauseNotByMessage() {
        let cases: [(error: any Error, code: TelemetryCode)] = [
            (StorageFailure("busy", sqliteCode: SQLITE_BUSY), .storageSqliteBusy),
            (StorageFailure("locked", sqliteCode: SQLITE_LOCKED), .storageSqliteBusy),
            (StorageFailure("corrupt", sqliteCode: SQLITE_CORRUPT), .storageSqliteCorrupt),
            (StorageFailure("not a db", sqliteCode: SQLITE_NOTADB), .storageSqliteCorrupt),
            (StorageFailure("full", sqliteCode: SQLITE_FULL), .storageDiskFull),
            (StorageFailure("read-only", sqliteCode: SQLITE_READONLY), .storagePermissionDenied),
            (StorageFailure("write", sqliteCode: SQLITE_IOERR | (3 << 8)), .storageIOError),
            (
                StorageFailure("open", sqliteCode: SQLITE_CANTOPEN, systemErrno: EACCES),
                .storagePermissionDenied
            ),
            (StorageFailure("io", sqliteCode: SQLITE_IOERR, systemErrno: ENOSPC), .storageDiskFull),
            (StorageFailure("other", sqliteCode: SQLITE_ERROR), .storageUnknown),
            (POSIXError(.ENOSPC), .storageDiskFull),
            (POSIXError(.EDQUOT), .storageDiskFull),
            (POSIXError(.EACCES), .storagePermissionDenied),
            (POSIXError(.EROFS), .storagePermissionDenied),
            (POSIXError(.EIO), .storageIOError),
            (CocoaError(.fileWriteOutOfSpace), .storageDiskFull),
            (CocoaError(.fileWriteNoPermission), .storagePermissionDenied),
            (CocoaError(.fileWriteVolumeReadOnly), .storagePermissionDenied),
            (CocoaError(.fileNoSuchFile), .storageIOError),
            (
                NSError(
                    domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                    userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]), .storageDiskFull
            ),
            (CoreFailure("磁盘已满：/Users/alice/secret"), .storageUnknown),
        ]
        for (index, item) in cases.enumerated() {
            XCTAssertEqual(TelemetryCode.storage(item.error), item.code, "case \(index)")
        }
    }

    @MainActor
    func testARefusedDatabaseWriteKeepsItsWordingAndItsCause() throws {
        let store = SQLiteStore(home: home)
        try store.save(["value": "first"], kind: "fixture", id: "one")
        let file = home.appendingPathComponent("state/openhoot.sqlite")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        XCTAssertThrowsError(
            try SQLiteStore(home: home).save(["value": "second"], kind: "fixture", id: "two")
        ) { error in
            XCTAssertTrue(
                [
                    "Local record write failed",
                    "Local record transaction failed; existing data was preserved",
                ].contains(error.localizedDescription), error.localizedDescription)
            XCTAssertEqual(TelemetryCode.storage(error), .storagePermissionDenied)
        }
        XCTAssertEqual(
            try SQLiteStore(home: home).load([String: String].self, kind: "fixture"),
            [["value": "first"]])
    }

    // MARK: Workflow and log

    /// Runs one task through the execution workflow and returns it as the ledger finished it.
    @MainActor
    private func execute(
        _ result: ExecutionResult, repository: MemoryTaskRepository = MemoryTaskRepository(),
        context: @escaping (TaskRecord) throws -> String = { _ in "" },
        quitDuringRun: Bool = false,
        log: any RuntimeLogging
    ) async throws -> TaskRecord {
        let ledger = TaskLedger()
        var settled = false
        let executor = PreparedExecutor(result)
        let workflow = ExecutionWorkflow(
            maxConcurrent: 1, ledger: ledger, executor: executor,
            repository: repository, diagnostics: RuntimeDiagnostics(),
            telemetry: CoreTelemetry(log: log, heartbeats: nil), context: context,
            publish: { _ in }, settled: { settled = true }, completed: { _ in })
        if quitDuringRun { executor.onRun = { [weak workflow] in workflow?.beginShutdown() } }
        workflow.handle(
            try ledger.apply(
                TaskUpdate(
                    action: "create", id: nil, key: "fixture", origin: "user", kind: "code",
                    title: "Fixture", dispatchText: "Fixture", instruction: "Do it.",
                    quote: "Do it.", repo: nil)))
        try await until { quitDuringRun ? workflow.pendingCount == 0 : settled }
        return try XCTUnwrap(ledger.tasks.first)
    }

    @MainActor
    func testQuittingPreservesAnUnconfirmedActionButInterruptsAnEarlyExit() async throws {
        let receipt = ConnectorActionReceipt(
            connector: .official("computer-use"), id: UUID(), state: .unconfirmed, explanation: "No receipt")
        var result = ExecutionResult(status: .done, text: "SUMMARY: Sent")
        result.applyActionReceipts([receipt])
        let blocked = try await execute(result, quitDuringRun: true, log: RecordingLog())
        XCTAssertEqual(blocked.status, "failed")
        XCTAssertEqual(blocked.actionReceipts, [receipt])
        XCTAssertEqual(blocked.failure, .blocked)

        var exit = ExecutionResult(status: .failed, text: "", failure: TaskFailure(.protocol, .executorExitedEarly))
        exit.applyActionReceipts([receipt])
        let interrupted = try await execute(exit, quitDuringRun: true, log: RecordingLog())
        XCTAssertEqual(interrupted.status, "running")
        let history = WireMapping.history(interrupted)
        XCTAssertEqual(history.summaryProblem?.code, "task.interrupted")
        XCTAssertEqual(history.actionReceipts, [receipt])
    }

    @MainActor
    func testInterruptedReceiptsAreSavedOnlyForTheOwningRevision() async throws {
        let receipt = ConnectorActionReceipt(connector: .official("computer-use"), id: UUID(), state: .succeeded)
        enum Scenario { case noResult, amended, stoppedByShutdown }
        for scenario in [Scenario.noResult, .amended, .stoppedByShutdown] {
            let amend = scenario == .amended
            let ledger = TaskLedger()
            let repository = LocalTaskRepository(home: home, store: SQLiteStore(home: home))
            ledger.onTask = { task in
                do { try repository.save(task) } catch { XCTFail(error.localizedDescription) }
            }
            var result = ExecutionResult(status: .failed, text: "", failure: TaskFailure(.running, .executorNoResult))
            if scenario == .stoppedByShutdown { result = ExecutionResult(status: .cancelled, text: "") }
            result.applyActionReceipts([receipt])
            let executor = PreparedExecutor(result)
            let workflow = ExecutionWorkflow(
                maxConcurrent: 1, ledger: ledger, executor: executor,
                repository: repository, diagnostics: RuntimeDiagnostics(), context: { _ in "" },
                publish: { _ in }, settled: {}, completed: { _ in })
            func update(_ action: String, id: String? = nil) -> TaskUpdate {
                TaskUpdate(
                    action: action, id: id, key: "fixture", origin: "user", kind: "code",
                    title: "Fixture", dispatchText: "Fixture", instruction: action, quote: action, repo: nil)
            }
            let effects = try ledger.apply(update("create"))
            let id = try XCTUnwrap(ledger.tasks.first?.id)
            let (gate, release) = AsyncStream<Void>.makeStream()
            executor.onRun = {
                for await _ in gate {}
            }
            workflow.handle(effects)
            try await until { workflow.runningJobs == 1 }
            if amend { _ = try ledger.apply(update("amend", id: id)) }
            workflow.beginShutdown()
            release.finish()
            if scenario == .stoppedByShutdown {
                await workflow.shutdown()
            } else {
                try await until { workflow.pendingCount == 0 }
            }
            let saved = try XCTUnwrap(repository.loadTasks().first { $0.id == id })
            XCTAssertEqual(saved.revision, amend ? 2 : 1)
            XCTAssertEqual(saved.status, "running")
            XCTAssertEqual(WireMapping.history(saved).actionReceipts, amend ? nil : [receipt])
        }
    }

    private struct WorkflowCase {
        let name: String
        let result: ExecutionResult
        var admissionError: (any Error)?
        var contextError: (any Error)?
        var resultError: (any Error)?
        let status: String
        var failure: TaskFailure?
        var level: LogLevel?
        var detail: String?
    }

    @MainActor
    func testTheWorkflowRecordsOneCauseAndOneLogPerFailedTask() async throws {
        let done = ExecutionResult(status: .done, text: "SUMMARY: Finished\nAll good")
        let cases: [WorkflowCase] = [
            .init(name: "done", result: done, status: "done"),
            .init(
                name: "persist",
                result: done,
                admissionError: StorageFailure(
                    "Local record write failed", sqliteCode: SQLITE_FULL),
                status: "failed", failure: TaskFailure(.persist, .storageDiskFull), level: .error,
                detail: "任务或上下文未能保存，执行尚未开始，请检查本机存储。\nLocal record write failed"),
            .init(
                name: "persist-context", result: done,
                contextError: CoreFailure("转写上下文尚未保存，执行尚未开始，请检查本机存储。"), status: "failed",
                failure: TaskFailure(.persist, .storageUnknown), level: .error,
                detail: "任务或上下文未能保存，执行尚未开始，请检查本机存储。\n转写上下文尚未保存，执行尚未开始，请检查本机存储。"),
            .init(
                name: "result-save", result: done, resultError: CocoaError(.fileWriteNoPermission),
                status: "failed", failure: TaskFailure(.resultSave, .storagePermissionDenied),
                level: .error,
                detail: "任务结果未能保存，请检查任务目录权限和可用空间。\n\n执行结果：\nSUMMARY: Finished\nAll good"),
            .init(
                name: "blocked",
                result: .init(
                    status: .done, text: "BLOCKED: Repository access missing\nAsk for it"),
                status: "failed", failure: .blocked, level: .warn, detail: "Ask for it"),
            .init(
                name: "empty", result: .init(status: .done, text: ""), status: "failed",
                failure: TaskFailure(.running, .executorNoResult), level: .error,
                detail: "执行结束，但没有返回结果"),
            .init(
                name: "unexplained", result: .init(status: .failed, text: "Something failed"),
                status: "failed", failure: TaskFailure(.running, .executorUnknown), level: .error,
                detail: "Something failed"),
            .init(
                name: "executor",
                result: .init(
                    status: .failed, text: "Codex 没有完成任务：Not logged in",
                    failure: TaskFailure(.running, .executorNotLoggedIn)),
                status: "failed", failure: TaskFailure(.running, .executorNotLoggedIn),
                level: .warn, detail: "Codex 没有完成任务：Not logged in"),
        ]
        for item in cases {
            let repository = MemoryTaskRepository()
            repository.admissionError = item.admissionError
            repository.resultError = item.resultError
            let log = RecordingLog()
            let task = try await execute(
                item.result, repository: repository,
                context: { [contextError = item.contextError] _ in
                    if let contextError { throw contextError }
                    return ""
                }, log: log)
            let label = item.name
            XCTAssertEqual(task.status, item.status, label)
            XCTAssertEqual(task.failure, item.failure, label)
            if let detail = item.detail { XCTAssertEqual(task.detail, detail, label) }
            let records = log.named("task.failed")
            guard let failure = item.failure, let level = item.level else {
                XCTAssertTrue(records.isEmpty, label)
                continue
            }
            XCTAssertEqual(records.count, 1, label)
            let record = try XCTUnwrap(records.first, label)
            XCTAssertEqual(record.level, level, label)
            XCTAssertEqual(record.code, failure.code, label)
            XCTAssertEqual(record.context.taskID, task.id, label)
            XCTAssertEqual(record.context.revision, task.revision, label)
            XCTAssertEqual(
                record.attributes["failure_phase"], .token(failure.phase.rawValue), label)
            XCTAssertEqual(record.attributes["alertable"], .bool(level == .error), label)
            XCTAssertEqual(record.attributes["kind"], "code", label)
            XCTAssertNotNil(record.attributes["elapsed_ms"], label)
            XCTAssertTrue(Set(record.attributes.keys).isSubset(of: LogEvent.taskFailed.keys), label)
        }
    }

    @MainActor
    func testTaskFailedCarriesRunFactsButNoExecutorTextOrPaths() async throws {
        let log = RuntimeLog(
            home: home, process: .core, appSessionID: nil, runID: "run", mirror: false)
        var result = ExecutionResult(
            status: .failed,
            text:
                "Codex 没有完成任务：stream disconnected: error sending request for url (https://chatgpt.com/backend-api) in /Users/alice/secret-repo",
            failure: TaskFailure(.running, .executorOffline))
        result.executor = .codex
        result.executorVersion = "0.42.0"
        result.fallbackUsed = true
        result.timeoutMS = 900_000
        result.processExit = ProcessExit(code: 1)
        let task = try await execute(result, log: log)
        log.flush()
        let directory = home.appendingPathComponent("logs/core")
        let file = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: directory.path).first)
        let raw = try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
        for secret in [
            "alice", "secret-repo", "chatgpt", "stream disconnected", "没有完成任务", "Fixture",
        ] {
            XCTAssertFalse(raw.contains(secret), secret)
        }
        let record = try XCTUnwrap(
            raw.split(separator: "\n").map { try jsonObject(Data($0.utf8)) }.first {
                $0["event"] as? String == "task.failed"
            })
        XCTAssertEqual(record["level"] as? String, "warn")
        XCTAssertEqual(record["error_code"] as? String, "executor.offline")
        XCTAssertEqual(record["task_id"] as? String, task.id)
        let attributes = try XCTUnwrap(record["attrs"] as? [String: Any])
        XCTAssertEqual(attributes["kind"] as? String, "code")
        XCTAssertEqual(attributes["executor"] as? String, "codex")
        XCTAssertEqual(attributes["executor_version"] as? String, "0.42.0")
        XCTAssertEqual(attributes["failure_phase"] as? String, "running")
        XCTAssertEqual(attributes["exit_code"] as? Int, 1)
        XCTAssertNil(attributes["signal"])
        XCTAssertEqual(attributes["timeout_ms"] as? Int, 900_000)
        XCTAssertEqual(attributes["fallback_used"] as? Bool, true)
        XCTAssertEqual(attributes["alertable"] as? Bool, false)
        XCTAssertNotNil(attributes["elapsed_ms"] as? Int)
        XCTAssertEqual(log.status["droppedAttributes"] as? Int, 0)
    }

    // MARK: Stored records

    @MainActor
    func testTasksSavedBeforeFailureCausesStillLoad() throws {
        let store = SQLiteStore(home: home)
        try store.save(["value": "schema"], kind: "fixture", id: "schema")
        func row(_ id: String, _ seq: Int, status: String, failure: String = "") -> String {
            #"{"archived":false,"id":"\#(id)","seq":\#(seq),"key":"\#(id)","origin":"user","kind":"research","title":"Old","dispatchText":"Old","instruction":"Look it up","quote":"Look it up","status":"\#(status)","revision":1,"summary":"Codex 没有完成任务","startedAt":1,"quotes":[],"spoken":[]\#(failure)}"#
        }
        let rows = [
            ("t0ld0001", row("t0ld0001", 1, status: "failed")),
            ("t0ld0002", row("t0ld0002", 2, status: "running")),
            // Written by a later build with a phase and code this one does not know.
            (
                "t0ld0003",
                row(
                    "t0ld0003", 3, status: "failed",
                    failure: #","failure":{"phase":"sandbox","code":"executor.sandbox_denied"}"#)
            ),
        ]
        var database: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open(home.appendingPathComponent("state/openhoot.sqlite").path, &database),
            SQLITE_OK)
        for (id, payload) in rows {
            var statement: OpaquePointer?
            XCTAssertEqual(
                sqlite3_prepare_v2(
                    database, "INSERT INTO records(kind,id,revision,payload) VALUES('task',?,1,?)",
                    -1, &statement, nil), SQLITE_OK)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, id, -1, transient)
            let data = Data(payload.utf8)
            _ = data.withUnsafeBytes {
                sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient)
            }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }
        sqlite3_close(database)

        let repository = LocalTaskRepository(home: home, store: SQLiteStore(home: home))
        let loaded = try repository.loadTasks()
        XCTAssertEqual(loaded.map(\.id), ["t0ld0001", "t0ld0002", "t0ld0003"])
        XCTAssertNil(loaded[0].failure)
        XCTAssertEqual(loaded[2].failure?.phase.rawValue, "sandbox")
        XCTAssertEqual(
            TelemetryCode(registered: try XCTUnwrap(loaded[2].failure?.code)), .executorUnknown)
        let ledger = TaskLedger()
        ledger.restore(loaded)
        XCTAssertTrue(ledger.tasks.isEmpty)
        XCTAssertEqual(ledger.history, loaded)
        XCTAssertNil(ledger.resultTask("t0ld0001")?.failure, "Old failures are not guessed afterwards")
        XCTAssertNil(ledger.resultTask("t0ld0002")?.failure)
        XCTAssertEqual(ledger.resultTask("t0ld0002")?.status, "running")
        XCTAssertEqual(ledger.resultTask("t0ld0003")?.failure, loaded[2].failure)
    }

    @MainActor
    func testACauseIsClearedWhenTheTaskRunsAgainOrIsCancelled() throws {
        let ledger = TaskLedger()
        let update = TaskUpdate(
            action: "create", id: nil, key: "fixture", origin: "user", kind: "code",
            title: "Fixture", dispatchText: "Fixture", instruction: "Do it.", quote: "Do it.",
            repo: nil)
        _ = try ledger.apply(update)
        let id = try XCTUnwrap(ledger.tasks.first?.id)
        XCTAssertTrue(
            ledger.finish(
                id, revision: 1, status: "failed", text: "Codex 没有完成任务",
                failure: TaskFailure(.running, .executorNoResult)))
        XCTAssertEqual(ledger.task(id)?.failure, TaskFailure(.running, .executorNoResult))
        _ = try ledger.apply(
            TaskUpdate(
                action: "amend", id: id, key: "fixture", origin: "user", kind: "code",
                title: "Fixture", dispatchText: "Fixture", instruction: "Do it again.",
                quote: "Do it again.", repo: nil))
        XCTAssertEqual(ledger.task(id)?.status, "running")
        XCTAssertNil(ledger.task(id)?.failure)
        XCTAssertTrue(
            ledger.finish(id, revision: 2, status: "done", text: "BLOCKED: Missing access"))
        XCTAssertEqual(ledger.task(id)?.failure, .blocked)
        _ = ledger.cancel(id)
        XCTAssertEqual(ledger.task(id)?.status, "cancelled")
        XCTAssertNil(ledger.task(id)?.failure)
    }

    @MainActor
    func testReopeningInterruptedTasksNeverRewritesThemOrEmitsNewFailures() async throws {
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path])
        var running = TaskRecord(
            id: "t1nterr1", seq: 1, key: "fixture", origin: "user", kind: "metric",
            title: "Fixture", dispatchText: "Fixture", instruction: "Count it.",
            quote: "Count it.", repo: nil)
        running.revision = 2
        try LocalTaskRepository(home: home, store: SQLiteStore(home: home)).save(running)

        let repository = MemoryTaskRepository()
        repository.tasks[running.id] = running
        repository.saveError = StorageFailure("Local record write failed", sqliteCode: SQLITE_FULL)
        let refused = RecordingLog()
        let blocked = try CoreEngine(
            config: config, taskRepository: repository, telemetry: CoreTelemetry(log: refused, heartbeats: nil))
        XCTAssertNil(blocked.taskStorageError)
        XCTAssertEqual(blocked.ledger.history, [running])
        repository.saveError = nil
        let client = UUID()
        blocked.connect(id: client) { _ in }
        blocked.send(id: client, command: .taskCancel(id: running.id))
        await blocked.shutdown()
        XCTAssertEqual(repository.tasks[running.id], running)
        XCTAssertTrue(refused.named("task.failed").isEmpty)

        let store = SQLiteStore(home: home)
        let original = try store.records(kind: "task")
        for _ in 0..<2 {
            let log = RecordingLog()
            let core = try CoreEngine(config: config, telemetry: CoreTelemetry(log: log, heartbeats: nil))
            XCTAssertTrue(core.ledger.tasks.isEmpty)
            XCTAssertEqual(core.ledger.history, [running])
            await core.shutdown()
            XCTAssertTrue(log.named("task.failed").isEmpty)
            XCTAssertEqual(try store.records(kind: "task"), original)
        }
    }
}
