import Foundation
import OpenHootContracts
import OpenHootInterface

extension SkydiveInferenceTransport {
    package static func prepareOpenRouter() async throws {
        #if DEBUG
            try await SkydiveRouterAccount.shared.prepare()
        #else
            throw SkydiveCodexIssue.isolation
        #endif
    }
}

#if DEBUG
    /// The credential belongs to this development checkout. Nothing is exported
    /// to the helper, shell, preferences or application bundle.
    @MainActor final class SkydiveRouterAccount {
        static let shared = SkydiveRouterAccount()
        private var key: String?
        private var remaining = 0.0

        func prepare() async throws {
            guard let ceiling = AppPreferences.skydiveOpenRouterLimit else { throw SkydiveCodexIssue.isolation }
            if key != nil {
                guard remaining >= 1 else { throw VoiceServiceError.limit }
                return
            }
            let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            let env = try String(contentsOf: root.appending(path: ".env.local"), encoding: .utf8)
            let prefix = "OPENROUTER_API_KEY="
            guard let line = env.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(prefix) }) else {
                throw VoiceServiceError.signIn
            }
            let token = String(line.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            guard token.count > 16, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw VoiceServiceError.signIn
            }
            let request = VoiceHTTP.request(URL(string: "https://openrouter.ai/api/v1/key")!, token: token)
            let result = try await VoiceHTTP.fetch(request)
            guard let response = try JSONSerialization.jsonObject(with: result) as? [String: Any],
                let data = response["data"] as? [String: Any], let usage = data["usage"] as? Double, usage >= 0
            else { throw VoiceServiceError.format }
            try Task.checkCancellation()
            remaining = min(ceiling - usage, data["limit_remaining"] as? Double ?? ceiling)
            guard remaining >= 1 else { throw VoiceServiceError.limit }
            key = token
        }

        // Reserve before the first await. A lost or cancelled response retains
        // the full reservation, including across listening restarts.
        func request(_ body: Data) throws -> URLRequest {
            guard let key, remaining >= 1 else { throw VoiceServiceError.limit }
            guard body.count <= 12 * 1024 * 1024 else { throw VoiceServiceError.format }
            remaining -= 1
            var request = VoiceHTTP.request(URL(string: "https://openrouter.ai/api/v1/responses")!, token: key)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = body
            return request
        }

        func settle(_ cost: Double?) {
            if let cost, cost.isFinite, cost >= 0 { remaining += 1 - cost }
        }
    }

    /// OpenRouter Responses uses HTTP event streams. Continuations retain only
    /// text and tool receipts in this lane, never a previous workspace image.
    @MainActor final class SkydiveRouterLane: SkydiveInferenceLane {
        typealias Object = [String: Any]
        typealias Events = AsyncThrowingStream<Data, Error>
        private let lane: SkydiveLane
        private let account: SkydiveRouterAccount
        private var id: UUID?
        private var job: Task<Void, Never>?
        private var stream: Events?
        private var sink: Events.Continuation?
        private var previous: String?
        private var history = [Object]()

        init(_ lane: SkydiveLane, account: SkydiveRouterAccount) {
            self.lane = lane
            self.account = account
        }

        func prepare(model: String) async throws -> UUID {
            guard model == SkydiveCodexSelection.defaultModel else { throw SkydiveCodexIssue.model }
            if let id { return id }
            let connection = UUID()
            id = connection
            return connection
        }

        func close(connection: UUID?) {
            guard connection == nil || connection == id else { return }
            id = nil
            job?.cancel()
            job = nil
            sink?.finish(throwing: CancellationError())
            stream = nil
            sink = nil
            previous = nil
            history = []
        }

        func receive(connection: UUID) async throws -> Data {
            guard id == connection, let stream else { throw VoiceServiceError.stream }
            var iterator = stream.makeAsyncIterator()
            guard let packet = try await iterator.next(), id == connection else { throw VoiceServiceError.stream }
            return packet
        }

        func send(_ payload: Data, connection: UUID) async throws {
            guard id == connection, let raw = try JSONSerialization.jsonObject(with: payload) as? Object else {
                throw VoiceServiceError.stream
            }
            if raw["type"] as? String == "response.steer" {
                guard let prior = raw["previous_response_id"] as? String, let sink else {
                    throw VoiceServiceError.stream
                }
                // The helper queues the correction rather than assuming it was delivered.
                sink.yield(
                    try JSONSerialization.data(
                        withJSONObject: [
                            "type": "response.steer.failed", "steer": ["previous_response_id": prior],
                        ] as Object))
                return
            }
            guard job == nil, raw["type"] as? String == "response.create",
                var input = raw["input"] as? [Object]
            else { throw VoiceServiceError.stream }
            sink?.finish()
            let (packets, channel) = Events.makeStream()
            stream = packets
            sink = channel
            if raw["generate"] as? Bool == false && input.isEmpty {
                // An empty HTTP warmup cannot prepare remote state. Allocate a
                // local empty chain without spending credits on a synthetic turn.
                let name = UUID().uuidString
                previous = name
                history = []
                for state in ["created", "completed"] {
                    let result: Object = ["id": name, "status": state, "output": [Object]()]
                    channel.yield(
                        try JSONSerialization.data(
                            withJSONObject: ["type": "response." + state, "response": result] as Object))
                }
                return
            }
            if let prior = raw["previous_response_id"] as? String {
                guard prior == previous else { throw VoiceServiceError.stream }
                input = history + input
            }
            let body = try Self.payload(raw, input: input)
            let request = try account.request(body)
            job = Task { [weak self] in
                guard let self else { return }
                defer { if connection == id { job = nil } }
                do {
                    let (bytes, response) = try await VoiceHTTP.session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw VoiceServiceError.network }
                    guard http.statusCode == 200 else {
                        if [402, 429].contains(http.statusCode) { throw VoiceServiceError.limit }
                        throw VoiceServiceError.status(http.statusCode)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard id == connection else { throw CancellationError() }
                        guard line.hasPrefix("data:"), line != "data: [DONE]" else { continue }
                        let data = Data(line.dropFirst(5).utf8)
                        guard let event = try JSONSerialization.jsonObject(with: data) as? Object,
                            let type = event["type"] as? String
                        else { throw VoiceServiceError.format }
                        if type == "response.completed" {
                            guard let answer = event["response"] as? Object, let name = answer["id"] as? String,
                                let output = answer["output"] as? [Object]
                            else { throw VoiceServiceError.format }
                            account.settle((answer["usage"] as? Object)?["cost"] as? Double)
                            if lane == .main {
                                previous = name
                                history = Self.remember(input, output)
                            }
                            channel.yield(data)
                            return
                        }
                        if ["error", "response.failed", "response.incomplete", "response.cancelled"].contains(type) {
                            channel.yield(data)
                            return
                        }
                        if lane == .control
                            || [
                                "response.created", "response.output_item.done",
                                "response.reasoning_summary_text.delta",
                            ].contains(type)
                        {
                            channel.yield(data)
                        }
                    }
                    throw VoiceServiceError.stream
                } catch { channel.finish(throwing: error) }
            }
        }

        static func payload(_ raw: Object, input: [Object]) throws -> Data {
            let fast = raw["service_tier"] as? String == SkydiveResponsesAPI.fastTier
            let tools = (raw["tools"] as? [Object] ?? []).flatMap { item -> [Object] in
                switch item["type"] as? String {
                case "tool_search": return [item]
                case "namespace": return item["tools"] as? [Object] ?? []
                default: return []
                }
            }
            var body: Object = [
                "model": "openai/" + SkydiveCodexSelection.defaultModel, "stream": true, "store": false,
                "service_tier": fast ? "priority" : "default", "input": input, "tools": tools,
                "provider": [
                    "only": [fast ? "openai/fast" : "openai"], "allow_fallbacks": false,
                    "data_collection": "deny", "zdr": true, "max_price": ["prompt": "2", "completion": "10"],
                ] as Object,
            ]
            for field in ["instructions", "text", "reasoning"] { body[field] = raw[field] }
            return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        }

        static func remember(_ input: [Object], _ output: [Object]) -> [Object] {
            let items = output.filter {
                ["function_call", "message", "tool_search_call"].contains($0["type"] as? String ?? "")
            }
            return (input + items).map { item in
                var copy = item
                for key in ["content", "output"] {
                    if let parts = item[key] as? [Object] {
                        copy[key] = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    }
                }
                return copy
            }
        }
    }
#endif
