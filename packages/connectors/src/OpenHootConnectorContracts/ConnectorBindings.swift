import Foundation

/// Local tool bindings for the private App-to-helper pipe. The Mac sets both owner IDs to `local`.
package struct ConnectorBindings: Codable, Equatable, Sendable {
    package let userID: String
    package let grantID: String
    package let servers: [MCPServerBinding]
    /// Legacy grants excluded from new clients.
    package let unavailableGrants: Set<UUID>

    package init(userID: String, grantID: String, servers: [MCPServerBinding], unavailableGrants: Set<UUID> = []) {
        self.userID = userID
        self.grantID = grantID
        self.servers = servers
        self.unavailableGrants = unavailableGrants
    }

    // Deduplicate server settings to keep the encoded message within the parent pipe limit.
    private enum CodingKeys: String, CodingKey { case userID, grantID, servers, settings, indices, unavailableGrants }

    package func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        var indices: [[String: String]: Int] = [:]
        var settings: [[String: String]] = []
        var references: [Int] = []
        for server in servers {
            let values = server.settings
            if let index = indices[values] {
                references.append(index)
            } else {
                indices[values] = settings.count
                references.append(settings.count)
                settings.append(values)
            }
        }
        try box.encode(userID, forKey: .userID)
        try box.encode(grantID, forKey: .grantID)
        if !unavailableGrants.isEmpty { try box.encode(unavailableGrants, forKey: .unavailableGrants) }
        try box.encode(servers.map { $0.withSettings([:]) }, forKey: .servers)
        try box.encode(settings, forKey: .settings)
        try box.encode(references, forKey: .indices)
    }

    package init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        userID = try box.decode(String.self, forKey: .userID)
        grantID = try box.decode(String.self, forKey: .grantID)
        unavailableGrants = try box.decodeIfPresent(Set<UUID>.self, forKey: .unavailableGrants) ?? []
        let endpoints = try box.decode([MCPServerBinding].self, forKey: .servers)
        let settings = try box.decode([[String: String]].self, forKey: .settings)
        let indices = try box.decode([Int].self, forKey: .indices)
        guard endpoints.count == indices.count, indices.allSatisfy(settings.indices.contains) else {
            throw DecodingError.dataCorruptedError(
                forKey: .indices, in: box, debugDescription: "Invalid MCP settings reference")
        }
        servers = zip(endpoints, indices).map { $0.withSettings(settings[$1]) }
    }
}

/// A provider assigns a stable server name and a fresh grant ID when the approved scope changes.
package struct MCPServerBinding: Codable, Equatable, Sendable {
    package enum Transport: Codable, Equatable, Sendable {
        case http(url: URL, headers: [String: String])
        case stdio(command: String, arguments: [String], environment: [String: String])
    }

    package let name: String
    package let displayName: String
    /// Stable provider or custom connector identity, absent in older parent-pipe frames.
    package let connectorID: ConnectorID?
    package let connectionID: UUID
    package let transport: Transport
    package let expiresAt: Date?
    /// Explicitly ordinary fields in a custom connector. Older bindings use conservative defaults.
    package let plainSettings: Set<String>?

    package init(
        name: String, displayName: String, connectorID: ConnectorID? = nil, connectionID: UUID, transport: Transport,
        expiresAt: Date? = nil,
        plainSettings: Set<String>? = nil
    ) {
        self.name = name
        self.displayName = displayName
        self.connectorID = connectorID
        self.connectionID = connectionID
        self.transport = transport
        self.expiresAt = expiresAt
        self.plainSettings = plainSettings
    }

    package var settings: [String: String] {
        switch transport {
        case .http(_, let values), .stdio(_, _, let values): values
        }
    }

    package static func requiresRedaction(_ name: String) -> Bool {
        ["authorization", "proxy-authorization", "cookie", "set-cookie"].contains(name.lowercased())
    }

    package static func isSecretSetting(_ name: String, plainSettings: Set<String>? = nil) -> Bool {
        if requiresRedaction(name) { return true }
        if let plainSettings { return !plainSettings.contains(name) }
        // Unknown fields in previously saved configurations may hold arbitrary credentials.
        switch name.uppercased() {
        case "DEBUG", "VERBOSE", "PORT", "LOG_LEVEL", "MCP_LOG_LEVEL", "NODE_ENV", "LANG", "LANGUAGE", "LC_ALL",
            "LC_CTYPE", "TZ", "REGION",
            "AWS_REGION", "AWS_DEFAULT_REGION", "ACCEPT", "ACCEPT-LANGUAGE", "CONTENT-TYPE", "USER-AGENT":
            return false
        default: return true
        }
    }

    package func withSettings(_ values: [String: String]) -> Self {
        let next: Transport
        switch transport {
        case .http(let url, _): next = .http(url: url, headers: values)
        case .stdio(let command, let arguments, _):
            next = .stdio(command: command, arguments: arguments, environment: values)
        }
        return Self(
            name: name, displayName: displayName, connectorID: connectorID, connectionID: connectionID, transport: next,
            expiresAt: expiresAt,
            plainSettings: plainSettings)
    }
}
