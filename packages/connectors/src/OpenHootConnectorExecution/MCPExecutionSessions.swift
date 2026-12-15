import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors

@MainActor
package final class MCPExecutionSessions: ExecutionConnectors {
    private struct Run {
        let revision: Int
        let access: AgentConnectorAccess
    }
    private var catalog: ConnectorBindings?
    private var runs: [String: Run] = [:]

    package init() {}

    /// The Mac app can publish only its own local Computer Use endpoint through the parent pipe.
    package func authorizeLocal(_ bindings: ConnectorBindings?) {
        guard let bindings, bindings.userID == "local", bindings.grantID == "local",
            bindings.servers.count == 1, let server = bindings.servers.first,
            case .http(let url, _) = server.transport, url.port != nil,
            AgentConnectorConfiguration.receiptProvider(server, at: url) != nil
        else { return authorize(nil) }
        authorize(bindings)
    }

    /// The parent App's connectors, which only its private pipe delivers. None, or another owner's,
    /// end every run that holds the previous ones.
    package func authorize(_ next: ConnectorBindings?) {
        guard let next, Set(next.servers.map(\.name)).count == next.servers.count else {
            for id in Array(runs.keys) { cancel(taskID: id) }
            catalog = nil
            return
        }
        let sameOwner = catalog?.userID == next.userID && catalog?.grantID == next.grantID
        let byName = Dictionary(uniqueKeysWithValues: next.servers.map { ($0.name, $0) })
        let now = Date()
        for (id, run) in runs {
            if !sameOwner
                || !run.access.servers.allSatisfy({ server in
                    if let updated = byName[server.name] { return Self.permits(server, updated: updated, at: now) }
                    return (server.expiresAt ?? .distantFuture) <= now
                        && next.unavailableGrants.contains(server.connectionID)
                })
            {
                cancel(taskID: id)
            }
        }
        catalog = next
    }

    private static func permits(_ issued: MCPServerBinding, updated: MCPServerBinding, at now: Date) -> Bool {
        guard issued.connectorID == updated.connectorID, issued.connectionID == updated.connectionID,
            issued.displayName == updated.displayName,
            issued.plainSettings == updated.plainSettings
        else { return false }
        if issued.transport == updated.transport {
            return (updated.expiresAt ?? .distantFuture) >= (issued.expiresAt ?? .distantFuture)
        }
        // Only a short-lived Bearer may rotate without changing the consented endpoint or other headers.
        guard let issuedExpiry = issued.expiresAt, let expiry = updated.expiresAt,
            expiry > now || issuedExpiry <= now,
            case .http(let oldURL, var oldHeaders) = issued.transport,
            case .http(let newURL, var newHeaders) = updated.transport, oldURL == newURL,
            oldHeaders.removeValue(forKey: "Authorization")?.hasPrefix("Bearer ") == true,
            newHeaders.removeValue(forKey: "Authorization")?.hasPrefix("Bearer ") == true
        else { return false }
        return oldHeaders == newHeaders
    }

    package func begin(_ task: any ConnectorTask) -> AgentConnectorAccess? {
        guard task.allowsLocalConnectors, let catalog,
            runs[task.id].map({ $0.revision <= task.revision }) ?? true
        else { return nil }
        let id = task.id
        cancel(taskID: id)
        let servers = catalog.servers.filter { server in
            !catalog.unavailableGrants.contains(server.connectionID) && (server.expiresAt ?? .distantFuture) > Date()
        }
        guard !servers.isEmpty else { return nil }
        let access = AgentConnectorAccess(servers: servers)
        runs[id] = Run(revision: task.revision, access: access)
        return access
    }

    package func end(_ access: AgentConnectorAccess) {
        if let id = runs.first(where: { $0.value.access === access })?.key { cancel(taskID: id) }
    }

    package func cancel(taskID: String) {
        guard let run = runs.removeValue(forKey: taskID) else { return }
        run.access.revoke()
    }
}
