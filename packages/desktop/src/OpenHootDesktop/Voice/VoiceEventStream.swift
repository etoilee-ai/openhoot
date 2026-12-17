import Foundation

struct VoiceCompletion: Sendable {
    let items: [VoiceItem]
    let callID: String
    let name: String
    let arguments: String
    var following: [VoiceCompletion] = []
}

extension VoiceServiceError {
    /// Service errors are mapped to local strings. Never include a provider's raw request,
    /// message, tool arguments or credentials in an island alert or persisted failure.
    static func response(_ object: [String: Any], fallback: Self) -> Self {
        let info = object["response"] as? [String: Any] ?? object
        let error = info["error"] as? [String: Any] ?? info
        switch error["code"] as? String {
        case "subscription_sharing_usage_limit_exceeded", "rate_limit_exceeded",
            "usage_limit_reached", "insufficient_quota":
            return .limit
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable",
            "server_error", "service_unavailable":
            return .unavailable
        case "subscription_sharing_user_not_eligible": return .ineligible
        case "subscription_sharing_unsupported_capability", "unsupported_parameter",
            "unsupported_value", "invalid_function_parameters":
            return .capability
        case "subscription_sharing_invalid_user", "subscription_sharing_route_not_supported": return .rejected
        case "context_length_exceeded": return .contextTooLong
        case "invalid_api_key", "invalid_token", "token_expired": return .expired
        default: return fallback
        }
    }
}

/// Text deltas are presentation only. A partial function, EOF or [DONE] never authorizes I/O.
struct VoiceEventStream {
    private let directive: VoiceDirective?

    init(directive: VoiceDirective? = nil) {
        self.directive = directive
    }

    private(set) var text = ""
    private(set) var responseID: String?
    private(set) var missingParent = false
    private(set) var rejectedFormat = false
    private(set) var malformedDirective = false
    private var bytes = 0
    private var finished = false

    private(set) var received = false

    /// A successful Responses request can arrive without the event-stream MIME label.
    /// Require valid Responses events from the fixed HTTPS origin, even for HTTP 200.
    mutating func read(_ line: String, socket: Bool = false) throws -> VoiceCompletion? {
        guard !finished else { throw VoiceServiceError.stream }
        bytes += line.utf8.count
        guard bytes < 12 * 1024 * 1024 else { throw VoiceServiceError.stream }
        let raw = line.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        if raw.isEmpty || raw.hasPrefix(":") || raw.hasPrefix("event:") || raw.hasPrefix("id:")
            || raw.hasPrefix("retry:")
        {
            return nil
        }
        let json = raw.hasPrefix("data:") ? raw.dropFirst(5).trimmingCharacters(in: .whitespaces) : raw
        guard !json.isEmpty else { return nil }
        if json == "[DONE]" { throw VoiceServiceError.stream }
        guard let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            VoiceDiagnostics.record("unreadable_frame", bytes: raw.utf8.count)
            throw received ? VoiceServiceError.stream : .format
        }
        if let error = event["error"] as? [String: Any] {
            missingParent =
                !received && event["type"] as? String == "error"
                && error["code"] as? String == "previous_response_not_found"
            if let param = error["param"] as? String, let code = error["code"] as? String {
                rejectedFormat =
                    !received && event["type"] as? String == "error"
                    && (param == "text" || param.hasPrefix("text.format"))
                    && ["invalid_json_schema", "unsupported_parameter", "unsupported_value", "invalid_request_error"]
                        .contains(code)
            }
            throw VoiceServiceError.response(event, fallback: .rejected)
        }
        guard let kind = event["type"] as? String, !kind.isEmpty else {
            VoiceDiagnostics.record("missing_type", count: event.count, bytes: raw.utf8.count)
            throw VoiceServiceError.format
        }
        if kind != "error", !kind.hasPrefix("response.") {
            // WebSocket peers can publish connection metadata between two inferences.
            // Metadata cannot supply text, reset the deadline or dispatch a tool.
            VoiceDiagnostics.event(kind)
            guard socket, event["error"] == nil, event["code"] == nil, !kind.hasSuffix(".error")
            else { throw VoiceServiceError.format }
            return nil
        }
        if !received || kind == "response.output_item.done" { VoiceDiagnostics.event(kind) }
        received = true
        switch kind {
        case "response.output_text.delta" where directive != nil, "response.output_text.done" where directive != nil:
            // A command is private protocol data, never text for the island.
            break
        case "response.output_text.delta":
            if let part = event["delta"] as? String { text = String((text + part).suffix(500)) }
        case "response.output_text.done":
            if let complete = event["text"] as? String { text = String(complete.suffix(500)) }
        case "response.incomplete":
            throw VoiceServiceError.truncated
        case "response.failed", "error":
            throw VoiceServiceError.response(event, fallback: .rejected)
        case "response.completed":
            finished = true
            guard let response = event["response"] as? [String: Any], response["status"] as? String == "completed",
                let output = response["output"] as? [[String: Any]], output.count <= 64
            else { throw VoiceServiceError.invalidCall }
            if let id = response["id"] as? String, (1...256).contains(id.utf8.count) { responseID = id }
            if let directive {
                do {
                    let (completion, progress) = try directive.read(output)
                    text = progress
                    return completion
                } catch {
                    malformedDirective = true
                    VoiceDiagnostics.record("invalid_directive", count: output.count)
                    throw error
                }
            }
            var items: [VoiceItem] = []
            var call: (String, String, String)?
            for item in output {
                switch item["type"] as? String {
                case "reasoning":
                    guard item["encrypted_content"] is String else { continue }
                case "message":
                    guard item["role"] as? String == "assistant" else { throw VoiceServiceError.invalidCall }
                    // Some streams supply only the final assistant message. Never display
                    // reasoning, function arguments or tool output as the assistant's words.
                    if let parts = item["content"] as? [[String: Any]] {
                        let line = parts.compactMap { part -> String? in
                            guard part["type"] as? String == "output_text" else { return nil }
                            return part["text"] as? String
                        }.joined()
                        if !line.isEmpty { text = String(line.suffix(500)) }
                    }
                case "function_call":
                    guard call == nil, let id = item["call_id"] as? String, (1...256).contains(id.utf8.count),
                        let name = item["name"] as? String, (1...64).contains(name.utf8.count),
                        let arguments = item["arguments"] as? String, arguments.utf8.count <= 256 * 1024,
                        item["status"] == nil || item["status"] as? String == "completed"
                    else { throw VoiceServiceError.invalidCall }
                    call = (id, name, arguments)
                default: throw VoiceServiceError.unsupported
                }
                items.append(.output(try JSONSerialization.data(withJSONObject: item)))
            }
            guard let call else { throw VoiceServiceError.noAction }
            return VoiceCompletion(items: items, callID: call.0, name: call.1, arguments: call.2)
        default: break
        }
        return nil
    }
}

@MainActor
protocol VoiceModel: AnyObject, Sendable {
    func prepareConnection()
    func closeVoice()
    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion
}

extension VoiceModel {
    func prepareConnection() {}
    func closeVoice() {}
}

extension ChatGPTPlan: VoiceModel {
    func closeVoice() {
        warming?.cancel()
        warming = nil
        voiceSockets.close()
    }

    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        let active = try await session(forVoice: true)
        do {
            guard request.flight?.retired != true else { throw CancellationError() }
            let transport = try await voiceSockets.readyForSend(request, session: active)
            if let result = try await transport.respond(request, session: active, progress: progress) {
                return result
            }
            // A failed WebSocket upgrade has sent no inference event. Never replay an ambiguous send.
            try Task.checkCancellation()
            guard request.flight?.retired != true else { throw CancellationError() }
            VoiceDiagnostics.record("http_fallback")
            var fallback = request
            fallback.lineTurn = nil
            fallback.structuredDirective = nil
            return try await Self.stream(fallback, session: active, progress: progress)
        } catch VoiceServiceError.expired {
            if !Task.isCancelled, request.flight?.retired != true { expired(active.client) }
            throw VoiceServiceError.expired
        }
    }

    /// Reuse the ephemeral connection pool. Never replay a POST after an interrupted response.
    nonisolated static func stream(
        _ request: VoiceModelRequest, session: Session, transport: URLSession = VoiceHTTP.session,
        progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        var post = VoiceHTTP.request(URL(string: ChatGPTLogin.resource + "/responses")!, token: session.token)
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        post.httpBody = try request.body(model: session.model)
        try Task.checkCancellation()
        let (stream, raw) = try await VoiceConnection.connect { delegate in
            try await transport.bytes(for: post, delegate: delegate)
        }
        defer { stream.task.cancel() }
        guard let reply = raw as? HTTPURLResponse else { throw VoiceServiceError.format }
        guard reply.statusCode == 200 else {
            var data = Data()
            do {
                for try await byte in stream {
                    if data.count >= 64 * 1024 { break }
                    data.append(byte)
                }
            } catch {
                try Task.checkCancellation()
                throw VoiceServiceError.status(reply.statusCode)
            }
            let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw VoiceServiceError.response(info ?? [:], fallback: .status(reply.statusCode))
        }
        let task = stream.task
        do {
            return try await withTaskCancellationHandler {
                var events = VoiceEventStream(directive: request.directive(for: session.model))
                var next = ContinuousClock.now
                var shown = ""
                for try await line in stream.lines {
                    try Task.checkCancellation()
                    let result = try events.read(line)
                    // Flush the last words before tool dispatch even if a short sentence
                    // finishes inside the throttle window.
                    if events.text != shown && (result != nil || ContinuousClock.now >= next) {
                        shown = events.text
                        await progress(shown)
                        next = .now + .milliseconds(75)
                    }
                    if let result { return result }
                }
                throw events.received ? VoiceServiceError.stream : .format
            } onCancel: {
                task.cancel()
            }
        } catch {
            try Task.checkCancellation()
            throw VoiceServiceError.failure(error, receiving: true)
        }
    }
}
