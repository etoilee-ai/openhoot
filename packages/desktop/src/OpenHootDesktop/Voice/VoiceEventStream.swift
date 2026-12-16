import Foundation

struct VoiceCompletion: Sendable {
    let items: [VoiceItem]
    let callID: String
    let name: String
    let arguments: String
}

/// Text deltas are presentation only. A partial function, EOF or [DONE] never authorizes I/O.
struct VoiceEventStream {
    private(set) var text = ""
    private var bytes = 0
    private var finished = false

    mutating func read(_ line: String) throws -> VoiceCompletion? {
        guard !finished else { throw VoiceServiceError.stream }
        bytes += line.utf8.count
        guard bytes < 12 * 1024 * 1024 else { throw VoiceServiceError.stream }
        guard line.hasPrefix("data:") else { return nil }
        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
            let kind = event["type"] as? String
        else { throw VoiceServiceError.stream }
        switch kind {
        case "response.output_text.delta":
            if let part = event["delta"] as? String { text = String((text + part).suffix(500)) }
        case "response.failed", "response.incomplete", "error":
            let info = event["response"] as? [String: Any] ?? event
            let error = info["error"] as? [String: Any] ?? info
            if let code = error["code"] as? String,
                ["rate_limit_exceeded", "usage_limit_reached", "insufficient_quota"].contains(code)
            {
                throw VoiceServiceError.limit
            }
            throw VoiceServiceError.stream
        case "response.completed":
            finished = true
            guard let response = event["response"] as? [String: Any], response["status"] as? String == "completed",
                let output = response["output"] as? [[String: Any]], output.count <= 64
            else { throw VoiceServiceError.stream }
            var items: [VoiceItem] = []
            var call: (String, String, String)?
            for item in output {
                switch item["type"] as? String {
                case "reasoning":
                    guard item["encrypted_content"] is String else { continue }
                case "message":
                    guard item["role"] as? String == "assistant" else { throw VoiceServiceError.stream }
                case "function_call":
                    guard call == nil, let id = item["call_id"] as? String, (1...256).contains(id.utf8.count),
                        let name = item["name"] as? String, (1...64).contains(name.utf8.count),
                        let arguments = item["arguments"] as? String, arguments.utf8.count <= 256 * 1024,
                        item["status"] == nil || item["status"] as? String == "completed"
                    else { throw VoiceServiceError.stream }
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
protocol VoiceModel: AnyObject {
    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion
}

extension ChatGPTPlan: VoiceModel {
    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        let active = try await session()
        do {
            return try await Self.stream(request, session: active, progress: progress)
        } catch VoiceServiceError.expired {
            if !Task.isCancelled { expired(active.client) }
            throw VoiceServiceError.expired
        }
    }

    /// Reuse the ephemeral connection pool. Never replay a POST after an interrupted response.
    nonisolated static func stream(
        _ request: VoiceModelRequest, session: Session, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        var post = VoiceHTTP.request(URL(string: ChatGPTLogin.resource + "/responses")!, token: session.token)
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        post.httpBody = try request.body(model: session.model)
        try Task.checkCancellation()
        let (stream, raw) = try await VoiceHTTP.session.bytes(for: post)
        defer { stream.task.cancel() }
        guard let reply = raw as? HTTPURLResponse else { throw VoiceServiceError.network }
        guard reply.statusCode == 200 else { throw VoiceServiceError.status(reply.statusCode) }
        guard reply.mimeType == "text/event-stream" else { throw VoiceServiceError.stream }
        let task = stream.task
        return try await withTaskCancellationHandler {
            var events = VoiceEventStream()
            var next = ContinuousClock.now
            for try await line in stream.lines {
                try Task.checkCancellation()
                let previous = events.text
                if let result = try events.read(line) { return result }
                if events.text != previous && ContinuousClock.now >= next {
                    await progress(events.text)
                    next = .now + .milliseconds(75)
                }
            }
            throw VoiceServiceError.stream
        } onCancel: {
            task.cancel()
        }
    }
}
