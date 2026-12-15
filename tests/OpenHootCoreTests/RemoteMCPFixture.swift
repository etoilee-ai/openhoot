import Foundation
import OpenHootConnectorContracts

/// Remote MCP servers shaped like a connector OpenHoot once offered: one endpoint per selected
/// project, each with a short-lived bearer. Execution treats every binding alike, so its tests use
/// these to exercise expiry, revocation and redaction on servers that are not OpenHoot Computer Use.
struct FixtureProject: Equatable {
    let id: Int
    let name: String
    var organizationID: String? = nil
    var organizationName: String? = nil
}

struct FixtureGrant: Equatable {
    static let connector = ConnectorID.official("posthog")
    let connectionID: UUID
    let userID: String
    let grantID: String
    let projects: [FixtureProject]
    let accessToken: String?
    let expiresAt: Date

    var mcpServers: [MCPServerBinding] {
        guard let token = accessToken, !token.isEmpty, expiresAt > Date(),
            projects.allSatisfy({ $0.id > 0 }), Set(projects.map(\.id)).count == projects.count
        else { return [] }
        return projects.map { project in
            var url = URLComponents(string: "https://mcp.posthog.com/mcp")!
            var items = [
                URLQueryItem(name: "mode", value: "tools"),
                URLQueryItem(name: "readonly", value: "true"),
                URLQueryItem(name: "project_id", value: String(project.id)),
            ]
            if let organization = project.organizationID {
                items.append(.init(name: "organization_id", value: organization))
            }
            url.queryItems = items
            return MCPServerBinding(
                name: "posthog_\(project.id)",
                displayName: [project.organizationName, project.name].compactMap { $0 }.joined(
                    separator: " / "),
                connectorID: Self.connector, connectionID: connectionID,
                transport: .http(url: url.url!, headers: ["Authorization": "Bearer " + token]),
                expiresAt: expiresAt)
        }
    }
}

/// A remote server with one long-lived token, shaped like a code host's MCP.
struct FixtureAccount {
    let id: UUID
    let login: String
    let expiresAt: Date?
    let token: String

    var server: MCPServerBinding {
        MCPServerBinding(
            name: "openhoot_github", displayName: "GitHub (@" + login + ")",
            connectorID: .official("github"), connectionID: id,
            transport: .http(
                url: URL(string: "https://api.githubcopilot.com/mcp/x/all")!,
                headers: ["Authorization": "Bearer " + token]), expiresAt: expiresAt)
    }
}
