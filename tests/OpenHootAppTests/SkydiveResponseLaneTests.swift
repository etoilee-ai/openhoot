import Foundation
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveResponseLaneTests {
    private typealias Lane = SkydiveResponseLane

    @Test func readerStartsBeforeFirstBusinessReadAndBuffersOnlyOnePacketInOrder() throws {
        var reads = [SkydiveSocketReader.Reply]()
        var received = [Result<Data, Error>]()
        let reader = SkydiveSocketReader { reads.append($0) }
        let sink: SkydiveSocketReader.Reply = { received.append($0) }
        try #require(reads.count == 1)
        reads.removeFirst()(.success(Data([1])))
        #expect(reads.isEmpty && received.isEmpty)
        reader.receive(sink)
        try #require(reads.count == 1 && received.count == 1)
        reader.receive(sink)
        reader.receive(sink)  // A competing reader must not steal the pending packet.
        try #require(reads.count == 1 && received.count == 2)
        #expect(throws: VoiceServiceError.unavailable) { try received[1].get() }
        reads.removeFirst()(.success(Data([2])))
        try #require(reads.count == 1 && received.count == 3)
        reads.removeFirst()(.success(Data([3])))
        #expect(reads.isEmpty)
        reader.receive(sink)
        let packets = received.compactMap { try? $0.get() }
        #expect(packets == [Data([1]), Data([2]), Data([3])])
        #expect(reads.count == 1)
        reader.close()
    }

    @Test func readerPropagatesFailureBeforeOrDuringDemandWithoutRestarting() throws {
        for waiting in [false, true] {
            var reads = [SkydiveSocketReader.Reply]()
            var received = [Result<Data, Error>]()
            let reader = SkydiveSocketReader { reads.append($0) }
            let sink: SkydiveSocketReader.Reply = { received.append($0) }
            if waiting { reader.receive(sink) }
            try #require(reads.count == 1)
            reads.removeFirst()(.failure(VoiceServiceError.network))
            if !waiting { reader.receive(sink) }
            reader.receive(sink)
            #expect(reader.ended && reads.isEmpty && received.count == 2)
            for packet in received {
                #expect(throws: VoiceServiceError.network) { try packet.get() }
            }
        }
    }

    @Test func closingReaderUnblocksWaiterAndLateCallbackCannotRetainOrRestartIt() throws {
        var reads = [SkydiveSocketReader.Reply]()
        var received = [Result<Data, Error>]()
        var reader: SkydiveSocketReader? = .init { reads.append($0) }
        let released = { [weak reader] in reader == nil }
        reader?.receive { received.append($0) }
        reader?.close()
        reader?.close()
        try #require(reads.count == 1 && received.count == 1)
        #expect(throws: CancellationError.self) { try received[0].get() }
        reader = nil
        #expect(released())
        reads.removeFirst()(.success(Data([42])))
        #expect(received.count == 1 && reads.isEmpty)
    }

    /// Wait for an actual wire event rather than a scheduling delay on the main actor.
    @MainActor private final class Signal {
        private let channel = AsyncStream<Void>.makeStream()

        func notify() { channel.continuation.yield() }

        func wait() async throws {
            let deadline = Task {
                try await Task.sleep(for: .seconds(5))
                channel.continuation.finish()
            }
            defer { deadline.cancel() }
            var iterator = channel.stream.makeAsyncIterator()
            let ready = await iterator.next() != nil
            try #require(ready)
        }
    }

    @MainActor private final class Wire: Lane.Wire {
        var usable = true
        var status: Int?
        var closed = false
        var holdPing = false
        var pings = 0
        var sent = [String]()
        var sendError: Error?
        let pinging = Signal()
        let reading = Signal()
        let closing = Signal()
        var pong: Lane.Reply<Void>?
        var packet: Lane.Reply<Data>?

        func ping(_ reply: @escaping Lane.Reply<Void>) {
            pings += 1
            if holdPing {
                pong = reply
            } else if status != nil {
                reply(.failure(URLError(.badServerResponse)))
            } else {
                reply(.success(()))
            }
            pinging.notify()
        }

        func send(_ text: String, reply: @escaping Lane.Reply<Void>) {
            sent.append(text)
            if let sendError { reply(.failure(sendError)) } else { reply(.success(())) }
        }

        func receive(_ reply: @escaping Lane.Reply<Data>) {
            packet = reply
            reading.notify()
        }

        // Deliberately retain pending callbacks to simulate a late or lost response.
        func close() {
            closed = true
            usable = false
            closing.notify()
        }
    }

    @MainActor private final class Factory {
        var token = "sample"
        var requests = [URLRequest]()
        var wires = [Wire]()
        var next = Wire()
        func lane(readTimeout: Duration = .seconds(5), keepAlive: SkydiveSocketKeepAlive = .init()) -> Lane {
            Lane(
                readTimeout: readTimeout, keepAlive: keepAlive,
                authenticate: { model in
                    .init(
                        client: "local", token: self.token,
                        model: .init(
                            slug: model, displayName: model, visibility: "list", supportedReasoningLevels: nil,
                            inputModalities: ["image"]))
                }, current: { self.token == $0.token },
                open: { request in
                    let wire = self.next
                    self.next = Wire()
                    self.requests.append(request)
                    self.wires.append(wire)
                    return wire
                })
        }
    }

    @Test func idlePingsKeepTheSameConnectionWithoutSendingARequest() async throws {
        let factory = Factory()
        let wire = factory.next
        let lane = factory.lane(keepAlive: .init(interval: .milliseconds(5)))
        defer { lane.close() }
        let id = try await lane.prepare(model: "sample")
        try await wire.pinging.wait()  // Initial upgrade
        try await wire.pinging.wait()  // Idle probe
        try await wire.pinging.wait()  // Still alive
        let next = try await lane.prepare(model: "sample")
        #expect(next == id && factory.requests.count == 1 && wire.sent.isEmpty)
    }

    @Test func lostIdlePongRetiresOnlyTheStaleSocketAndNeverReplays() async throws {
        let factory = Factory()
        let wire = factory.next
        let lane = factory.lane(keepAlive: .init(interval: .milliseconds(5), timeout: .milliseconds(10)))
        defer { lane.close() }
        let id = try await lane.prepare(model: "sample")
        try await lane.send(Data("first".utf8), connection: id)
        wire.holdPing = true
        try await wire.closing.wait()
        #expect(wire.closed && wire.sent == ["first"] && factory.requests.count == 1)
        let next = try await lane.prepare(model: "sample")
        #expect(next != id && factory.requests.count == 2)
        wire.pong?(.success(()))
        try await lane.send(Data("second".utf8), connection: next)
        #expect(factory.wires.last?.sent == ["second"])
    }

    @Test func lateIdlePingFailureDoesNotAbortNewTraffic() async throws {
        let factory = Factory()
        let wire = factory.next
        let lane = factory.lane(keepAlive: .init(interval: .milliseconds(5)))
        defer { lane.close() }
        let id = try await lane.prepare(model: "sample")
        try await wire.pinging.wait()
        wire.holdPing = true
        try await wire.pinging.wait()
        try await lane.send(Data("new".utf8), connection: id)
        wire.pong?(.failure(URLError(.timedOut)))
        try await wire.pinging.wait()
        #expect(!wire.closed && wire.sent == ["new"])
    }

    @Test func warmupIsSharedAndOnlyPingsWhileOneWaiterCancels() async throws {
        let factory = Factory()
        let socket = factory.next
        let lane = factory.lane()
        defer { lane.close() }
        socket.holdPing = true
        let first = Task { try await lane.prepare(model: "sample") }
        try await socket.pinging.wait()
        let joining = Signal()
        let second = Task {
            joining.notify()
            return try await lane.prepare(model: "sample")
        }
        try await joining.wait()
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        socket.pong?(.success(()))
        let id = try await second.value
        let reused = try await lane.prepare(model: "sample")
        #expect(reused == id && socket.pings == 1 && socket.sent.isEmpty)
        #expect(factory.requests.count == 1)
        let request = try #require(factory.requests.first)
        #expect(request.url?.absoluteString == "wss://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample")
        #expect(request.httpBody == nil)
    }

    @Test func steeringCanWriteDuringReadWithoutStartingASecondReader() async throws {
        let factory = Factory()
        let wire = factory.next
        let lane = factory.lane()
        defer { lane.close() }
        let id = try await lane.prepare(model: "sample")
        try await lane.send(Data("create".utf8), connection: id)
        let read = Task { try await lane.receive(connection: id) }
        try await wire.reading.wait()
        await #expect(throws: VoiceServiceError.unavailable) { try await lane.receive(connection: id) }
        try await lane.send(Data("steer".utf8), connection: id)
        let data = Data("reply".utf8)
        wire.packet?(.success(data))
        let result = try await read.value
        #expect(wire.sent == ["create", "steer"] && result == data && !wire.closed)
    }

    @Test func tokenAndModelChangesOrStaleConnectionsReplaceTheID() async throws {
        let factory = Factory()
        let lane = factory.lane()
        defer { lane.close() }
        let first = try await lane.prepare(model: "sample")
        factory.token = "rotated"
        let second = try await lane.prepare(model: "sample")
        let third = try await lane.prepare(model: "other")
        factory.wires.last?.usable = false
        let last = try await lane.prepare(model: "other")
        #expect(Set([first, second, third, last]).count == 4)
        #expect(factory.wires.count == 4 && factory.wires.dropLast().allSatisfy(\.closed))
        #expect(factory.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer rotated")
        await #expect(throws: CancellationError.self) { try await lane.send(Data([65]), connection: third) }
        factory.token = "revoked"
        await #expect(throws: VoiceServiceError.expired) { try await lane.send(Data([65]), connection: last) }
        #expect(factory.wires.allSatisfy { $0.closed && $0.sent.isEmpty })
    }

    @Test func closeOrTaskCancellationUnblocksReadAndLatePacketCannotRetireSuccessor() async throws {
        for cancel in [true, false] {
            let factory = Factory()
            let retired = factory.next
            let lane = factory.lane()
            defer { lane.close() }
            let first = try await lane.prepare(model: "sample")
            let read = Task { try await lane.receive(connection: first) }
            try await retired.reading.wait()
            if cancel { read.cancel() } else { lane.close() }
            await #expect(throws: CancellationError.self) { try await read.value }
            let replacement = factory.next
            let second = try await lane.prepare(model: "sample")
            retired.packet?(.failure(URLError(.networkConnectionLost)))
            try await lane.send(Data([65]), connection: second)
            #expect(first != second && retired.closed && !replacement.closed && replacement.sent == ["A"])
        }
    }

    @Test func stalledReadOrUncertainSendFailsWithoutReplay() async throws {
        let factory = Factory()
        let lane = factory.lane(readTimeout: .milliseconds(5))
        defer { lane.close() }
        let first = try await lane.prepare(model: "sample")
        await #expect(throws: VoiceServiceError.timeout) { try await lane.receive(connection: first) }
        let wire = factory.next
        wire.sendError = URLError(.networkConnectionLost)
        let next = try await lane.prepare(model: "sample")
        await #expect(throws: VoiceServiceError.network) { try await lane.send(Data([65]), connection: next) }
        #expect(wire.closed && wire.sent == ["A"] && factory.wires.count == 2)
        _ = try await lane.prepare(model: "sample")
        #expect(factory.wires.last?.sent.isEmpty == true)
    }

    @Test func failedHandshakeIsSanitizedAndNeverSendsContent() async throws {
        let factory = Factory()
        let lane = factory.lane()
        defer { lane.close() }
        factory.next.status = 429
        await #expect(throws: VoiceServiceError.limit) { try await lane.prepare(model: "sample") }
        #expect(factory.wires.count == 1 && factory.wires[0].closed && factory.wires[0].sent.isEmpty)
    }
}
