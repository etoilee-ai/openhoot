import Foundation
import OpenHootConnectorContracts
import Synchronization
import XCTest

@testable import OpenHootDesktop

private final class ScriptedVoiceWire: VoiceWire {
    private let events: Mutex<[String]>
    let frames = Mutex<[String]>([])
    let closed = Mutex(false)
    let pings = Mutex(0)
    let rejectsUpgrade: Bool
    let barrier = Mutex<AsyncStream<Void>?>(nil)

    init(_ lines: [String], rejectsUpgrade: Bool = false) {
        self.events = Mutex(lines)
        self.rejectsUpgrade = rejectsUpgrade
    }

    let pong = Mutex<(@Sendable (Error?) -> Void)?>(nil)
    let holdPing = Mutex(false)

    func ping(_ completion: @escaping @Sendable (Error?) -> Void) {
        pong.withLock { $0 = completion }
        pings.withLock { $0 += 1 }
        if !holdPing.withLock({ $0 }) { completion(rejectsUpgrade ? URLError(.badServerResponse) : nil) }
    }
    func send(_ payload: String) async throws { frames.withLock { $0.append(payload) } }
    func receive() async throws -> String {
        if let barrier = barrier.withLock({ $0 }) {
            var iterator = barrier.makeAsyncIterator()
            _ = await iterator.next()
        }
        guard let line = events.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
            throw URLError(.networkConnectionLost)
        }
        return line
    }
    func close() { closed.withLock { $0 = true } }

    func sent() throws -> [[String: Any]] {
        try frames.withLock { $0 }.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }
}

@MainActor
private final class LineSocketModel: VoiceModel {
    let socket: VoiceSocket
    var flight: VoiceFlight?
    private let session = ChatGPTPlan.Session(
        client: "fixture", token: "example",
        model: .init(
            slug: ChatGPTModel.terra, displayName: "Example", visibility: "list",
            supportedReasoningLevels: nil, inputModalities: ["image"]))

    init(_ socket: VoiceSocket) { self.socket = socket }

    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        flight = request.flight
        let result = try await socket.respond(request, session: session, progress: progress)
        return try XCTUnwrap(result)
    }
}

@MainActor
final class VoiceSocketTests: XCTestCase {
    private let chain = UUID()
    private let session = ChatGPTPlan.Session(
        client: "fixture", token: "example",
        model: .init(
            slug: "example", displayName: "Example", visibility: "list",
            supportedReasoningLevels: nil, inputModalities: ["image"]))

    private func completed(_ n: Int) -> String {
        """
        {"type":"response.completed","response":{"id":"response_\(n)","status":"completed","output":[\
        {"type":"function_call","name":"inspect","call_id":"call_\(n)","arguments":"{}"}]}}
        """
    }

    private func request(_ n: Int = 0, newRevision: Bool = false) -> VoiceModelRequest {
        var items = [VoiceItem.words(role: "user", text: "Check the example")]
        for i in 0..<n {
            items.append(
                .output(
                    Data(#"{"type":"function_call","name":"inspect","call_id":"call_\#(i)","arguments":"{}"}"#.utf8)))
            items.append(
                .result(
                    call: "call_\(i)", text: "view_\(i)", pictures: [.init(data: Data([1, 2]), mimeType: "image/jpeg")])
            )
        }
        return VoiceModelRequest(input: items, draft: nil, canNavigate: false, chain: newRevision ? UUID() : chain)
    }

    func testUpgradeCanWinAfterARequestIsAlreadyWaiting() async throws {
        let slow = ScriptedVoiceWire([])
        let fast = ScriptedVoiceWire([completed(0)])
        for wire in [slow, fast] { wire.holdPing.withLock { $0 = true } }
        let one = VoiceSocket { _ in slow }
        let two = VoiceSocket { _ in fast }
        let pool = VoiceSockets(primary: one, secondary: two)
        defer { pool.close() }
        pool.prepare(session)
        let pending = Task { try await pool.readyForSend(request(), session: session) }
        let end = ContinuousClock.now + .milliseconds(350)
        while fast.pings.withLock({ $0 }) == 0 && ContinuousClock.now < end { await Task.yield() }
        XCTAssertFalse(one.ready)
        XCTAssertFalse(two.ready)
        try XCTUnwrap(fast.pong.withLock { $0 })(nil)
        let chosen = try await pending.value
        XCTAssertTrue(chosen === two)
        guard chosen === two else { return }
        let answer = try await chosen.respond(request(), session: session) { _ in }
        XCTAssertEqual(answer?.callID, "call_0")
        XCTAssertTrue(try slow.sent().isEmpty)
        XCTAssertEqual(try fast.sent().count, 1)
    }

    func testCancelledHandshakeRaceDoesNotSendAnything() async throws {
        let wireA = ScriptedVoiceWire([])
        let wireB = ScriptedVoiceWire([])
        for wire in [wireA, wireB] { wire.holdPing.withLock { $0 = true } }
        let pool = VoiceSockets(primary: VoiceSocket { _ in wireA }, secondary: VoiceSocket { _ in wireB })
        defer { pool.close() }
        pool.prepare(session)
        let pending = Task { try await pool.readyForSend(request(), session: session) }
        await Task.yield()
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("A cancelled prediction obtained a socket")
        } catch is CancellationError {}
        XCTAssertTrue(try wireA.sent().isEmpty)
        XCTAssertTrue(try wireB.sent().isEmpty)
    }

    func testReadySocketWinsWithoutWaitingForTheOtherHandshakeOrDuplicatingInput() async throws {
        let slow = ScriptedVoiceWire([])
        slow.holdPing.withLock { $0 = true }
        let fast = ScriptedVoiceWire([completed(0)])
        let one = VoiceSocket { _ in slow }
        let two = VoiceSocket { _ in fast }
        let pool = VoiceSockets(primary: one, secondary: two)
        defer { pool.close() }
        pool.prepare(session)
        let end = ContinuousClock.now + .milliseconds(350)
        while !two.ready && ContinuousClock.now < end { await Task.yield() }
        let selected = pool.select(for: request(), session: session)
        XCTAssertTrue(selected === two)
        guard selected === two else { return }
        let result = try await selected.respond(request(), session: session) { _ in }
        XCTAssertEqual(result?.callID, "call_0")
        XCTAssertTrue(try slow.sent().isEmpty)
        XCTAssertEqual(try fast.sent().count, 1)
    }

    func testContinuousVisualWorkRefreshesExpiredSpareWithoutSendingASecondRequest() async throws {
        let normal = ScriptedVoiceWire([completed(0)])
        let idle = ScriptedVoiceWire([])
        let refreshed = ScriptedVoiceWire([])
        var clock = ContinuousClock.now
        var wires = [idle, refreshed]
        let one = VoiceSocket(now: { clock }, open: { _ in normal })
        let two = VoiceSocket(now: { clock }, open: { _ in wires.removeFirst() })
        let pool = VoiceSockets(primary: one, secondary: two)
        defer { pool.close() }
        pool.prepare(session)
        clock += .seconds(20)
        _ = try await one.respond(request(), session: session) { _ in }
        clock += .seconds(6)
        XCTAssertTrue(one.ready)
        XCTAssertFalse(two.available)
        XCTAssertTrue(pool.select(for: request(), session: session) === one)
        XCTAssertFalse(idle.closed.withLock { $0 })
        var visual = request(1)
        visual.step = .init(last: "L", excluded: [])
        XCTAssertTrue(pool.select(for: visual, session: session) === one)
        let end = ContinuousClock.now + .milliseconds(350)
        while !two.ready && ContinuousClock.now < end { await Task.yield() }
        XCTAssertTrue(two.ready)
        XCTAssertTrue(idle.closed.withLock { $0 })
        XCTAssertFalse(normal.closed.withLock { $0 })
        XCTAssertTrue(try refreshed.sent().isEmpty)
        XCTAssertTrue(try idle.sent().isEmpty)
        XCTAssertEqual(try normal.sent().count, 1)
    }

    func testConfirmationWaitsForOneOfTwoBusyConnections() async throws {
        let a = ScriptedVoiceWire([completed(0)])
        let b = ScriptedVoiceWire([completed(1)])
        let (gateA, releaseA) = AsyncStream<Void>.makeStream()
        let (gateB, releaseB) = AsyncStream<Void>.makeStream()
        a.barrier.withLock { $0 = gateA }
        b.barrier.withLock { $0 = gateB }
        let first = VoiceSocket { _ in a }
        let second = VoiceSocket { _ in b }
        let pool = VoiceSockets(primary: first, secondary: second)
        defer {
            releaseA.finish()
            releaseB.finish()
            pool.close()
        }
        let x = Task { try await first.respond(request(), session: session) { _ in } }
        let y = Task { try await second.respond(request(1), session: session) { _ in } }
        let deadline = ContinuousClock.now + .milliseconds(300)
        while !(first.busy && second.busy) && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(first.busy && second.busy)
        let choice = Task { try await pool.readyForSend(request(2), session: session) }
        try await Task.sleep(for: .milliseconds(15))
        releaseB.finish()
        _ = try await y.value
        let free = try await choice.value
        XCTAssertTrue(free === second)
        XCTAssertTrue(first.busy)
        releaseA.finish()
        _ = try await x.value
        XCTAssertEqual(try a.sent().count, 1)
        XCTAssertEqual(try b.sent().count, 1)
    }

    func testBusyWireCanDrainWhileAnotherDecidesWithoutInheritingItsCursor() async throws {
        let slow = ScriptedVoiceWire([completed(0), completed(2)])
        let fast = ScriptedVoiceWire([completed(1)])
        let (barrier, proceed) = AsyncStream<Void>.makeStream()
        slow.barrier.withLock { $0 = barrier }
        defer { proceed.finish() }
        let one = VoiceSocket { _ in slow }
        let two = VoiceSocket { _ in fast }
        let pool = VoiceSockets(primary: one, secondary: two)
        defer { pool.close() }
        pool.prepare(session)
        let flight = VoiceFlight()
        var old = request()
        old.flight = flight
        let pending = Task { @MainActor [old] in
            try await one.respond(old, session: session) { _ in XCTFail("Retired progress") }
        }
        let end = ContinuousClock.now + .milliseconds(400)
        while !flight.submitted && ContinuousClock.now < end { await Task.yield() }
        XCTAssertTrue(flight.submitted)
        flight.resolve(accepted: false)
        pool.prepare(session)
        let next = request(1)
        let selected = pool.select(for: next, session: session)
        XCTAssertTrue(selected === two)
        let fresh = try await selected.respond(next, session: session) { _ in }
        XCTAssertEqual(fresh?.callID, "call_1")
        XCTAssertTrue(one.busy)
        XCTAssertFalse(slow.closed.withLock { $0 })
        XCTAssertNil(try fast.sent().first?["previous_response_id"])
        proceed.finish()
        _ = try await pending.value
        XCTAssertTrue(pool.select(for: next, session: session) === two)
        _ = try await one.respond(next, session: session) { _ in }
        XCTAssertNil(try slow.sent().last?["previous_response_id"])
        XCTAssertEqual(slow.pings.withLock { $0 }, 1)
        XCTAssertEqual(try slow.sent().count, 2)
        XCTAssertEqual(try fast.sent().count, 1)
    }

    func testPoolFillsOnlyConfiguredIndependentReaders() async throws {
        for (limit, count) in [(-1, 1), (1, 1), (2, 2), (3, 3), (4, 4), (8, 4)] {
            var wires: [ScriptedVoiceWire] = []
            var releases: [AsyncStream<Void>.Continuation] = []
            let pool = VoiceSockets(limit: limit) {
                let wire = ScriptedVoiceWire([self.completed(wires.count)])
                let (gate, release) = AsyncStream<Void>.makeStream()
                wire.barrier.withLock { $0 = gate }
                releases.append(release)
                wires.append(wire)
                return VoiceSocket { _ in wire }
            }
            var tasks: [Task<VoiceCompletion?, Error>] = []
            defer {
                for release in releases { release.finish() }
                for task in tasks { task.cancel() }
                pool.close()
            }
            XCTAssertEqual(wires.count, count)
            guard wires.count == count else { return }
            pool.prepare(session)
            let end = ContinuousClock.now + .milliseconds(300)
            for _ in 0..<count {
                let socket = try await pool.readyForSend(request(), session: session)
                tasks.append(Task { try await socket.respond(request(), session: session) { _ in } })
                while !socket.busy && ContinuousClock.now < end { await Task.yield() }
                XCTAssertTrue(socket.busy)
            }
            for release in releases { release.finish() }
            for task in tasks { _ = try await task.value }
            for wire in wires { XCTAssertEqual(try wire.sent().count, 1) }
        }
    }

    func testOneReaderReclaimsRetiredWireAndLateCallbackCannotReleaseItsReplacement() async throws {
        let oldWire = ScriptedVoiceWire([completed(0)])
        let newWire = ScriptedVoiceWire([completed(1)])
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (liveGate, liveRelease) = AsyncStream<Void>.makeStream()
        oldWire.barrier.withLock { $0 = gate }
        newWire.barrier.withLock { $0 = liveGate }
        var wires = [oldWire, newWire]
        let socket = VoiceSocket { _ in wires.removeFirst() }
        let pool = VoiceSockets(limit: 1) { socket }
        let flight = VoiceFlight()
        var old = request()
        old.flight = flight
        let pending = Task { @MainActor [old] in
            try await socket.respond(old, session: session) { _ in XCTFail("Retired progress") }
        }
        let timeout = Task {
            try await Task.sleep(for: .milliseconds(400))
            release.finish()
        }
        defer {
            timeout.cancel()
            release.finish()
            liveRelease.finish()
            pool.close()
        }
        let end = ContinuousClock.now + .milliseconds(300)
        while !flight.submitted && ContinuousClock.now < end { await Task.yield() }
        XCTAssertTrue(flight.submitted)
        flight.resolve(accepted: false)
        let next = try await pool.readyForSend(request(1), session: session)
        XCTAssertTrue(oldWire.closed.withLock { $0 })
        let live = Task { try await next.respond(request(1), session: session) { _ in } }
        while newWire.frames.withLock({ $0.isEmpty }) && ContinuousClock.now < end { await Task.yield() }
        release.finish()
        do {
            _ = try await pending.value
            XCTFail("The old reader must lose its lease")
        } catch is CancellationError {}
        XCTAssertTrue(socket.busy)
        XCTAssertFalse(newWire.closed.withLock { $0 })
        liveRelease.finish()
        let result = try await live.value
        XCTAssertEqual(result?.callID, "call_1")
        XCTAssertEqual(try oldWire.sent().count, 1)
        XCTAssertEqual(try newWire.sent().count, 1)
    }

    func testRetiredLineTurnWakesImmediatelyAndDrainsWithoutDeliveringInstructions() async throws {
        let wire = ScriptedVoiceWire([
            #"{"type":"response.output_text.delta","delta":"click 40 40\n"}"#, completed(0),
        ])
        let (gate, release) = AsyncStream<Void>.makeStream()
        wire.barrier.withLock { $0 = gate }
        let socket = VoiceSocket { _ in wire }
        let model = LineSocketModel(socket)
        let turn = VoiceLineTurn()
        defer {
            release.finish()
            socket.close()
        }
        var input = request()
        input.continuous = true
        turn.start(input, model: model) { XCTFail("Retired turn signalled a reply") }
        let end = ContinuousClock.now + .milliseconds(300)
        while model.flight?.submitted != true && ContinuousClock.now < end { await Task.yield() }
        XCTAssertEqual(model.flight?.submitted, true)
        turn.retire(VoiceServiceError.incomplete)
        turn.stop()
        do {
            _ = try await turn.next()
            XCTFail("Retired turn returned a candidate")
        } catch VoiceServiceError.incomplete {}
        XCTAssertTrue(socket.busy)
        XCTAssertNotNil(socket.drainingSince)
        release.finish()
        while socket.busy && ContinuousClock.now < end { await Task.yield() }
        XCTAssertFalse(socket.busy)
        XCTAssertTrue(socket.ready)
        XCTAssertFalse(turn.started)
        XCTAssertFalse(wire.closed.withLock { $0 })
        XCTAssertEqual(try wire.sent().count, 1)
    }

    func testSocketNoticesCannotActAndDoNotReplaceTheResponse() async throws {
        let meta = #"{"type":"codex.rate_limits","delta":"ignored"}"#
        let wire = ScriptedVoiceWire([meta, #"{"type":"response.created"}"#, meta, completed(0)])
        let socket = VoiceSocket { _ in wire }
        let reply = try await socket.respond(request(), session: session) { _ in XCTFail("Metadata reached the UI") }
        XCTAssertEqual(reply?.callID, "call_0")
        XCTAssertEqual(try wire.sent().count, 1)
        var stream = VoiceEventStream()
        XCTAssertThrowsError(try stream.read(meta))
        XCTAssertThrowsError(try stream.read(#"{"type":"connection.error","code":"unknown"}"#, socket: true))
        XCTAssertThrowsError(try stream.read(#"{"type":"error","error":{"code":"invalid_token"}}"#, socket: true))
    }

    func testWarmConnectionContinuesOnlyOwnReceiptsAndDeduplicatesOnlyOnThatConnection() async throws {
        let wire = ScriptedVoiceWire([completed(0), completed(1), completed(2), completed(3)])
        var opens = 0
        let socket = VoiceSocket { upgrade in
            XCTAssertEqual(upgrade.url?.absoluteString, "wss://api.openai.com/v1/responses")
            XCTAssertEqual(upgrade.value(forHTTPHeaderField: "Authorization"), "Bearer example")
            opens += 1
            return wire
        }
        socket.prepare(session)
        let until = ContinuousClock.now + .milliseconds(350)
        while wire.pings.withLock({ $0 }) == 0 && ContinuousClock.now < until { await Task.yield() }
        XCTAssertEqual(wire.pings.withLock { $0 }, 1)
        XCTAssertTrue(try wire.sent().isEmpty)
        for i in 0...3 {
            _ = try await socket.respond(request(i, newRevision: i == 3), session: session) { _ in }
        }
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(wire.pings.withLock { $0 }, 1)
        let frames = try wire.sent()
        XCTAssertEqual(frames.count, 4)
        XCTAssertTrue(frames.allSatisfy { $0["stream"] == nil && $0["store"] as? Bool == false })
        XCTAssertTrue(frames.allSatisfy { $0["type"] as? String == "response.create" })
        XCTAssertNil(frames[0]["previous_response_id"])
        XCTAssertEqual(frames[1]["previous_response_id"] as? String, "response_0")
        XCTAssertEqual(frames[2]["previous_response_id"] as? String, "response_1")
        XCTAssertNil(frames[3]["previous_response_id"])
        let inputs = try frames.map { try XCTUnwrap($0["input"] as? [[String: Any]]) }
        XCTAssertEqual(inputs.map(\.count), [1, 1, 1, 7])
        let sent = try XCTUnwrap(inputs[1].first?["output"] as? [[String: String]])
        let reduced = try XCTUnwrap(inputs[2].first?["output"] as? [[String: String]])
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(reduced.count, 1)
        XCTAssertTrue(reduced.first?["text"]?.contains("view_1") == true)
        XCTAssertEqual((inputs[3].last?["output"] as? [[String: String]])?.count, 2)
        socket.close()
        XCTAssertTrue(wire.closed.withLock { $0 })
    }

    func testMalformedProposalCanBeReplacedBeforeAnyInput() async throws {
        let model = ChatGPTModel(
            slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list", supportedReasoningLevels: nil,
            inputModalities: ["image", "text"])
        let account = ChatGPTPlan.Session(client: "local", token: "synthetic", model: model)
        let bad =
            #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"commands\":[{\"op\":\"open\",\"value\":\"Calendar\"},{\"op\":\"press_key\",\"value\":\"unknownkey\"}]}"}]}]}}"#
        let good =
            #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"commands\":[{\"op\":\"inspect\",\"value\":\"\"}]}"}]}]}}"#
        let wire = ScriptedVoiceWire([bad, good])
        let socket = VoiceSocket { _ in wire }
        let result = try await socket.respond(request(), session: account) { _ in XCTFail("Raw action leaked") }
        XCTAssertEqual(result?.name, "inspect")
        XCTAssertEqual(result?.following.count, 0)
        let sent = try wire.sent()
        XCTAssertEqual(sent.count, 2)
        XCTAssertNil(sent.last?["previous_response_id"])
        XCTAssertTrue((sent.last?["instructions"] as? String)?.contains("None of it ran") == true)
        socket.close()
    }

    func testMalformedFinalDirectionRequiresANewConstrainedDecision() async throws {
        let model = ChatGPTModel(
            slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list", supportedReasoningLevels: nil,
            inputModalities: ["image", "text"])
        let account = ChatGPTPlan.Session(client: "local", token: "synthetic", model: model)
        let bad =
            #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"UL"}]}]}}"#
        let good =
            #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"op\":\"D\",\"value\":\"\"}"}]}]}}"#
        let wire = ScriptedVoiceWire([bad, good])
        let socket = VoiceSocket { _ in wire }
        var current = request(1)
        current.step = .init(last: "R", excluded: ["R"])
        current.input[current.input.count - 1] = .result(
            call: "previous", text: "New scene",
            pictures: [
                .init(
                    data: Data([9]), mimeType: "image/jpeg",
                    view: .init(id: UUID().uuidString, app: "Browser", window: 1))
            ])
        let result = try await socket.respond(current, session: account) { _ in XCTFail("Raw action leaked") }
        XCTAssertEqual(result?.arguments, #"{"direction":"D"}"#)
        let sent = try wire.sent()
        XCTAssertEqual(sent.count, 2)
        XCTAssertNil(sent.first?["text"])
        XCTAssertNotNil(sent.last?["text"])
        socket.close()

        let missing = ScriptedVoiceWire([])
        let interrupted = VoiceSocket { _ in missing }
        do {
            _ = try await interrupted.respond(current, session: account) { _ in }
            XCTFail("No completed result")
        } catch {}
        XCTAssertEqual(try missing.sent().count, 1)
    }

    func testSingleStepResendsTheExactCurrentImageEvenIfItDidNotChange() async throws {
        let wire = ScriptedVoiceWire([completed(0), completed(1), completed(2)])
        let socket = VoiceSocket { _ in wire }
        _ = try await socket.respond(request(), session: session) { _ in }
        for index in 1...2 {
            var current = request(index)
            current.step = .init(last: "R", excluded: ["R"])
            current.input[current.input.count - 1] = .result(
                call: "call_\(index - 1)", text: "Unchanged",
                pictures: [
                    .init(
                        data: Data([1, 2]), mimeType: "image/jpeg",
                        view: .init(id: UUID().uuidString, app: "Browser", window: 7, changed: false))
                ])
            _ = try await socket.respond(current, session: session) { _ in }
        }
        let frames = try wire.sent()
        XCTAssertEqual(frames.count, 3)
        for frame in frames.dropFirst() {
            let items = try XCTUnwrap(frame["input"] as? [[String: Any]])
            XCTAssertEqual(items.count, 1)
            let content = try XCTUnwrap(items.first?["output"] as? [[String: String]])
            XCTAssertEqual(content.map { $0["type"] }, ["input_text", "input_image"])
            XCTAssertEqual(content.last?["image_url"], "data:image/jpeg;base64,AQI=")
            let tools = try XCTUnwrap(frame["tools"] as? [[String: Any]])
            XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["steer", "inspect", "voice_reply"])
            let steer = try XCTUnwrap(tools.first { $0["name"] as? String == "steer" })
            let params = try XCTUnwrap(steer["parameters"] as? [String: Any])
            let fields = try XCTUnwrap(params["properties"] as? [String: [String: Any]])
            XCTAssertEqual(Set(fields.keys), ["direction"])
            XCTAssertEqual(fields["direction"]?["enum"] as? [String], ["L", "U", "D"])
        }
        var stale = request(1)
        stale.step = .init(last: "R", excluded: [])
        XCTAssertThrowsError(try stale.body(model: session.model))
    }

    func testLongSpeechReusesTheFirstPongAndIdleReplacementCannotInheritHistory() async throws {
        let first = ScriptedVoiceWire([completed(0)])
        let second = ScriptedVoiceWire([completed(1)])
        var wires = [first, second]
        var now = ContinuousClock.now
        let socket = VoiceSocket(now: { now }, open: { _ in wires.removeFirst() })
        socket.prepare(session)
        now += .seconds(14)
        _ = try await socket.respond(request(), session: session) { _ in }
        let callback = try XCTUnwrap(first.pong.withLock { $0 })
        callback(URLError(.cancelled))
        callback(nil)
        XCTAssertEqual(first.pings.withLock { $0 }, 1)
        XCTAssertEqual(try first.sent().count, 1)
        now += .seconds(26)
        _ = try await socket.respond(request(1), session: session) { _ in }
        XCTAssertTrue(first.closed.withLock { $0 })
        XCTAssertNil(try second.sent().first?["previous_response_id"])
        XCTAssertEqual((try second.sent().first?["input"] as? [Any])?.count, 3)
    }

    func testMissingPongCannotBlockInferenceOrReplayOnALateCallback() async throws {
        let wire = ScriptedVoiceWire([])
        wire.holdPing.withLock { $0 = true }
        let socket = VoiceSocket(now: { .now }, upgradeLimit: .milliseconds(15), open: { _ in wire })
        let result = try await socket.respond(request(), session: session) { _ in }
        XCTAssertNil(result)
        let callback = try XCTUnwrap(wire.pong.withLock { $0 })
        callback(nil)
        callback(URLError(.cancelled))
        XCTAssertTrue(wire.closed.withLock { $0 })
        XCTAssertTrue(try wire.sent().isEmpty)
    }

    func testCancelledHandshakeCannotSendOrFallBack() async throws {
        let wire = ScriptedVoiceWire([])
        wire.holdPing.withLock { $0 = true }
        let socket = VoiceSocket { _ in wire }
        let work = Task { try await socket.respond(request(), session: session) { _ in } }
        let deadline = ContinuousClock.now + .milliseconds(350)
        while wire.pings.withLock({ $0 }) == 0 && ContinuousClock.now < deadline { await Task.yield() }
        work.cancel()
        do {
            _ = try await work.value
            XCTFail("Cancellation must not permit a fallback")
        } catch is CancellationError {}
        let callback = try XCTUnwrap(wire.pong.withLock { $0 })
        callback(nil)
        callback(URLError(.cancelled))
        XCTAssertTrue(wire.closed.withLock { $0 })
        XCTAssertTrue(try wire.sent().isEmpty)
    }

    func testMissingParentRebuildsOnceAndDroppedResponseCannotReplay() async throws {
        let missing = #"{"type":"error","error":{"code":"previous_response_not_found"}}"#
        let wire = ScriptedVoiceWire([
            completed(0), missing, completed(1), #"{"type":"response.output_text.delta","delta":"checking"}"#,
        ])
        let socket = VoiceSocket { _ in wire }
        _ = try await socket.respond(request(), session: session) { _ in }
        _ = try await socket.respond(request(1), session: session) { _ in }
        var lines = [String]()
        do {
            _ = try await socket.respond(request(2), session: session) { lines.append($0) }
            XCTFail("A partial response cannot authorize an action")
        } catch { XCTAssertEqual(error as? VoiceServiceError, .stream) }
        let frames = try wire.sent()
        XCTAssertEqual(lines, ["checking"])
        XCTAssertEqual(frames.count, 4)
        XCTAssertNil(frames[2]["previous_response_id"])
        XCTAssertEqual((frames[2]["input"] as? [Any])?.count, 3)
        XCTAssertTrue(wire.closed.withLock { $0 })
    }

    func testUpgradeFailurePermitsFallbackButAnUnauthenticatedContinuationCannotReuseHistory() async throws {
        let denied = ScriptedVoiceWire([], rejectsUpgrade: true)
        let first = ScriptedVoiceWire([completed(0)])
        let second = ScriptedVoiceWire([completed(1)])
        var wires = [denied, first, second]
        let socket = VoiceSocket { _ in wires.removeFirst() }
        let none = try await socket.respond(request(), session: session) { _ in }
        XCTAssertNil(none)
        XCTAssertTrue(try denied.sent().isEmpty)
        socket.close()
        _ = try await socket.respond(request(), session: session) { _ in }
        let next = ChatGPTPlan.Session(client: session.client, token: "renewed", model: session.model)
        _ = try await socket.respond(request(1), session: next) { _ in }
        XCTAssertTrue(first.closed.withLock { $0 })
        XCTAssertNil(try second.sent().first?["previous_response_id"])
        XCTAssertEqual((try second.sent().first?["input"] as? [Any])?.count, 3)
    }
}
