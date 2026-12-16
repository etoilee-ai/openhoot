import Foundation
import os

/// Local structured runtime log: one JSONL file per UTC day under `<home>/logs/<process>/`,
/// mirrored to unified logging. Records are formatted on the caller and written on a private serial
/// queue, so file I/O never blocks capture or the UI. Failures are counted, never thrown.
///
/// Retention only removes files this logger names (`<YYYY-MM-DD>[-<n>].jsonl` directly under
/// `logs/app` or `logs/core`). On the first write and on each new UTC day it removes such files
/// older than `retentionDays`. When all `.jsonl` under `logs/` would exceed the limit, it removes
/// the oldest such files from earlier days; if only today's files remain, this process stops
/// writing until the next day. Other files in `logs/` and the rest of `OPENHOOT_HOME` are kept.
/// The App and core write under the same limit, so the shared total is measured before each write.
package final class RuntimeLog: RuntimeLogging, @unchecked Sendable {
    package static let defaultLimitBytes = 200 * 1024 * 1024
    package static let defaultFileLimitBytes = 20 * 1024 * 1024
    package static let retentionDays = 14
    package static let subsystem = "ai.adastralab.openhoot"

    package let directory: URL
    private let root: URL
    private let process: LogProcess
    private let appSessionID: String?
    private let runID: String?
    private let limitBytes: Int
    private let fileLimitBytes: Int
    private let mirror: Bool
    private let devConsole: DevConsole?
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "ai.adastralab.openhoot.runtime-log")

    // Confined to `queue`.
    private var retainedBytes: Int?
    private var retentionDay: String?
    private var removedFiles = 0
    private var currentDay = ""
    private var currentFile: URL?
    private var currentSize = 0
    private var written = 0
    private var failed = 0
    private var droppedAttributes = 0
    private var capacityReached = false
    private var loggers: [String: Logger] = [:]
    private let timestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let dayFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    package init(
        home: URL, process: LogProcess, appSessionID: String?, runID: String?,
        limitBytes: Int = RuntimeLog.defaultLimitBytes,
        fileLimitBytes: Int = RuntimeLog.defaultFileLimitBytes, mirror: Bool = true,
        devConsole: DevConsole? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        root = home.appendingPathComponent("logs")
        directory = root.appendingPathComponent(process.rawValue)
        self.process = process
        self.appSessionID = appSessionID.flatMap { LogValue.isToken($0) ? $0 : nil }
        self.runID = runID
        self.limitBytes = limitBytes
        self.fileLimitBytes = fileLimitBytes
        self.mirror = mirror
        self.devConsole = devConsole
        self.now = now
    }

    /// `OPENHOOT_LOG_MAX_BYTES` overrides the shared size limit for all files under `logs/`.
    package static func limitBytes(_ environment: [String: String]) -> Int {
        guard let value = environment["OPENHOOT_LOG_MAX_BYTES"].flatMap(Int.init), value > 0 else {
            return defaultLimitBytes
        }
        return value
    }

    package func record(
        _ event: LogEvent, level: LogLevel?, code: TelemetryCode?, context: LogContext,
        attributes: [String: LogValue]
    ) {
        let declared = attributes.filter { event.keys.contains($0.key) }
        let pending = Pending(
            event: event, level: level ?? event.level, code: code, context: context,
            attributes: declared, dropped: attributes.count - declared.count, at: now())
        queue.async { [self] in write(pending) }
    }

    private struct Pending: Sendable {
        let event: LogEvent
        let level: LogLevel
        let code: TelemetryCode?
        let context: LogContext
        let attributes: [String: LogValue]
        let dropped: Int
        let at: Date
    }

    private func write(_ record: Pending) {
        droppedAttributes += record.dropped
        var values: [String: Any] = [:]
        for (key, value) in record.attributes {
            values[key] = value.json(declared: record.event.attributes[key])
        }
        let origin = record.context.origin
        let ids: [String: Any] = [
            "app_session_id": origin.map { token($0.appSessionID) }
                ?? (appSessionID as Any? ?? NSNull()),
            "run_id": origin.map { token($0.runID) } ?? (runID as Any? ?? NSNull()),
            "capture_id": token(record.context.captureID),
            "task_id": token(record.context.taskID),
            "revision": record.context.revision as Any? ?? NSNull(),
        ]
        var object = ids
        object["v"] = 1
        let time = timestamp.string(from: record.at)
        devConsole?.record(
            timestamp: time, process: process, event: record.event, level: record.level, code: record.code,
            attributes: record.attributes)
        object["ts"] = time
        object["level"] = record.level.rawValue
        object["process"] = process.rawValue
        object["event"] = record.event.name
        object["error_code"] = token(record.code?.rawValue)
        object["attrs"] = values
        // Local lines carry no version except for a build other than this one (a crash MetricKit
        // delivered at a later launch), which the line would otherwise not name.
        if case .reported(let version) = record.context.build {
            object["app_version"] = TelemetryCatalog.text(.version, version)
        }
        do {
            var line = try JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            line.append(10)
            try append(line, at: record.at)
        } catch {
            failed += 1
            if failed == 1 {
                FileHandle.standardError.write(
                    Data("OpenHoot runtime log write failed; see /health runtimeLog.\n".utf8))
            }
        }
        if mirror {
            unified(record.event, level: record.level, code: record.code, values: values, ids: ids)
        }
    }

    /// Waits for queued records. Used at shutdown and by tests.
    package func flush() { queue.sync {} }

    package var status: [String: Any] {
        queue.sync {
            [
                "path": directory.path, "eventsWritten": written, "failedWrites": failed,
                "droppedAttributes": droppedAttributes, "capacityReached": capacityReached,
                "limitBytes": limitBytes, "retainedBytes": retainedBytes as Any? ?? NSNull(),
                "retentionDays": Self.retentionDays, "removedFiles": removedFiles,
            ]
        }
    }

    private func token(_ value: String?) -> Any {
        value.map { LogValue.token($0).json ?? NSNull() } ?? NSNull()
    }

    private func append(_ line: Data, at date: Date) throws {
        let day = dayFormat.string(from: date)
        let files = FileManager.default
        for folder in [root, directory] where !files.fileExists(atPath: folder.path) {
            try files.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        if retentionDay != day {
            // The first write and each new day expire old files; a new day may also free room.
            let cutoff = dayFormat.string(
                from: date.addingTimeInterval(-Double(Self.retentionDays - 1) * 86_400))
            for file in loggerFiles() where file.day < cutoff { remove(file) }
            retentionDay = day
            capacityReached = false
        }
        guard !capacityReached else { return }
        // The other process writes and removes under the same limit, so a cached total would drift.
        var retained = try measure()
        if retained + line.count > limitBytes {
            retained = makeRoom(for: line.count, today: day, retained: retained)
            retainedBytes = retained
            guard retained + line.count <= limitBytes else {
                capacityReached = true
                return
            }
        }
        let file = try target(day: day, adding: line.count)
        if !files.fileExists(atPath: file.path) {
            guard files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let offset = try handle.seekToEnd()
        do { try handle.write(contentsOf: line) } catch {
            // Keep earlier complete lines parseable after a short write.
            try? handle.truncate(atOffset: offset)
            throw error
        }
        currentSize += line.count
        retainedBytes = retained + line.count
        written += 1
    }

    private func target(day: String, adding count: Int) throws -> URL {
        if day != currentDay || currentFile == nil {
            currentDay = day
            var index = 0
            while FileManager.default.fileExists(atPath: file(day, index + 1).path) { index += 1 }
            currentFile = file(day, index)
            currentSize = (try? currentFile!.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        if currentSize > 0, currentSize + count > fileLimitBytes {
            var index = 1
            while FileManager.default.fileExists(atPath: file(day, index).path) { index += 1 }
            currentFile = file(day, index)
            currentSize = 0
        }
        return currentFile!
    }

    private func file(_ day: String, _ index: Int) -> URL {
        directory.appendingPathComponent(index == 0 ? "\(day).jsonl" : "\(day)-\(index).jsonl")
    }

    private struct LoggerFile {
        let url: URL
        let day: String
        let index: Int
        let size: Int
    }

    /// Logger-named files in every process folder, oldest first. Symbolic links are skipped.
    private func loggerFiles() -> [LoggerFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var result: [LoggerFile] = []
        for process in LogProcess.allCases {
            let folder = root.appendingPathComponent(process.rawValue)
            let link = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink
            guard link == false,
                let urls = try? FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: Array(keys))
            else { continue }
            for url in urls {
                guard let values = try? url.resourceValues(forKeys: keys),
                    values.isRegularFile == true, values.isSymbolicLink != true,
                    let name = loggerName(url.lastPathComponent)
                else { continue }
                result.append(
                    LoggerFile(
                        url: url, day: name.day, index: name.index, size: values.fileSize ?? 0))
            }
        }
        return result.sorted { ($0.day, $0.index) < ($1.day, $1.index) }
    }

    /// `<YYYY-MM-DD>.jsonl` or `<YYYY-MM-DD>-<n>.jsonl` (n >= 1): the only names `file` creates.
    private func loggerName(_ name: String) -> (day: String, index: Int)? {
        guard name.hasSuffix(".jsonl") else { return nil }
        let stem = name.dropLast(".jsonl".count)
        let day = String(stem.prefix(10))
        guard let date = dayFormat.date(from: day), dayFormat.string(from: date) == day else {
            return nil
        }
        let rest = stem.dropFirst(10)
        if rest.isEmpty { return (day, 0) }
        let digits = rest.dropFirst()
        guard rest.first == "-", let index = Int(digits), index > 0, String(index) == digits else {
            return nil
        }
        return (day, index)
    }

    /// Removes the oldest logger files from days before `today` until `count` more bytes fit and
    /// returns the retained size.
    private func makeRoom(for count: Int, today: String, retained measured: Int) -> Int {
        var retained = measured
        for file in loggerFiles() where file.day < today {
            guard retained + count > limitBytes else { break }
            if remove(file) { retained -= file.size }
        }
        return retained
    }

    @discardableResult
    private func remove(_ file: LoggerFile) -> Bool {
        guard (try? FileManager.default.removeItem(at: file.url)) != nil else { return false }
        removedFiles += 1
        return true
    }

    private func measure() throws -> Int {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var failure: Error?
        guard
            let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys,
                errorHandler: { _, error in
                    failure = error
                    return false
                })
        else { throw CocoaError(.fileReadUnknown) }
        var total = 0
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                files.skipDescendants()
                continue
            }
            if values.isRegularFile == true, file.pathExtension == "jsonl" {
                total += values.fileSize ?? 0
            }
        }
        if let failure { throw failure }
        return total
    }

    private func unified(
        _ event: LogEvent, level: LogLevel, code: TelemetryCode?, values: [String: Any],
        ids: [String: Any]
    ) {
        let logger =
            loggers[event.domain]
            ?? Logger(subsystem: Self.subsystem, category: event.domain)
        loggers[event.domain] = logger
        let details =
            (try? JSONSerialization.data(
                withJSONObject: values.merging(ids.filter { !($0.value is NSNull) }) { a, _ in a },
                options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let name = event.name
        let codeText = code?.rawValue ?? "-"
        switch level {
        case .debug:
            logger.debug("\(name, privacy: .public) \(codeText, privacy: .public) \(details, privacy: .private)")
        case .info:
            logger.info("\(name, privacy: .public) \(codeText, privacy: .public) \(details, privacy: .private)")
        case .warn:
            logger.warning("\(name, privacy: .public) \(codeText, privacy: .public) \(details, privacy: .private)")
        case .error:
            logger.error("\(name, privacy: .public) \(codeText, privacy: .public) \(details, privacy: .private)")
        }
    }
}
