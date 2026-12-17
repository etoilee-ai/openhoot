import Foundation
import Network
import OpenHootConnectorContracts
import XCTest

@testable import OpenHootDesktop

/// Only the endpoint is replaced. URLSession performs the real upgrade, ping,
/// frame encoding and text/binary reads against a disposable IPv4 loopback peer.
final class VoiceLoopbackTests: XCTestCase {
    /// Exercise repeated handoffs with real WebSocket framing. Advance only the
    /// local idle clock. Hold the old peer reply until the new one has arrived.
    @MainActor
    func testExpiredSpareIsAlreadyConnectedWhenAChangedFrameSupersedesTheOldOne() async throws {
        let peer = try VoiceLoopbackPeer()
        defer { peer.stop() }
        let url = try await peer.start()
        var clock = ContinuousClock.now
        func connection() -> VoiceSocket {
            VoiceSocket(
                now: { clock }, open: { _ in VoiceWebSocket(URLRequest(url: url, timeoutInterval: 2)) })
        }
        let primary = connection()
        let spare = connection()
        let pool = VoiceSockets(primary: primary, secondary: spare)
        defer { pool.close() }
        let model = ChatGPTModel(
            slug: "synthetic", displayName: "Synthetic", visibility: "list", supportedReasoningLevels: nil,
            inputModalities: nil)
        let session = ChatGPTPlan.Session(client: "offline", token: "synthetic", model: model)
        pool.prepare(session)
        func waitUntil(_ condition: () -> Bool) async throws {
            let limit = ContinuousClock.now + .milliseconds(400)
            while !condition(), .now < limit { try await Task.sleep(for: .milliseconds(1)) }
            guard condition() else { throw VoiceServiceError.timeout }
        }
        try await waitUntil { primary.ready && spare.ready }
        for round in 1...3 {
            clock += .seconds(20)
            let normal = VoiceModelRequest(input: [.words(role: "user", text: "Look")], draft: nil, canNavigate: false)
            let active = pool.select(for: normal, session: session)
            _ = try await active.respond(normal, session: session) { _ in }
            clock += .seconds(6)
            let image = LocalToolPicture(
                data: Data([UInt8(round)]), mimeType: "image/jpeg",
                view: .init(id: UUID().uuidString, app: "App", window: 7))
            let flight = VoiceFlight()
            let old = VoiceModelRequest(
                input: [.result(call: "look", text: "Old", pictures: [image])], draft: nil, canNavigate: false,
                step: .init(last: "L", excluded: []), flight: flight)
            let first = pool.select(for: old, session: session)
            XCTAssertTrue(first === active)
            peer.holdNext = true
            let pending = Task { try await first.respond(old, session: session) { _ in } }
            defer { pending.cancel() }
            try await waitUntil { peer.release != nil && primary.ready && spare.ready && flight.submitted }
            let pings = peer.pings
            let start = ContinuousClock.now
            flight.resolve(accepted: false)
            pool.prepare(session)
            let fresh = pool.select(for: normal, session: session)
            XCTAssertFalse(fresh === active)
            let result = try await fresh.respond(normal, session: session) { _ in }
            let elapsed = start.duration(to: .now)
            XCTAssertEqual(result?.callID, "call-\(3 * round)")
            XCTAssertTrue(first.busy)
            XCTAssertEqual(peer.pings, pings)
            XCTAssertEqual(peer.connections.count, 2 + round)
            print("Loopback handoff \(round) completed in \(elapsed) with no new handshake")
            peer.release?()
            peer.release = nil
            _ = try await pending.value
        }
        XCTAssertEqual(peer.requests.count, 9)
    }

    @MainActor
    func testAStalledPongNeverSendsAnInferenceAndTheNextConversationCanOpen() async throws {
        let peer = try VoiceLoopbackPeer()
        defer { peer.stop() }
        peer.replyToPing = false
        let local = try await peer.start()
        let socket = VoiceSocket(
            now: { .now }, upgradeLimit: .milliseconds(250),
            open: { _ in VoiceWebSocket(URLRequest(url: local, timeoutInterval: 2)) })
        defer { socket.close() }
        let model = ChatGPTModel(
            slug: "synthetic", displayName: "Synthetic", visibility: "list", supportedReasoningLevels: nil,
            inputModalities: nil)
        let session = ChatGPTPlan.Session(client: "offline", token: "synthetic", model: model)
        let request = VoiceModelRequest(
            input: [.words(role: "user", text: "Synthetic task")], draft: nil, canNavigate: false, chain: UUID())
        let first = try await socket.respond(request, session: session) { _ in XCTFail("Unexpected progress") }
        XCTAssertNil(first)
        XCTAssertEqual(peer.pings, 1)
        XCTAssertTrue(peer.requests.isEmpty)

        socket.close()
        peer.replyToPing = true
        let next = try await socket.respond(request, session: session) { _ in }
        XCTAssertEqual(next?.callID, "call-1")
        XCTAssertEqual(peer.connections.count, 2)
        XCTAssertEqual(peer.requests.count, 1)
    }

    @MainActor
    func testTerraContinuesWithJustTheLatestFrameAndNoFunctionCall() async throws {
        let peer = try VoiceLoopbackPeer()
        peer.direct = true
        defer { peer.stop() }
        let local = try await peer.start()
        let socket = VoiceSocket { _ in VoiceWebSocket(URLRequest(url: local, timeoutInterval: 2)) }
        defer { socket.close() }
        let model = ChatGPTModel(
            slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
            supportedReasoningLevels: [.init(effort: "low")], inputModalities: ["image", "text"])
        let session = ChatGPTPlan.Session(client: "offline", token: "synthetic", model: model)
        let chain = UUID()
        var input = [VoiceItem.words(role: "user", text: "Inspect the current window")]
        for index in 0..<3 {
            let request = VoiceModelRequest(
                input: input, draft: nil, canNavigate: false, chain: chain,
                step: index == 2 ? .init(last: "U", excluded: []) : nil)
            let result = try await socket.respond(request, session: session) { _ in
                XCTFail("Partial protocol output leaked")
            }
            let reply = try XCTUnwrap(result)
            XCTAssertEqual(reply.name, index == 0 ? "inspect" : "steer")
            if index == 2 {
                XCTAssertEqual(reply.arguments, #"{"direction":"R"}"#)
                break
            }
            input = input.compactMap(\.withoutPictures) + reply.items
            let picture = LocalToolPicture(
                data: Data([UInt8(index)]), mimeType: "image/jpeg",
                view: .init(id: UUID().uuidString, app: "App", window: 7))
            input.append(.result(call: reply.callID, text: "Fresh image", pictures: [picture]))
        }
        XCTAssertEqual(peer.connections.count, 1)
        XCTAssertEqual(peer.requests.count, 3)
        for (index, data) in peer.requests.enumerated() {
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual((object["tools"] as? [Any])?.count, 0)
            XCTAssertEqual((object["reasoning"] as? [String: String])?["effort"], "none")
            guard index > 0 else { continue }
            XCTAssertEqual(object["previous_response_id"] as? String, "response-\(index)")
            let items = try XCTUnwrap(object["input"] as? [[String: Any]])
            XCTAssertEqual(items.count, 1)
            XCTAssertNil(items.first?["call_id"])
            let parts = try XCTUnwrap(items.first?["content"] as? [[String: String]])
            XCTAssertEqual(parts.count, 2)
            XCTAssertEqual(
                parts.last?["image_url"], "data:image/jpeg;base64," + Data([UInt8(index - 1)]).base64EncodedString())
        }
    }

    @MainActor
    func testOneWebSocketContinuesWithJustTheToolReceipt() async throws {
        let peer = try VoiceLoopbackPeer()
        defer { peer.stop() }
        let local = try await peer.start()
        let socket = VoiceSocket { request in
            XCTAssertEqual(request.url?.scheme, "wss")
            var loopback = URLRequest(url: local, timeoutInterval: 2)
            loopback.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
            return VoiceWebSocket(loopback)
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(2))
            socket.close()
            peer.stop()
        }
        defer {
            deadline.cancel()
            socket.close()
        }

        let model = ChatGPTModel(
            slug: "synthetic", displayName: "Synthetic", visibility: "list", supportedReasoningLevels: nil,
            inputModalities: nil)
        let session = ChatGPTPlan.Session(client: "offline", token: "synthetic", model: model)
        let chain = UUID()
        var input = [VoiceItem.words(role: "user", text: "Synthetic task")]
        var progress: [String] = []
        socket.prepare(session)
        for index in 1...2 {
            let request = VoiceModelRequest(input: input, draft: nil, canNavigate: false, chain: chain)
            let result = try await socket.respond(request, session: session) { progress.append($0) }
            let action = try XCTUnwrap(
                result, "Unexpected fallback after \(peer.connections.count) connections and \(peer.pings) pings")
            XCTAssertEqual(action.callID, "call-\(index)")
            XCTAssertEqual(action.name, "observe")
            input += action.items
            input.append(.result(call: action.callID, text: "Synthetic receipt", pictures: []))
        }
        XCTAssertEqual(progress, ["step-1", "step-2"])
        XCTAssertEqual(peer.connections.count, 1)
        XCTAssertEqual(peer.pings, 1)
        XCTAssertEqual(peer.requests.count, 2)
        for (index, data) in peer.requests.enumerated() {
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["type"] as? String, "response.create")
            XCTAssertNil(object["stream"])
            let items = try XCTUnwrap(object["input"] as? [[String: Any]])
            XCTAssertEqual(items.count, 1)
            if index == 0 {
                XCTAssertNil(object["previous_response_id"])
                XCTAssertEqual(items.first?["content"] as? String, "Synthetic task")
            } else {
                XCTAssertEqual(object["previous_response_id"] as? String, "response-1")
                XCTAssertEqual(items.first?["type"] as? String, "function_call_output")
                XCTAssertEqual(items.first?["call_id"] as? String, "call-1")
            }
        }
    }
}

@MainActor
final class VoiceLoopbackPeer {
    var respond: ((Data, Int) throws -> Data)?
    let listener: NWListener
    var connections: [NWConnection] = []
    var requests: [Data] = []
    var direct = false
    var pings = 0
    var replyToPing = true
    var holdNext = false
    var release: (() -> Void)?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = false
        websocket.maximumMessageSize = 1_048_576
        websocket.setClientRequestHandler(.main) { _, _ in .init(status: .accept, subprotocol: nil) }
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { return connection.cancel() }
                self.connections.append(connection)
                connection.start(queue: .main)
                self.receive(connection)
            }
        }
        listener.start(queue: .main)
        let deadline = ContinuousClock.now + .seconds(1)
        // A listener with a required local endpoint can report port 0 before .ready.
        while (listener.port?.rawValue ?? 0) == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let port = try XCTUnwrap(listener.port.flatMap { $0.rawValue > 0 ? $0 : nil })
        return try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port.rawValue)/v1/responses"))
    }

    func stop() {
        listener.cancel()
        for connection in connections { connection.forceCancel() }
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
            let opcode = (metadata as? NWProtocolWebSocket.Metadata)?.opcode
            Task { @MainActor in
                guard let self, error == nil else { return connection.cancel() }
                switch opcode {
                case .ping:
                    self.pings += 1
                    if self.replyToPing { self.send(data ?? Data(), as: .pong, to: connection) }
                case .text:
                    guard let data else { return connection.cancel() }
                    self.requests.append(data)
                    let index = self.requests.count
                    let delta = #"{"type":"response.output_text.delta","delta":"step-\#(index)"}"#
                    var done = """
                        {"type":"response.completed","response":{"id":"response-\(index)",
                        "status":"completed","output":[{"type":"function_call","name":"observe",
                        "call_id":"call-\(index)","arguments":"{}"}]}}
                        """
                    if self.direct {
                        let line = index == 1 ? "inspect {}" : index == 2 ? "U 100,200,800,900" : "R"
                        done = """
                            {"type":"response.completed","response":{"id":"response-\(index)",
                            "status":"completed","output":[{"type":"message","role":"assistant",
                            "content":[{"type":"output_text","text":"\(line)"}]}]}}
                            """
                    }
                    self.send(Data(delta.utf8), as: .text, to: connection)
                    do {
                        let bytes = try self.respond?(data, index) ?? Data(done.utf8)
                        if self.holdNext {
                            self.holdNext = false
                            self.release = { [weak self] in self?.send(bytes, as: .binary, to: connection) }
                        } else {
                            self.send(bytes, as: .binary, to: connection)
                        }
                    } catch {
                        XCTFail("Invalid loopback request: \(error)")
                        connection.cancel()
                        return
                    }
                default: return connection.cancel()
                }
                self.receive(connection)
            }
        }
    }

    private func send(_ data: Data, as opcode: NWProtocolWebSocket.Opcode, to connection: NWConnection) {
        let context = NWConnection.ContentContext(
            identifier: UUID().uuidString, metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        connection.send(
            content: data, contentContext: context,
            completion: .contentProcessed { error in
                if error != nil { connection.cancel() }
            })
    }
}
