import Foundation
import OpenHootConnectorContracts
import OpenHootMCP

package typealias MCPHeaderRelay = MCPHTTPRelay

extension MCPHTTPRelay {
    /// One relay per executor run. Only known local providers can report action receipts.
    package static func open(
        for servers: [MCPServerBinding], forwardCustomHeaders: Bool = true, taskTimeout: TimeInterval? = nil,
        configuration: URLSessionConfiguration = .ephemeral,
        access: AgentConnectorAccess? = nil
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
        return try await open(
            servers: targets, taskTimeout: taskTimeout, configuration: configuration,
            receiptProviders: providers,
            record: { provider, value in
                if let action = ConnectorActionReceipt.read(value, connector: provider) {
                    await access?.record(action.receipt, isUpdate: action.isUpdate)
                }
            })
    }
}
