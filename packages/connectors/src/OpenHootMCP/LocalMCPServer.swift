import Foundation
import OpenHootConnectorContracts

package struct LocalMCPResponse: Sendable {
    package let status: Int
    package let data: Data
    package let receipt: String?

    package init(status: Int, data: Data, receipt: String? = nil) {
        self.status = status
        self.data = data
        self.receipt = receipt
    }
}

package struct LocalMCPResult {
    let data: Data
    let isError: Bool
    let receipt: String?
    /// Sent after the text as MCP image content.
    let pictures: [LocalToolPicture]
    let outcome: LocalToolOutput.Outcome

    package init(
        data: Data, isError: Bool = false, receipt: String? = nil, pictures: [LocalToolPicture] = [],
        outcome: LocalToolOutput.Outcome = .returned
    ) {
        self.data = data
        self.isError = isError
        self.receipt = receipt
        self.pictures = pictures
        self.outcome = outcome
    }

    package static func error(_ message: String, receipt: String? = nil) -> Self {
        Self(data: Data(message.utf8), isError: true, receipt: receipt)
    }
}

@MainActor
package enum LocalMCPServer {
    nonisolated static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    package static func respond(
        to data: Data, name: String, instructions: String, tools: [[String: Any]],
        call: @MainActor (String, [String: Any]) async -> LocalMCPResult
    ) async -> LocalMCPResponse {
        await respond(
            to: data, name: name, instructions: instructions, list: { _ in ["tools": tools] },
            contains: { name in tools.contains { $0["name"] as? String == name } }, call: call)
    }

    package static func respond(
        to data: Data, name: String, instructions: String,
        list: @MainActor (String?) -> [String: Any]?, contains: @MainActor (String) -> Bool,
        call: @MainActor (String, [String: Any]) async -> LocalMCPResult
    ) async -> LocalMCPResponse {
        let object = try? JSONSerialization.jsonObject(with: data)
        let request = object as? [String: Any]
        let id = request?["id"]
        func reply(_ key: String, _ value: Any, receipt: String? = nil) -> LocalMCPResponse {
            let response: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(), key: value]
            do {
                return try .init(status: 200, data: JSONSerialization.data(withJSONObject: response), receipt: receipt)
            } catch { return .init(status: 500, data: Data()) }
        }
        func failure(_ code: Int, _ message: String) -> LocalMCPResponse {
            reply("error", ["code": code, "message": message])
        }
        guard let request, request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
            return failure(object == nil ? -32700 : -32600, "Invalid JSON-RPC request")
        }
        if id == nil, method.hasPrefix("notifications/") { return .init(status: 202, data: Data()) }
        guard id is String || id is Int else { return failure(-32600, "Invalid request id") }
        let params = request["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? ""
            return reply(
                "result",
                [
                    "protocolVersion": versions.contains(version) ? version : versions[0],
                    "instructions": instructions, "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": name, "version": "1"],
                ])
        case "ping": return reply("result", [String: Any]())
        case "tools/list":
            guard params["cursor"] == nil || params["cursor"] is String, let page = list(params["cursor"] as? String)
            else {
                return failure(-32602, "Invalid tools cursor")
            }
            return reply("result", page)
        case "tools/call":
            guard let name = params["name"] as? String, contains(name),
                let args = params["arguments"] as? [String: Any] ?? (params["arguments"] == nil ? [:] : nil)
            else { return failure(-32602, "Unknown or unauthorized tool, or invalid arguments") }
            let result = await call(name, args)
            let text: [String: Any] = [
                "type": "text", "text": String(decoding: result.data, as: UTF8.self),
            ]
            let pictures: [[String: Any]] = result.pictures.map {
                ["type": "image", "data": $0.data.base64EncodedString(), "mimeType": $0.mimeType]
            }
            return reply(
                "result", ["isError": result.isError, "content": [text] + pictures],
                receipt: result.receipt)
        default: return failure(-32601, "Method not found")
        }
    }
}
