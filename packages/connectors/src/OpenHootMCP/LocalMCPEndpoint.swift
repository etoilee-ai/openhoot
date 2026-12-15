import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

import struct OpenHootConnectorContracts.ConnectorActionReceipt

/// Stateless Streamable HTTP. This listener is private to the parent/helper connection.
package struct LocalMCPEndpoint: Sendable {
    package typealias Respond = @MainActor @Sendable (Data) async -> LocalMCPResponse
    let channel: Channel
    package let url: URL
    package let bearer: String

    package static func open(maxBodyBytes: Int = 128 * 1024, respond: @escaping Respond) async throws -> Self {
        let bearer = UUID().uuidString
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    // One response per connection. Keep reading so a task disconnect cancels its draft.
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline(withPipeliningAssistance: false)
                    try channel.pipeline.syncOperations.addHandler(IdleStateHandler(readTimeout: .seconds(30)))
                    try channel.pipeline.syncOperations.addHandler(
                        Request(bearer: bearer, maxBodyBytes: maxBodyBytes, respond: respond))
                }
            }.bind(host: "127.0.0.1", port: 0).get()
        guard let port = listener.localAddress?.port, let url = URL(string: "http://127.0.0.1:\(port)/mcp") else {
            listener.close(promise: nil)
            throw URLError(.cannotConnectToHost)
        }
        return Self(channel: listener, url: url, bearer: bearer)
    }

    package func close() { channel.close(promise: nil) }

    private final class Request: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = HTTPServerRequestPart
        let bearer: String
        let maxBodyBytes: Int
        let respond: Respond
        var acceptingBody = false
        var complete = false
        var data = Data()
        var task: Task<Void, Never>?

        init(bearer: String, maxBodyBytes: Int, respond: @escaping Respond) {
            self.bearer = bearer
            self.maxBodyBytes = maxBodyBytes
            self.respond = respond
        }

        func channelInactive(context: ChannelHandlerContext) {
            task?.cancel()
            context.fireChannelInactive()
        }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            // Limit incomplete HTTP requests. A complete tool call may be awaiting a human.
            if event is IdleStateHandler.IdleStateEvent {
                if !complete { context.close(promise: nil) }
            } else {
                context.fireUserInboundEventTriggered(event)
            }
        }

        func channelRead(context: ChannelHandlerContext, data part: NIOAny) {
            guard !complete else { return }
            let channel = context.channel
            func reject(_ status: HTTPResponseStatus) {
                complete = true
                Self.finish(channel, status: status, body: Data())
            }
            switch unwrapInboundIn(part) {
            case .head(let head):
                guard let port = channel.localAddress?.port, head.uri == "/mcp",
                    head.headers["Host"] == ["127.0.0.1:\(port)"], head.headers["Origin"].isEmpty,
                    head.headers["Authorization"] == ["Bearer " + bearer]
                else {
                    reject(.forbidden)
                    return
                }
                guard head.method == .POST else {
                    reject(.methodNotAllowed)
                    return
                }
                guard head.headers["Content-Type"].first?.lowercased().split(separator: ";").first == "application/json"
                else {
                    reject(.unsupportedMediaType)
                    return
                }
                acceptingBody = true
            case .body(let buffer):
                guard acceptingBody else {
                    reject(.badRequest)
                    return
                }
                guard data.count + buffer.readableBytes <= maxBodyBytes else {
                    reject(.payloadTooLarge)
                    return
                }
                data.append(contentsOf: buffer.readableBytesView)
            case .end:
                guard acceptingBody else {
                    reject(.badRequest)
                    return
                }
                complete = true
                task = Task { [respond, data] in
                    guard !Task.isCancelled else { return }
                    let response = await respond(data)
                    guard !Task.isCancelled else { return }
                    channel.eventLoop.execute {
                        Self.finish(
                            channel, status: .init(statusCode: response.status), body: response.data,
                            receipt: response.receipt)
                    }
                }
            }
        }

        static func finish(_ channel: Channel, status: HTTPResponseStatus, body: Data, receipt: String? = nil) {
            var headers: HTTPHeaders = [
                "content-length": String(body.count), "connection": "close", "cache-control": "no-store",
            ]
            if !body.isEmpty { headers.add(name: "content-type", value: "application/json") }
            if let receipt { headers.add(name: ConnectorActionReceipt.header, value: receipt) }
            if status == .methodNotAllowed { headers.add(name: "allow", value: "POST") }
            channel.write(
                HTTPServerResponsePart.head(.init(version: .http1_1, status: status, headers: headers)), promise: nil)
            if !body.isEmpty {
                channel.write(
                    HTTPServerResponsePart.body(.byteBuffer(channel.allocator.buffer(bytes: body))), promise: nil)
            }
            channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in channel.close(promise: nil) }
        }
    }
}
