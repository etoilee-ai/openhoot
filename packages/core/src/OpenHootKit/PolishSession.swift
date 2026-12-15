import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import OpenHootModelLibrary

/// The same local chat-completions protocol as OpenHootKit. The socket lives in a private directory.
struct PolishSession: Sendable {
    let socket: String

    private func request(_ path: String, json: Data? = nil) async throws -> (status: UInt, data: Data) {
        typealias HTTP = NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>
        let channel: HTTP = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connect(unixDomainSocketPath: socket) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHTTPClientHandlers()
                    return try HTTP(wrappingChannelSynchronously: channel)
                }
            }
        let timeout = channel.channel.eventLoop.scheduleTask(in: .seconds(json == nil ? 2 : 180)) {
            channel.channel.close(promise: nil)
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await channel.executeThenClose { inbound, outbound in
                var head = HTTPRequestHead(version: .http1_1, method: json == nil ? .GET : .POST, uri: path)
                head.headers.add(name: "Host", value: "localhost")
                head.headers.add(name: "Connection", value: "close")
                if let json {
                    head.headers.add(name: "Content-Type", value: "application/json")
                    head.headers.add(name: "Content-Length", value: String(json.count))
                }
                try await outbound.write(.head(head))
                if let json { try await outbound.write(.body(.byteBuffer(ByteBuffer(bytes: json)))) }
                try await outbound.write(.end(nil))
                var status: UInt = 0
                var data = Data()
                for try await part in inbound {
                    switch part {
                    case .head(let head): status = head.status.code
                    case .body(let buffer):
                        guard data.count + buffer.readableBytes <= 256 * 1024 else {
                            throw OpenHootKitError.inferenceFailed("The polish reply is too large.")
                        }
                        data.append(contentsOf: buffer.readableBytesView)
                    case .end: return (status, data)
                    }
                }
                throw OpenHootKitError.inferenceFailed("The polish model disconnected.")
            }
        } onCancel: {
            channel.channel.close(promise: nil)
        }
    }

    func waitUntilReady(process: Process) async throws {
        let deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard process.isRunning else {
                throw OpenHootKitError.inferenceFailed("The local polish model could not start.")
            }
            if FileManager.default.fileExists(atPath: socket), let response = try? await request("/health") {
                if response.status == 200 { return }
                if response.status != 503 {
                    throw OpenHootKitError.inferenceFailed("Polish startup returned HTTP \(response.status).")
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw OpenHootKitError.inferenceFailed("Timed out loading the polish model.")
    }

    func clean(_ text: String, prompt: PolishPrompt, chunkCharacters: Int) async throws -> String {
        var remaining = text.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        var result = ""
        var separator = ""
        while !remaining.isEmpty {
            try Task.checkCancellation()
            var end = remaining.endIndex
            if let limit = remaining.index(remaining.startIndex, offsetBy: chunkCharacters, limitedBy: end), limit < end
            {
                let tail = remaining[..<limit].suffix(chunkCharacters / 2)
                let boundary =
                    tail.lastIndex(where: { ".!?。！？\n".contains($0) }) ?? tail.lastIndex(where: \.isWhitespace)
                end = boundary.map { remaining.index(after: $0) } ?? limit
            }
            let chunk = remaining[..<end]
            remaining = remaining[end...]
            let cleaned = try await complete(
                String(chunk).trimmingCharacters(in: .whitespacesAndNewlines), prompt: prompt)
            if !cleaned.isEmpty {
                if !result.isEmpty { result += separator }
                result += cleaned
            }
            let whitespace = remaining.prefix(while: \.isWhitespace)
            separator =
                chunk.last?.isNewline == true || whitespace.contains(where: \.isNewline)
                ? "\n" : (chunk.last?.isWhitespace == true || !whitespace.isEmpty ? " " : "")
            remaining = remaining.dropFirst(whitespace.count)
        }
        return result
    }

    private func complete(_ text: String, prompt: PolishPrompt) async throws -> String {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
                let finishReason: String
                enum CodingKeys: String, CodingKey {
                    case message
                    case finishReason = "finish_reason"
                }
            }
            let choices: [Choice]
        }
        let body: [String: Any] = [
            "messages": [
                ["role": "system", "content": prompt.system], ["role": "user", "content": prompt.prefix + text],
            ],
            "temperature": 0, "seed": 42, "max_tokens": min(4096, text.utf8.count + 128),
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        let response = try await request("/v1/chat/completions", json: JSONSerialization.data(withJSONObject: body))
        guard response.status == 200 else {
            throw OpenHootKitError.inferenceFailed("Polish inference returned HTTP \(response.status).")
        }
        let completion = try JSONDecoder().decode(Completion.self, from: response.data)
        guard let choice = completion.choices.first, choice.finishReason == "stop" else {
            throw OpenHootKitError.inferenceFailed("The polish model did not finish its output.")
        }
        return choice.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
