import CryptoKit
import Foundation

/// One crash MetricKit reported for this App (`MXCrashDiagnostic`), reduced to the attributes of
/// `app.crash_reported` (docs/design/desktop/logging.md#crashes-and-unclean-exits). Nothing else of the
/// diagnostic is read: no Objective-C exception message, memory region description, symbol,
/// address or other free text. There is no symbolication on this device.
package struct CrashReport: Sendable, Equatable {
    /// SHA-256 of the diagnostic's JSON with sorted keys. The same crash delivered again has the
    /// same fingerprint; two crashes differ at least in their frame addresses (ASLR) and pid.
    package var fingerprint: String
    /// The crashed build (`diagnosticMetaData.appVersion`), in the catalog's `version` form or
    /// `UNREGISTERED`; nil when the diagnostic names none.
    package var appVersion: String?
    package var exceptionType: LogValue?
    package var signal: LogValue?
    /// In the catalog's `termination_reason` form or `UNREGISTERED`; the original text is not kept.
    package var terminationReason: String?
    /// The crashed thread's frames from the crash site outwards, at most 64; nil when no thread
    /// is attributed to the crash.
    package var callStack: [CallFrame]?

    package var attributes: [String: LogValue] {
        var attributes: [String: LogValue] = [:]
        attributes["exception_type"] = exceptionType
        attributes["signal"] = signal
        attributes["termination_reason"] = terminationReason.map(LogValue.token)
        attributes["call_stack"] = callStack.map(LogValue.frames)
        return attributes
    }
}

/// Reads `MXDiagnosticPayload.jsonRepresentation()`. Pure: no MetricKit, so the App's subscriber
/// stays a thin adapter and payload samples under `tests/` cover every rule.
package enum CrashDiagnostics {
    /// The catalog's `call_stack.maxFrames`; frames beyond it are dropped from the outer end.
    package static let maxFrames = 64

    /// One report per crash diagnostic of the payload; other diagnostics are ignored and a payload
    /// that is not JSON yields none.
    package static func reports(payload: Data) -> [CrashReport] {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
            let crashes = object["crashDiagnostics"] as? [Any]
        else { return [] }
        return crashes.compactMap { ($0 as? [String: Any]).flatMap(report) }
    }

    static func report(_ diagnostic: [String: Any]) -> CrashReport? {
        guard
            let canonical = try? JSONSerialization.data(
                withJSONObject: diagnostic, options: [.sortedKeys])
        else { return nil }
        let fingerprint = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }
            .joined()
        let meta = diagnostic["diagnosticMetaData"] as? [String: Any] ?? [:]
        return CrashReport(
            fingerprint: fingerprint,
            appVersion: checked(.version, meta["appVersion"]),
            exceptionType: integer(meta["exceptionType"]),
            signal: integer(meta["signal"]),
            terminationReason: checked(.named("termination_reason"), meta["terminationReason"]),
            callStack: crashedThread(diagnostic["callStackTree"]))
    }

    /// The frames of the thread MetricKit attributes the crash to, depth first from its root frame
    /// (the crash site) through `subFrames`. Only the binary name, UUID and text-segment offset of
    /// each frame are kept.
    private static func crashedThread(_ tree: Any?) -> [CallFrame]? {
        guard let stacks = (tree as? [String: Any])?["callStacks"] as? [Any],
            let crashed = stacks.lazy.compactMap({ $0 as? [String: Any] }).first(where: {
                $0["threadAttributed"] as? Bool == true
            })
        else { return nil }
        var frames: [CallFrame] = []
        var pending: [Any] = (crashed["callStackRootFrames"] as? [Any] ?? []).reversed()
        while frames.count < maxFrames, let next = pending.popLast() {
            guard let frame = next as? [String: Any] else { continue }
            let offset: Int?
            if case .int(let value) = integer(frame["offsetIntoBinaryTextSegment"]) {
                offset = value
            } else {
                offset = nil
            }
            frames.append(
                CallFrame(
                    binaryName: frame["binaryName"] as? String,
                    binaryUUID: frame["binaryUUID"] as? String, offset: offset))
            pending.append(contentsOf: (frame["subFrames"] as? [Any] ?? []).reversed())
        }
        return frames.isEmpty ? nil : frames
    }

    /// An integer field: nil when absent, `UNREGISTERED` when it is not an integer.
    private static func integer(_ value: Any?) -> LogValue? {
        guard let value, !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            !CFNumberIsFloatType(number)
        else { return .token(LogValue.unregistered) }
        return .int(number.intValue)
    }

    /// A string field in its catalog form: nil when absent, `UNREGISTERED` when it fails the type.
    private static func checked(_ type: TelemetryType, _ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        return TelemetryCatalog.text(type, value as? String ?? "") as? String
            ?? LogValue.unregistered
    }
}

/// Crashes already recorded, by fingerprint (`<home>/telemetry/crash-reports.json`). MetricKit may
/// hand the App the same payload more than once, to the subscriber and again in
/// `pastDiagnosticPayloads`; only the first is recorded. A fingerprint is saved before its record
/// is written, so a process that exits in between loses that record rather than repeating it.
/// Fingerprints older than 30 days, or beyond the newest 512, are forgotten.
package final class CrashLedger: @unchecked Sendable {
    package static let retention: TimeInterval = 30 * 86_400
    package static let capacity = 512

    package let file: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// Claimed by this process, so a ledger that cannot be written still records each crash once
    /// per launch.
    private var claimed: Set<String> = []

    private struct Contents: Codable {
        var v = 1
        /// Fingerprint to the time it was first recorded, in milliseconds since 1970.
        var seen: [String: Double]
    }

    package init(home: URL, now: @escaping @Sendable () -> Date = Date.init) {
        file = home.appendingPathComponent("telemetry/crash-reports.json")
        self.now = now
    }

    /// True the first time `fingerprint` is seen in this ledger.
    package func claim(_ fingerprint: String) -> Bool {
        lock.withLock {
            guard !claimed.contains(fingerprint) else { return false }
            claimed.insert(fingerprint)
            var seen = load()
            guard seen[fingerprint] == nil else { return false }
            let at = now().timeIntervalSince1970 * 1000
            seen[fingerprint] = at
            let cutoff = at - Self.retention * 1000
            let kept = seen.filter { $0.value >= cutoff }
                .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(Self.capacity)
            save(Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) }))
            return true
        }
    }

    private func load() -> [String: Double] {
        guard let data = try? Data(contentsOf: file),
            let contents = try? JSONDecoder().decode(Contents.self, from: data)
        else { return [:] }
        return contents.seen
    }

    private func save(_ seen: [String: Double]) {
        let files = FileManager.default
        try? files.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Contents(seen: seen)) else { return }
        try? data.write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Records the crashed build's version and diagnostic attributes in the local runtime log.
/// The number of newly recorded crashes is all the caller needs for anonymous crash counts.
package struct CrashRecorder: Sendable {
    private let ledger: CrashLedger
    private let log: any RuntimeLogging

    package init(ledger: CrashLedger, log: any RuntimeLogging) {
        self.ledger = ledger
        self.log = log
    }

    /// Records the crashes of `MXDiagnosticPayload.jsonRepresentation()` not recorded before and
    /// returns how many it recorded.
    @discardableResult
    package func receive(payload: Data, onCrash: (CrashReport) -> Void = { _ in }) -> Int {
        var recorded = 0
        for report in CrashDiagnostics.reports(payload: payload)
        where ledger.claim(report.fingerprint) {
            log.record(
                .appCrashReported,
                context: LogContext(build: .reported(version: report.appVersion)),
                report.attributes)
            onCrash(report)
            recorded += 1
        }
        return recorded
    }
}
