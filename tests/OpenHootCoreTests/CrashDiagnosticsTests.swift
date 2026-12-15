import Foundation
import XCTest

@testable import OpenHootTelemetry

/// De-identified MetricKit payloads (`tests/metrickit-payloads/`) become `app.crash_reported`
/// records that follow the shared catalog (`tests/telemetry-catalog.json`), carry no path or
/// personal text, and are recorded once however often MetricKit delivers them.
final class CrashDiagnosticsTests: XCTestCase {
    private static let openhoot = "3f2a1b4c-5d6e-4f70-8a9b-0c1d2e3f4a5b"
    private static let fixtures = [
        "crash-thread-in-middle", "deep-stack", "paths-and-free-text", "missing-fields",
    ]
    /// Text the samples put into fields the event must never carry.
    private static let secrets = [
        "alice", "/Users", "@example.com", "secret-repo", "Library not loaded", "Meeting with",
        "is not in any region", "NSInvalidArgumentException",
    ]

    private var home: URL!
    private let clock = TestClock()
    private let session = "8f1c2b7a-3d4e-4f50-9a6b-7c8d9e0f1a2b"
    private var types: [String: [String: Any]] = [:]

    private var tests: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-crash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let shared = try JSONSerialization.jsonObject(
            with: Data(contentsOf: tests.appendingPathComponent("telemetry-catalog.json")))
        let catalog = try XCTUnwrap((shared as? [String: Any])?["catalog"] as? [String: Any])
        types = try XCTUnwrap(catalog["types"] as? [String: [String: Any]])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func payload(_ name: String) throws -> Data {
        try Data(contentsOf: tests.appendingPathComponent("metrickit-payloads/\(name).json"))
    }

    private func report(_ name: String) throws -> CrashReport {
        try XCTUnwrap(CrashDiagnostics.reports(payload: payload(name)).first)
    }

    /// The upload form of a stack: what the website whitelist would rebuild.
    private func uploaded(_ frames: [CallFrame]?) throws -> [[String: Any]] {
        try XCTUnwrap(
            TelemetryCatalog.value(.named("call_stack"), .frames(try XCTUnwrap(frames)))
                as? [[String: Any]])
    }

    // MARK: Parsing

    func testTheCrashedThreadIsTakenFromAmongOtherThreads() throws {
        let reports = CrashDiagnostics.reports(payload: try payload("crash-thread-in-middle"))
        XCTAssertEqual(reports.count, 1, "A hang diagnostic is not a crash")
        let report = try XCTUnwrap(reports.first)
        XCTAssertEqual(report.appVersion, "2026.11.5")
        XCTAssertEqual(report.exceptionType, .int(1))
        XCTAssertEqual(report.signal, .int(11))
        XCTAssertEqual(report.terminationReason, "Namespace SIGNAL, Code 0xb")
        XCTAssertEqual(
            report.callStack?.map(\.binaryName),
            [
                "OpenHoot", "OpenHoot", "libswiftCore.dylib", "libdispatch.dylib",
                "libsystem_pthread.dylib",
            ],
            "Only the attributed thread, from the crash site outwards")
        XCTAssertEqual(
            report.callStack?.map(\.offset), [1_052_672, 1_049_100, 3_933_184, 16384, 28672])
        XCTAssertEqual(
            try uploaded(report.callStack).first as? [String: AnyHashable],
            ["binary_name": "OpenHoot", "binary_uuid": Self.openhoot, "offset": 1_052_672])
        XCTAssertEqual(report.fingerprint.count, 64)
        XCTAssertEqual(
            Set(report.attributes.keys),
            ["exception_type", "signal", "termination_reason", "call_stack"])
    }

    func testOnlyTheSixtyFourFramesNearestTheCrashSiteAreKept() throws {
        let report = try report("deep-stack")
        let frames = try XCTUnwrap(report.callStack)
        XCTAssertEqual(frames.count, CrashDiagnostics.maxFrames)
        XCTAssertEqual(frames.map(\.offset), (0..<64).map { 1000 + $0 })
        XCTAssertEqual(try uploaded(frames).count, 64, "A stack within the limit is never dropped")
        XCTAssertEqual(report.exceptionType, .int(10))
        XCTAssertEqual(report.signal, .int(6))
        XCTAssertEqual(report.terminationReason, "Namespace SIGNAL, Code 6")
    }

    func testPathsAndFreeTextAreNeverKept() throws {
        let report = try report("paths-and-free-text")
        XCTAssertEqual(report.appVersion, "UNREGISTERED")
        XCTAssertEqual(report.exceptionType, .token("UNREGISTERED"))
        XCTAssertEqual(report.signal, .token("UNREGISTERED"))
        XCTAssertEqual(report.terminationReason, "UNREGISTERED", "Not the catalog form: never sent")
        let stack = try uploaded(report.callStack)
        XCTAssertEqual(
            stack.map { $0["binary_name"] as? String },
            [
                "UNREGISTERED", "UNREGISTERED", "UNREGISTERED", "libsystem_kernel.dylib",
                "libdispatch.dylib",
            ])
        XCTAssertEqual(
            stack.map { $0["binary_uuid"] as? String },
            [
                Self.openhoot, Self.openhoot, "UNREGISTERED", "7d6c5b4a-3f2e-4d1c-9b0a-8f7e6d5c4b3a",
                "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d",
            ])
        XCTAssertEqual(
            stack.map { "\($0["offset"]!)" },
            ["4096", "8192", "UNREGISTERED", "UNREGISTERED", "16384"])
    }

    func testMissingFieldsAreLeftOutOrUnregistered() throws {
        let reports = CrashDiagnostics.reports(payload: try payload("missing-fields"))
        XCTAssertEqual(reports.count, 3, "An entry that is not a diagnostic is skipped")
        XCTAssertEqual(reports[0].attributes, [:], "An empty diagnostic is still a crash")
        XCTAssertNil(reports[0].appVersion)
        XCTAssertEqual(
            reports[1].attributes, ["signal": .int(9)],
            "Without an attributed thread there is no call stack")
        XCTAssertEqual(reports[2].appVersion, "2026.11.4")
        XCTAssertNil(reports[2].terminationReason, "null is absent")
        XCTAssertEqual(
            reports[2].callStack,
            [
                CallFrame(binaryName: "OpenHoot", binaryUUID: nil, offset: nil),
                CallFrame(
                    binaryName: nil, binaryUUID: "9E8D7C6B-5A4F-4E3D-8C2B-1A0F9E8D7C6B", offset: 77),
                CallFrame(
                    binaryName: "libdyld.dylib", binaryUUID: "7D6C5B4A-3F2E-4D1C-9B0A-8F7E6D5C4B3A",
                    offset: 12),
            ], "Every root frame and its subframes, depth first")
        let stack = try uploaded(reports[2].callStack)
        XCTAssertEqual(stack[0]["binary_uuid"] as? String, "UNREGISTERED")
        XCTAssertEqual(stack[0]["offset"] as? String, "UNREGISTERED")
        XCTAssertEqual(stack[1]["binary_name"] as? String, "UNREGISTERED")
        XCTAssertEqual(CrashDiagnostics.reports(payload: Data("not json".utf8)), [])
        XCTAssertEqual(CrashDiagnostics.reports(payload: Data("{}".utf8)), [])
    }

    // MARK: Records

    func testRecordsFollowTheSharedCatalogAndCarryNoPrivateText() throws {
        let clock = self.clock
        let log = RuntimeLog(
            home: home, process: .app, appSessionID: session, runID: nil, mirror: false,
            now: { clock.now })
        let recorder = CrashRecorder(ledger: CrashLedger(home: home, now: { clock.now }), log: log)
        var recorded = 0
        for name in Self.fixtures {
            clock.advance(61)
            recorded += recorder.receive(payload: try payload(name))
            log.flush()
        }
        XCTAssertEqual(recorded, 6)

        let local = try jsonLines(in: home.appendingPathComponent("logs/app"))
        XCTAssertEqual(local.count, 6, "The local log keeps every crash")
        for record in local {
            XCTAssertEqual(record["event"] as? String, "app.crash_reported")
            XCTAssertEqual(record["level"] as? String, "error")
            XCTAssertEqual(record["process"] as? String, "app")
            XCTAssertEqual(
                record["app_session_id"] as? String, session, "The session that wrote it")
            let attributes = try XCTUnwrap(record["attrs"] as? [String: Any])
            XCTAssertNil(attributes["repeat_count"])
            try assertCatalogValues(attributes)
        }
        XCTAssertEqual(
            (local[0]["attrs"] as? [String: Any])?["termination_reason"] as? String,
            "Namespace SIGNAL, Code 0xb", "Kept locally although it is not a plain token")
        do {
            let records = local
            XCTAssertEqual(
                records.map { $0["app_version"] as? String },
                ["2026.11.5", "2026.11.5", "UNREGISTERED", nil, nil, "2026.11.4"],
                "The crashed build, never the reporting one (2026.11.6)")
            XCTAssertTrue(records[3]["app_version"] is NSNull, "Unknown is null, not a guess")
        }

        var written = ""
        let files = FileManager.default.enumerator(at: home, includingPropertiesForKeys: nil)!
        for case let file as URL in files where !file.hasDirectoryPath {
            written += (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        }
        XCTAssertTrue(written.contains("app.crash_reported"))
        for secret in Self.secrets {
            XCTAssertFalse(written.contains(secret), "Leaked \(secret)")
        }
    }

    // MARK: Repeated deliveries

    func testARedeliveredPayloadIsRecordedOnce() throws {
        let log = RecordingLog()
        let data = try payload("crash-thread-in-middle")
        let first = CrashRecorder(ledger: CrashLedger(home: home), log: log)
        XCTAssertEqual(first.receive(payload: data), 1)
        XCTAssertEqual(
            first.receive(payload: data), 0,
            "Delivered to the subscriber and again in pastDiagnosticPayloads")

        // The next launch reads the saved fingerprints.
        let relaunched = CrashRecorder(ledger: CrashLedger(home: home), log: log)
        XCTAssertEqual(relaunched.receive(payload: data), 0)
        // The same diagnostic in another payload, serialized in another key order.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let repackaged = try JSONSerialization.data(withJSONObject: [
            "timeStampBegin": "2026-11-15 08:00:00", "timeStampEnd": "2026-11-15 09:00:00",
            "crashDiagnostics": try XCTUnwrap(object["crashDiagnostics"]),
        ])
        XCTAssertEqual(relaunched.receive(payload: repackaged), 0)
        XCTAssertEqual(relaunched.receive(payload: try payload("deep-stack")), 1)
        XCTAssertEqual(log.named("app.crash_reported").count, 2)
        XCTAssertEqual(
            log.entries.first?.context.build, .reported(version: "2026.11.5"),
            "The record names the crashed build")

        let ledger = home.appendingPathComponent("telemetry/crash-reports.json")
        let permissions = { (path: String) in
            try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try permissions(ledger.path), 0o600)
        XCTAssertEqual(try permissions(ledger.deletingLastPathComponent().path), 0o700)
    }

    // MARK: Helpers

    private func jsonLines(in folder: URL) throws -> [[String: Any]] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try urls.flatMap { url in
            try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
                try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
            }
        }
    }

    private func pattern(_ type: String, _ key: String = "pattern") throws -> String {
        try XCTUnwrap(types[type]?[key] as? String)
    }

    private func matches(_ pattern: String, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: value, range: range)?
            .range == range
    }

    private func isCount(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            !CFNumberIsFloatType(number)
        else { return false }
        return number.intValue >= 0
    }

    /// Each attribute is a valid value of its catalog type or exactly `UNREGISTERED`.
    private func assertCatalogValues(_ attributes: [String: Any]) throws {
        let unregistered = "UNREGISTERED"
        XCTAssertTrue(
            Set(attributes.keys).isSubset(of: [
                "exception_type", "signal", "termination_reason", "call_stack", "repeat_count",
            ]))
        for key in ["exception_type", "signal", "repeat_count"] {
            guard let value = attributes[key] else { continue }
            XCTAssertTrue(isCount(value) || value as? String == unregistered, "\(key) \(value)")
        }
        if let reason = attributes["termination_reason"] as? String {
            let reasons = try pattern("termination_reason")
            XCTAssertTrue(reason == unregistered || matches(reasons, reason), reason)
        }
        guard let stack = attributes["call_stack"] else { return }
        let frames = try XCTUnwrap(stack as? [[String: Any]], "\(stack)")
        let limit = try XCTUnwrap(types["call_stack"]?["maxFrames"] as? Int)
        XCTAssertTrue((1...limit).contains(frames.count))
        let name = try pattern("call_stack", "binaryName")
        let uuid = try pattern("uuid")
        for frame in frames {
            XCTAssertEqual(Set(frame.keys), ["binary_name", "binary_uuid", "offset"])
            let binary = try XCTUnwrap(frame["binary_name"] as? String)
            XCTAssertTrue(matches(name, binary), binary)
            let id = try XCTUnwrap(frame["binary_uuid"] as? String)
            XCTAssertTrue(id == unregistered || (matches(uuid, id) && id == id.lowercased()), id)
            XCTAssertTrue(
                isCount(frame["offset"]) || frame["offset"] as? String == unregistered,
                "\(frame["offset"] ?? "nil")")
        }
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date = Date()) { current = date }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}
