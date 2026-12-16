import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors

/// Configured on the client's private control channel, after login and before the user's first turn.
@MainActor
package enum AgentConnectorConfiguration {
    /// Voice sessions use only the signed app's one local Mac provider. Resolve names and
    /// permissions from the embedded manifest, never from model arguments or MCP hints.
    package static func voiceTool(
        _ name: String, access: AgentConnectorAccess, serverName: String? = nil
    ) -> (connection: UUID, tool: LocalConnectorTool)? {
        let servers = access.availableServers
        guard servers.count == 1, let server = servers.first, serverName == nil || serverName == server.name,
            server.connectorID == .official("computer-use"), case .http(let url, _) = server.transport,
            receiptProvider(server, at: url) == server.connectorID,
            let definition = ConnectorRegistry.definitions.first(where: { $0.id == server.connectorID }),
            let tool = definition.tools.declarations.first(where: { $0.name == name })
        else { return nil }
        return (server.connectionID, tool)
    }

    private static func servers(_ access: AgentConnectorAccess, relay: MCPHeaderRelay?) throws -> [MCPServerBinding] {
        try access.availableServers.map { server in
            let configured = relay?.configuration(for: server) ?? server
            guard !requiresTaskRelay(server) || configured.transport != server.transport else {
                throw ConfigurationFailure.missingRelay
            }
            return configured
        }
    }

    package static func codex(_ access: AgentConnectorAccess, relay: MCPHeaderRelay? = nil) throws -> [String: Any] {
        Dictionary(
            uniqueKeysWithValues: try servers(access, relay: relay).map { server in
                var configuration: [String: Any]
                switch server.transport {
                case .http(let url, let headers):
                    configuration = ["url": url.absoluteString, "http_headers": headers]
                case .stdio(let command, let arguments, let environment):
                    configuration = ["command": command, "args": arguments, "env": environment]
                }
                if let relay,
                    ConnectorRegistry.definitions.contains(where: { $0.matches(server) && $0.hasConfirmationActions })
                {
                    configuration["tool_timeout_sec"] = relay.forwardingTimeout
                }
                return ("mcp_servers." + server.name, configuration)
            })
    }

    package static func claude(_ access: AgentConnectorAccess, relay: MCPHeaderRelay? = nil) throws -> [String: Any] {
        Dictionary(
            uniqueKeysWithValues: try servers(access, relay: relay).map { server in
                let configuration: [String: Any]
                switch server.transport {
                case .http(let url, let headers):
                    configuration = ["type": "http", "url": url.absoluteString, "headers": headers]
                case .stdio(let command, let arguments, let environment):
                    configuration = ["type": "stdio", "command": command, "args": arguments, "env": environment]
                }
                return (server.name, configuration)
            })
    }

    package static func connectClaude(
        access: AgentConnectorAccess, relay: MCPHeaderRelay?,
        control: @MainActor ([String: Any]) async throws -> [String: Any]
    ) async throws -> [String] {
        _ = try await control(["subtype": "initialize"])
        guard access.valid else { throw ConfigurationFailure.revoked }
        let servers = try claude(access, relay: relay)
        guard !servers.isEmpty else { return [] }
        let result = try await control(["subtype": "mcp_set_servers", "servers": servers])
        guard let added = result["added"] as? [String], Set(added) == Set(servers.keys) else {
            throw ConfigurationFailure.unconfigured
        }
        return added
    }

    private enum ConfigurationFailure: LocalizedError {
        case revoked, unconfigured, missingRelay
        var errorDescription: String? {
            switch self {
            case .missingRelay: "Could not create task-scoped connector access"
            case .revoked: "Connector access for this task was withdrawn"
            case .unconfigured: "Claude Code could not configure the enabled MCP servers"
            }
        }
    }

    nonisolated static func requiresTaskRelay(_ server: MCPServerBinding) -> Bool {
        ConnectorRegistry.definitions.contains { $0.requiresTaskRelay && $0.matches(server) }
    }

    nonisolated static func receiptProvider(_ server: MCPServerBinding, at url: URL) -> ConnectorID? {
        guard url.scheme == "http", url.host == "127.0.0.1", let id = server.connectorID else { return nil }
        return ConnectorRegistry.definitions.contains {
            $0.id == id && $0.serverName == server.name && $0.requiresTaskRelay && $0.hasConfirmationActions
        } ? id : nil
    }

    /// Provider-authored guidance is included once, even when a module publishes several project endpoints.
    package static func instructions(for access: AgentConnectorAccess?) throws -> String {
        let servers = access?.availableServers ?? []
        let definitions = ConnectorRegistry.definitions.filter { definition in
            servers.contains(where: definition.matches)
        }
        var guidance = definitions.map(\.instructions)
        if definitions.contains(where: \.hasConfirmationActions) {
            guidance.append(
                "OpenHoot handles action reviews during tool calls. Call the tool directly for a requested action."
            )
        }
        return ([try directory(servers)] + guidance).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func directory(_ servers: [MCPServerBinding]) throws -> String {
        let directory = servers.map { ["server": $0.name, "name": $0.displayName] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return String(decoding: try encoder.encode(directory), as: UTF8.self)
    }
}
