import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors

/// Normalizes Codex and Claude tool events, distinguishing calls to the MCP servers supplied by OpenHoot.
@MainActor
package final class ConnectorCallTrace {
    private let content: ToolCallContent
    private let revision: Int
    private let executionID: String
    private let executor: String
    private let record: (ExecutorToolCall) -> Void
    private var servers: [MCPServerBinding] = []
    private var pending: [String: ExecutorToolCall] = [:]
    private var outputDeltas: [String: String] = [:]
    private var completed: Set<String> = []

    package init(
        access: AgentConnectorAccess?, environment: [String: String], revision: Int, executionID: String,
        executor: String, record: @escaping (ExecutorToolCall) -> Void
    ) {
        content = ToolCallContent(access: access, environment: environment)
        self.revision = revision
        self.executionID = executionID
        self.executor = executor
        self.record = record
    }

    package var onConfigured: (([MCPServerBinding]) -> Void)?
    /// The local request journal can inspect a currently bound private connector. Task history gets metadata.
    package var onLocalJournal: ((ExecutorToolCall, _ localBodyOnly: Bool) -> Void)?

    package func configured(_ names: [String]) {
        let accepted = Set(names)
        servers = (content.access?.servers ?? []).filter { accepted.contains($0.name) }.sorted {
            $0.name.count > $1.name.count
        }
        onConfigured?(servers)
    }

    private func call(tool: String, kind: ExecutorToolCall.Kind = .tool, serverName: String? = nil)
        -> ExecutorToolCall
    {
        let server = serverName.flatMap { name in servers.first { $0.name == name } }
        let valid =
            (1...128).contains(tool.utf8.count)
            && tool.range(of: #"[^A-Za-z0-9_.-]"#, options: .regularExpression) == nil
        return ExecutorToolCall(
            summary: .init(
                revision: revision, executionID: executionID, executor: executor,
                kind: server == nil ? kind : .mcp, tool: valid ? content.redacted(tool) : "[redacted]",
                server: serverName.map { String(content.redacted($0).prefix(180)) },
                connectorID: server?.connectorID.map { content.redacted($0.rawValue) },
                connectionID: server?.connectionID.uuidString.lowercased()))
    }

    private static let privateDefinitions = ConnectorRegistry.definitions.filter(\.privateToolContent)

    package static func containsPrivateServer(_ line: String) -> Bool {
        privateDefinitions.contains { line.contains($0.serverName) }
    }

    private func keepsTaskBody(_ call: ExecutorToolCall) -> Bool {
        let summary = call.summary
        // A resumed CLI session can also replay an event after the original grant has been revoked.
        return !Self.privateDefinitions.contains { definition in
            summary.connectorID == definition.id.rawValue || summary.server == definition.serverName
                || summary.tool.hasPrefix("mcp__" + definition.serverName + "__")
        }
    }

    private func capturesBody(_ call: ExecutorToolCall) -> Bool {
        keepsTaskBody(call) || (onLocalJournal != nil && call.summary.kind == .mcp && call.summary.connectionID != nil)
    }

    private func publish(_ call: ExecutorToolCall) {
        let localBodyOnly = !keepsTaskBody(call)
        record(localBodyOnly ? ExecutorToolCall(summary: call.summary) : call)
        onLocalJournal?(call, localBodyOnly)
    }

    private struct Fields {
        var tool: String
        var kind = ExecutorToolCall.Kind.tool
        var serverName: String?
        var label: String?
        var input: Any?
        var output: Any?
        var failed = false
    }

    private func codexFields(_ item: [String: Any], type: String) -> Fields? {
        switch type {
        case "mcpToolCall":
            guard let name = item["server"] as? String, let tool = item["tool"] as? String else { return nil }
            let error = item["error"] as? [String: Any]
            let result = item["result"] as? [String: Any]
            return Fields(
                tool: tool, serverName: name, input: item["arguments"],
                output: error ?? result, failed: error != nil || result?["isError"] as? Bool == true)
        case "commandExecution":
            let actions = item["commandActions"] as? [[String: Any]]
            let action = actions?.first?["type"] as? String
            let kind: ExecutorToolCall.Kind =
                action == "read" ? .file : ["search", "listFiles"].contains(action) ? .search : .command
            return Fields(
                tool: type, kind: kind, label: item["command"] as? String,
                input: item.filter { ["command", "cwd", "commandActions"].contains($0.key) },
                output: item["aggregatedOutput"] as? String, failed: (item["exitCode"] as? Int ?? 0) != 0)
        case "fileChange":
            let changes = item["changes"] as? [[String: Any]]
            return Fields(
                tool: type, kind: .file, label: changes?.compactMap { $0["path"] as? String }.joined(separator: ", "),
                input: changes?.map { $0.filter { $0.key != "diff" } }, output: changes)
        case "webSearch":
            return Fields(
                tool: type, kind: .search, label: item["query"] as? String, input: item["action"] ?? item["query"],
                output: item["results"])
        case "dynamicToolCall":
            return Fields(
                tool: item["tool"] as? String ?? type, input: item["arguments"],
                output: item["contentItems"], failed: item["success"] as? Bool == false)
        case "collabAgentToolCall":
            return Fields(tool: item["tool"] as? String ?? type, input: item["prompt"], output: item["agentsStates"])
        case "imageView": return Fields(tool: type, kind: .file, label: item["path"] as? String, input: item["path"])
        case "imageGeneration":
            return Fields(tool: type, input: item["revisedPrompt"], output: item["failure"] ?? item["savedPath"])
        case "functionCallOutput": return Fields(tool: item["name"] as? String ?? type, output: item["output"])
        case "sleep": return Fields(tool: type, input: item["durationMs"])
        case "contextCompaction": return Fields(tool: type)
        default: return nil
        }
    }

    /// Tool bodies go to the sanitized recorder. Other protocol frames keep their usual raw diagnostics.
    @discardableResult
    package func codexNotification(method: String, params: [String: Any]) -> Bool {
        if method == "item/commandExecution/outputDelta" || method == "item/fileChange/outputDelta" {
            if let id = params["itemId"] as? String, pending[id] != nil, let delta = params["delta"] as? String {
                outputDeltas[id, default: ""] += delta
            }
            return true
        }
        if method.hasPrefix("item/mcpToolCall/") { return true }
        return codex(method: method, item: params["item"] as? [String: Any] ?? [:])
    }

    @discardableResult
    package func codex(method: String, item: [String: Any]) -> Bool {
        guard method == "item/started" || method == "item/completed",
            let type = item["type"] as? String, let fields = codexFields(item, type: type)
        else { return false }
        let started = method == "item/started"
        guard let id = item["id"] as? String, !completed.contains(id), !(started && pending[id] != nil) else {
            return true
        }
        var value = pending[id] ?? call(tool: fields.tool, kind: fields.kind, serverName: fields.serverName)
        if capturesBody(value), let input = fields.input { value.input = content.render(input) }
        if keepsTaskBody(value), let label = fields.label {
            value.summary.label = String(content.redacted(label).prefix(180))
        }
        if started {
            start(id, value)
            return true
        }
        if capturesBody(value) { value.output = content.render(fields.output) }
        let status = item["status"] as? String
        let state: ExecutorToolCall.State
        if fields.failed || ["failed", "declined"].contains(status) {
            state = .failed
        } else if status == "completed" || (status == nil && type != "mcpToolCall") {
            state = .done
        } else {
            state = .unconfirmed
        }
        if let ms = item["durationMs"] as? Int, ms >= 0 { value.summary.elapsedMs = ms }
        finish(id, value, state: state)
        return true
    }

    /// Records tool blocks and returns the remaining message for the journal, or nil for an ordinary frame.
    @discardableResult
    package func claude(_ value: [String: Any]) -> [String: Any]? {
        guard let role = value["type"] as? String, role == "assistant" || role == "user",
            var message = value["message"] as? [String: Any], let parts = message["content"] as? [Any]
        else { return nil }
        var remaining: [Any] = []
        for block in parts {
            guard let part = block as? [String: Any], let type = part["type"] as? String,
                type == "tool_use" || type == "tool_result"
            else {
                remaining.append(block)
                continue
            }
            if role == "assistant", type == "tool_use", let id = part["id"] as? String,
                pending[id] == nil, !completed.contains(id), let name = part["name"] as? String
            {
                let server = servers.first { name.hasPrefix("mcp__" + $0.name + "__") }
                let tool = server.map { String(name.dropFirst("mcp__".count + $0.name.count + 2)) } ?? name
                let kind: ExecutorToolCall.Kind
                switch tool {
                case "Bash": kind = .command
                case "Read", "Edit", "Write", "NotebookEdit": kind = .file
                case "Grep", "Glob", "WebSearch", "WebFetch": kind = .search
                default: kind = .tool
                }
                var call = call(tool: tool, kind: kind, serverName: server?.name)
                if keepsTaskBody(call) {
                    let inputs = part["input"] as? [String: Any]
                    if let label = ["command", "file_path", "pattern", "query", "url"].compactMap({
                        inputs?[$0] as? String
                    }).first {
                        call.summary.label = String(content.redacted(label).prefix(180))
                    }
                }
                if capturesBody(call) { call.input = content.render(part["input"]) }
                start(id, call)
            } else if role == "user", type == "tool_result", let id = part["tool_use_id"] as? String,
                var call = pending[id]
            {
                if capturesBody(call) { call.output = content.render(part["content"]) }
                finish(id, call, state: part["is_error"] as? Bool == true ? .failed : .done)
            }
        }
        guard remaining.count < parts.count else { return nil }
        var frame = value
        message["content"] = remaining
        frame["message"] = message
        // Some Claude frames repeat the raw tool result outside message.content.
        frame.removeValue(forKey: "tool_use_result")
        frame.removeValue(forKey: "toolUseResult")
        return frame
    }

    private func start(_ id: String, _ call: ExecutorToolCall) {
        pending[id] = call
        publish(call)
    }

    private func finish(_ id: String, _ call: ExecutorToolCall, state: ExecutorToolCall.State) {
        var call = call
        if let delta = outputDeltas.removeValue(forKey: id), call.output == nil, capturesBody(call) {
            call.output = content.render(delta)
        }
        call.summary.state = state
        pending.removeValue(forKey: id)
        completed.insert(id)
        publish(call)
    }

    package func finish() {
        for (id, call) in pending { finish(id, call, state: .unconfirmed) }
    }
}
