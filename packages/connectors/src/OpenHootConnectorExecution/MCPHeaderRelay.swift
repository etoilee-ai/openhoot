import Foundation
import OpenHootConnectorContracts
import OpenHootMCP

package typealias MCPHeaderRelay = MCPHTTPRelay

extension MCPHTTPRelay {
    package typealias VoiceControl = @MainActor @Sendable (String, UUID, Int?) async -> Bool

    /// Enforce consent again on the actual local tool call, including clients that do
    /// not ask the host before dispatch. The provider still performs its normal review.
    @MainActor
    package static func reviewVoiceCall(
        _ body: Data, access: AgentConnectorAccess, authorize: VoiceControl
    ) async -> Decision {
        let refused = Decision.respond(.init(status: 403, data: Data()))
        guard !Task.isCancelled, access.valid,
            let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let method = message["method"] as? String
        else { return refused }
        guard method == "tools/call" else { return .forward(body) }
        guard let params = message["params"] as? [String: Any], let name = params["name"] as? String,
            let target = AgentConnectorConfiguration.voiceTool(name, access: access)
        else { return refused }
        if target.tool.isReadOnly { return .forward(body) }
        let draft: Int?
        if let args = params["arguments"] as? [String: Any], args["draft"] != nil {
            do {
                draft = try target.tool.arguments(args).draftNavigation(name)
            } catch { return refused }
        } else {
            draft = nil
        }
        guard await authorize(name, target.connection, draft), !Task.isCancelled,
            AgentConnectorConfiguration.voiceTool(name, access: access)?.connection == target.connection
        else {
            let response: [String: Any] = [
                "jsonrpc": "2.0", "id": message["id"] ?? NSNull(),
                "result": [
                    "isError": true,
                    "content": [["type": "text", "text": "Mac control unavailable. No action sent. Do not retry."]],
                ] as [String: Any],
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: response) else { return refused }
            return .respond(.init(status: 200, data: data))
        }
        return .forward(body)
    }

    /// One relay per executor run. Only known local providers can report action receipts.
    package static func open(
        for servers: [MCPServerBinding], forwardCustomHeaders: Bool = true, taskTimeout: TimeInterval? = nil,
        configuration: URLSessionConfiguration = .ephemeral,
        access: AgentConnectorAccess? = nil, voiceControl: VoiceControl? = nil
    ) async throws -> MCPHeaderRelay? {
        var targets: [MCPServerBinding] = []
        var providers: [String: ConnectorID] = [:]
        for server in servers {
            guard case .http(let url, let headers) = server.transport,
                AgentConnectorConfiguration.requiresTaskRelay(server)
                    || (forwardCustomHeaders && headers.keys.contains(where: { $0.lowercased() != "authorization" }))
            else { continue }
            targets.append(server)
            providers[server.name] = AgentConnectorConfiguration.receiptProvider(server, at: url)
        }
        guard !targets.isEmpty else { return nil }
        let review: Review?
        if let voiceControl {
            review = { [weak access] body in
                guard let access else { return .respond(.init(status: 403, data: Data())) }
                return await Self.reviewVoiceCall(body, access: access, authorize: voiceControl)
            }
        } else {
            review = nil
        }
        return try await open(
            servers: targets, taskTimeout: taskTimeout, configuration: configuration,
            receiptProviders: providers,
            record: { provider, value in
                if let action = ConnectorActionReceipt.read(value, connector: provider) {
                    await access?.record(action.receipt, isUpdate: action.isUpdate)
                }
            }, review: review)
    }
}
