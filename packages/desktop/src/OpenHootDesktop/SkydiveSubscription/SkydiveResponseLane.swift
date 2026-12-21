import Foundation

@MainActor protocol SkydivePingWire: AnyObject {
    var usable: Bool { get }
    func ping(_ reply: @escaping @Sendable (Result<Void, Error>) -> Void)
    func close()
}

/// One sleeper per open socket. Pings carry no inference data and never compete
/// with a pending response. A late pong cannot invalidate a newer exchange.
@MainActor struct SkydiveSocketKeepAlive {
    var interval: Duration = .seconds(8)
    var timeout: Duration = .seconds(3)

    func monitor(
        _ wire: any SkydivePingWire, current: @escaping () -> Bool,
        idleSince: @escaping () -> ContinuousClock.Instant?
    ) -> Task<Void, Never> {
        Task { [weak wire] in
            var delay = interval
            while !Task.isCancelled {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let wire, !Task.isCancelled else { return }
                delay = interval
                guard let last = idleSince() else { continue }
                guard current(), wire.usable else {
                    wire.close()
                    return
                }
                let elapsed = last.duration(to: .now)
                if elapsed < interval {
                    delay = interval - elapsed
                    continue
                }
                let alive = await probe(wire)
                if !alive, !Task.isCancelled, idleSince() == last {
                    wire.close()
                    return
                }
            }
        }
    }

    private func probe(_ wire: any SkydivePingWire) async -> Bool {
        let (events, signal) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let deadline = Task {
            try await Task.sleep(for: timeout)
            signal.finish()
        }
        defer {
            deadline.cancel()
            signal.finish()
        }
        wire.ping { result in signal.yield((try? result.get()) != nil) }
        var iterator = events.makeAsyncIterator()
        return await iterator.next() == true
    }
}

/// URLSession needs an outstanding receive to process idle Pong frames. Start
/// before the first handshake ping, then apply backpressure at one unread packet.
@MainActor final class SkydiveSocketReader {
    typealias Reply = @MainActor @Sendable (Result<Data, Error>) -> Void

    private enum State {
        case reading(Reply?)
        case buffered(Data)
        case ended(Error)
    }

    private let read: (@escaping Reply) -> Void
    private var state = State.reading(nil)

    init(_ read: @escaping (@escaping Reply) -> Void) {
        self.read = read
        start()
    }

    var ended: Bool {
        if case .ended = state { return true }
        return false
    }

    func receive(_ reply: @escaping Reply) {
        switch state {
        case .reading(nil): state = .reading(reply)
        case .reading(.some): reply(.failure(VoiceServiceError.unavailable))
        case .buffered(let data):
            start()
            reply(.success(data))
        case .ended(let error): reply(.failure(error))
        }
    }

    func close() {
        let previous = state
        state = .ended(CancellationError())
        if case .reading(let reply) = previous { reply?(.failure(CancellationError())) }
    }

    private func start() {
        state = .reading(nil)
        read { [weak self] result in self?.received(result) }
    }

    private func received(_ result: Result<Data, Error>) {
        guard case .reading(let reply) = state else { return }
        switch result {
        case .failure(let error): state = .ended(error)
        case .success(let data):
            guard reply != nil else {
                state = .buffered(data)
                return
            }
            start()
        }
        reply?(result)
    }
}

/// One authenticated WebSocket. The caller owns response IDs, event parsing and any
/// conversation state. A new connection ID invalidates all work on the previous one.
@MainActor
final class SkydiveResponseLane {
    typealias Reply<T: Sendable> = @Sendable (Result<T, Error>) -> Void

    @MainActor protocol Wire: SkydivePingWire {
        var status: Int? { get }
        func send(_ text: String, reply: @escaping Reply<Void>)
        func receive(_ reply: @escaping Reply<Data>)
    }

    private enum Operation { case ping, send, receive }

    @MainActor private final class Link {
        let id = UUID()
        let owner: ChatGPTPlan.Session
        let wire: any Wire
        var lastUsed = ContinuousClock.now
        var pending: [Operation: () -> Void] = [:]
        var heartbeat: Task<Void, Never>?
        var output = SkydiveResponseOutput()

        init(_ owner: ChatGPTPlan.Session, _ wire: any Wire) {
            self.owner = owner
            self.wire = wire
        }

        func close() {
            heartbeat?.cancel()
            for cancel in pending.values { cancel() }
            pending.removeAll()
            wire.close()
        }
    }

    private struct Opening {
        let model: String
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: AsyncStream<Result<UUID, Error>>.Continuation] = [:]
    }

    private let authenticate: (String) async throws -> ChatGPTPlan.Session
    private let current: (ChatGPTPlan.Session) -> Bool
    private let open: (URLRequest) -> any Wire
    private let readTimeout: Duration
    private let keepAlive: SkydiveSocketKeepAlive
    private var link: Link?
    private var opening: Opening?

    convenience init(plan: ChatGPTPlan = .shared) {
        self.init(
            authenticate: { try await plan.session(model: $0) },
            current: { plan.isCurrent($0) }, open: { WebSocket($0, maximumPacket: Self.maximumPacket) })
    }

    init(
        readTimeout: Duration = .seconds(60), keepAlive: SkydiveSocketKeepAlive = .init(),
        authenticate: @escaping (String) async throws -> ChatGPTPlan.Session,
        current: @escaping (ChatGPTPlan.Session) -> Bool, open: @escaping (URLRequest) -> any Wire
    ) {
        self.readTimeout = readTimeout
        self.keepAlive = keepAlive
        self.authenticate = authenticate
        self.current = current
        self.open = open
    }

    /// Concurrent warmup and foreground callers can share authentication and the first pong.
    /// Cancelling one waiter must not cancel the other's connection.
    func prepare(model: String) async throws -> UUID {
        try Task.checkCancellation()
        guard !model.isEmpty else { throw VoiceServiceError.models }
        if let opening, opening.model != model { close() }
        if opening == nil {
            let id = UUID()
            let task = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let result: Result<UUID, Error>
                do { result = .success(try await connect(model)) } catch { result = .failure(Self.sanitized(error)) }
                guard let request = opening, request.id == id else { return }
                opening = nil
                for waiter in request.waiters.values { waiter.yield(result) }
            }
            opening = Opening(model: model, id: id, task: task)
        }
        let waiter = UUID()
        let (events, signal) = AsyncStream<Result<UUID, Error>>.makeStream()
        opening?.waiters[waiter] = signal
        defer {
            signal.finish()
            if opening?.waiters.removeValue(forKey: waiter) != nil, opening?.waiters.isEmpty == true {
                opening?.task.cancel()
                opening = nil
                if link?.pending[.ping] != nil { retire() }
            }
        }
        var iterator = events.makeAsyncIterator()
        guard let result = await iterator.next(), !Task.isCancelled else { throw CancellationError() }
        return try require(result.get()).id
    }

    private func connect(_ model: String) async throws -> UUID {
        // ChatGPTPlan coalesces expiring-token refresh across all lanes.
        let owner = try await authenticate(model)
        try Task.checkCancellation()
        guard owner.model.slug == model, current(owner) else { throw VoiceServiceError.expired }
        if let link, current(link.owner), link.owner.client == owner.client, link.owner.model.slug == model,
            link.owner.token == owner.token, link.wire.usable
        {
            return link.id
        }
        retire()
        var request = VoiceHTTP.request(URL(string: "wss://api.openai.com/v1/responses")!, token: owner.token)
        request.timeoutInterval = 70
        let next = Link(owner, open(request))
        link = next
        try await transact(.ping, next, timeout: .seconds(5)) { next.wire.ping($0) }
        next.heartbeat = keepAlive.monitor(
            next.wire, current: { [weak self] in self?.current(owner) == true },
            idleSince: { [weak next] in
                guard let next, next.pending.isEmpty else { return nil }
                return next.lastUsed
            })
        return next.id
    }

    func send(_ payload: Data, connection: UUID) async throws {
        let target = try require(connection)
        guard !payload.isEmpty, payload.count <= Self.maximumPacket, let text = String(data: payload, encoding: .utf8)
        else { throw VoiceServiceError.format }
        try await transact(.send, target, timeout: .seconds(15)) { target.wire.send(text, reply: $0) }
    }

    func receive(connection: UUID) async throws -> Data {
        // A peer can close immediately after sending its last valid packet.
        // Drain that packet or surface the reader's original error.
        let target = try require(connection, reading: true)
        let packet = try await transact(.receive, target, timeout: readTimeout) { target.wire.receive($0) }
        do { return try target.output.receive(packet) } catch {
            retire()
            throw VoiceServiceError.format
        }
    }

    func close(connection: UUID? = nil) {
        if let connection, link?.id != connection { return }
        opening?.task.cancel()
        if let opening { for waiter in opening.waiters.values { waiter.finish() } }
        opening = nil
        retire()
    }

    private func retire() {
        link?.close()
        link = nil
    }

    private func require(_ id: UUID, reading: Bool = false) throws -> Link {
        try Task.checkCancellation()
        guard let link, link.id == id else { throw CancellationError() }
        guard current(link.owner) else {
            retire()
            throw VoiceServiceError.expired
        }
        guard reading || link.wire.usable else {
            let error = link.wire.status.map(VoiceServiceError.status) ?? .network
            retire()
            throw error
        }
        return link
    }

    /// Keep one reader and one writer independent. A lost callback cannot keep either
    /// caller suspended after close, cancellation or timeout. Never replay a write.
    private func transact<T: Sendable>(
        _ operation: Operation, _ target: Link, timeout: Duration,
        start: (@escaping Reply<T>) -> Void
    ) async throws -> T {
        guard target.pending[operation] == nil else { throw VoiceServiceError.unavailable }
        let (events, signal) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        target.pending[operation] = { signal.finish() }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            signal.yield(.failure(VoiceServiceError.timeout))
        }
        defer {
            signal.finish()
            deadline.cancel()
            target.pending[operation] = nil
        }
        start { signal.yield($0) }
        do {
            var iterator = events.makeAsyncIterator()
            guard let result = await iterator.next(), !Task.isCancelled, link === target else {
                throw CancellationError()
            }
            let value = try result.get()
            _ = try require(target.id, reading: operation == .receive)
            target.lastUsed = .now
            return value
        } catch {
            guard link === target else { throw Self.sanitized(error) }
            let status = target.wire.status
            retire()
            if let status, !(error is CancellationError) { throw VoiceServiceError.status(status) }
            throw Self.sanitized(error)
        }
    }

    private static func sanitized(_ error: Error) -> Error {
        if error is CancellationError { return CancellationError() }
        return VoiceServiceError.failure(error)
    }

    private nonisolated static let maximumPacket = 12 * 1024 * 1024

    final class WebSocket: Wire, SkydiveResponsesSocket.Wire {
        private let task: URLSessionWebSocketTask
        private let reader: SkydiveSocketReader
        var usable: Bool { !reader.ended && task.state == .running && task.error == nil && task.closeCode == .invalid }
        var status: Int? {
            guard let code = (task.response as? HTTPURLResponse)?.statusCode, code >= 300 else { return nil }
            return code
        }

        init(_ request: URLRequest, maximumPacket: Int) {
            // The shared ephemeral session rejects redirects including during upgrade.
            task = VoiceHTTP.session.webSocketTask(with: request)
            task.maximumMessageSize = maximumPacket
            task.resume()
            reader = SkydiveSocketReader { [task] reply in
                task.receive { result in
                    let packet: Result<Data, Error> = result.flatMap { message in
                        switch message {
                        case .data(let bytes): return .success(bytes)
                        case .string(let text): return .success(Data(text.utf8))
                        @unknown default: return .failure(VoiceServiceError.format)
                        }
                    }
                    Task { @MainActor in reply(packet) }
                }
            }
        }

        func ping(_ reply: @escaping Reply<Void>) {
            task.sendPing { error in reply(error.map { .failure($0) } ?? .success(())) }
        }

        func send(_ text: String, reply: @escaping Reply<Void>) {
            task.send(.string(text)) { error in reply(error.map { .failure($0) } ?? .success(())) }
        }

        func send(_ text: String) async throws { try await task.send(.string(text)) }

        func receive(_ reply: @escaping Reply<Data>) { reader.receive(reply) }

        func receive() async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                reader.receive { continuation.resume(with: $0) }
            }
        }

        func close() {
            reader.close()
            task.cancel()
        }
        deinit { task.cancel() }
    }
}
