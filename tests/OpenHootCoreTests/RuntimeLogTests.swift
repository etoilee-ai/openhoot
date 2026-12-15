import Foundation
import OpenHootTelemetry
import XCTest

@testable import OpenHootApplication

/// Captures records in memory so workflow tests can assert what was logged.
final class RecordingLog: RuntimeLogging, @unchecked Sendable {
    struct Entry {
        let event: String
        let level: LogLevel
        let code: String?
        let context: LogContext
        let attributes: [String: LogValue]
    }
    private let lock = NSLock()
    private var storage: [Entry] = []
    var entries: [Entry] { lock.withLock { storage } }
    func named(_ name: String) -> [Entry] { entries.filter { $0.event == name } }
    func record(
        _ event: LogEvent, level: LogLevel?, code: TelemetryCode?, context: LogContext,
        attributes: [String: LogValue]
    ) {
        let entry = Entry(
            event: event.name, level: level ?? event.level, code: code?.rawValue, context: context,
            attributes: attributes)
        lock.withLock { storage.append(entry) }
    }
}

final class RuntimeLogTests: XCTestCase {
    private var home: URL!
    private let day = Date(timeIntervalSince1970: 1_794_873_600)  // 2026-11-17 UTC

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-runtime-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func lines(_ process: String, _ name: String) throws -> [[String: Any]] {
        let text = try String(
            contentsOf: home.appendingPathComponent("logs/\(process)/\(name)"), encoding: .utf8)
        return try text.split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    func testRecordsOnlyDeclaredTokensWithCorrelationIDsAndPrivatePermissions() throws {
        let fixed = day
        let log = RuntimeLog(
            home: home, process: .core, appSessionID: "app-session", runID: "run-1",
            mirror: false, now: { fixed })
        log.record(
            .speechAudioLost, code: .speechBackfillFailed,
            context: LogContext(captureID: "capture-1"),
            [
                "lost_ms": 3, "lost_ms_total": 3,
                "transcript": "嘿 Catch 帮我查一下上周的数据",
            ])
        log.record(.captureStarted, ["source": "Meeting with Alice about /Users/alice/secret"])
        log.flush()

        let records = try lines("core", "2026-11-17.jsonl")
        XCTAssertEqual(records.count, 2)
        let first = records[0]
        XCTAssertEqual(first["v"] as? Int, 1)
        XCTAssertEqual(first["event"] as? String, "speech.audio_lost")
        XCTAssertEqual(first["level"] as? String, "warn")
        XCTAssertEqual(first["process"] as? String, "core")
        XCTAssertEqual(first["app_session_id"] as? String, "app-session")
        XCTAssertEqual(first["run_id"] as? String, "run-1")
        XCTAssertEqual(first["capture_id"] as? String, "capture-1")
        XCTAssertEqual(first["error_code"] as? String, "speech.backfill_failed")
        XCTAssertEqual(first["ts"] as? String, "2026-11-17T00:00:00.000Z")
        let attributes = try XCTUnwrap(first["attrs"] as? [String: Any])
        XCTAssertEqual(attributes["lost_ms"] as? Int, 3)
        XCTAssertNil(attributes["transcript"], "Undeclared keys must be dropped")
        XCTAssertEqual(
            (records[1]["attrs"] as? [String: Any])?["source"] as? String,
            LogValue.unregistered, "Free text must never reach the log")
        let raw = try String(
            contentsOf: home.appendingPathComponent("logs/core/2026-11-17.jsonl"), encoding: .utf8)
        XCTAssertFalse(raw.contains("Catch"))
        XCTAssertFalse(raw.contains("alice"))
        XCTAssertEqual(log.status["droppedAttributes"] as? Int, 1)
        XCTAssertEqual(log.status["eventsWritten"] as? Int, 2)

        let attributesOf = { (path: String) in
            try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try attributesOf(home.appendingPathComponent("logs").path), 0o700)
        XCTAssertEqual(try attributesOf(home.appendingPathComponent("logs/core").path), 0o700)
        XCTAssertEqual(
            try attributesOf(home.appendingPathComponent("logs/core/2026-11-17.jsonl").path), 0o600)
    }

    func testARecordForAnEarlierRunCarriesThatRunsIDs() throws {
        let fixed = day
        let log = RuntimeLog(
            home: home, process: .core, appSessionID: "new-session", runID: "new-run",
            mirror: false, now: { fixed })
        log.record(
            .captureStopped,
            context: LogContext(
                captureID: "capture", origin: LogOrigin(runID: "old-run", appSessionID: nil)))
        log.record(
            .captureStopped,
            context: LogContext(
                origin: LogOrigin(runID: "/Users/me/run", appSessionID: "old-session")))
        log.record(.coreStopped, ["uptime_ms": 1])
        log.flush()
        let records = try lines("core", "2026-11-17.jsonl")
        XCTAssertEqual(records[0]["run_id"] as? String, "old-run")
        XCTAssertTrue(records[0]["app_session_id"] is NSNull, "No session is not the current one")
        XCTAssertEqual(records[1]["run_id"] as? String, LogValue.unregistered)
        XCTAssertEqual(records[1]["app_session_id"] as? String, "old-session")
        XCTAssertEqual(records[2]["run_id"] as? String, "new-run")
        XCTAssertEqual(records[2]["app_session_id"] as? String, "new-session")
    }

    func testRotatesFilesWithinADayAndKeepsEveryLineComplete() throws {
        let fixed = day
        let log = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, fileLimitBytes: 600,
            mirror: false, now: { fixed })
        for attempt in 0..<10 { log.record(.clientReconnected, ["gap_ms": .int(attempt)]) }
        log.flush()
        let first = try lines("app", "2026-11-17.jsonl")
        let second = try lines("app", "2026-11-17-1.jsonl")
        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(second.isEmpty)
        XCTAssertGreaterThan(first.count + second.count, 2)
        let size =
            try FileManager.default.attributesOfItem(
                atPath: home.appendingPathComponent("logs/app/2026-11-17.jsonl").path)[.size] as? Int
        XCTAssertLessThanOrEqual(size ?? .max, 600)

        // A new process continues the latest file of the day instead of overwriting it.
        let next = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, fileLimitBytes: 600,
            mirror: false, now: { fixed })
        next.record(.clientReconnected, ["gap_ms": 99])
        next.flush()
        XCTAssertEqual(try lines("app", "2026-11-17.jsonl").count, first.count)
    }

    private func place(_ path: String, bytes: Int = 10) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 65, count: bytes).write(to: url)
        return url
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path)
    }

    func testRemovesOnlyItsOwnFilesOlderThanTheRetentionWindow() throws {
        // Today is 2026-11-17, so the 14-day window starts at 2026-11-04.
        let expired = ["logs/core/2026-11-03.jsonl", "logs/app/2026-11-01-2.jsonl"]
        let kept = [
            "logs/core/2026-11-04.jsonl", "logs/core/notes.jsonl", "logs/core/2026-11-01-0.jsonl",
            "logs/core/2026-11-01.jsonl.bak", "logs/2026-11-01.jsonl", "logs/session.json",
            "runs/requests/run/2026-11-01.jsonl",
        ]
        for path in expired + kept { _ = try place(path) }
        let fixed = day
        let log = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, mirror: false, now: { fixed })
        log.record(.appStopped, ["uptime_ms": 1])
        log.flush()
        for path in expired { XCTAssertFalse(exists(path), path) }
        for path in kept { XCTAssertTrue(exists(path), "Only logger-named files expire: \(path)") }
        XCTAssertEqual(log.status["removedFiles"] as? Int, 2)
        XCTAssertEqual(log.status["retentionDays"] as? Int, 14)
        XCTAssertEqual(log.status["eventsWritten"] as? Int, 1)
    }

    func testMakesRoomFromEarlierDaysButStopsWhenOnlyTodayRemains() throws {
        _ = try place("logs/core/2026-11-10.jsonl", bytes: 300)
        _ = try place("logs/app/2026-11-12.jsonl", bytes: 300)
        _ = try place("logs/core/2026-11-17.jsonl", bytes: 300)
        _ = try place("logs/core/notes.jsonl", bytes: 50)
        let fixed = day
        let log = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, limitBytes: 1000,
            mirror: false, now: { fixed })
        log.record(.appStopped, ["uptime_ms": 1])
        log.flush()
        XCTAssertFalse(exists("logs/core/2026-11-10.jsonl"), "The oldest file makes room first")
        XCTAssertTrue(exists("logs/app/2026-11-12.jsonl"), "Only as much as needed is removed")
        XCTAssertEqual(log.status["eventsWritten"] as? Int, 1)
        XCTAssertEqual(log.status["capacityReached"] as? Bool, false)

        // Today's files are never removed: once nothing older is left, writing stops instead.
        let small = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, limitBytes: 400,
            mirror: false, now: { fixed })
        small.record(.appStopped, ["uptime_ms": 2])
        small.flush()
        XCTAssertFalse(exists("logs/app/2026-11-12.jsonl"))
        XCTAssertEqual(small.status["capacityReached"] as? Bool, true)
        XCTAssertEqual(small.status["eventsWritten"] as? Int, 0)
        XCTAssertTrue(exists("logs/core/2026-11-17.jsonl"))
        XCTAssertTrue(exists("logs/core/notes.jsonl"))
        XCTAssertEqual(try lines("app", "2026-11-17.jsonl").count, 1)
        XCTAssertEqual(RuntimeLog.limitBytes(["OPENHOOT_LOG_MAX_BYTES": "4096"]), 4096)
        XCTAssertEqual(
            RuntimeLog.limitBytes(["OPENHOOT_LOG_MAX_BYTES": "-1"]), RuntimeLog.defaultLimitBytes)
    }

    func testAppAndCoreStayUnderTheSharedLimitTogether() throws {
        _ = try place("logs/core/2026-11-17.jsonl", bytes: 500)
        let fixed = day
        let app = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, limitBytes: 1000,
            mirror: false, now: { fixed })
        let core = RuntimeLog(
            home: home, process: .core, appSessionID: nil, runID: nil, limitBytes: 1000,
            mirror: false, now: { fixed })
        app.record(.appStopped, ["uptime_ms": 1])
        app.flush()
        // The core's write lands after the App last measured; the App must not count only its own.
        core.record(.coreStopped, ["uptime_ms": 1])
        core.flush()
        app.record(.appStopped, ["uptime_ms": 2])
        app.flush()
        XCTAssertEqual(app.status["eventsWritten"] as? Int, 1)
        XCTAssertEqual(core.status["eventsWritten"] as? Int, 1)
        XCTAssertEqual(app.status["capacityReached"] as? Bool, true)
        let total = try FileManager.default.subpathsOfDirectory(
            atPath: home.appendingPathComponent("logs").path
        ).reduce(0) { sum, path in
            let attributes = try FileManager.default.attributesOfItem(
                atPath: home.appendingPathComponent("logs/\(path)").path)
            return sum
                + ((attributes[.type] as? FileAttributeType) == .typeRegular
                    ? (attributes[.size] as? Int ?? 0) : 0)
        }
        XCTAssertLessThanOrEqual(total, 1000)
    }

    func testANewDayFreesRoomAfterTheLimitWasReached() throws {
        _ = try place("logs/core/2026-11-17.jsonl", bytes: 400)
        let clock = LogClock(day)
        let log = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, limitBytes: 500,
            mirror: false, now: { clock.date })
        log.record(.appStopped, ["uptime_ms": 1])
        log.flush()
        XCTAssertEqual(log.status["capacityReached"] as? Bool, true)

        clock.date = day.addingTimeInterval(86_400)
        log.record(.appStopped, ["uptime_ms": 2])
        log.flush()
        XCTAssertEqual(log.status["capacityReached"] as? Bool, false)
        XCTAssertEqual(log.status["eventsWritten"] as? Int, 1)
        XCTAssertFalse(exists("logs/core/2026-11-17.jsonl"))
        XCTAssertEqual(try lines("app", "2026-11-18.jsonl").count, 1)
    }

    func testSentinelReportsOnlySessionsThatDidNotEndCleanly() {
        var clock = Date(timeIntervalSince1970: 1000)
        let sentinel = SessionSentinel(home: home, now: { clock })
        XCTAssertNil(sentinel.begin(appSessionID: "first", version: "2026.11.1"))
        clock = Date(timeIntervalSince1970: 1060)
        sentinel.update(state: "capturing")

        let next = SessionSentinel(home: home, now: { clock })
        let previous = next.begin(appSessionID: "second", version: "2026.11.2")
        XCTAssertEqual(previous?.appSessionID, "first")
        XCTAssertEqual(previous?.state, "capturing")
        XCTAssertEqual(previous?.version, "2026.11.1")
        XCTAssertEqual((previous?.updatedAt ?? 0) - (previous?.startedAt ?? 0), 60_000)
        next.end()
        XCTAssertNil(SessionSentinel(home: home).begin(appSessionID: "third", version: nil))
    }

    func testInterruptedCapturesAreReportedOnceAndOnlyForDeadHelpers() throws {
        let alive: Int32 = 4242
        let writer = CaptureHeartbeats(home: home, runID: "old-run", isRunningCore: { _ in false })
        writer.write(
            .init(
                captureID: "dead", runID: "old-run", appSessionID: "old-session", pid: 7,
                source: "microphone", startedAt: 1_000, updatedAt: 61_000, audioMS: 58_000,
                silentAudioMS: 3_000,
                reconnectCount: 2, gapCount: 1))
        writer.write(
            .init(
                captureID: "finishing", runID: "old-run", pid: alive, source: "microphone",
                startedAt: 1_000, updatedAt: 2_000))
        writer.write(
            .init(
                captureID: "current", runID: "new-run", pid: 7, source: "microphone",
                startedAt: 1_000, updatedAt: 2_000))

        let log = RecordingLog()
        let telemetry = CoreTelemetry(
            log: log,
            heartbeats: CaptureHeartbeats(
                home: home, runID: "new-run", isRunningCore: { $0 == alive }))
        telemetry.started(runtimeInfo: nil, runID: "new-run")

        XCTAssertEqual(log.named("core.started").first?.attributes["recovered_captures"], .int(1))
        let stopped = try XCTUnwrap(log.named("capture.stopped").first)
        XCTAssertEqual(log.named("capture.stopped").count, 1)
        XCTAssertEqual(stopped.context.captureID, "dead")
        XCTAssertEqual(
            stopped.context.origin, LogOrigin(runID: "old-run", appSessionID: "old-session"),
            "A recovered stop keeps the run and App session that recorded the capture")
        XCTAssertEqual(stopped.attributes["reason"], "interrupted")
        XCTAssertEqual(stopped.attributes["estimated"], true)
        XCTAssertEqual(stopped.attributes["duration_ms"], .int(60_000))
        XCTAssertEqual(stopped.attributes["silent_audio_ms"], .int(3_000))
        XCTAssertEqual(stopped.attributes["reconnect_count"], .int(2))
        XCTAssertEqual(stopped.attributes["gap_count"], .int(1))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: writer.directory.path)
        XCTAssertEqual(Set(remaining), ["finishing.json", "current.json"])

        let again = RecordingLog()
        CoreTelemetry(
            log: again,
            heartbeats: CaptureHeartbeats(home: home, runID: "new-run", isRunningCore: { _ in false })
        ).started(runtimeInfo: nil, runID: "new-run")
        XCTAssertEqual(again.named("capture.stopped").map(\.context.captureID), ["finishing"])
        XCTAssertNil(again.named("capture.stopped").first?.attributes["silent_audio_ms"])
    }

    @MainActor
    func testCaptureSamplesFollowTheMinuteAndFiveMinuteCadence() throws {
        let log = RecordingLog()
        let heartbeats = CaptureHeartbeats(home: home, runID: "run")
        let capture = CaptureTelemetry(CoreTelemetry(log: log, heartbeats: heartbeats), runID: "run")
        var reads = 0
        let bufferedMS = { () -> Double in
            reads += 1
            return 800
        }
        capture.started(captureID: "capture", at: 0)
        capture.audio(Data(repeating: 1, count: 3_840_000))
        capture.tick(at: 59_000, bufferedMS: bufferedMS)
        XCTAssertEqual(reads, 0, "Stream statistics are read only when a sample is due")
        capture.tick(at: 60_000, bufferedMS: bufferedMS)
        XCTAssertEqual(log.named("resource.sampled").count, 1)
        XCTAssertEqual(
            log.named("resource.sampled").first?.attributes["audio_buffer_ms"], .int(800))
        let beat = try JSONDecoder().decode(
            CaptureHeartbeats.Beat.self,
            from: Data(contentsOf: heartbeats.directory.appendingPathComponent("capture.json")))
        XCTAssertEqual(beat.updatedAt, 60_000)
        XCTAssertEqual(beat.audioMS, 120_000)
        XCTAssertEqual(beat.silentAudioMS, 0)

        XCTAssertNil(beat.maxRetryAttempt)
        XCTAssertNil(beat.offlineMS)
        capture.tick(at: 300_000, bufferedMS: bufferedMS)
        let health = try XCTUnwrap(log.named("speech.health_sampled").first)
        XCTAssertEqual(health.context.captureID, "capture")
        XCTAssertEqual(health.attributes["audio_buffer_ms"], .int(800))
        XCTAssertNil(health.attributes["reconnect_count"])
        XCTAssertNil(health.attributes["gap_count"])
        XCTAssertNil(health.attributes["lag_p95_ms"])
        XCTAssertNil(health.attributes["backfill_pending_ms"])
        XCTAssertEqual(health.attributes["window_ms"], .int(300_000))
        XCTAssertEqual(log.named("resource.sampled").count, 1, "Health samples carry resources")

        capture.stopped(reason: "user", at: 300_500)
        XCTAssertEqual(log.named("speech.health_sampled").count, 1, "No empty sub-second window")
        let stopped = try XCTUnwrap(log.named("capture.stopped").first)
        XCTAssertNil(stopped.attributes["reconnect_count"])
        XCTAssertEqual(stopped.attributes["duration_ms"], .int(300_500))
        XCTAssertEqual(stopped.attributes["audio_ms"], .int(120_000), "Audio is this capture's own")
        capture.stopped(reason: "quit")
        XCTAssertEqual(log.named("capture.stopped").count, 1, "A capture is stopped once")
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: heartbeats.directory.appendingPathComponent("capture.json").path))
    }

    func testOnlyClosedTokensAreAccepted() {
        XCTAssertTrue(LogValue.isToken("speech.backfill_failed"))
        XCTAssertTrue(LogValue.isToken("2026.11.3"))
        XCTAssertTrue(LogValue.isToken("8f4c2a1e-3b5d-4c6e-9f70-1a2b3c4d5e6f"))
        for value in ["", "has space", "路径", "/Users/me", "a\"b", String(repeating: "x", count: 65)] {
            XCTAssertFalse(LogValue.isToken(value), value)
        }
    }
}

private final class LogClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var date: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
