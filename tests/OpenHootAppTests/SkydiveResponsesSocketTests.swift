import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveResponsesSocketTests {
    private typealias Socket = SkydiveResponsesSocket
    private typealias Object = [String: Any]
    private let png = Data([137, 80, 78, 71, 13, 10, 26, 10])

    // Synchronize with the actual fake transport event, even under a busy main actor.
    @MainActor private final class Signal<Value: Sendable> {
        private let channel = AsyncStream<Value>.makeStream()

        func send(_ value: Value) { channel.continuation.yield(value) }

        func wait() async throws -> Value {
            let deadline = Task {
                try await Task.sleep(for: .seconds(5))
                channel.continuation.finish()
            }
            defer { deadline.cancel() }
            var iterator = channel.stream.makeAsyncIterator()
            let value = await iterator.next()
            return try #require(value)
        }
    }

    @MainActor private final class Wire: Socket.Wire {
        var packets = [Data]()
        var sent = [String]()
        var closed = false
        var usable = true
        let reading = Signal<Void>()
        let pinging = Signal<Void>()
        let closing = Signal<Void>()
        var pingError: Error?
        var pending: CheckedContinuation<Data, Error>?
        func send(_ text: String) async throws { sent.append(text) }

        func ping(_ reply: @escaping @Sendable (Result<Void, Error>) -> Void) {
            pinging.send(())
            if let pingError { reply(.failure(pingError)) } else { reply(.success(())) }
        }

        func receive() async throws -> Data {
            if !packets.isEmpty { return packets.removeFirst() }
            return try await withCheckedThrowingContinuation {
                pending = $0
                reading.send(())
            }
        }

        func close() {
            closed = true
            usable = false
            closing.send(())
        }

        func resume(_ packet: Data) {
            pending?.resume(returning: packet)
            pending = nil
        }
    }

    @MainActor private final class Factory {
        var requests = [URLRequest]()
        var token = "sample"
        var wires = [Wire]()
        var duringAuthentication: () -> Void = {}
        private var warming: Signal<Wire>?

        func warm(_ socket: Socket) async throws -> Wire {
            let signal = Signal<Wire>()
            warming = signal
            defer { warming = nil }
            socket.prepare(model: "sample")
            return try await signal.wait()
        }

        func socket(_ timeout: Duration = .seconds(5), keepAlive: SkydiveSocketKeepAlive = .init()) -> Socket {
            Socket(
                timeout: timeout, keepAlive: keepAlive,
                authenticate: { model in
                    self.duringAuthentication()
                    return .init(
                        client: "local", token: self.token,
                        model: .init(
                            slug: model, displayName: model, visibility: "list", supportedReasoningLevels: nil,
                            inputModalities: ["image"]))
                }, current: { self.token == $0.token },
                open: { request in
                    self.requests.append(request)
                    let wire = Wire()
                    self.wires.append(wire)
                    self.warming?.send(wire)
                    return wire
                })
        }
    }

    @Test func visualWarmupPingsWithoutImagesAndReplacesFailedIdleSocketBeforeNextDecision() async throws {
        let factory = Factory()
        let socket = factory.socket(keepAlive: .init(interval: .milliseconds(5)))
        defer { socket.close() }
        let wire = try await factory.warm(socket)
        try await wire.pinging.wait()
        #expect(wire.sent.isEmpty && !wire.closed)
        wire.packets = try packets()
        _ = try await socket.decide(model: "sample", instructions: "i", goal: "first", png: png)
        wire.pingError = URLError(.networkConnectionLost)
        try await wire.closing.wait()
        #expect(factory.requests.count == 1 && wire.sent.count == 1)
        let replacement = try await factory.warm(socket)
        #expect(replacement.sent.isEmpty)
        replacement.packets = try packets()
        _ = try await socket.decide(model: "sample", instructions: "i", goal: "second", png: png)
        #expect(replacement.sent.count == 1 && replacement.sent[0].contains("second"))
    }

    private func packets(_ answer: String = "B", phase: String = "final_answer", tier: String? = nil) throws -> [Data] {
        let item = ["type": "message", "role": "assistant", "phase": phase, "id": "m"]
        var final: Object = item
        final["content"] = [["type": "output_text", "text": answer]]
        var response: Object = ["id": "r", "status": "completed", "output": [final]]
        response["service_tier"] = tier
        let events: [Object] = [
            ["type": "response.created", "response": ["id": "r"]],
            ["type": "response.output_item.added", "item": item, "output_index": 0],
            [
                "type": "response.output_text.delta", "item_id": "m", "output_index": 0,
                "content_index": 0, "delta": answer,
            ],
            ["type": "response.completed", "response": response],
        ]
        return try events.map { try JSONSerialization.data(withJSONObject: $0) }
    }

    @Test func visualDecisionAcceptsACompactCompletionWithoutReplayingDeltas() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        let wire = try await factory.warm(socket)
        wire.packets =
            Array(try packets().dropLast()) + [
                Data(
                    #"{"type":"response.output_item.done","output_index":0,"item":{"type":"message","role":"assistant","id":"m","content":[{"type":"output_text","text":"B"}]}}"#
                        .utf8),
                Data(#"{"type":"response.completed","response":{"id":"r","output":[],"status":"completed"}}"#.utf8),
            ]
        var deltas = [String]()
        let answer = try await socket.decide(
            model: "sample", instructions: "i", goal: "g", png: png,
            onDelta: {
                deltas.append($0)
            })
        #expect(answer == "B" && deltas == ["B"])
    }

    @Test func warmConnectionCarriesNoContentAndEachDecisionGetsOnlyTheCurrentFrame() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        let wire = try await factory.warm(socket)
        #expect(wire.sent.isEmpty)
        let request = try #require(factory.requests.first)
        #expect(request.url?.absoluteString == "wss://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample")
        #expect(request.httpBody == nil)
        var deltas = [String]()
        for (i, answer) in ["B", "P 20,90 80,80\n!"].enumerated() {
            wire.packets = try packets(answer)
            if i == 0 { wire.packets.remove(at: 2) }  // A completed message with no streamed deltas.
            let image = png + Data([UInt8(i)])
            let value = try await socket.decide(
                model: "sample", instructions: "instructions", goal: "goal \(i)", png: image,
                onDelta: { deltas.append($0) })
            #expect(value == answer)
            let body = try #require(try JSONSerialization.jsonObject(with: Data(wire.sent[i].utf8)) as? Object)
            #expect(body["type"] as? String == "response.create")
            #expect(body["store"] as? Bool == false)
            #expect(body["tools"] as? [String] == [])
            #expect(body["reasoning"] as? [String: String] == ["effort": "none"])
            #expect(body["service_tier"] as? String == "priority")
            #expect(socket.lastServiceTier == nil)
            #expect(body["previous_response_id"] == nil && body["stream"] == nil)
            let input = try #require(body["input"] as? [Object])
            #expect(input.count == 1)
            let parts = try #require(input.first?["content"] as? [[String: String]])
            #expect(parts.count == 2 && parts.first?["text"] == "goal \(i)")
            #expect(parts.last?["image_url"] == "data:image/png;base64," + image.base64EncodedString())
        }
        #expect(deltas == ["B", "P 20,90 80,80\n!"])
        #expect(factory.wires.count == 1)
    }

    @Test func usageLimitDoesNotRetryAnImageOrRetireFast() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        let wire = try await factory.warm(socket)
        wire.packets = [
            Data(#"{"type":"response.created","response":{"id":"r"}}"#.utf8),
            Data(#"{"type":"error","error":{"code":"subscription_sharing_usage_limit_exceeded"}}"#.utf8),
        ]
        await #expect(throws: SkydiveCodexIssue.usageLimit) {
            try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        }
        #expect(wire.sent.count == 1 && !socket.fastUnavailable)
    }

    @Test func revokedScopeBlocksTheImageAndLateDeltas() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        var authorized = true
        factory.duringAuthentication = { authorized = false }
        await #expect(throws: CancellationError.self) {
            try await socket.decide(
                model: "sample", instructions: "i", goal: "g", png: png, isAuthorized: { authorized })
        }
        #expect(factory.wires.allSatisfy { $0.sent.isEmpty })

        factory.duringAuthentication = {}
        authorized = true
        let wire = try await factory.warm(socket)
        let events = try packets()
        wire.packets = Array(events.prefix(2))
        let task = Task {
            try await socket.decide(
                model: "sample", instructions: "i", goal: "g", png: png, isAuthorized: { authorized },
                onDelta: { _ in Issue.record("Retired output reached the gesture decoder") })
        }
        try await wire.reading.wait()
        authorized = false
        wire.resume(events[2])
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(wire.closed)
    }

    @Test func tierAndEffortAreExplicitAndRejectedSettingsAreRetiredWithoutReplay() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        let wire = try await factory.warm(socket)
        wire.packets = try packets(tier: "default")
        _ = try await socket.decide(
            model: "sample", effort: "high", fast: false, instructions: "i", goal: "g", png: png)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(wire.sent[0].utf8)) as? Object)
        #expect(body["service_tier"] as? String == "default")
        #expect(body["reasoning"] as? [String: String] == ["effort": "high"])
        #expect(socket.lastServiceTier == "default")
        wire.packets = [Data(#"{"type":"error","error":{"param":"service_tier","code":"unsupported_value"}}"#.utf8)]
        await #expect(throws: VoiceServiceError.rejected) {
            try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        }
        #expect(socket.fastUnavailable && socket.lastServiceTier == nil && wire.sent.count == 2)
        wire.packets = try packets(tier: "default")
        _ = try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        #expect(!wire.sent[2].contains("service_tier") && socket.lastServiceTier == "default")
        wire.packets = try packets(tier: "default")
        _ = try await socket.decide(model: "sample", fast: false, instructions: "i", goal: "g", png: png)
        let disabled = try #require(try JSONSerialization.jsonObject(with: Data(wire.sent[3].utf8)) as? Object)
        #expect(disabled["service_tier"] as? String == "default")
        wire.usable = false
        let replacement = try await factory.warm(socket)
        replacement.packets = try packets(tier: "default")
        _ = try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        #expect(!replacement.sent[0].contains("service_tier"))
        socket.close()
        #expect(!socket.fastUnavailable)
    }

    @Test func deadPrewarmIsReplacedBeforeSendingAndReportedPriorityIsRetained() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        let stale = try await factory.warm(socket)
        stale.usable = false
        let replacement = try await factory.warm(socket)
        #expect(stale.closed && stale.sent.isEmpty)
        replacement.packets = try packets(tier: "priority")
        _ = try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        #expect(replacement.sent.count == 1 && socket.lastServiceTier == "priority")
    }

    @Test func cancellationAndTokenRotationDoNotDeliverOrReplayLateWork() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        let wire = try await factory.warm(socket)
        let first = Task { try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png) }
        try await wire.reading.wait()
        await #expect(throws: VoiceServiceError.unavailable) {
            try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(wire.closed && wire.sent.count == 1)
        let replacement = try await factory.warm(socket)
        wire.resume(try packets()[0])
        replacement.packets = try packets("A")
        let result = try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        #expect(result == "A" && replacement.sent.count == 1 && !replacement.closed)
        factory.token = "rotated"
        let rotated = try await factory.warm(socket)
        #expect(replacement.closed && rotated.sent.isEmpty)
    }

    @Test func mismatchedOutputAndUntrustedStreamsFailClosed() async throws {
        let factory = Factory()
        let socket = factory.socket()
        defer { socket.close() }
        var mismatch = try packets()
        mismatch[3] = try packets("X")[3]
        var stale = try packets()
        stale[2] = Data(
            #"{"type":"response.output_text.delta","item_id":"other","delta":"A","content_index":0,"output_index":0}"#
                .utf8)
        let bad = try [
            packets(phase: "commentary"), packets(String(repeating: "x", count: 128 * 1024 + 1)), stale,
            [Data(#"{"type":"error","error":{"message":"private"}}"#.utf8)], mismatch,
        ]
        for (index, packets) in bad.enumerated() {
            let wire = try await factory.warm(socket)
            wire.packets = packets
            var deltas = [String]()
            await #expect(throws: VoiceServiceError.format) {
                try await socket.decide(
                    model: "sample", instructions: "i", goal: "g", png: png,
                    onDelta: { deltas.append($0) })
            }
            #expect(wire.closed && wire.sent.count == 1)
            #expect(deltas == (index == bad.count - 1 ? ["B"] : []))
        }
    }

    @Test func timeoutRetiresTheSocketWithoutWaitingForAnUncooperativeReader() async throws {
        let factory = Factory()
        let socket = factory.socket(.milliseconds(30))
        defer { socket.close() }
        await #expect(throws: VoiceServiceError.timeout) {
            try await socket.decide(model: "sample", instructions: "i", goal: "g", png: png)
        }
        let wire = try #require(factory.wires.first)
        #expect(factory.wires.count == 1 && wire.closed && wire.sent.count == 1)
        wire.resume(Data())
    }
}
