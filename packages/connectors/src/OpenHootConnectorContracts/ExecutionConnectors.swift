import Foundation

/// Execution only needs the task identity and its eligibility for local connectors.
package protocol ConnectorTask {
    var id: String { get }
    var revision: Int { get }
    var allowsLocalConnectors: Bool { get }
}

/// The owner a binding belongs to: this Mac's single local owner.
package struct ConnectorAccount: Equatable, Sendable {
    package let userID: String
    package let grantID: String

    package init(userID: String, grantID: String) {
        self.userID = userID
        self.grantID = grantID
    }
}

/// One snapshot per executing client. A renewed token is used by the next client.
@MainActor
package final class AgentConnectorAccess {
    package let servers: [MCPServerBinding]
    package let redactor: SecretRedactor
    package let hasPrivateSettings: Bool
    package private(set) var revoked = false
    package var onRevoke: (() -> Void)?
    package private(set) var receipts: [ConnectorActionReceipt] = []

    package func record(_ receipt: ConnectorActionReceipt, isUpdate: Bool) {
        guard !revoked else { return }
        if let index = receipts.firstIndex(where: { $0.id == receipt.id && $0.connector == receipt.connector }) {
            if receipts[index].state == .unconfirmed || receipt.state != .unconfirmed { receipts[index] = receipt }
        } else if !isUpdate {
            receipts.append(receipt)
        }
    }
    package var valid: Bool { !revoked }
    package var availableServers: [MCPServerBinding] {
        guard valid else { return [] }
        let now = Date()
        return servers.filter { ($0.expiresAt ?? .distantFuture) > now }
    }

    package init(servers: [MCPServerBinding]) {
        self.servers = servers
        hasPrivateSettings = servers.contains { !$0.settings.isEmpty }
        var sensitive = Set<String>()
        for server in servers {
            for (key, value) in server.settings
            where MCPServerBinding.isSecretSetting(key, plainSettings: server.plainSettings) {
                sensitive.insert(value)
                if case .http = server.transport, ["authorization", "proxy-authorization"].contains(key.lowercased()),
                    let separator = value.firstIndex(of: " ")
                {
                    sensitive.insert(String(value[value.index(after: separator)...]))
                }
            }
        }
        redactor = SecretRedactor(Array(sensitive))
    }

    package func redacted(_ text: String) -> String {
        redactor.redacted(text)
    }

    package func revoke() {
        guard !revoked else { return }
        revoked = true
        onRevoke?()
        onRevoke = nil
    }
}

/// Manages task-scoped access to the tools supplied to an executor.
@MainActor
package protocol ExecutionConnectors: AnyObject {
    /// Acquires access for the task when tools are available.
    func begin(_ task: any ConnectorTask) -> AgentConnectorAccess?
    /// Releases access when the whole turn ends, including failures and turns interrupted by cancellation.
    func end(_ access: AgentConnectorAccess)
    /// Revokes outstanding access for a cancelled task.
    func cancel(taskID: String)
}
