import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import OpenHootApplication
import OpenHootContracts
import OpenHootSupport

private let maximumMessageBytes = 1024 * 1024

private func allowedOrigin(_ headers: HTTPHeaders) -> Bool {
    let origins = headers["origin"]
    guard !origins.isEmpty else { return true }
    guard origins.count == 1, let url = URL(string: origins[0]),
        url.scheme == "http" || url.scheme == "https"
    else { return false }
    return url.host == "127.0.0.1" || url.host?.lowercased() == "localhost"
}

private func allowedLocalRequest(_ request: HTTPRequestHead) -> Bool {
    guard request.headers["host"].count == 1,
        let host = request.headers["host"].first,
        let local = URL(string: "http://" + host),
        ["127.0.0.1", "localhost"].contains(local.host?.lowercased() ?? ""),
        local.user == nil, local.password == nil, local.path.isEmpty, local.query == nil, local.fragment == nil,
        request.headers["sec-fetch-site"].first != "cross-site"
    else { return false }
    let origins = request.headers["origin"]
    guard !origins.isEmpty else { return true }
    guard origins.count == 1, let origin = URL(string: origins[0]) else { return false }
    return origin.scheme == "http" && origin.host == local.host && origin.port == local.port
}

package typealias ResultToolRequest = @MainActor @Sendable (String, String?, Data) -> (Int, Data)

/// The listener and every accepted connection have one shutdown owner.
@MainActor
package final class CoreServer {
    private let engine: CoreEngine
    private let resultTool: ResultToolRequest?
    private let port: Int
    private let localToken: String?
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let connections = Connections()
    private var listener: (any Channel)?
    private var stopped = false

    package var listeningPort: Int? { listener?.localAddress?.port }

    package init(engine: CoreEngine, port: Int, localToken: String? = nil, resultTool: ResultToolRequest? = nil) {
        self.resultTool = resultTool
        self.engine = engine
        self.port = port
        self.localToken = localToken
    }

    package func start() async throws {
        guard listener == nil, !stopped else {
            throw CoreFailure("Native server already started or stopped")
        }
        let engine = engine
        let resultTool = resultTool
        let connections = connections
        let localToken = localToken
        listener = try await ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 32)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { channel in
                connections.add(channel)
                return channel.eventLoop.makeCompletedFuture {
                    let http = HTTPHandler(engine: engine, resultTool: resultTool, localToken: localToken)
                    let upgrader = NIOWebSocketServerUpgrader(
                        maxFrameSize: maximumMessageBytes,
                        shouldUpgrade: { channel, request in
                            let permitted =
                                request.uri == "/openhoot" && allowedOrigin(request.headers)
                                && (localToken == nil || request.headers["x-openhoot-local-token"] == [localToken!])
                            return channel.eventLoop.makeSucceededFuture(
                                permitted ? HTTPHeaders() : nil)
                        },
                        upgradePipelineHandler: { channel, _ in
                            channel.eventLoop.makeCompletedFuture {
                                try channel.pipeline.syncOperations.addHandlers([
                                    NIOWebSocketFrameAggregator(
                                        minNonFinalFragmentSize: 1,
                                        maxAccumulatedFrameCount: 1024,
                                        maxAccumulatedFrameSize: maximumMessageBytes
                                    ),
                                    WebSocketHandler(engine: engine),
                                ])
                            }
                        }
                    )
                    let upgrade: NIOHTTPServerUpgradeConfiguration = (
                        upgraders: [upgrader],
                        completionHandler: { context in
                            context.pipeline.removeHandler(http, promise: nil)
                        }
                    )
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline(
                        withServerUpgrade: upgrade)
                    try channel.pipeline.syncOperations.addHandler(http)
                }
            }
            .bind(host: "127.0.0.1", port: port)
            .get()
    }

    package func stop() async {
        guard !stopped else { return }
        stopped = true
        try? await listener?.close().get()
        for channel in connections.takeForShutdown() { try? await channel.close().get() }
        try? await group.shutdownGracefully()
    }
}

/// NIO calls initializers on its event loop; shutdown snapshots them on the main actor.
private final class Connections: @unchecked Sendable {
    private let lock = NSLock()
    private var channels: [ObjectIdentifier: any Channel] = [:]
    private var stopped = false

    package func add(_ channel: any Channel) {
        lock.lock()
        let close = stopped
        if !close { channels[ObjectIdentifier(channel)] = channel }
        lock.unlock()
        if close {
            channel.close(promise: nil)
            return
        }
        channel.closeFuture.whenComplete { [weak self, weak channel] _ in
            guard let self, let channel else { return }
            self.lock.lock()
            self.channels.removeValue(forKey: ObjectIdentifier(channel))
            self.lock.unlock()
        }
    }

    package func takeForShutdown() -> [any Channel] {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        let result = Array(channels.values)
        channels.removeAll()
        return result
    }
}

/// All mutable handler state stays on the channel event loop. Only Data crosses to the core actor.
private final class HTTPHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    package typealias InboundIn = HTTPServerRequestPart
    package typealias OutboundOut = HTTPServerResponsePart
    private let engine: CoreEngine
    private var head: HTTPRequestHead?
    private var body = Data()
    private var responding = false

    private let resultTool: ResultToolRequest?
    private let localToken: String?
    package init(engine: CoreEngine, resultTool: ResultToolRequest?, localToken: String?) {
        self.engine = engine
        self.resultTool = resultTool
        self.localToken = localToken
    }

    package func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !responding else { return }
        switch unwrapInboundIn(data) {
        case .head(let request):
            guard head == nil else {
                context.close(promise: nil)
                return
            }
            head = request
            if request.uri == "/mcp/result-page",
                !request.headers["origin"].isEmpty
                    || request.headers["host"] != ["127.0.0.1:\(context.channel.localAddress?.port ?? 0)"]
            {
                responding = true
                Self.respond(context.channel, status: 403, body: Data(), contentType: "application/json")
                return
            }
            let modelCatalog = request.uri.hasPrefix("/api/models/intent/")
            if modelCatalog, let localToken, request.headers["x-openhoot-local-token"] != [localToken] {
                responding = true
                Self.respond(context.channel, status: 403, body: Data(), contentType: "application/json")
                return
            }
            if modelCatalog || request.uri.hasPrefix("/api/diagnostics/"), !allowedLocalRequest(request) {
                responding = true
                Self.respond(
                    context.channel, status: 403, body: Data("{\"error\":\"Origin refused\"}".utf8),
                    contentType: "application/json")
                return
            }
            if request.method == .POST && !allowedOrigin(request.headers) {
                responding = true
                Self.respond(
                    context.channel, status: 403, body: Data("{\"error\":\"Origin refused\"}".utf8),
                    contentType: "application/json")
            }
        case .body(var bytes):
            guard body.count + bytes.readableBytes <= maximumMessageBytes else {
                responding = true
                Self.respond(
                    context.channel, status: 413,
                    body: Data("{\"error\":\"Request too large\"}".utf8),
                    contentType: "application/json")
                return
            }
            body.append(contentsOf: bytes.readBytes(length: bytes.readableBytes) ?? [])
        case .end:
            guard let head else {
                context.close(promise: nil)
                return
            }
            responding = true
            let channel = context.channel
            let method = head.method.rawValue
            let path = head.uri
            let body = body
            if path == "/mcp/result-page", let resultTool {
                let authorization =
                    head.headers["authorization"].count == 1 ? head.headers.first(name: "authorization") : nil
                Task { @MainActor in
                    let (status, data) = resultTool(method, authorization, body)
                    Self.respond(channel, status: status, body: data, contentType: "application/json")
                }
                return
            }
            let engine = engine
            Task { @MainActor in
                let (status, data, type) = await CoreHTTPRouter(engine: engine).request(
                    method: method, path: path, body: body)
                Self.respond(channel, status: status, body: data, contentType: type)
            }
        }
    }

    private static func respond(
        _ channel: any Channel, status: Int, body: Data, contentType: String
    ) {
        channel.eventLoop.execute {
            guard channel.isActive else { return }
            var headers = HTTPHeaders()
            headers.add(name: "Content-Type", value: contentType)
            headers.add(name: "Content-Length", value: String(body.count))
            headers.add(name: "Connection", value: "close")
            headers.add(name: "Cache-Control", value: "no-store")
            headers.add(name: "X-Content-Type-Options", value: "nosniff")
            headers.add(name: "X-Frame-Options", value: "DENY")
            headers.add(name: "Referrer-Policy", value: "no-referrer")
            if contentType.hasPrefix("text/html") {
                headers.add(
                    name: "Content-Security-Policy",
                    value:
                        "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
                )
            }
            let head = HTTPResponseHead(
                version: .http1_1, status: HTTPResponseStatus(statusCode: status), headers: headers)
            var buffer = channel.allocator.buffer(capacity: body.count)
            buffer.writeBytes(body)
            channel.write(HTTPServerResponsePart.head(head), promise: nil)
            channel.write(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
            channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in
                channel.close(promise: nil)
            }
        }
    }

    package func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}

private enum Incoming: Sendable {
    case text(Data)
    case audio(Data)
}

/// A bounded stream keeps connect, commands, audio and disconnect ordered across executors.
private final class WebSocketHandler: ChannelInboundHandler, @unchecked Sendable {
    package typealias InboundIn = WebSocketFrame
    package typealias OutboundOut = WebSocketFrame
    private let engine: CoreEngine
    private let id = UUID()
    private let stream: AsyncStream<Incoming>
    private let continuation: AsyncStream<Incoming>.Continuation
    private var worker: Task<Void, Never>?

    package init(engine: CoreEngine) {
        self.engine = engine
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(128))
    }

    package func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        let engine = engine
        let id = id
        let stream = stream
        worker = Task { @MainActor in
            engine.subscribe(id: id) { event in
                guard let data = try? JSONEncoder().encode(event) else {
                    channel.close(promise: nil)
                    return
                }
                channel.eventLoop.execute {
                    guard channel.isActive else { return }
                    guard channel.isWritable else {
                        channel.close(promise: nil)
                        return
                    }
                    var buffer = channel.allocator.buffer(capacity: data.count)
                    buffer.writeBytes(data)
                    channel.writeAndFlush(
                        WebSocketFrame(fin: true, opcode: .text, data: buffer), promise: nil)
                }
            }
            defer { engine.disconnect(id: id) }
            for await event in stream {
                guard !Task.isCancelled else { break }
                switch event {
                case .text(let data):
                    if let command = try? JSONDecoder().decode(AppMessage.self, from: data) {
                        engine.send(id: id, command: command)
                    }
                case .audio(let data): engine.audio(id: id, data: data)
                }
            }
        }
    }

    package func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        var bytes = frame.unmaskedData
        guard bytes.readableBytes <= maximumMessageBytes else {
            context.close(promise: nil)
            return
        }
        switch frame.opcode {
        case .text, .binary:
            let payload = Data(bytes.readBytes(length: bytes.readableBytes) ?? [])
            if frame.opcode == .text, String(data: payload, encoding: .utf8) == nil {
                context.close(promise: nil)
                return
            }
            let event: Incoming = frame.opcode == .text ? .text(payload) : .audio(payload)
            if case .dropped = continuation.yield(event) {
                worker?.cancel()
                continuation.finish()
                context.close(promise: nil)
            }
        case .ping:
            context.writeAndFlush(
                wrapOutboundOut(WebSocketFrame(fin: true, opcode: .pong, data: bytes)), promise: nil
            )
        case .pong: break
        case .connectionClose:
            let channel = context.channel
            context.writeAndFlush(
                wrapOutboundOut(WebSocketFrame(fin: true, opcode: .connectionClose, data: bytes))
            )
            .whenComplete { _ in channel.close(promise: nil) }
        default: context.close(promise: nil)
        }
    }

    package func channelInactive(context: ChannelHandlerContext) {
        worker?.cancel()
        continuation.finish()
        context.fireChannelInactive()
    }

    package func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}
