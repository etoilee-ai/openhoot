import Darwin
import Foundation
import OpenHootConnectorContracts

/// Local request journal. All events are serialized under one lock, including worker-actor streams.
/// Recording failures are observable but must not cancel paid work or discard its usage/result.
package enum RequestTrace {
    @TaskLocal package static var captureID: String?
    @TaskLocal package static var taskID: String?
    @TaskLocal package static var taskRevision: Int?
    package static let runID = UUID().uuidString.lowercased()
    private static let startedAt = Date().timeIntervalSince1970 * 1000
    private static let source = Source()
    private static let storage = Storage()

    private struct Source: Sendable {
        let executable: String
        let commit: String?
        let dirty: Bool?
        let traceByDefault: Bool

        init() {
            let url = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
            executable = url.resolvingSymlinksInPath().path
            let contents = url.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            let plist = contents.appendingPathComponent("Info.plist")
            let info = (try? Data(contentsOf: plist)).flatMap {
                try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
            }
            // A packaged helper must positively identify a development build.
            let bundled = contents.deletingLastPathComponent().pathExtension.lowercased() == "app"
            traceByDefault = !bundled || info?["OpenHootEnvironment"] as? String == "development"
            commit = info?["OpenHootSourceCommit"] as? String
            dirty = info?["OpenHootSourceDirty"] as? Bool
        }
    }

    // Every mutable field is accessed while holding lock. The process normally has one home;
    // separate homes keep isolated harnesses and their diagnostics independent.
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var counts: [String: Int] = [:]
        var failures: [String: Int] = [:]
        var initialized: Set<String> = []
        var reservedBytes: [String: Int] = [:]
        var capacityReached: Set<String> = []
        var measurementFailed: Set<String> = []
    }

    private enum JournalFailure: Error { case capacity }

    private static func limitBytes(_ environment: [String: String]) -> Int {
        guard let value = environment["OPENHOOT_TRACE_MAX_BYTES"].flatMap(Int.init), value > 0 else {
            return 512 * 1024 * 1024
        }
        return value
    }

    package static func enabled(_ environment: [String: String]) -> Bool {
        enabled(environment, defaultValue: source.traceByDefault)
    }

    static func enabled(_ environment: [String: String], defaultValue: Bool) -> Bool {
        guard let setting = environment["OPENHOOT_TRACE_REQUESTS"] else { return defaultValue }
        return setting == "1"
    }

    private static func directory(_ home: URL) -> URL {
        home.appendingPathComponent("runs/requests/\(runID)")
    }

    /// A cheap change token for local diagnostics; never reads or serializes the journal.
    package static func changeVersion(home: URL) -> String {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return "\(storage.counts[home.path] ?? 0).\(storage.failures[home.path] ?? 0)"
    }

    package static func status(home: URL, environment: [String: String]) -> [String: Any] {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        let failures = storage.failures[home.path] ?? 0
        let full = storage.capacityReached.contains(home.path)
        let measurementFailed = storage.measurementFailed.contains(home.path)
        var error: Any = NSNull()
        var errorCode: Any = NSNull()
        if full {
            errorCode = "trace.capacity_reached"
            error = "本轮请求记录不完整：已达到本地记录容量上限。旧记录已保留；调高 OPENHOOT_TRACE_MAX_BYTES 并重启可继续采集。"
        } else if measurementFailed {
            errorCode = "trace.capacity_unknown"
            error = "本轮请求记录不完整：无法统计旧记录容量，采集已停止。请检查记录目录的访问权限并重启。"
        } else if failures > 0 {
            errorCode = "trace.write_failed"
            error = "本轮请求记录不完整：本地写入失败，请检查磁盘和目录权限。"
        }
        return [
            "enabled": enabled(environment), "runID": runID, "startedAt": startedAt,
            "path": directory(home).appendingPathComponent("events.jsonl").path,
            "eventsWritten": storage.counts[home.path] ?? 0, "failedWrites": failures,
            "error": error, "errorCode": errorCode, "capacityReached": full, "limitBytes": limitBytes(environment),
            "measurementFailed": measurementFailed,
            "reservedBytes": storage.reservedBytes[home.path] as Any? ?? NSNull(),
            "executable": source.executable, "sourceCommit": source.commit as Any? ?? NSNull(),
            "sourceDirty": source.dirty as Any? ?? NSNull(),
        ]
    }

    @discardableResult
    package static func record(
        home: URL, environment: [String: String], name: String,
        payload: [String: Any], snapshot: Bool = false, redacting secrets: SecretRedactor? = nil
    ) -> String? {
        do {
            return try write(
                home: home, environment: environment, name: name, payload: payload,
                snapshot: snapshot, redacting: secrets)
        } catch {
            storage.lock.lock()
            storage.failures[home.path, default: 0] += 1
            storage.lock.unlock()
            // Do not echo a filesystem/provider error that might contain private content.
            FileHandle.standardError.write(
                Data("OpenHoot request journal write failed; see /health requestTracing.\n".utf8))
            return nil
        }
    }

    @discardableResult
    package static func write(
        home: URL, environment: [String: String], name: String,
        payload: [String: Any], snapshot: Bool = true, redacting secrets: SecretRedactor? = nil
    ) throws -> String? {
        guard enabled(environment) else { return nil }
        var contextual = payload
        if let captureID, contextual["captureID"] == nil { contextual["captureID"] = captureID }
        if let taskID, contextual["taskID"] == nil { contextual["taskID"] = taskID }
        if let taskRevision, contextual["revision"] == nil { contextual["revision"] = taskRevision }
        let safe =
            try RequestTraceRedactor(environment: environment, including: secrets)?.redact(contextual) ?? contextual
        storage.lock.lock()
        defer { storage.lock.unlock() }
        guard !storage.capacityReached.contains(home.path),
            !storage.measurementFailed.contains(home.path)
        else {
            return nil
        }
        let folder = directory(home)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let sequence = (storage.counts[home.path] ?? 0) + 1
        let eventID = UUID().uuidString.lowercased()
        var data = try JSONSerialization.data(
            withJSONObject: [
                "schemaVersion": 1, "eventID": eventID, "runID": runID,
                "sequence": sequence, "at": nowMS(), "event": name,
                "pid": ProcessInfo.processInfo.processIdentifier, "payload": safe,
            ], options: [.sortedKeys, .withoutEscapingSlashes])
        data.append(10)
        let pretty =
            snapshot
            ? try JSONSerialization.data(
                withJSONObject: safe,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            : Data()
        // Serialize all processes sharing this home. The counter avoids rescanning every historical
        // file for each streamed token. Reserve before writing; interrupted writes can overcount,
        // never undercount. A new process recounts actual files while holding this same lock.
        let usageURL = folder.deletingLastPathComponent().appendingPathComponent(".usage-v1")
        let descriptor = open(usageURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CoreFailure("Cannot open journal capacity record") }
        let usage = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? usage.close() }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw CoreFailure("Cannot lock journal capacity")
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        let recorded = try usage.read(upToCount: 64) ?? Data()
        let previous = Int(String(decoding: recorded, as: UTF8.self))
        let retained: Int
        if storage.initialized.contains(home.path), let previous, previous >= 0 {
            retained = previous
        } else {
            do {
                retained = try retainedBytes(folder.deletingLastPathComponent())
            } catch {
                // Unknown retained usage cannot safely admit new payloads. Stop this run instead
                // of rescanning the same unreadable history for every incoming stream event.
                storage.measurementFailed.insert(home.path)
                throw error
            }
            storage.initialized.insert(home.path)
        }
        storage.reservedBytes[home.path] = retained
        let required = data.count + pretty.count
        let limit = limitBytes(environment)
        guard retained <= limit, required <= limit - retained else {
            storage.capacityReached.insert(home.path)
            throw JournalFailure.capacity
        }
        let reserved = retained + required
        try usage.seek(toOffset: 0)
        try usage.write(contentsOf: Data(String(reserved).utf8))
        try usage.truncate(atOffset: UInt64(String(reserved).utf8.count))
        storage.reservedBytes[home.path] = reserved
        let journal = folder.appendingPathComponent("events.jsonl")
        if !FileManager.default.fileExists(atPath: journal.path) {
            guard
                FileManager.default.createFile(
                    atPath: journal.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CoreFailure("Cannot create request journal") }
        }
        let handle = try FileHandle(forWritingTo: journal)
        defer { try? handle.close() }
        let offset = try handle.seekToEnd()
        do { try handle.write(contentsOf: data) } catch {
            // Keep earlier complete lines parseable after a short write (e.g. disk full).
            try? handle.truncate(atOffset: offset)
            throw error
        }
        storage.counts[home.path] = sequence
        guard snapshot else { return journal.path }
        let file = folder.appendingPathComponent("\(name)-\(eventID).json")
        guard
            FileManager.default.createFile(
                atPath: file.path, contents: pretty, attributes: [.posixPermissions: 0o600])
        else { throw CoreFailure("Cannot write request snapshot") }
        return file.path
    }

    private static func retainedBytes(_ root: URL) throws -> Int {
        var enumerationError: Error?
        guard
            let files = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                errorHandler: { _, error in
                    enumerationError = error
                    return false
                }
            )
        else { throw CoreFailure("Cannot measure retained request journals") }
        var total = 0
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            if values.isSymbolicLink == true {
                files.skipDescendants()
                continue
            }
            if values.isRegularFile == true && ["json", "jsonl"].contains(file.pathExtension) {
                total += values.fileSize ?? 0
            }
        }
        if let enumerationError { throw enumerationError }
        return total
    }
}
