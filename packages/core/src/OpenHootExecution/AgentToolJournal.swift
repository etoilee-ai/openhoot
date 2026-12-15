import Foundation
import OpenHootConfiguration
import OpenHootConnectorContracts
import OpenHootConnectorExecution
import OpenHootPorts
import OpenHootSupport

/// Associates local request traces and tool-call evidence with a single task revision.
extension AgentRunner {

    /// What the request journal files a task's exchanges under; connectivity trials are not journaled.
    struct TraceKey {
        let task: String
        let revision: Int
        /// Only user connector settings restrict which frames may enter the journal. The built-in
        /// page bearer is removed from the frames that ordinary tasks have always recorded.
        let userConnectors: AgentConnectorAccess?
    }

    func connectorCallTrace(
        _ trace: TraceKey?, access: AgentConnectorAccess?, executor: ExecutorID,
        executionID: String
    ) -> ConnectorCallTrace? {
        guard let trace, onToolCall != nil || RequestTrace.enabled(config.environment)
        else { return nil }
        let calls = ConnectorCallTrace(
            access: access, environment: config.environment, revision: trace.revision,
            executionID: executionID, executor: executor.rawValue
        ) { [onToolCall] call in
            onToolCall?(trace.task, call)
        }
        if RequestTrace.enabled(config.environment) {
            calls.onLocalJournal = { [config] call, localBodyOnly in
                Self.recordToolCall(call, task: trace.task, localBodyOnly: localBodyOnly, config: config)
            }
        }
        if let access {
            calls.onConfigured = { [config] servers in
                let ids = Set(servers.compactMap(\.connectorID?.rawValue)).sorted().map(access.redacted)
                RequestTrace.record(
                    home: config.home, environment: config.environment, name: "executor-connectors",
                    payload: [
                        "taskID": trace.task, "revision": trace.revision, "executionID": executionID,
                        "executor": executor.rawValue, "connectorIDs": ids,
                        "connectorServers": servers.map(\.name).sorted().map(access.redacted),
                    ])
            }
        }
        return calls
    }

    static func recordToolCall(_ call: ExecutorToolCall, task: String, localBodyOnly: Bool, config: Configuration) {
        let item = call.summary
        var fields: [String: Any] = [
            "taskID": task, "revision": item.revision, "executionID": item.executionID,
            "executor": item.executor, "callID": item.id, "tool": item.tool, "state": item.state.rawValue,
        ]
        fields["server"] = item.server
        fields["connectorID"] = item.connectorID
        fields["connectionID"] = item.connectionID
        fields["elapsedMs"] = item.elapsedMs
        // Normal calls have a separate full task record. Private connector results live only in this journal.
        for (key, body) in [("toolInput", call.input), ("toolOutput", call.output)] {
            guard let body else { continue }
            let bytes = body.utf8
            if !localBodyOnly, bytes.count > 65_536 {
                fields[key] = String(decoding: bytes.prefix(65_536), as: UTF8.self)
                fields[key + "Clipped"] = true
            } else {
                fields[key] = body
            }
        }
        RequestTrace.record(
            home: config.home, environment: config.environment,
            name: item.kind == .mcp ? "connector-tool-call" : "executor-tool-call", payload: fields)
    }
}
