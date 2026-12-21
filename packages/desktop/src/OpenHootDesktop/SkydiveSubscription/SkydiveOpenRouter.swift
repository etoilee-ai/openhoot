import Foundation
import Observation
import OpenHootContracts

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
    /// A dev-only credential. Never send the key to the helper or save edits to disk.
    @MainActor @Observable
    package final class SkydiveRouterAccount {
        package static let shared: SkydiveRouterAccount = {
            let environment = ProcessInfo.processInfo.environment
            let available = Bundle.main.bundleIdentifier == "ai.adastralab.openhoot.dev"
            guard available, environment["OPENHOOT_DEV_CONSOLE"] != nil else {
                return SkydiveRouterAccount(available: available)
            }
            let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            let contents = try? String(contentsOf: root.appending(path: ".env.local"), encoding: .utf8)
            return SkydiveRouterAccount(contents: contents ?? "")
        }()

        package let available: Bool
        package var entry: String {
            didSet { if entry != oldValue { key = nil } }
        }
        var configured: Bool {
            available && !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        @ObservationIgnored private var key: String?
        let session: URLSession

        init(available: Bool = true, contents: String = "", session: URLSession = VoiceHTTP.session) {
            self.session = session
            self.available = available
            var token = ""
            for line in contents.split(whereSeparator: \.isNewline) {
                var name = line.trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("export ") { name.removeFirst(7) }
                guard let equal = name.firstIndex(of: "=") else { continue }
                let field = name[..<equal].trimmingCharacters(in: .whitespaces)
                guard field == "OPENROUTER_API_KEY" else { continue }
                token = name[name.index(after: equal)...].prefix { $0 != "#" }
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            }
            entry = available ? token : ""
        }

        // Authenticate once per key. Only OpenRouter decides whether a request
        // fits its spending limits, even when a stream is cancelled mid-response.
        func prepare() async throws {
            guard available else { throw SkydiveCodexIssue.isolation }
            if key != nil { return }
            let token = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard token.count > 16, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw SkydiveCodexIssue.routerKey
            }
            let request = VoiceHTTP.request(URL(string: "https://openrouter.ai/api/v1/key")!, token: token)
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard token == entry.trimmingCharacters(in: .whitespacesAndNewlines) else { throw CancellationError() }
            try Self.check(response)
            guard data.count <= 4 * 1024 * 1024,
                let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                result["data"] is [String: Any]
            else { throw VoiceServiceError.format }
            key = token
        }

        static func check(_ response: URLResponse) throws {
            guard let http = response as? HTTPURLResponse else { throw VoiceServiceError.network }
            if let issue = issue(status: http.statusCode) { throw issue }
            guard http.statusCode == 200 else { throw VoiceServiceError.status(http.statusCode) }
        }

        static func issue(status: Int) -> SkydiveCodexIssue? {
            switch status {
            case 401, 403: .routerKey
            case 402: .routerCredits
            case 429: .routerRateLimit
            default: nil
            }
        }

        func request(_ body: Data) throws -> URLRequest {
            guard body.count <= 12 * 1024 * 1024 else { throw VoiceServiceError.format }
            guard let key else { throw SkydiveCodexIssue.routerKey }
            var request = VoiceHTTP.request(URL(string: "https://openrouter.ai/api/v1/responses")!, token: key)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = body
            return request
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
            let request = try account.request(Self.payload(raw, input: input))
            job = Task { [weak self] in
                guard let self, connection == self.id, !Task.isCancelled else { return }
                defer { if connection == id { job = nil } }
                do {
                    let (bytes, response) = try await account.session.bytes(for: request)
                    try SkydiveRouterAccount.check(response)
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard id == connection else { throw CancellationError() }
                        guard line.hasPrefix("data:"), line != "data: [DONE]" else { continue }
                        let data = Data(line.dropFirst(5).utf8)
                        guard let event = try JSONSerialization.jsonObject(with: data) as? Object else {
                            throw VoiceServiceError.format
                        }
                        if let issue = Self.issue(event: event) { throw issue }
                        guard let type = event["type"] as? String else { throw VoiceServiceError.format }
                        if type == "response.completed" {
                            guard let answer = event["response"] as? Object, let name = answer["id"] as? String,
                                let output = answer["output"] as? [Object]
                            else { throw VoiceServiceError.format }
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
                        if lane == .control || type == "response.created"
                            || (lane == .main
                                && [
                                    "response.output_item.done", "response.reasoning_summary_text.delta",
                                    "response.web_search_call.in_progress",
                                ].contains(type))
                        {
                            channel.yield(data)
                        }
                    }
                    throw VoiceServiceError.stream
                } catch { channel.finish(throwing: error) }
            }
        }

        // Streaming providers can also report a failure after HTTP 200.
        // Only forward typed issues, never a provider's error body.
        static func issue(event: Object) -> SkydiveCodexIssue? {
            let response = event["response"] as? Object
            let error = event["error"] as? Object ?? response?["error"] as? Object
            guard let code = error?["code"] ?? (event["type"] as? String == "error" ? event["code"] : nil)
            else { return nil }
            switch code as? String {
            case "rate_limit_exceeded": return .routerRateLimit
            case "insufficient_quota", "insufficient_credits", SkydiveResponsesAPI.usageLimit: return .routerCredits
            case "invalid_api_key": return .routerKey
            default: return Int(String(describing: code)).flatMap(SkydiveRouterAccount.issue(status:))
            }
        }

        static func payload(_ raw: Object, input: [Object]) throws -> Data {
            let fast = raw["service_tier"] as? String == SkydiveResponsesAPI.fastTier
            let tools = (raw["tools"] as? [Object] ?? []).flatMap { item -> [Object] in
                switch item["type"] as? String {
                case "web_search": return [["type": "openrouter:web_search"]]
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
                ["function_call", "message"].contains($0["type"] as? String ?? "")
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
