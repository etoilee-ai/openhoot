import Foundation
import OpenHootConnectorContracts
import OpenHootConnectorExecution
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.ExecutorTaskModel

/// Translates a Claude Code stream into progress, tool calls and a single task result.
extension AgentRunner {

    /// `--name` arrived in Claude Code 2.1.76; an older CLI refuses the whole run over it, so a
    /// known older version runs untitled. An unknown version is taken to have it.
    package static func claudeTakesName(version line: String?) -> Bool {
        guard let number = versionNumber(line) else { return true }
        let parts = number.prefix { $0.isNumber || $0 == "." }.split(separator: ".").map {
            Int($0) ?? 0
        }
        let minimum = [2, 1, 76]
        for (part, least) in zip(parts + Array(repeating: 0, count: 3), minimum) where part != least {
            return part > least
        }
        return true
    }

    /// Claude Code's user message: the prompt alone, or the prompt and the pictures it mentions.
    package nonisolated static func claudeContent(_ prompt: String, pictures: [URL], inline: [Data] = []) throws -> Any
    {
        guard !pictures.isEmpty || !inline.isEmpty else { return prompt }
        let data = try pictures.map { try Data(contentsOf: $0) } + inline
        let images: [[String: Any]] = data.map {
            [
                "type": "image",
                "source": [
                    "type": "base64", "media_type": "image/jpeg",
                    "data": $0.base64EncodedString(),
                ],
            ]
        }
        return [["type": "text", "text": prompt]] + images
    }

    /// `session` keeps the conversation on disk under that ID (`resume` reopens it); without one,
    /// as for a trial, nothing is saved. A new session is titled `name` in the person's Claude apps.
    func runClaude(
        _ process: AgentProcess, owner: String, trace: TraceKey? = nil, launch: ExecutorLaunch,
        cwd: URL, env: [String: String], model: ExecutorTaskModel, rules: String, prompt: String, pictures: [URL] = [],
        voice: VoiceExecution? = nil, seconds: Double?, session: (id: String, resume: Bool)? = nil, name: String? = nil,
        connectorAccess: AgentConnectorAccess? = nil,
        headerRelay: MCPHeaderRelay? = nil, progress: @escaping (String) -> Void
    ) async throws -> ExecutionResult {
        var result: String?
        var subtype: String?
        var succeeded = false
        // Subagents and commands started in the background; a turn that ends while one runs is
        // only waiting for it, so the task is not finished yet (#233).
        var background: Set<String> = []
        var receivedFinalResult = false
        var env = env
        // Background work would outlive the turn OpenHoot reads as the task's end; run it in the turn.
        env["CLAUDE_CODE_DISABLE_BACKGROUND_TASKS"] = "1"
        let executionID = UUID().uuidString
        let calls = connectorCallTrace(trace, access: connectorAccess, executor: .claude, executionID: executionID)
        defer { calls?.finish() }
        process.onSend = { [config] body in
            guard voice == nil, let trace else { return }
            RequestTrace.record(
                home: config.home, environment: config.environment, name: "claude-send",
                payload: [
                    "taskID": trace.task, "revision": trace.revision,
                    "executionID": executionID, "body": Self.withoutPictures(body),
                ], redacting: connectorAccess?.redactor)
        }
        var sawOutput = false
        process.onLine = { [config] line in
            sawOutput = true
            let parsed = try? jsonObject(Data(line.utf8))
            let remainingMessage = parsed.flatMap { calls?.claude($0) }
            if voice == nil, let trace, trace.userConnectors?.hasPrivateSettings != true,
                !ConnectorCallTrace.containsPrivateServer(line)
            {
                var payload: [String: Any] = [
                    "taskID": trace.task, "revision": trace.revision, "executionID": executionID,
                ]
                if let remainingMessage {
                    payload["body"] = remainingMessage
                } else {
                    payload["rawBody"] = line
                }
                RequestTrace.record(
                    home: config.home, environment: config.environment, name: "claude-receive",
                    payload: payload, redacting: connectorAccess?.redactor)
            }
            guard let value = parsed else { return }
            if value["type"] as? String == "assistant",
                let message = value["message"] as? [String: Any]
            {
                for part in message["content"] as? [[String: Any]] ?? [] {
                    if let text = part["text"] as? String {
                        progress(Self.progressLine(connectorAccess?.redacted(text) ?? text))
                    }
                }
            }
            if value["type"] as? String == "system", let task = value["task_id"] as? String {
                switch value["subtype"] as? String {
                case "task_started" where value["is_backgrounded"] as? Bool == true:
                    background.insert(task)
                case "task_notification": background.remove(task)
                default: break
                }
            }
            if value["type"] as? String == "result" {
                result = (value["result"] as? String).map { connectorAccess?.redacted($0) ?? $0 }
                subtype = value["subtype"] as? String
                succeeded =
                    value["subtype"] as? String == "success" && value["is_error"] as? Bool != true
                // Claude Code starts another turn when the background work reports back.
                receivedFinalResult = background.isEmpty
                if receivedFinalResult { process.stop() }
            }
        }
        var launched = false
        do {
            let persistence =
                session.map {
                    $0.resume
                        ? ["--resume", $0.id]
                        : ["--session-id", $0.id] + (name.map { ["--name", $0] } ?? [])
                }
                ?? ["--no-session-persistence"]
            var options = ["--settings", try jsonText(["fastMode": model.fast, "fastModePerSessionOptIn": false])]
            if voice != nil {
                // Keep the selected agent as a single conversational executor. Only granted
                // task connectors are attached, using the existing live MCP control channel.
                options += ["--tools", "", "--strict-mcp-config", "--permission-mode", "dontAsk"]
                let allowed = connectorAccess?.availableServers.map { "mcp__" + $0.name + "__*" } ?? []
                if !allowed.isEmpty { options += ["--allowedTools"] + allowed }
            } else {
                options += ["--dangerously-skip-permissions"]
            }
            if let explicit = model.explicitModel { options += ["--model", explicit] }
            if let effort = model.explicitEffort { options += ["--effort", effort] }
            try launch.requireCurrent(.claude)
            try process.start(
                [
                    launch.executable, "-p", "--input-format", "stream-json", "--output-format",
                    "stream-json",
                    "--verbose", "--max-budget-usd", "2",
                ] + options + persistence
                    + ["--append-system-prompt", rules], launch: launch, cwd: cwd, environment: env,
                seconds: seconds)
            launched = true
            if let connectorAccess {
                let servers = try await AgentConnectorConfiguration.connectClaude(
                    access: connectorAccess, relay: headerRelay
                ) { request in
                    try await process.claudeControl(request, timeoutSeconds: 30)
                }
                calls?.configured(servers)
            }
            let content = voice?.input.content(access: connectorAccess)
            if let session { voice?.opened(.init(executor: ExecutorID.claude.rawValue, id: session.id)) }
            try await process.send([
                "type": "user",
                "message": [
                    "role": "user",
                    "content": try Self.claudeContent(
                        content?.prompt ?? prompt, pictures: pictures, inline: content?.pictures ?? []),
                ],
            ])
            _ = await process.wait()
        } catch {
            if process.started {
                process.stop()
                _ = await process.wait()
            }
            if cancelled.contains(owner) {
                throw error
            }
            let failure =
                launched ? Self.earlyExit(process) : TaskFailure(.spawn, .executorSpawnFailed)
            if !sawOutput {
                throw ExecutorUnavailable(
                    reason: error.localizedDescription, failure: failure,
                    processExit: process.ownExit)
            }
            throw ExecutorFault(
                failure: failure, message: error.localizedDescription,
                processExit: process.ownExit)
        }
        try checkCancellation(owner)
        if process.timedOut, result == nil || !receivedFinalResult, let seconds {
            throw ExecutorProblem.timedOut(.claude, seconds: seconds)
        }
        if succeeded, receivedFinalResult, let result {
            var done = ExecutionResult(status: .done, text: result)
            done.session = session.map { TaskSession(executor: ExecutorID.claude.rawValue, id: $0.id) }
            return done
        }
        // Nothing was printed, so the task never reached Claude Code.
        if !sawOutput {
            throw ExecutorUnavailable(
                reason: "Claude Code exited before answering", failure: Self.earlyExit(process),
                processExit: process.ownExit)
        }
        let detail = (result ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ExecutorID.claude.reportsSignedOut(detail) { throw ExecutorProblem.signedOut(.claude) }
        throw ExecutorFault(
            failure: Self.unfinished(.claude, detail),
            message: detail.isEmpty
                ? "Claude Code 没有返回成功结果（\(subtype ?? "没有结果")）"
                : "Claude Code 没有返回成功结果：\(detail.prefix(300))",
            processExit: process.ownExit,
            problem: CoreProblem(
                "executor.claude_no_result",
                detail.isEmpty
                    ? subtype.map { ["subtype": $0] } ?? [:]
                    : ["detail": String(detail.prefix(300))], text: ""))
    }
}
