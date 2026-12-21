import Foundation
import OpenHootContracts

/// Reuse an authenticated connection, never a conversation. Every visual
/// decision starts with exactly the current approved image and no tools.
@MainActor
package final class SkydiveResponsesSocket {
    @MainActor protocol Wire: SkydivePingWire {
        func send(_ text: String) async throws
        func receive() async throws -> Data
    }

    @MainActor private struct Connection {
        let owner: ChatGPTPlan.Session
        let wire: any Wire
        let heartbeat: Task<Void, Never>
        var lastUsed = ContinuousClock.now

        func close() {
            heartbeat.cancel()
            wire.close()
        }
    }

    private struct Decision {
        let id: UUID
        let task: Task<Void, Never>
        let timer: Task<Void, Never>
        let completion: CheckedContinuation<String, Error>
    }

    private let authenticate: (String) async throws -> ChatGPTPlan.Session
    private let current: (ChatGPTPlan.Session) -> Bool
    private let open: (URLRequest) -> any Wire
    private let timeout: Duration
    private let keepAlive: SkydiveSocketKeepAlive
    private var warming: Task<Void, Never>?
    private var connection: Connection?
    private var active: Decision?
    package private(set) var lastServiceTier: String?
    // The helper's fallback cooldown outlasts an idle connection. A new
    // transport for the same model must retain the service's rejection.
    private var rejectedTier: (client: String, model: String)?
    var fastUnavailable: Bool { rejectedTier != nil }

    package convenience init() {
        self.init(
            authenticate: { try await ChatGPTPlan.shared.session(model: $0) },
            current: { ChatGPTPlan.shared.isCurrent($0) },
            open: { SkydiveResponseLane.WebSocket($0, maximumPacket: Stream.maximumPacket) })
    }

    init(
        timeout: Duration = .seconds(35), keepAlive: SkydiveSocketKeepAlive = .init(),
        authenticate: @escaping (String) async throws -> ChatGPTPlan.Session,
        current: @escaping (ChatGPTPlan.Session) -> Bool, open: @escaping (URLRequest) -> any Wire
    ) {
        self.timeout = timeout
        self.keepAlive = keepAlive
        self.authenticate = authenticate
        self.current = current
        self.open = open
    }

    /// Start the WebSocket upgrade during speech. This sends no inference request.
    package func prepare(model: String) {
        guard active == nil, !model.isEmpty else { return }
        warming?.cancel()
        warming = Task { [weak self, authenticate] in
            guard !Task.isCancelled, let account = try? await authenticate(model), !Task.isCancelled, let self,
                active == nil, current(account), account.model.slug == model
            else { return }
            _ = connect(account)
        }
    }

    package func close() {
        lastServiceTier = nil
        rejectedTier = nil
        warming?.cancel()
        warming = nil
        connection?.close()
        connection = nil
        if let active { finish(active.id, .failure(CancellationError())) }
    }

    private func connect(_ account: ChatGPTPlan.Session) -> any Wire {
        if let connection, connection.wire.usable, current(connection.owner),
            connection.owner.client == account.client, connection.owner.token == account.token,
            connection.owner.model.slug == account.model.slug
        {
            return connection.wire
        }
        connection?.close()
        if rejectedTier?.client != account.client || rejectedTier?.model != account.model.slug {
            rejectedTier = nil
        }
        var request = VoiceHTTP.request(URL(string: "wss://api.openai.com/v1/responses")!, token: account.token)
        request.timeoutInterval = 5
        let wire = open(request)
        let heartbeat = keepAlive.monitor(
            wire, current: { [weak self] in self?.current(account) == true },
            idleSince: { [weak self] in
                guard let self, active == nil else { return nil }
                return connection?.lastUsed
            })
        connection = Connection(owner: account, wire: wire, heartbeat: heartbeat)
        return wire
    }

    package func decide(
        model: String, effort: String = "none", fast: Bool = true,
        instructions: String, goal: String, png: Data,
        isAuthorized: @escaping @MainActor @Sendable () -> Bool = { true },
        onDelta: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) async throws -> String {
        try Task.checkCancellation()
        guard active == nil else { throw VoiceServiceError.unavailable }
        lastServiceTier = nil
        guard isAuthorized() else { throw CancellationError() }
        guard !model.isEmpty, SkydiveReasoningEffort(rawValue: effort) != nil,
            (1...8192).contains(instructions.utf8.count),
            (1...SkydiveRequest.maximumControlBriefBytes).contains(goal.utf8.count),
            png.count <= SkydiveRequest.maximumWorkspaceBytes, png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        else { throw VoiceServiceError.format }
        warming?.cancel()
        warming = nil
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                let task = Task { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    do {
                        let account = try await authenticate(model)
                        guard !Task.isCancelled, active?.id == id, account.model.slug == model, current(account)
                        else { throw CancellationError() }
                        let wire = connect(account)
                        // An omitted tier follows project settings, which can themselves select Fast.
                        let tier = fast ? (fastUnavailable ? nil : SkydiveResponsesAPI.fastTier) : "default"
                        let payload = try Self.payload(
                            model: model, effort: effort, tier: tier,
                            instructions: instructions, goal: goal, png: png)
                        guard isAuthorized() else { throw CancellationError() }
                        try await wire.send(payload)
                        var stream = Stream()
                        var output = SkydiveResponseOutput()
                        while !Task.isCancelled && active?.id == id {
                            let packet = try await wire.receive()
                            guard !Task.isCancelled, active?.id == id, current(account), isAuthorized()
                            else { throw CancellationError() }
                            if let answer = try stream.read(output.receive(packet), emit: onDelta) {
                                lastServiceTier = stream.tier
                                finish(id, .success(answer))
                                return
                            }
                        }
                    } catch is UnsupportedTier {
                        // The service expressly rejected this setting before generation.
                        // Leave this decision to the caller. Only a later one can omit the tier.
                        guard active?.id == id else { return }
                        let retireFast = fast && !fastUnavailable
                        if retireFast, let owner = connection?.owner {
                            rejectedTier = (owner.client, owner.model.slug)
                        }
                        finish(id, .failure(VoiceServiceError.rejected), keepConnection: retireFast)
                    } catch VoiceServiceError.limit {
                        finish(id, .failure(SkydiveCodexIssue.usageLimit))
                    } catch is CancellationError {
                        finish(id, .failure(CancellationError()))
                    } catch {
                        // Never surface provider response bodies or retry a possibly submitted request.
                        finish(id, .failure(error as? VoiceServiceError ?? .network))
                    }
                }
                let timer = Task { [weak self, timeout] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.finish(id, .failure(VoiceServiceError.timeout))
                }
                active = Decision(id: id, task: task, timer: timer, completion: completion)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .failure(CancellationError())) }
        }
    }

    /// A late callback from a retired socket cannot finish or close its successor.
    private func finish(_ id: UUID, _ result: Result<String, Error>, keepConnection: Bool = false) {
        guard let request = active, request.id == id else { return }
        active = nil
        request.timer.cancel()
        if case .failure = result, !keepConnection {
            request.task.cancel()
            connection?.close()
            connection = nil
        } else {
            connection?.lastUsed = .now
        }
        request.completion.resume(with: result)
    }

    private static func payload(
        model: String, effort: String, tier: String?, instructions: String, goal: String, png: Data
    ) throws -> String {
        let content = [
            ["type": "input_text", "text": goal],
            ["type": "input_image", "image_url": "data:image/png;base64," + png.base64EncodedString()],
        ]
        var body: [String: Any] = [
            "type": "response.create", "model": model, "store": false, "tools": [],
            "reasoning": ["effort": effort], "instructions": instructions,
            "input": [["role": "user", "content": content] as [String: Any]],
        ]
        body["service_tier"] = tier
        let bytes = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
        return String(decoding: bytes, as: UTF8.self)
    }

    private struct UnsupportedTier: Error {}

    /// Only deltas from the current assistant message may enter the gesture decoder.
    /// A completed response must agree byte for byte with everything already emitted.
    struct Stream {
        static let maximumPacket = 1024 * 1024
        private static let maximumText = 128 * 1024
        private typealias Object = [String: Any]
        private var response: String?
        private var message: String?
        private var index: Int?
        private var text = Data()
        private var packets = 0
        private var bytes = 0
        private(set) var tier: String?

        mutating func read(_ packet: Data, emit: (String) -> Void) throws -> String? {
            packets += 1
            bytes += packet.count
            guard packet.count <= Self.maximumPacket, packets <= 16_384, bytes <= 8 * 1024 * 1024,
                let event = try JSONSerialization.jsonObject(with: packet) as? Object,
                let type = event["type"] as? String, !type.isEmpty
            else { throw VoiceServiceError.format }
            if let id = event["response_id"] as? String, let response, response != id {
                throw VoiceServiceError.format
            }
            if type == "error" || type == "response.failed",
                let issue = (event["error"] ?? (event["response"] as? Object)?["error"]) as? Object
            {
                if issue["code"] as? String == SkydiveResponsesAPI.usageLimit { throw VoiceServiceError.limit }
                if response == nil, message == nil, SkydiveResponsesAPI.rejectedTier(issue) { throw UnsupportedTier() }
            }
            guard event["error"] == nil else { throw VoiceServiceError.format }
            switch type {
            case "response.created":
                guard response == nil, let item = event["response"] as? Object,
                    let id = item["id"] as? String, !id.isEmpty
                else { throw VoiceServiceError.format }
                response = id
            case "response.output_item.added":
                guard response != nil, let item = event["item"] as? Object else { throw VoiceServiceError.format }
                if item["type"] as? String == "reasoning" { return nil }
                guard message == nil, Self.assistant(item), let id = item["id"] as? String, !id.isEmpty,
                    let position = event["output_index"] as? Int, position >= 0
                else { throw VoiceServiceError.format }
                message = id
                index = position
            case "response.output_text.delta":
                guard let message, event["item_id"] as? String == message, event["output_index"] as? Int == index,
                    event["content_index"] as? Int == 0, let part = event["delta"] as? String,
                    text.count + part.utf8.count <= Self.maximumText
                else { throw VoiceServiceError.format }
                text.append(contentsOf: part.utf8)
                if !part.isEmpty { emit(part) }
            case "response.completed":
                guard let response, let result = event["response"] as? Object, result["id"] as? String == response,
                    result["status"] as? String == "completed", let output = result["output"] as? [Object],
                    let index, output.indices.contains(index), output[index]["id"] as? String == message,
                    Self.assistant(output[index]),
                    output.enumerated().allSatisfy({
                        $0.offset == index || $0.element["type"] as? String == "reasoning"
                    }), let parts = output[index]["content"] as? [Object], parts.count == 1,
                    parts[0]["type"] as? String == "output_text", let final = parts[0]["text"] as? String,
                    (1...Self.maximumText).contains(final.utf8.count), text.isEmpty || final.utf8.elementsEqual(text)
                else { throw VoiceServiceError.format }
                if let value = result["service_tier"] as? String,
                    ["fast", "priority", "default", "auto", "flex", "scale", "ultrafast"].contains(value)
                {
                    tier = value
                }
                if text.isEmpty { emit(final) }
                return final
            case "error", "response.failed", "response.incomplete", "response.cancelled", "response.refusal.delta",
                "response.refusal.done":
                throw VoiceServiceError.stream
            default: break
            }
            return nil
        }

        private static func assistant(_ item: Object) -> Bool {
            let phase = item["phase"]
            return item["type"] as? String == "message" && item["role"] as? String == "assistant"
                && (phase == nil || phase is NSNull || phase as? String == "final_answer")
        }
    }
}
