import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import OpenHootConnectorContracts

/// A loopback transport pinned to its configured upstreams. Tokens are private to this listener.
package final class MCPHTTPRelay: @unchecked Sendable {
    package enum Decision: Sendable {
        case forward(Data, headers: [String: String] = [:])
        case respond(LocalMCPResponse)
    }

    package typealias Review = @MainActor @Sendable (Data) async -> Decision
    package typealias Receipt = @Sendable (ConnectorID, String) async -> Void

    package struct BearerAuthorization: Sendable {
        let token: @MainActor @Sendable () async -> String?
        let rejected: @MainActor @Sendable (String) -> Void

        package init(
            token: @escaping @MainActor @Sendable () async -> String?,
            rejected: @escaping @MainActor @Sendable (String) -> Void
        ) {
            self.token = token
            self.rejected = rejected
        }
    }

    private struct Target: Sendable {
        let url: URL
        let headers: [String: String]
        let key: String
        let expiresAt: Date?
        let receiptProvider: ConnectorID?
    }
    private let targets: [String: Target]
    private let review: Review?
    private let record: Receipt?
    private let authorization: BearerAuthorization?
    private let session: URLSession
    package let forwardingTimeout: TimeInterval
    private let lock = NSLock()
    private var channels: [ObjectIdentifier: Channel] = [:]
    private var closed = false
    private var listener: Channel?
    private var port = 0

    private init(
        _ targets: [String: Target], review: Review?, record: Receipt?, authorization: BearerAuthorization?,
        taskTimeout: TimeInterval?,
        configuration privateSession: URLSessionConfiguration
    ) {
        self.review = review
        self.record = record
        self.authorization = authorization
        self.targets = targets
        // MCP tools and event streams may stay silent throughout the task. Closing the relay cancels them.
        forwardingTimeout = taskTimeout ?? privateSession.timeoutIntervalForResource
        privateSession.timeoutIntervalForRequest = forwardingTimeout
        privateSession.timeoutIntervalForResource = forwardingTimeout
        privateSession.connectionProxyDictionary = [:]
        privateSession.urlCache = nil
        privateSession.httpShouldSetCookies = false
        privateSession.urlCredentialStorage = nil
        session = URLSession(configuration: privateSession, delegate: FixedDestination(), delegateQueue: nil)
    }

    package static func open(
        servers: [MCPServerBinding], taskTimeout: TimeInterval? = nil,
        configuration: URLSessionConfiguration = .ephemeral, receiptProviders: [String: ConnectorID] = [:],
        record: Receipt? = nil, authorization: BearerAuthorization? = nil, review: Review? = nil
    ) async throws -> MCPHTTPRelay {
        guard authorization == nil || servers.count == 1 else { throw URLError(.badURL) }
        var targets: [String: Target] = [:]
        for server in servers {
            guard case .http(let url, let headers) = server.transport else { throw URLError(.unsupportedURL) }
            targets["/" + server.name] = Target(
                url: url, headers: headers, key: UUID().uuidString, expiresAt: server.expiresAt,
                receiptProvider: receiptProviders[server.name])
        }
        let relay = MCPHTTPRelay(
            targets, review: review, record: record, authorization: authorization,
            taskTimeout: taskTimeout, configuration: configuration)
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    relay.track(channel)
                    // A client can cancel while the upstream tool is waiting for user input.
                    // Each forwarded response closes this connection, so pipelining is unnecessary.
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline(withPipeliningAssistance: false)
                    try channel.pipeline.syncOperations.addHandler(Handler(relay: relay))
                }
            }.bind(host: "127.0.0.1", port: 0).get()
        relay.listener = channel
        guard let port = channel.localAddress?.port else {
            relay.close()
            throw URLError(.cannotConnectToHost)
        }
        relay.port = port
        return relay
    }

    package func configuration(for server: MCPServerBinding) -> MCPServerBinding {
        guard let target = targets["/" + server.name] else { return server }
        let url = URL(string: "http://127.0.0.1:\(port)/\(server.name)")!
        return MCPServerBinding(
            name: server.name, displayName: server.displayName, connectorID: server.connectorID,
            connectionID: server.connectionID,
            transport: .http(url: url, headers: ["Authorization": "Bearer " + target.key]), expiresAt: server.expiresAt)
    }

    private func track(_ channel: Channel) {
        let id = ObjectIdentifier(channel)
        let alreadyClosed = lock.withLock {
            if !closed { channels[id] = channel }
            return closed
        }
        if alreadyClosed { channel.close(promise: nil) }
        channel.closeFuture.whenComplete { [weak self] _ in
            self?.lock.withLock { _ = self?.channels.removeValue(forKey: id) }
        }
    }

    package func close() {
        let active: [Channel]? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            let active = Array(channels.values)
            channels.removeAll()
            return active
        }
        guard let active else { return }
        session.invalidateAndCancel()
        listener?.close(promise: nil)
        for channel in active { channel.close(promise: nil) }
    }

    private func request(for head: HTTPRequestHead, port: Int) -> URLRequest? {
        guard [.POST, .GET, .DELETE].contains(head.method),
            head.headers["Host"] == ["127.0.0.1:\(port)"], head.headers["Origin"].isEmpty,
            let target = targets[head.uri], head.headers["Authorization"] == ["Bearer " + target.key],
            (target.expiresAt ?? .distantFuture) > Date(),
            !lock.withLock({ closed })
        else { return nil }
        var request = URLRequest(url: target.url, timeoutInterval: forwardingTimeout)
        request.httpMethod = head.method.rawValue
        for (name, value) in head.headers {
            let field = name.lowercased()
            let protocolHeader =
                review == nil ? field.hasPrefix("mcp-") : ["mcp-session-id", "mcp-protocol-version"].contains(field)
            if protocolHeader || ["accept", "content-type", "last-event-id"].contains(field) {
                request.addValue(value, forHTTPHeaderField: name)
            }
        }
        for (name, value) in target.headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    private final class FixedDestination: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private final class Handler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        let relay: MCPHTTPRelay
        var request: URLRequest?
        var target: Target?
        var body = Data()
        var forwarding: Task<Void, Never>?

        init(relay: MCPHTTPRelay) { self.relay = relay }

        func channelInactive(context: ChannelHandlerContext) {
            forwarding?.cancel()
            context.fireChannelInactive()
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let channel = context.channel
            switch unwrapInboundIn(data) {
            case .head(let head):
                guard forwarding == nil, let port = channel.localAddress?.port,
                    let valid = relay.request(for: head, port: port)
                else {
                    finish(channel, status: .forbidden)
                    return
                }
                request = valid
                target = relay.targets[head.uri]
            case .body(let buffer):
                guard request != nil else { return }
                guard body.count + buffer.readableBytes <= 16 * 1_024 * 1_024 else {
                    request = nil
                    finish(channel, status: .payloadTooLarge)
                    return
                }
                body.append(contentsOf: buffer.readableBytesView)
            case .end:
                guard var next = request, let target else { return }
                request = nil
                if !body.isEmpty {
                    next.httpBody = body
                    body = Data()
                }
                forwarding = Task { [relay, next] in
                    await Self.forward(next, relay: relay, target: target, channel: channel)
                }
            }
        }

        private func finish(_ channel: Channel, status: HTTPResponseStatus) {
            let head = HTTPResponseHead(
                version: .http1_1, status: status, headers: ["content-length": "0", "connection": "close"])
            channel.write(HTTPServerResponsePart.head(head), promise: nil)
            channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in channel.close(promise: nil) }
        }

        private static func forward(_ request: URLRequest, relay: MCPHTTPRelay, target: Target, channel: Channel) async
        {
            var sentHead = false
            defer { channel.close(promise: nil) }
            do {
                var request = request
                if let review = relay.review {
                    if request.httpMethod == "POST" {
                        switch await review(request.httpBody ?? Data()) {
                        case .forward(let body, let headers):
                            request.httpBody = body
                            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        case .respond(let response):
                            var headers: HTTPHeaders = [
                                "connection": "close", "content-length": String(response.data.count),
                            ]
                            headers.add(name: "content-type", value: "application/json")
                            let head = HTTPResponseHead(
                                version: .http1_1, status: .init(statusCode: response.status), headers: headers)
                            channel.write(HTTPServerResponsePart.head(head), promise: nil)
                            channel.write(
                                HTTPServerResponsePart.body(
                                    .byteBuffer(channel.allocator.buffer(bytes: response.data))), promise: nil)
                            try? await channel.writeAndFlush(HTTPServerResponsePart.end(nil)).get()
                            return
                        }
                    } else if request.httpBody != nil {
                        throw URLError(.badURL)
                    }
                    try Task.checkCancellation()
                    guard channel.isActive, !relay.lock.withLock({ relay.closed }),
                        (target.expiresAt ?? .distantFuture) > Date()
                    else { throw URLError(.cancelled) }
                }
                var bearer: String?
                if let authorization = relay.authorization {
                    guard let token = await authorization.token() else {
                        let head = HTTPResponseHead(
                            version: .http1_1, status: .serviceUnavailable,
                            headers: ["content-length": "0", "connection": "close"])
                        try await channel.writeAndFlush(HTTPServerResponsePart.head(head)).get()
                        try await channel.writeAndFlush(HTTPServerResponsePart.end(nil)).get()
                        return
                    }
                    try Task.checkCancellation()
                    guard channel.isActive, !relay.lock.withLock({ relay.closed }) else { throw URLError(.cancelled) }
                    bearer = token
                    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                }
                let (bytes, response) = try await relay.session.bytes(for: request)
                defer { bytes.task.cancel() }
                guard let http = response as? HTTPURLResponse, !(300..<400).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                var headers: HTTPHeaders = ["connection": "close"]
                if http.statusCode == 200, let provider = target.receiptProvider,
                    let value = http.value(forHTTPHeaderField: ConnectorActionReceipt.header)
                {
                    await relay.record?(provider, value)
                }
                for (key, value) in http.allHeaderFields {
                    guard let name = key as? String, let value = value as? String else { continue }
                    let field = name.lowercased()
                    if field.hasPrefix("mcp-") || ["content-type", "retry-after", "allow"].contains(field) {
                        headers.add(name: name, value: value)
                    }
                }
                let head = HTTPResponseHead(
                    version: .http1_1, status: .init(statusCode: http.statusCode), headers: headers)
                try await channel.writeAndFlush(HTTPServerResponsePart.head(head)).get()
                sentHead = true
                let events = http.mimeType == "text/event-stream"
                var buffer = channel.allocator.buffer(capacity: 8192)
                for try await byte in bytes {
                    buffer.writeInteger(byte)
                    if buffer.readableBytes >= 8192 || (events && byte == 10) {
                        try await channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer))).get()
                        buffer.clear()
                    }
                }
                if buffer.readableBytes > 0 {
                    try await channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer))).get()
                }
                try await channel.writeAndFlush(HTTPServerResponsePart.end(nil)).get()
                if http.statusCode == 401, let bearer { await relay.authorization?.rejected(bearer) }
            } catch {
                if !sentHead && channel.isActive {
                    let head = HTTPResponseHead(
                        version: .http1_1, status: .badGateway,
                        headers: ["content-length": "0", "connection": "close"])
                    try? await channel.writeAndFlush(HTTPServerResponsePart.head(head)).get()
                    try? await channel.writeAndFlush(HTTPServerResponsePart.end(nil)).get()
                }
            }
        }
    }
}
