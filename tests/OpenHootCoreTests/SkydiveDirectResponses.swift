import Foundation
import OpenHootContracts

@testable import OpenHootExecution

/// Opt-in, tool-free visual decisions. Reuse the transport, never a conversation or a previous image.
@MainActor
final class SkydiveDirectResponses {
    @MainActor protocol Wire: AnyObject {
        func send(_ text: String) async throws
        func receive() async throws -> Data
        func close()
    }

    private let model: String
    private let open: (URLRequest) -> any Wire
    private var key: String?
    private var wire: (any Wire)?
    private var active: UUID?
    private(set) var usage: [String: Int] = [:]

    convenience init(apiKey: String, model: String) {
        self.init(apiKey: apiKey, model: model, open: Socket.init)
    }

    init(apiKey: String, model: String, open: @escaping (URLRequest) -> any Wire) {
        self.model = model
        self.open = open
        if !apiKey.isEmpty, apiKey.utf8.allSatisfy({ (33...126).contains($0) }) { key = apiKey }
    }

    /// The handshake contains no user content and starts no inference.
    func prepare() {
        guard let key, !model.isEmpty, wire == nil else { return }
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/responses")!)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        wire = open(request)
    }

    func close() {
        key = nil
        disconnect()
    }

    private func disconnect() {
        active = nil
        wire?.close()
        wire = nil
    }

    func stream(
        instructions: String, prompt: String, png: Data?,
        onDelta: @escaping @MainActor (String) throws -> Void
    ) async throws -> String {
        try Task.checkCancellation()
        guard key != nil else { throw SkydiveCodexIssue.signIn }
        guard !model.isEmpty else { throw SkydiveCodexIssue.model }
        guard active == nil else { throw SkydiveCodexIssue.isolation }
        usage = [:]
        var content = [["type": "input_text", "text": prompt]]
        if let png {
            content.append(["type": "input_image", "image_url": try SkydiveNativeTools.workspaceURL(png)])
        }
        let request: [String: Any] = [
            "type": "response.create", "model": model, "instructions": instructions, "store": false,
            "reasoning": ["effort": "low"], "service_tier": "default",
            "tools": [], "tool_choice": "none",
            "input": [["type": "message", "role": "user", "content": content] as [String: Any]],
        ]
        let payload = try JSONSerialization.data(withJSONObject: request, options: .withoutEscapingSlashes)
        prepare()
        guard let wire else { throw SkydiveCodexIssue.connection }
        let id = UUID()
        active = id
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(60))
            if self?.active == id { self?.disconnect() }
        }
        defer { timeout.cancel() }
        do {
            return try await withTaskCancellationHandler {
                var events = Events()
                try Task.checkCancellation()
                try await wire.send(String(decoding: payload, as: UTF8.self))
                while true {
                    try check(id)
                    let data = try await wire.receive()
                    try check(id)
                    if let result = try events.read(data, emit: onDelta) {
                        try check(id)
                        usage = events.usage
                        active = nil
                        return result
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    if self?.active == id { self?.disconnect() }
                }
            }
        } catch {
            // A previous read may wake after a replacement connection starts.
            // Never replay a submitted request or surface service error bodies.
            if active == id { disconnect() }
            if Task.isCancelled || key == nil || error is CancellationError { throw CancellationError() }
            throw error as? SkydiveCodexIssue ?? .connection
        }
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard active == id else { throw SkydiveCodexIssue.connection }
    }

    /// Bind deltas to a single final assistant message. Prose from other items
    /// (including commentary), reasoning and tool arguments cannot feed the executor.
    private struct Events {
        private typealias Object = [String: Any]
        private var response: String?
        private var message: String?
        private var index: Int?
        private var text = ""
        private(set) var usage: [String: Int] = [:]

        mutating func read(_ data: Data, emit: (String) throws -> Void) throws -> String? {
            guard let event = try JSONSerialization.jsonObject(with: data) as? Object,
                let type = event["type"] as? String
            else { throw SkydiveCodexIssue.isolation }
            switch type {
            case "response.created":
                guard response == nil, let object = event["response"] as? Object,
                    let id = object["id"] as? String, !id.isEmpty
                else { throw SkydiveCodexIssue.isolation }
                response = id
            case "response.output_item.added":
                guard response != nil, let item = event["item"] as? Object else { throw SkydiveCodexIssue.isolation }
                if item["type"] as? String == "reasoning" { return nil }
                guard message == nil, Self.isAnswer(item), let id = item["id"] as? String, !id.isEmpty,
                    let position = event["output_index"] as? Int
                else { throw SkydiveCodexIssue.isolation }
                message = id
                index = position
            case "response.output_text.delta":
                guard let message, event["item_id"] as? String == message, event["output_index"] as? Int == index,
                    event["content_index"] as? Int == 0, let delta = event["delta"] as? String,
                    text.utf8.count + delta.utf8.count <= 65_536
                else { throw SkydiveCodexIssue.isolation }
                text += delta
                if !delta.isEmpty { try emit(delta) }
            case "response.completed":
                guard let response, let object = event["response"] as? Object,
                    object["id"] as? String == response, object["status"] as? String == "completed",
                    let output = object["output"] as? [Object], let index, output.indices.contains(index),
                    output[index]["id"] as? String == message, Self.isAnswer(output[index]),
                    output.enumerated().allSatisfy({
                        $0.offset == index || $0.element["type"] as? String == "reasoning"
                    }),
                    let parts = output[index]["content"] as? [Object], parts.count == 1,
                    parts[0]["type"] as? String == "output_text", let final = parts[0]["text"] as? String,
                    !final.isEmpty, final.utf8.count <= 65_536, text.isEmpty || final.utf8.elementsEqual(text.utf8)
                else { throw SkydiveCodexIssue.isolation }
                if let counts = object["usage"] as? Object {
                    usage["inputTokens"] = counts["input_tokens"] as? Int
                    usage["cachedInputTokens"] = (counts["input_tokens_details"] as? Object)?["cached_tokens"] as? Int
                    usage["outputTokens"] = counts["output_tokens"] as? Int
                }
                return final
            case "response.failed", "response.incomplete", "error": throw SkydiveCodexIssue.connection
            case "response.refusal.delta", "response.refusal.done": throw SkydiveCodexIssue.isolation
            default: break
            }
            return nil
        }

        private static func isAnswer(_ item: Object) -> Bool {
            let phase = item["phase"]
            return item["type"] as? String == "message" && item["role"] as? String == "assistant"
                && (phase == nil || phase is NSNull || phase as? String == "final_answer")
        }
    }

    private final class Socket: Wire {
        private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        private let task: URLSessionWebSocketTask

        init(_ request: URLRequest) {
            task = Self.session.webSocketTask(with: request)
            task.resume()
        }

        func send(_ text: String) async throws { try await task.send(.string(text)) }

        func receive() async throws -> Data {
            switch try await task.receive() {
            case .string(let text): return Data(text.utf8)
            case .data(let data): return data
            @unknown default: throw SkydiveCodexIssue.connection
            }
        }

        func close() { task.cancel() }
        deinit { task.cancel() }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
