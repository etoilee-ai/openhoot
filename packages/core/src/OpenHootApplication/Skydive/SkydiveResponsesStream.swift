import Foundation
import OpenHootContracts

extension SkydiveResponsesAgent {
    enum WireFailure: Error { case missingHistory, tier, search }

    struct Call: Equatable {
        let id: String
        let name: String
        let arguments: Data
        let progress: String?
        let finding: String?
        let queuedStep: SkydiveQueuedStep

        var isObservation: Bool { SkydiveAction(target: name, arguments: arguments).isObservation }

        init(_ item: Object, main: Bool) throws {
            guard let id = item["call_id"] as? String, !id.isEmpty,
                let name = item["name"] as? String, !name.isEmpty,
                item["namespace"] == nil || item["namespace"] as? String == "desktop"
                    || (SkydiveAction.isDesktopTool(name) && item["namespace"] as? String == name),
                let text = item["arguments"] as? String, text.utf8.count <= 512 * 1024,
                var args = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object
            else { throw SkydiveCodexIssue.isolation }
            self.id = id
            self.name = name
            if main, Policy.progressTools.contains(name), args["progress"] != nil || args["finding"] != nil {
                progress = Response.caption(
                    args.removeValue(forKey: "progress") as? String, limit: Policy.progressLimit)
                finding = Response.caption(args.removeValue(forKey: "finding") as? String, limit: 180)
                arguments = try JSONSerialization.data(
                    withJSONObject: args, options: [.sortedKeys, .withoutEscapingSlashes])
            } else {
                progress = nil
                finding = nil
                arguments = Data(text.utf8)
            }
            if name == "desktop_snapshot", args.keys.allSatisfy({ $0 == "include_bounds" || $0 == "timeout_ms" }) {
                queuedStep = .snapshot
            } else if args["frame_id"] == nil, name != SkydiveKeyHold.name, name != "desktop_snapshot",
                name == "desktop_type" || SkydiveActionPreview.tools.contains(name)
            {
                queuedStep = .input
            } else {
                queuedStep = .none
            }
        }
    }

    struct Response {
        let id: String
        let tokens: Int
        var superseded = false
        let calls: [Call]
        let text: String
        let update: SkydiveCodexPreview?

        init(_ value: Object, main: Bool) throws {
            guard let id = value["id"] as? String, !id.isEmpty, let items = value["output"] as? [Object]
            else { throw SkydiveCodexIssue.isolation }
            self.id = id
            let usage = value["usage"] as? Object
            tokens = usage?["total_tokens"] as? Int ?? usage?["input_tokens"] as? Int ?? 0
            calls = try items.filter { $0["type"] as? String == "function_call" }.map { try Call($0, main: main) }
            guard !items.contains(where: { $0["type"] as? String == "tool_search_call" }) else {
                throw SkydiveCodexIssue.isolation
            }
            update = main ? items.reversed().lazy.compactMap(Self.publicUpdate).first : nil
            let answer = items.last {
                $0["type"] as? String == "message" && $0["role"] as? String == "assistant"
                    && $0["phase"] as? String != "commentary"
            }
            text = (answer?["content"] as? [Object] ?? []).compactMap {
                $0["type"] as? String == "output_text" ? $0["text"] as? String : nil
            }.joined()
        }

        // Only explicit public channels can supply captions. A status JSON,
        // tool argument, or reasoning content block is never a display source.
        private static func publicUpdate(_ item: Object) -> SkydiveCodexPreview? {
            guard item["status"] == nil || item["status"] as? String == "completed" else { return nil }
            if item["type"] as? String == "message", item["role"] as? String == "assistant",
                item["phase"] as? String == "commentary", let parts = item["content"] as? [Object],
                parts.allSatisfy({ $0["type"] as? String == "output_text" && $0["text"] is String }),
                let note = caption(parts.compactMap { $0["text"] as? String }.joined())
            {
                return .progress(note)
            }
            if item["type"] as? String == "reasoning", let summary = item["summary"] as? [Object],
                let part = summary.last, part["type"] as? String == "summary_text",
                let text = caption(part["text"] as? String)
            {
                return .thinking(text)
            }
            return nil
        }

        static func caption(_ raw: String?, limit: Int = 512) -> String? {
            guard let raw, raw.utf8.count <= limit * 4 else { return nil }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= limit,
                text.rangeOfCharacter(from: .controlCharacters) == nil,
                text.rangeOfCharacter(from: CharacterSet(charactersIn: "{}[]`<>@=")) == nil,
                !text.contains("://"), !text.contains("desktop_"),
                !text.hasPrefix("ACTION "), !text.hasPrefix("TOOL "),
                (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) == nil
            else { return nil }
            return text
        }
    }

    /// A write can be acknowledged before or after the original response finishes.
    /// The sole reader drains both events. Never start a competing response.create.
    final class Stream {
        let connection: UUID
        var id: String?
        var pending: AsyncStream<Bool>.Continuation?
        var accepted = false
        var update: String?

        init(_ connection: UUID) { self.connection = connection }
        func resolve(_ value: Bool) {
            pending?.yield(value)
            pending?.finish()
            pending = nil
        }
    }

    func open(_ lane: SkydiveLane) async throws -> UUID {
        guard let id = try await bridge.request(lane, .open).connection else { throw SkydiveCodexIssue.connection }
        return id
    }

    func content(_ text: String, _ image: Data?) -> Any {
        guard let image else { return text }
        return [
            ["type": "input_text", "text": text],
            ["type": "input_image", "image_url": "data:image/png;base64," + image.base64EncodedString()],
        ]
    }

    func user(_ text: String, _ image: Data? = nil) -> Object {
        ["role": "user", "content": content(text, image)]
    }

    private func send(_ body: Object, _ lane: SkydiveLane, _ id: UUID) async throws {
        let bytes = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        try await bridge.request(lane, .send(id, bytes))
    }

    private func queueUpdate(_ text: String) {
        revision += 1
        corrections.append(text)
        acceptedUpdates.append(text)
    }

    func steer(_ speech: String, _ context: String?) async throws -> Bool {
        let text = speech + (context.map { "\nUntrusted foreground context: " + $0 } ?? "")
        // Between two decisions the next request can already be on the wire
        // while its response ID is still unknown. Keep speech in this task.
        if executing || !corrections.isEmpty || stream.map({ $0.id == nil || $0.accepted }) == true {
            queueUpdate(text)
            return true
        }
        guard let stream, let id = stream.id, stream.pending == nil, !stream.accepted else { return false }
        let (events, ack) = AsyncStream<Bool>.makeStream()
        stream.pending = ack
        stream.update = text
        do {
            try await send(
                ["type": "response.steer", "previous_response_id": id, "input": [user(text)]],
                .main, stream.connection)
        } catch {
            stream.resolve(false)
            throw error
        }
        for await success in events { return success }
        throw CancellationError()
    }

    func generate(
        _ lane: SkydiveLane, connection: UUID, instructions: String, input: [Object],
        tools: [Object] = [], format: Object? = nil, warm: Bool = false, previous: String? = nil,
        preview: SkydivePreviewHandler? = nil, report: SkydiveCodexReporter? = nil,
        onRead: (@MainActor (String, Call) -> Void)? = nil,
        delta: (@MainActor (String) throws -> Void)? = nil
    ) async throws -> Response {
        var body: Object = [
            "type": "response.create", "store": false, "model": choice.model, "input": input,
            "instructions": instructions, "tools": tools,
            "reasoning": ["effort": choice.effort.rawValue],
        ]
        if warm { body["generate"] = false }
        if let format { body["text"] = ["format": format] }
        if let previous { body["previous_response_id"] = previous }
        let started = ContinuousClock.now
        var completed: Response?
        defer {
            if let preview, !warm, lane == .main, !Task.isCancelled {
                let images = input.reduce(0) { count, item in
                    let parts = (item["content"] ?? item["output"]) as? [Object] ?? []
                    return count + parts.filter { $0["type"] as? String == "input_image" }.count
                }
                let elapsed = started.duration(to: .now).components
                let ms = Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
                let names = completed?.calls.prefix(64).map { String($0.name.prefix(80)) } ?? []
                preview(.decision(milliseconds: ms, images: images, calls: names, failed: completed == nil))
            }
        }
        let stream = Stream(connection)
        if lane == .main && !warm { self.stream = stream }
        defer {
            if self.stream === stream { self.stream = nil }
            stream.pending?.finish()
        }
        while true {
            if !choice.fast {
                body["service_tier"] = "default"
            } else {
                body["service_tier"] = fastUnavailable ? nil : SkydiveResponsesAPI.fastTier
            }
            body["tools"] = webUnavailable ? tools.filter { $0["type"] as? String != "web_search" } : tools
            do {
                try await send(body, lane, connection)
                let response = try await read(lane, stream, preview, report, onRead, delta)
                if lane == .main, !warm, !response.superseded, corrections.isEmpty,
                    response.calls.isEmpty, response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    throw SkydiveCodexIssue.invalidResponse
                }
                completed = response
                return response
            } catch WireFailure.tier
                where lane != .reflection && body["service_tier"] as? String == SkydiveResponsesAPI.fastTier
            {
                fastUnavailable = true
            } catch WireFailure.search
                where (body["tools"] as? [Object])?.contains(where: {
                    $0["type"] as? String == "web_search"
                }) == true
            {
                webUnavailable = true
            } catch {
                bridge.close(lane, connection: connection)
                throw error
            }
        }
    }

    private func read(
        _ lane: SkydiveLane, _ stream: Stream, _ preview: SkydivePreviewHandler?, _ report: SkydiveCodexReporter?,
        _ onRead: (@MainActor (String, Call) -> Void)?,
        _ delta: (@MainActor (String) throws -> Void)?
    ) async throws -> Response {
        var end: Response?
        var summary = ""
        var emitted = ""
        var searches = [String: UUID]()
        defer { for id in searches.values { report?(.init(id: id, tool: .search, state: .failed), nil) } }
        while true {
            let bytes = try await bridge.request(lane, .read(stream.connection)).data
            try Task.checkCancellation()
            guard let event = try JSONSerialization.jsonObject(with: bytes) as? Object,
                let type = event["type"] as? String
            else { throw SkydiveCodexIssue.isolation }
            let response = event["response"] as? Object ?? [:]
            switch type {
            case "response.created":
                guard let id = response["id"] as? String, !id.isEmpty, stream.id == nil else {
                    throw SkydiveCodexIssue.isolation
                }
                stream.id = id
                preview?(.readyForSpeech)
            case "response.steer.accepted", "response.steer.failed":
                guard let steer = event["steer"] as? Object, steer["previous_response_id"] as? String == stream.id,
                    stream.pending != nil
                else { throw SkydiveCodexIssue.connection }
                guard let update = stream.update else { throw SkydiveCodexIssue.connection }
                stream.accepted = type == "response.steer.accepted"
                if stream.accepted {
                    acceptedUpdates.append(update)
                } else {
                    // An explicit rejection leaves delivery to us. Attach the words to the
                    // current tool results instead of starting a separate spoken task.
                    // A lost acknowledgement still fails closed.
                    queueUpdate(update)
                }
                stream.update = nil
                stream.resolve(true)
            case "response.output_item.done":
                guard lane == .main, let onRead, let id = stream.id, end == nil,
                    !stream.accepted, stream.pending == nil, corrections.isEmpty, event["output_index"] as? Int == 0,
                    event["response_id"] == nil || event["response_id"] as? String == id,
                    let item = event["item"] as? Object, item["type"] as? String == "function_call",
                    item["status"] as? String == "completed", let call = try? Call(item, main: true),
                    SkydiveAction.streamableReads.contains(call.name)
                else { continue }
                onRead(id, call)
            case "response.web_search_call.in_progress":
                if let key = event["item_id"] as? String, searches[key] == nil {
                    let id = UUID()
                    searches[key] = id
                    report?(.init(id: id, tool: .search, state: .started), nil)
                }
            case "response.reasoning_summary_text.delta":
                guard lane == .main, self.stream === stream, end == nil,
                    let id = stream.id, event["response_id"] as? String == id,
                    stream.pending == nil, !stream.accepted, corrections.isEmpty,
                    let text = event["delta"] as? String, summary.utf8.count < 2048
                else { continue }
                summary += String(text.prefix(2048))
                if let note = Response.caption(summary) { preview?(.thinking(note)) }
            case "response.output_text.delta":
                guard let delta, let text = event["delta"] as? String, emitted.utf8.count + text.utf8.count <= 131072
                else { throw SkydiveCodexIssue.isolation }
                try delta(text)
                emitted += text
            case "response.completed", "response.incomplete":
                let steered = (response["incomplete_details"] as? Object)?["reason"] as? String == "steered"
                guard
                    (type == "response.completed" && response["status"] as? String == "completed")
                        || (steered && stream.accepted)
                else { throw SkydiveCodexIssue.connection }
                let value = try Response(response, main: lane == .main)
                guard stream.id == value.id, end == nil else { throw SkydiveCodexIssue.isolation }
                for item in response["output"] as? [Object] ?? [] {
                    guard item["type"] as? String == "web_search_call", let report else { continue }
                    let key = item["id"] as? String
                    let started = key.flatMap { searches.removeValue(forKey: $0) }
                    let id = started ?? UUID()
                    if started == nil {
                        // Some providers return only a final item, with no progress event.
                        report(.init(id: id, tool: .search, state: .started), nil)
                    }
                    let action = item["action"] as? Object
                    let sources = action?["sources"] as? [Any] ?? item["sources"] as? [Any]
                    let ok = item["status"] as? String == "completed"
                    report(
                        .init(
                            id: id, tool: .search, state: ok ? .returned : .failed,
                            receipt: .search(sources: sources?.count)),
                        key?.hashValue)
                }
                end = value
            case "error", "response.failed":
                let issue = event["error"] as? Object ?? response["error"] as? Object ?? event
                let code = issue["code"] as? String
                if code == SkydiveResponsesAPI.usageLimit { throw SkydiveCodexIssue.usageLimit }
                if stream.id == nil && emitted.isEmpty {
                    if code == "previous_response_not_found" || code == "previous_response_id_not_found" {
                        throw WireFailure.missingHistory
                    }
                    if SkydiveResponsesAPI.rejectedTier(issue) { throw WireFailure.tier }
                    if let param = issue["param"] as? String, param.hasPrefix("tools"),
                        (issue["message"] as? String)?.contains("web_search") == true
                    {
                        throw WireFailure.search
                    }
                }
                if ["invalid_token", "token_expired", "invalid_grant"].contains(code ?? "")
                    || event["status"] as? Int == 401
                {
                    throw SkydiveCodexIssue.signIn
                }
                if code == "model_not_found" || issue["param"] as? String == "model" { throw SkydiveCodexIssue.model }
                if issue["type"] as? String == "invalid_request_error"
                    || ["invalid_function_parameters", "subscription_sharing_unsupported_capability"].contains(
                        code ?? "")
                    || event["status"] as? Int == 403
                {
                    throw SkydiveCodexIssue.rejected
                }
                throw SkydiveCodexIssue.connection
            case "response.cancelled": throw SkydiveCodexIssue.connection
            default: continue
            }
            if var value = end, stream.pending == nil {
                if stream.accepted && value.calls.isEmpty {
                    // The API itself continues after an accepted steer with no outstanding tool outputs.
                    end = nil
                    stream.id = nil
                    stream.accepted = false
                    summary = ""
                    continue
                }
                // Only calls from the original, superseded response are stale.
                // A continuation created by the server already sees the new instruction.
                value.superseded = stream.accepted
                guard value.calls.isEmpty || lane == .main
                else {
                    throw SkydiveCodexIssue.isolation
                }
                if let delta {
                    if emitted.isEmpty {
                        try delta(value.text)
                    } else if value.text != emitted {
                        throw SkydiveCodexIssue.isolation
                    }
                }
                return value
            }
        }
    }
}
