import Darwin
import Foundation

/// Bounded, read-only access to the existing request journal. File I/O stays off the core actor.
/// Cursors are byte offsets, so polling never reparses the whole history.
package actor RequestJournal {
    package static let shared = RequestJournal()
    private let windowBytes = 2 * 1024 * 1024
    private let detailBytes = 8 * 1024 * 1024
    private enum Failure: Error { case invalid, missing, unreadable, oversized }
    private struct CostCall { var value: Double? }
    private struct CostScan {
        var inode: ino_t
        var bytes: Int = 0
        var modified: Double = 0
        var cursor: Int = 0
        var calls: [String: CostCall] = [:]
        var incomplete = false
        var lastAccess: UInt64 = 0
    }
    private var costScans: [String: CostScan] = [:]
    private var costAccess: UInt64 = 0

    package func response(home: URL, components: [String], query: [String: String]) -> (Int, Data) {
        do {
            let value: [String: Any]
            if components.isEmpty {
                guard query.keys.allSatisfy({ $0 == "offset" }),
                    let offset = Int(query["offset"] ?? "0"), offset >= 0
                else { throw Failure.invalid }
                value = try runs(home: home, offset: offset)
            } else {
                guard let id = components.first, UUID(uuidString: id) != nil else {
                    throw Failure.invalid
                }
                let file = try openJournal(home: home, run: id)
                defer { close(file) }
                if components.count == 2, components[1] == "cost", query.isEmpty {
                    value = try cost(file, key: home.path + "/" + id)
                } else if components.count == 2, components[1] == "events" {
                    guard query.keys.allSatisfy({ ["before", "after"].contains($0) }),
                        query.count <= 1
                    else {
                        throw Failure.invalid
                    }
                    value = try page(file, query: query)
                } else if components.count == 3, components[1] == "events",
                    query.isEmpty, let offset = Int(components[2]), offset >= 0
                {
                    value = try detail(file, offset: offset)
                } else {
                    throw Failure.invalid
                }
            }
            return (200, try jsonData(value))
        } catch {
            let status: Int
            let message: String
            switch error {
            case Failure.invalid: (status, message) = (400, "Invalid journal identifier or cursor")
            case Failure.missing:
                (status, message) = (
                    404, "Request journal is unavailable; existing data was preserved"
                )
            case Failure.oversized:
                (status, message) = (
                    413, "Event exceeds the 8 MiB inspection limit; original journal was preserved"
                )
            default:
                (status, message) = (
                    500, "Request journal could not be read; existing data was preserved"
                )
            }
            return (status, (try? jsonData(["error": message])) ?? Data())
        }
    }

    /// Open every child relative to a held directory; never follow a journal symlink.
    private func directory(home: URL) throws -> Int32 {
        var fd = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.missing }
        for part in ["runs", "requests"] {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            close(fd)
            guard next >= 0 else { throw errno == ENOENT ? Failure.missing : Failure.unreadable }
            fd = next
        }
        return fd
    }

    private func openJournal(home: URL, run: String) throws -> Int32 {
        let root = try directory(home: home)
        defer { close(root) }
        let folder = openat(root, run, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.missing }
        defer { close(folder) }
        let file = openat(folder, "events.jsonl", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw Failure.missing }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(file)
            throw Failure.unreadable
        }
        return file
    }

    private func size(_ file: Int32) throws -> Int {
        var info = stat()
        guard fstat(file, &info) == 0 else { throw Failure.unreadable }
        return Int(info.st_size)
    }

    private func read(_ file: Int32, offset: Int, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let length = data.withUnsafeMutableBytes {
            pread(file, $0.baseAddress, count, off_t(offset))
        }
        guard length >= 0 else { throw Failure.unreadable }
        data.count = length
        return data
    }

    private func runs(home: URL, offset: Int) throws -> [String: Any] {
        let root: Int32
        do { root = try directory(home: home) } catch Failure.missing {
            return ["runs": [], "truncated": false, "nextOffset": 0, "total": 0]
        }
        defer { close(root) }
        guard let listing = fdopendir(dup(root)) else { throw Failure.unreadable }
        defer { closedir(listing) }
        var entries: [(id: String, at: Double, bytes: Int)] = []
        while let item = readdir(listing) {
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            guard UUID(uuidString: name) != nil else { continue }
            let folder = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else { continue }
            var info = stat()
            let result = fstatat(folder, "events.jsonl", &info, AT_SYMLINK_NOFOLLOW)
            close(folder)
            guard result == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            entries.append((name, Double(info.st_mtimespec.tv_sec) * 1000, Int(info.st_size)))
        }
        entries.sort { $0.at == $1.at ? $0.id < $1.id : $0.at > $1.at }
        var rows: [[String: Any]] = []
        for entry in entries.dropFirst(min(offset, entries.count)).prefix(100) {
            var row: [String: Any] = ["id": entry.id, "updatedAt": entry.at, "bytes": entry.bytes]
            if let file = try? openJournal(home: home, run: entry.id) {
                defer { close(file) }
                let prefix = try read(file, offset: 0, count: min(entry.bytes, 65_536))
                if let end = prefix.firstIndex(of: 10),
                    let first = try? jsonObject(prefix.prefix(upTo: end))
                {
                    row["startedAt"] = first["at"]
                    if first["event"] as? String == "core-start",
                        let payload = first["payload"] as? [String: Any]
                    {
                        row["runtimeInfo"] = payload["runtimeInfo"]
                        row["sourceCommit"] = payload["sourceCommit"]
                    }
                }
            } else {
                row["unreadable"] = true
            }
            rows.append(row)
        }
        let next = min(offset, entries.count) + rows.count
        return [
            "runs": rows, "truncated": entries.count > next, "nextOffset": next,
            "total": entries.count,
        ]
    }

    /// Incremental accounting shares the bounded reader, without sending prompts to the sidebar.
    /// Request IDs deduplicate usage across events, including summaries in older journals.
    private func cost(_ file: Int32, key: String) throws -> [String: Any] {
        var info = stat()
        guard fstat(file, &info) == 0 else { throw Failure.unreadable }
        let length = Int(info.st_size)
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        var scan = costScans[key] ?? CostScan(inode: info.st_ino)
        if scan.inode != info.st_ino || length < scan.bytes
            || (length == scan.bytes && scan.modified != modified)
        {
            scan = CostScan(inode: info.st_ino)
        }
        let result = try page(file, query: ["after": String(scan.cursor)])
        for event in result["events"] as? [[String: Any]] ?? [] {
            let name = event["event"] as? String ?? ""
            guard
                ["cloud-model-", "intent-", "result-router-", "meeting-summary-", "result-page-"]
                    .contains(where: { name.hasPrefix($0) }),
                let payload = event["payload"] as? [String: Any]
            else { continue }
            let id = (payload["requestID"] as? String ?? payload["requestId"] as? String)?
                .lowercased()
            guard let id else {
                scan.incomplete = true
                continue
            }
            if scan.calls[id] == nil, scan.calls.count >= 100_000 {
                scan.incomplete = true
                continue
            }
            var call = scan.calls[id] ?? CostCall()
            if let value = payload["costUsd"] as? Double, value.isFinite, value >= 0 {
                call.value = value
            }
            scan.calls[id] = call
        }
        scan.cursor = result["nextCursor"] as? Int ?? scan.cursor
        scan.bytes = length
        scan.modified = modified
        scan.incomplete =
            scan.incomplete || (result["bounded"] as? Bool == true)
            || (result["malformedLines"] as? Int ?? 0) > 0
        // Cache only accounting values, never prompt/response bodies. Eviction changes speed, not truth.
        if costScans[key] == nil, costScans.count >= 64,
            let oldest = costScans.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key
        {
            costScans.removeValue(forKey: oldest)
        }
        costAccess &+= 1
        scan.lastAccess = costAccess
        costScans[key] = scan
        let values = scan.calls.values.compactMap(\.value)
        return [
            "knownCostUsd": values.isEmpty ? NSNull() : values.reduce(0, +) as Any,
            "calls": scan.calls.count, "pricedCalls": values.count,
            "complete": scan.cursor == length && !scan.incomplete,
            "hasMore": scan.cursor < length && result["partialTail"] as? Bool != true,
            "scannedBytes": scan.cursor, "fileBytes": length, "incomplete": scan.incomplete,
        ]
    }

    private func page(_ file: Int32, query: [String: String]) throws -> [String: Any] {
        let length = try size(file)
        for value in query.values {
            guard let n = Int(value), n >= 0, n <= length else { throw Failure.invalid }
        }
        let forward = query["after"] != nil
        let end =
            forward
            ? min(length, Int(query["after"]!)! + windowBytes)
            : (query["before"].flatMap(Int.init) ?? length)
        let start = forward ? Int(query["after"]!)! : max(0, end - windowBytes)
        let data = try read(file, offset: start, count: end - start)
        var index = 0
        var skippedBoundary = false
        if start > 0, try read(file, offset: start - 1, count: 1).first != 10 {
            index = data.firstIndex(of: 10).map { $0 + 1 } ?? data.count
            skippedBoundary = true
        }
        var rows: [[String: Any]] = []
        var malformed = 0
        var consumed = start + index
        var stoppedAtLimit = false
        while index < data.count, let newline = data[index...].firstIndex(of: 10) {
            let offset = start + index
            let line = data.subdata(in: index..<newline)
            index = newline + 1
            consumed = start + index
            if var row = try? jsonObject(line), row["event"] is String {
                row["offset"] = offset
                row["endOffset"] = consumed
                row["payload"] = metadata(
                    row["payload"] as? [String: Any] ?? [:], event: row["event"] as? String ?? "")
                rows.append(row)
            } else {
                malformed += 1
            }
            if forward, rows.count >= 200 {
                stoppedAtLimit = true
                break
            }
        }
        if !forward { rows = Array(rows.suffix(200)) }
        let previous = rows.first?["offset"] as? Int ?? start
        let overWindow = forward && rows.isEmpty && consumed == start && end < length
        if overWindow { consumed = end }
        // A partial trailing line belongs to a future read; do not advance past it.
        return [
            "events": rows, "previousCursor": previous, "nextCursor": consumed,
            "hasEarlier": previous > 0, "hasLater": consumed < length,
            "fileBytes": length, "malformedLines": malformed,
            "bounded": skippedBoundary || overWindow,
            "partialTail": !stoppedAtLimit && end == length && consumed < end,
        ]
    }

    private func metadata(_ payload: [String: Any], event: String = "") -> [String: Any] {
        let privateKeys: Set<String> = [
            "rawBody", "prompt", "developerInstructions", "text", "sentences", "tail",
            "runtimeInfo", "body", "toolInput", "toolOutput",
        ]
        var result = payload.filter { !privateKeys.contains($0.key) }
        for (key, value) in result {
            if let text = value as? String {
                result[key] = String(text.prefix(500))
            } else if ["stream", "detection"].contains(key), let nested = value as? [String: Any] {
                result[key] = metadata(nested)
            } else if key == "captureIDs", let ids = value as? [String] {
                result[key] = Array(ids.prefix(100))
            } else if event == "executor-connectors", ["connectorServers", "connectorIDs"].contains(key),
                let names = value as? [String]
            {
                result[key] = names.prefix(100).map { String($0.prefix(128)) }
            } else if !(value is NSNumber || value is NSNull) {
                result.removeValue(forKey: key)
            }
        }
        if let body = payload["body"] as? [String: Any] {
            for key in ["purpose", "operationId", "httpStatus", "model", "type", "method"] {
                if let value = body[key] as? String {
                    result[key] = String(value.prefix(200))
                } else if let value = body[key] as? NSNumber {
                    result[key] = value
                }
            }
        }
        if let task = payload["task"] as? [String: Any] {
            for key in ["id", "title", "status", "resultMode", "resultError"] {
                if let value = task[key] as? String { result[key] = String(value.prefix(500)) }
            }
            result["taskID"] = task["id"]
            result["revision"] = task["revision"]
            result["state"] = task["status"]
        }
        let body = payload["body"] as? [String: Any] ?? [:]
        let response = body["response"] as? [String: Any] ?? body
        if let model = response["model"] as? String { result["model"] = String(model.prefix(200)) }
        if let diagnostics = response["detection_diagnostics"] as? [String: Any] {
            for (source, target) in [
                "status": "providerStatus", "incomplete_reason": "incompleteReason",
                "reason": "reason",
            ] {
                if let text = diagnostics[source] as? String {
                    result[target] = String(text.prefix(128))
                }
            }
            if diagnostics["reason"] is String { result["state"] = "failed" }
        }
        if let usage = payload["usage"] as? [String: Any] ?? response["usage"] as? [String: Any] {
            for (field, keys) in [
                "costUsd": ["cost"], "inputTokens": ["input_tokens", "prompt_tokens"],
                "outputTokens": ["output_tokens", "completion_tokens"],
            ] {
                if let value = keys.compactMap({ usage[$0] as? NSNumber }).first {
                    result[field] = value
                }
            }
            let details =
                usage["input_tokens_details"] as? [String: Any]
                ?? usage["prompt_tokens_details"] as? [String: Any]
            if let cached = details?["cached_tokens"] as? NSNumber {
                result["cachedInputTokens"] = cached
            }
        }
        let content = Self.content(payload, event: event)
        for key in ["input", "output"] {
            if let text = content[key], !text.isEmpty {
                result[key + "Preview"] = String(text.prefix(1200))
                result[key + "Characters"] = text.count
                result[key + "Truncated"] = text.count > 1200
            }
        }
        if content["output"] != nil { result["outputMode"] = content["mode"] ?? "final" }
        if let decision = Self.decision(body) { result["decision"] = decision }
        return result
    }

    /// Preserve the model's proposal separately from execution/adoption status.
    private static func decision(_ body: [String: Any]) -> [String: Any]? {
        guard
            let message = (body["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        else { return nil }
        if let text = message["content"] as? String,
            let object = try? jsonObject(Data(text.utf8)),
            let updates = object["updates"] as? [[String: Any]], updates.count <= 8
        {
            return [
                "kind": "task_updates",
                "updates": updates.map { update in
                    var item: [String: Any] = [:]
                    for key in ["action", "id", "title", "kind", "key"] {
                        if let value = update[key] as? String {
                            item[key] = String(value.prefix(200))
                        }
                    }
                    return item
                },
            ]
        }
        guard let calls = message["tool_calls"] as? [[String: Any]], calls.count == 1,
            let function = calls.first?["function"] as? [String: Any],
            let name = function["name"] as? String,
            ["show_task_text", "show_task_summary", "generate_task_ui"].contains(name)
        else { return nil }
        return [
            "kind": "result_route", "tool": name,
            "mode": name == "generate_task_ui" ? "page" : "text",
        ]
    }

    /// Bounded previews are derived from recorded content, never from status or a fabricated result.
    private static func content(_ payload: [String: Any], event: String) -> [String: String] {
        if event == "connector-tool-call" || event == "executor-tool-call" {
            var result: [String: String] = [:]
            result["input"] = payload["toolInput"] as? String
            result["output"] = payload["toolOutput"] as? String
            return result
        }
        func text(_ value: Any?) -> String {
            if let string = value as? String { return string }
            if let values = value as? [Any] {
                return values.map { text($0) }.filter { !$0.isEmpty }.joined(separator: "\n")
            }
            guard let object = value as? [String: Any] else { return "" }
            if let arguments = (object["function"] as? [String: Any])?["arguments"] {
                return text(arguments)
            }
            for key in ["text", "content", "tool_calls", "output"] {
                let value = text(object[key])
                if !value.isEmpty { return value }
            }
            return ""
        }
        var body = payload["body"] as? [String: Any] ?? [:]
        if body.isEmpty, let raw = payload["rawBody"] as? String {
            let json =
                raw.hasPrefix("data:")
                ? String(raw.dropFirst(5)).trimmingCharacters(in: .whitespaces) : raw
            body = (try? jsonObject(Data(json.utf8))) ?? [:]
        }
        var result: [String: String] = [:]
        if event.hasSuffix("-request") || event == "executor-input" {
            result["input"] = text(payload["prompt"] ?? body["messages"] ?? body["input"])
        }
        let choice = (body["choices"] as? [[String: Any]])?.first
        if let message = choice?["message"] as? [String: Any] {
            result["output"] = [text(message["content"]), text(message["tool_calls"])]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        } else if let delta = choice?["delta"] {
            result["output"] = text(delta)
            result["mode"] = "delta"
        }
        if let diagnostics = body["detection_diagnostics"] as? [String: Any],
            diagnostics["reason"] is String, let data = try? jsonData(diagnostics)
        {
            result["output"] = String(decoding: data, as: UTF8.self)
            result["mode"] = "rejected"
        }
        let type = body["type"] as? String
        if type == "response.output_text.delta" {
            result["output"] = text(body["delta"])
            result["mode"] = "delta"
        } else if type == "response.output_text.done" {
            result["output"] = text(body["text"])
        } else if type == "response.completed" {
            result["output"] = text((body["response"] as? [String: Any])?["output"])
        }
        if ["meeting-summary-end", "intent-response"].contains(event) { result["output"] = text(payload["text"]) }
        if event == "task-state", let task = payload["task"] as? [String: Any] {
            result["output"] = [text(task["summary"]), text(task["detail"])].filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
        if event == "capture-transcript" || event == "capture-stopped" {
            result["output"] = text(payload["sentences"])
        }
        if (result["output"] ?? "").isEmpty, let error = body["error"] as? [String: Any],
            let detail = try? jsonText(error)
        {
            result["output"] = detail
            result["mode"] = "error"
        }
        return result
    }

    private func detail(_ file: Int32, offset: Int) throws -> [String: Any] {
        let length = try size(file)
        guard offset < length else { throw Failure.invalid }
        let boundary = offset == 0 ? true : try read(file, offset: offset - 1, count: 1).first == 10
        guard boundary else {
            throw Failure.invalid
        }
        let data = try read(file, offset: offset, count: min(detailBytes + 1, length - offset))
        guard let end = data.firstIndex(of: 10) else {
            throw data.count > detailBytes ? Failure.oversized : Failure.unreadable
        }
        guard end <= detailBytes else { throw Failure.oversized }
        return try jsonObject(data.prefix(upTo: end))
    }
}
