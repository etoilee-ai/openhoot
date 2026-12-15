import OpenHootConnectorContracts

/// The parent authorizes the loopback connection and supplies its current Computer Use bindings.
package struct ParentControlFrame: Codable, Sendable {
    package let kind: String
    package let localToken: String?
    package let connectors: ConnectorBindings?

    package init(kind: String, localToken: String? = nil, connectors: ConnectorBindings? = nil) {
        self.kind = kind
        self.localToken = localToken
        self.connectors = connectors
    }
}
