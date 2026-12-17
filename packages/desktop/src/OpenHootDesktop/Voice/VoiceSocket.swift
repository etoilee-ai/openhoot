import CryptoKit
import Foundation

/// Only the desktop holds the authenticated connection. One consumer reads one response
/// at a time. Retiring the wire on cancellation also discards buffered late events.
protocol VoiceWire: AnyObject, Sendable {
    func ping(_ completion: @escaping @Sendable (Error?) -> Void)
    func send(_ payload: String) async throws
    func receive() async throws -> String
    func close()
}

final class VoiceWebSocket: VoiceWire {
    private let task: URLSessionWebSocketTask

    init(_ request: URLRequest) {
        task = VoiceHTTP.session.webSocketTask(with: request)
        task.maximumMessageSize = 12 * 1024 * 1024
        task.resume()
    }

    func ping(_ completion: @escaping @Sendable (Error?) -> Void) {
        task.sendPing(pongReceiveHandler: completion)
    }

    func send(_ payload: String) async throws { try await task.send(.string(payload)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let value): return value
        case .data(let data):
            guard let value = String(data: data, encoding: .utf8) else { throw VoiceServiceError.format }
            return value
        @unknown default: throw VoiceServiceError.format
        }
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }
}

@MainActor
final class VoiceSocket {
    private struct Cursor {
        let chain: UUID
        let response: String
        let call: String
        let depth: Int
        let image: SHA256.Digest?

        /// The local history sheds old pictures. Only continue at the exact receipt
        /// for our last tool, on this wire and in the same revision. Periodically
        /// rebuild from the bounded local history to age out previous screen images.
        func start(in request: VoiceModelRequest) -> Int? {
            guard request.chain == chain, request.judge == nil, request.draft == nil, depth < 10,
                let index = request.input.lastIndex(where: {
                    if case .result = $0 { return true }
                    return false
                }), index > 0, case .result(let id, _, _) = request.input[index], id == call
            else { return nil }
            return index
        }
    }

    private let open: (URLRequest) -> any VoiceWire
    private var socket: (any VoiceWire)?
    private var owner: ChatGPTPlan.Session?
    private var cursor: Cursor?
    private let now: () -> ContinuousClock.Instant
    private let upgradeLimit: Duration
    private var preflight: Task<Void, Error>?
    private var checkedAt: ContinuousClock.Instant?
    private var useHTTPUntil: ContinuousClock.Instant?
    /// A late receive from a discarded wire must not release the next reader's slot.
    private var reader: (id: UUID, flight: VoiceFlight?, started: ContinuousClock.Instant)?
    private struct Drained: Error {}
    var busy: Bool { reader != nil }
    var drainingSince: ContinuousClock.Instant? {
        guard let reader, reader.flight?.retired == true else { return nil }
        return reader.started
    }
    private var connected = false
    var ready: Bool { available && connected }
    /// Race only idle handshakes belonging to this session.
    func opening(for session: ChatGPTPlan.Session) -> Task<Void, Error>? {
        guard !busy, !ready, available, owner?.client == session.client, owner?.token == session.token,
            owner?.model.slug == session.model.slug
        else { return nil }
        return preflight
    }
    var available: Bool {
        guard socket != nil, let checkedAt else { return false }
        return checkedAt.duration(to: now()) < .seconds(25)
    }
    private var textFormatAvailable = true

    convenience init(open: @escaping (URLRequest) -> any VoiceWire = { VoiceWebSocket($0) }) {
        self.init(now: { .now }, open: open)
    }

    init(
        now: @escaping () -> ContinuousClock.Instant, upgradeLimit: Duration = .seconds(5),
        open: @escaping (URLRequest) -> any VoiceWire
    ) {
        self.now = now
        self.upgradeLimit = upgradeLimit
        self.open = open
    }

    func close() {
        reader = nil
        preflight?.cancel()
        preflight = nil
        socket?.close()
        socket = nil
        cursor = nil
        owner = nil
        connected = false
        checkedAt = nil
        useHTTPUntil = nil
        textFormatAvailable = true
    }

    /// Start the authenticated upgrade during local speech. No response.create,
    /// pictures, utterances or tools go out until there is actual work.
    func prepare(_ session: ChatGPTPlan.Session) {
        // Speech can start in the middle of a long response. Never retire a
        // reader from preflight, even if its last successful pong has aged out.
        guard !busy else { return }
        // Do not issue a second ping on an idle URLSession socket. A stale wire can
        // be retired safely here because no inference event has been sent yet.
        if socket != nil, owner?.client == session.client, owner?.token == session.token,
            owner?.model.slug == session.model.slug, let checkedAt, checkedAt.duration(to: now()) < .seconds(25)
        {
            return
        }
        close()
        let url = URL(string: "wss://api.openai.com/v1/responses")!
        var upgrade = VoiceHTTP.request(url, token: session.token)
        upgrade.timeoutInterval = 70
        let wire = open(upgrade)
        socket = wire
        owner = session
        checkedAt = now()
        preflight = Task { [weak self, upgradeLimit] in
            try Task.checkCancellation()
            let start = ContinuousClock.now
            // Cancel and late pong callbacks can both arrive during teardown.
            // Buffer just the first result and never resume a continuation twice.
            let (results, signal) = AsyncStream<Result<Void, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
            let deadline = Task {
                do { try await Task.sleep(for: upgradeLimit) } catch { return }
                signal.yield(.failure(VoiceServiceError.timeout))
            }
            defer {
                deadline.cancel()
                signal.finish()
            }
            wire.ping { error in
                if let error { signal.yield(.failure(error)) } else { signal.yield(.success(())) }
            }
            var next = results.makeAsyncIterator()
            guard let result = await next.next() else { throw CancellationError() }
            try Task.checkCancellation()
            try result.get()
            if self?.socket === wire { self?.connected = true }
            VoiceDiagnostics.record("socket_ready", since: start)
        }
    }

    private nonisolated static func encode(
        _ request: VoiceModelRequest, model: ChatGPTModel, parent: Cursor?, start: Int
    ) async throws -> (String, SHA256.Digest?) {
        var outgoing = request
        var image: SHA256.Digest?
        // Omit duplicate bytes only when that exact image is already in the parent.
        // Keep the fresh native receipt, including its current view ID. Reconnects,
        // stale parents and HTTP always rebuild from the untouched local request.
        if let index = request.input.indices.last,
            case .result(let call, let text, let pictures) = request.input[index],
            pictures.count == 1
        {
            image = SHA256.hash(data: pictures[0].data)
            if request.step == nil, pictures[0].view == nil, image == parent?.image {
                outgoing.input[index] = .result(
                    call: call,
                    text: text + "\nPicture unchanged since the preceding tool result. Use only the new view ID.",
                    pictures: [])
            }
        }
        let data = try outgoing.body(model: model, transport: .socket(previous: parent?.response, start: start))
        return (String(decoding: data, as: UTF8.self), image)
    }

    /// nil permits HTTP only before an inference event could have been submitted.
    func respond(
        _ request: VoiceModelRequest, session: ChatGPTPlan.Session,
        progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion? {
        try Task.checkCancellation()
        guard !busy else { throw VoiceServiceError.unavailable }
        if let useHTTPUntil, .now < useHTTPUntil { return nil }
        prepare(session)
        guard let wire = socket else { throw VoiceServiceError.network }
        let started = ContinuousClock.now
        let id = UUID()
        reader = (id, request.flight, started)
        defer { if reader?.id == id { reader = nil } }
        var timedOut = false
        let timer = Task {
            do { try await Task.sleep(for: .seconds(65)) } catch { return }
            guard reader?.id == id else { return }
            timedOut = true
            wire.close()
        }
        defer { timer.cancel() }
        let opening = preflight
        do {
            return try await withTaskCancellationHandler {
                if let opening {
                    do {
                        try await opening.value
                    } catch {
                        try Task.checkCancellation()
                        guard reader?.id == id, socket === wire, !timedOut else { throw VoiceServiceError.timeout }
                        if VoiceServiceError.failure(error) == .secureConnection {
                            throw VoiceServiceError.secureConnection
                        }
                        close()
                        VoiceDiagnostics.record("socket_upgrade_failed", since: started)
                        useHTTPUntil = .now + .seconds(30)
                        return nil
                    }
                    try Task.checkCancellation()
                    guard reader?.id == id, socket === wire else { throw VoiceServiceError.disconnected }
                    preflight = nil
                }
                var start = request.independentFrame && session.model.isTerra ? nil : cursor?.start(in: request)
                var turn = request
                if !textFormatAvailable { turn.structuredDirective = false }
                var corrected = false
                while true {
                    let parent = start == nil ? nil : cursor
                    let (payload, image) = try await Self.encode(
                        turn, model: session.model, parent: parent, start: start ?? 0)
                    try Task.checkCancellation()
                    guard reader?.id == id, socket === wire, !timedOut else { throw VoiceServiceError.timeout }
                    guard request.flight?.retired != true else { throw CancellationError() }
                    try await wire.send(payload)
                    try Task.checkCancellation()
                    guard reader?.id == id, socket === wire, !timedOut else { throw VoiceServiceError.timeout }
                    request.flight?.sent()
                    if let picture = request.surface {
                        VoiceDiagnostics.record(
                            request.step == nil ? "view_request" : "step_request", since: started,
                            count: 1, bytes: picture.data.count)
                    }
                    VoiceDiagnostics.record(
                        "socket_sent", since: started, count: parent?.depth ?? 0, bytes: payload.utf8.count)
                    let direct = request.directive(for: session.model)
                    if direct != nil { VoiceDiagnostics.record("terra_direct_none") }
                    if let channel = turn.lineTurn, let direct {
                        var lines = VoiceLineEvents(channel, directive: direct)
                        cursor = nil
                        var discarded = 0
                        while true {
                            let frame = try await wire.receive()
                            try Task.checkCancellation()
                            guard reader?.id == id, socket === wire, !timedOut else { throw VoiceServiceError.timeout }
                            if request.flight?.retired == true {
                                // The old decoder may hold a partial instruction. Do not parse
                                // any more text or deliver a terminal reply to the retired turn.
                                discarded += frame.utf8.count
                                guard discarded < 12 * 1024 * 1024,
                                    let event = try JSONSerialization.jsonObject(with: Data(frame.utf8))
                                        as? [String: Any],
                                    let type = event["type"] as? String, event["error"] == nil,
                                    !["error", "response.failed", "response.incomplete"].contains(type)
                                else { throw CancellationError() }
                                if type == "response.completed" {
                                    checkedAt = now()
                                    VoiceDiagnostics.record("retired_response_drained", since: started)
                                    throw Drained()
                                }
                                continue
                            }
                            if let result = try lines.read(frame) {
                                checkedAt = now()
                                VoiceDiagnostics.record("line_complete", since: started, tool: result.name)
                                return result
                            }
                        }
                    }
                    var events = VoiceEventStream(directive: direct)
                    var next = ContinuousClock.now
                    var shown = ""
                    while true {
                        let line = try await wire.receive()
                        try Task.checkCancellation()
                        guard reader?.id == id, socket === wire, !timedOut else { throw VoiceServiceError.timeout }
                        let result: VoiceCompletion?
                        do {
                            result = try events.read(line, socket: true)
                        } catch {
                            guard request.flight?.retired != true else { throw CancellationError() }
                            // Only an explicit format rejection before generation permits
                            // removing the wire constraint. The local grammar remains strict.
                            if direct != nil, events.rejectedFormat, textFormatAvailable,
                                turn.structuredDirective ?? (turn.step == nil)
                            {
                                textFormatAvailable = false
                                turn.structuredDirective = false
                                VoiceDiagnostics.record("text_format_rejected")
                                break
                            }
                            // A fully received but unusable direction issued no input. Ask
                            // for a constrained decision once. Never act on the bad text.
                            if events.malformedDirective, turn.step != nil, textFormatAvailable,
                                !corrected, turn.structuredDirective != true
                            {
                                corrected = true
                                turn.structuredDirective = true
                                cursor = nil
                                start = nil
                                VoiceDiagnostics.record("constrain_direction")
                                break
                            }
                            // Only a complete, rejected proposal is safe to replace. None
                            // of its commands have reached the device or the transcript.
                            if events.malformedDirective, direct != nil, turn.step == nil,
                                turn.draft == nil, !corrected
                            {
                                corrected = true
                                turn.repairDirective = true
                                cursor = nil
                                start = nil
                                break
                            }
                            // A missing parent is an explicit refusal before generation.
                            // Rebuild the input exactly once. Never retry a dropped stream.
                            guard events.missingParent, start != nil else { throw error }
                            VoiceDiagnostics.record("missing_parent")
                            cursor = nil
                            start = nil
                            break
                        }
                        if request.flight?.retired == true {
                            if result != nil {
                                checkedAt = now()
                                cursor = nil
                                VoiceDiagnostics.record("retired_response_drained", since: started)
                                return result
                            }
                            continue
                        }
                        if events.text != shown && (result != nil || .now >= next) {
                            if shown.isEmpty { VoiceDiagnostics.record("first_progress", since: started) }
                            shown = events.text
                            progress(shown)
                            next = .now + .milliseconds(75)
                        }
                        if let result {
                            VoiceDiagnostics.record("socket_complete", since: started, tool: result.name)
                            checkedAt = now()
                            cursor = nil
                            if result.following.isEmpty, let chain = request.chain, let response = events.responseID,
                                request.draft == nil, request.judge == nil
                            {
                                cursor = Cursor(
                                    chain: chain, response: response, call: result.callID,
                                    depth: (parent?.depth ?? 0) + 1, image: image)
                            }
                            return result
                        }
                    }
                }
            } onCancel: {
                opening?.cancel()
                wire.close()
            }
        } catch is Drained {
            // A complete envelope leaves the socket reusable with no parent cursor.
            throw CancellationError()
        } catch {
            guard reader?.id == id else { throw CancellationError() }
            VoiceDiagnostics.record("socket_closed", since: started, count: Task.isCancelled ? 1 : 0)
            if socket === wire { close() }
            try Task.checkCancellation()
            if timedOut { throw VoiceServiceError.timeout }
            throw VoiceServiceError.failure(error, receiving: true)
        }
    }
}
