import Foundation

/// Stable identity across account grants and MCP server names. Encodes as one string on the wire.
package struct ConnectorID: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) { self.rawValue = rawValue }

    package static func official(_ provider: String) -> Self { Self(rawValue: "official-" + provider) }

    package static func custom(_ draftID: UUID) -> Self {
        Self(rawValue: "custom-" + draftID.uuidString.lowercased())
    }
}
