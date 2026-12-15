import Foundation

package struct ConnectorActionCopy: Codable, Equatable, Sendable {
    package let title: String
    package let detail: String
}

/// The versioned manifest embedded in OpenHoot Computer Use.
package struct ConnectorDefinition: Codable, Equatable, Sendable {
    package enum Platform: String, Codable, Sendable { case macOS }

    package struct Tools: Codable, Equatable, Sendable {
        private enum Source: String, Codable { case manifest }
        private let source: Source
        package let declarations: [LocalConnectorTool]
    }

    package let schemaVersion: Int
    package let name: String
    package let summary: String
    package let id: ConnectorID
    package let platform: Platform
    package let serverName: String
    package let tools: Tools
    package let instructions: String
    package let requiresTaskRelay: Bool
    package let privateToolContent: Bool

    /// Only called for immutable resources compiled into OpenHoot after catalog validation in CI.
    package static func embedded(_ bytes: [UInt8], file: StaticString = #fileID) -> Self {
        do {
            let definition = try JSONDecoder().decode(Self.self, from: Data(bytes))
            precondition(definition.schemaVersion == 1, "Unsupported manifest.json version in \(file)")
            return definition
        } catch {
            preconditionFailure("Invalid manifest.json in \(file): \(error)")
        }
    }

    package var hasConfirmationActions: Bool {
        tools.declarations.contains { $0.policy.requiresConfirmation }
    }

    package func matches(_ binding: MCPServerBinding) -> Bool {
        if let connectorID = binding.connectorID { return id == connectorID }
        return serverName == binding.name
    }
}
