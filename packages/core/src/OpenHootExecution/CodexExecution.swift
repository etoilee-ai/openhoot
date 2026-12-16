import Foundation
import OpenHootConnectorContracts
import OpenHootConnectorExecution
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.ExecutorTaskModel

/// An app-server can send completion before acknowledging turn/start. Match notifications to the
/// outstanding turn, including while a model/list request separates two attempts on one thread.
struct CodexTurnState {
    var threadID: String?
    var requestID: Int?
    var turnID: String?
    var rejectedModel: String?
    private var finished: Set<String> = []
    private(set) var acceptedInput = false
    var beganWork = false

    mutating func start(request: Int) {
        requestID = request
        turnID = nil
        rejectedModel = nil
    }

    /// New speech is a new input, not a model retry. Remember retired turn IDs
    /// so delayed events from the preceding preparation cannot complete this one.
    mutating func advanceInput() {
        turnID = nil
        acceptedInput = false
        beganWork = false
        rejectedModel = nil
    }

    mutating func end() {
        if let turnID { finished.insert(turnID) }
        requestID = nil
    }

    mutating func accepts(_ method: String, params: [String: Any]) -> Bool {
        guard requestID != nil else { return false }
        if let thread = params["threadId"] as? String, thread != threadID { return false }
        let turn = params["turn"] as? [String: Any]
        if let id = turn?["id"] as? String ?? params["turnId"] as? String {
            guard !finished.contains(id), turnID == nil || turnID == id else { return false }
            if method == "turn/started" || method == "turn/completed" { turnID = id }
        }
        if method.hasPrefix("item/") {
            observe(params["item"] as? [String: Any], completed: method == "item/completed")
        }
        if method == "turn/completed" {
            for item in turn?["items"] as? [[String: Any]] ?? [] { observe(item, completed: true) }
        }
        return true
    }

    /// The CLI echoes our input even when the model is refused. Any other item, including a
    /// partial message or a tool start, means the task may already have had side effects.
    private mutating func observe(_ item: [String: Any]?, completed: Bool) {
        if item?["type"] as? String == "userMessage" {
            if completed { acceptedInput = true }
        } else {
            beganWork = true
        }
    }
}

/// Runs a Codex app-server turn and translates its messages into the shared execution result.
extension AgentRunner {

    /// The section the person's Codex app lists OpenHoot's task threads under.
    package nonisolated static let codexSectionName = "OpenHoot"

    /// `ephemeral` keeps the thread out of the person's Codex history (used by trials); `resume`
    /// reopens a task's earlier thread instead of starting one. A new thread is titled `name` and
    /// filed under the "OpenHoot" section of the person's Codex app.
    func runCodex(
        _ process: AgentProcess, owner: String, trace: TraceKey? = nil, launch: ExecutorLaunch,
        cwd: URL, env: [String: String], model: ExecutorTaskModel, rules: String, prompt: String, pictures: [URL] = [],
        voice: VoiceExecution? = nil, seconds: Double?, ephemeral: Bool = false, resume: String? = nil,
        name: String? = nil,
        connectorAccess: AgentConnectorAccess? = nil,
        headerRelay: MCPHeaderRelay? = nil,
        steerable: Bool = false,
        progress: @escaping (String) -> Void
    ) async throws -> ExecutionResult {
        var voice = voice
        var pending: [Int: CheckedContinuation<Data, Error>] = [:]
        var nextID = 0
        var result: ExecutionResult?
        var texts: [String] = []
        var errors: [String] = []
        var state = CodexTurnState()
        var steering: CodexSteering?
        func endSteering() {
            guard steering != nil else { return }
            steering = nil
            self.endSteering(owner, process: process)
        }
        defer { endSteering() }
        // Either the notification or the turn/start response can arrive first. Publish once.
        func offerSteering() {
            guard steerable, !ephemeral, let trace, trace.task == owner, steering == nil,
                state.requestID != nil, let thread = state.threadID, !thread.isEmpty,
                let turn = state.turnID, !turn.isEmpty
            else { return }
            let target = CodexSteering(
                process: process, revision: trace.revision, threadID: thread, turnID: turn, access: connectorAccess
            ) {
                // A replacement turn cannot safely replay or discard a change sent to this one.
                state.beganWork = true
                nextID += 1
                return nextID
            }
            steering = target
            self.offerSteering(target, for: owner)
        }
        let (turns, completion) = AsyncStream<Void>.makeStream()
        /// Titles and files a new thread once its turn has started: Codex refuses to name a
        /// thread before the turn has written its session record.
        var labelWhenStarted: (@MainActor () -> Void)?
        let executionID = UUID().uuidString
        let calls = connectorCallTrace(trace, access: connectorAccess, executor: .codex, executionID: executionID)
        defer { calls?.finish() }
        defer {
            if let trace {
                RequestTrace.record(
                    home: config.home, environment: config.environment, name: "codex-exit",
                    payload: [
                        "taskID": trace.task, "revision": trace.revision,
                        "executionID": executionID, "cancelled": cancelled.contains(owner),
                        "resultStatus": result?.status.rawValue as Any? ?? NSNull(),
                    ])
            }
        }
        process.onSend = { [config] body in
            guard voice == nil, let trace else { return }
            RequestTrace.record(
                home: config.home, environment: config.environment, name: "codex-send",
                payload: [
                    "taskID": trace.task, "revision": trace.revision,
                    "executionID": executionID, "body": body,
                ], redacting: connectorAccess?.redactor)
        }
        process.onLine = { [config] line in
            let parsed = try? jsonObject(Data(line.utf8))
            let params = parsed?["params"] as? [String: Any] ?? [:]
            let toolEvent =
                parsed?["id"] == nil
                && (parsed?["method"] as? String).map {
                    calls?.codexNotification(method: $0, params: params) == true
                } == true
            // Codex can echo spoken input and attached pictures in item or turn notifications.
            if voice == nil, let trace, !toolEvent, !line.contains("data:image"), !line.contains("userMessage"),
                trace.userConnectors?.hasPrivateSettings != true,
                !ConnectorCallTrace.containsPrivateServer(line)
            {
                RequestTrace.record(
                    home: config.home, environment: config.environment, name: "codex-receive",
                    payload: [
                        "taskID": trace.task, "revision": trace.revision,
                        "executionID": executionID, "rawBody": line,
                        "body": parsed as Any? ?? NSNull(),
                    ], redacting: connectorAccess?.redactor)
            }
            guard let value = parsed else { return }
            if let method = value["method"] as? String {
                if let id = value["id"] {
                    state.beganWork = true
                    if method == "mcpServer/elicitation/request", let voice, let access = connectorAccess,
                        let turn = state.turnID, state.requestID != nil, params["turnId"] as? String == turn,
                        let thread = state.threadID, params["threadId"] as? String == thread,
                        params["mode"] as? String == "form", let meta = params["_meta"] as? [String: Any],
                        meta["codex_approval_kind"] as? String == "mcp_tool_call",
                        let server = params["serverName"] as? String, let name = meta["tool_name"] as? String,
                        let target = AgentConnectorConfiguration.voiceTool(name, access: access, serverName: server),
                        !target.tool.isReadOnly
                    {
                        let revision = steering?.acceptedRevision ?? voice.input.revision
                        Task { @MainActor in
                            var allowed = false
                            if state.turnID == turn, state.requestID != nil, voice.plan.inputRevision == revision {
                                allowed = await voice.tools.authorize(
                                    tool: name, connection: target.connection, preflight: true)
                            }
                            let current =
                                state.turnID == turn && state.requestID != nil && process.running
                                && voice.plan.inputRevision == revision && access.valid
                                && AgentConnectorConfiguration.voiceTool(
                                    name, access: access, serverName: server)?.connection == target.connection
                            // A one-call answer, never a persisted CLI permission. The task relay
                            // rechecks the session grant before forwarding any actual operation.
                            let result: [String: Any] =
                                allowed && current
                                ? ["action": "accept", "content": [String: String]()] : ["action": "decline"]
                            try? await process.send(["id": id, "result": result], trace: false)
                        }
                        return
                    }
                    if method == "item/tool/call", let voice, params["tool"] as? String == "session_plan",
                        let turn = state.turnID, state.requestID != nil, params["turnId"] as? String == turn,
                        let current = state.threadID, params["threadId"] as? String == current
                    {
                        let response = voice.handlePlan(
                            params, inputRevision: steering?.acceptedRevision ?? voice.input.revision,
                            redact: { connectorAccess?.redacted($0) ?? $0 })
                        Task { try? await process.send(["id": id, "result": response], trace: false) }
                        return
                    }
                    Task {
                        try? await process.send([
                            "id": id, "error": ["code": -32601, "message": "Not supported"],
                        ])
                    }
                    return
                }
                guard state.accepts(method, params: params) else { return }
                if method == "turn/plan/updated", let voice, let turnID = state.turnID,
                    params["threadId"] as? String == state.threadID, params["turnId"] as? String == turnID,
                    let plan = VoiceExecution.plan(params["plan"], redact: { connectorAccess?.redacted($0) ?? $0 })
                {
                    state.beganWork = true
                    let revision = steering?.acceptedRevision ?? voice.input.revision
                    voice.plan.replace(
                        plan, base: voice.plan.version, input: revision, updateID: UUID().uuidString)
                }
                let item = params["item"] as? [String: Any] ?? [:]
                if method == "error" || method.hasSuffix("/error"),
                    let message = (params["error"] as? [String: Any])?["message"] as? String
                        ?? params["message"] as? String
                {
                    errors.append(connectorAccess?.redacted(message) ?? message)
                    if method == "error", params["willRetry"] as? Bool != true {
                        state.rejectedModel = CodexModelFallback.rejectedModel(in: message)
                    }
                }
                if method == "turn/started" {
                    offerSteering()
                    if let label = labelWhenStarted {
                        labelWhenStarted = nil
                        label()
                    }
                }
                if method == "item/completed", item["type"] as? String == "agentMessage",
                    let text = item["text"] as? String
                {
                    if item["phase"] as? String == "commentary" {
                        progress(Self.progressLine(connectorAccess?.redacted(text) ?? text))
                    } else {
                        texts.append(connectorAccess?.redacted(text) ?? text)
                    }
                }
                if method == "turn/completed", let turn = params["turn"] as? [String: Any],
                    let requestID = state.requestID
                {
                    state.end()
                    endSteering()
                    if let message = (turn["error"] as? [String: Any])?["message"] as? String {
                        errors.append(connectorAccess?.redacted(message) ?? message)
                        state.rejectedModel = CodexModelFallback.rejectedModel(in: message)
                    }
                    if turn["status"] as? String != "failed" { state.rejectedModel = nil }
                    result = .init(
                        status: turn["status"] as? String == "completed" ? .done : .failed,
                        text: texts.joined(separator: "\n\n"))
                    // A completion can precede or replace the turn/start acknowledgement.
                    pending.removeValue(forKey: requestID)?.resume(returning: Data("{}".utf8))
                    completion.yield()
                }
            } else if let id = value["id"] as? Int {
                if steering?.receive(id, response: value) == true { return }
                guard let waiter = pending.removeValue(forKey: id) else { return }
                if value["error"] != nil {
                    let message = (value["error"] as? [String: Any])?["message"] as? String ?? ""
                    if id == state.requestID {
                        state.end()
                        endSteering()
                    }
                    if let rejected = CodexModelFallback.rejectedModel(in: message) {
                        waiter.resume(throwing: CodexModelFallback.Rejection(model: rejected))
                    } else {
                        waiter.resume(
                            throwing: ExecutorFault(
                                failure: TaskFailure(.protocol, .executorRefused),
                                message: "Codex refused the request"))
                    }
                } else {
                    if id == state.requestID, let response = value["result"] as? [String: Any],
                        let turn = response["turn"] as? [String: Any], let id = turn["id"] as? String
                    {
                        if state.turnID != nil && state.turnID != id { endSteering() }
                        state.turnID = id
                        offerSteering()
                    }
                    waiter.resume(returning: (try? jsonData(value["result"] ?? [:])) ?? Data())
                }
            }
        }
        process.onExit = {
            voice?.updates?.closed()
            endSteering()
            completion.finish()
            let waiters = Array(pending.values)
            pending.removeAll()
            for waiter in waiters {
                waiter.resume(
                    throwing: ExecutorFault(
                        failure: Self.earlyExit(process), message: "Codex exited before answering",
                        processExit: process.ownExit))
            }
        }
        /// Without `stopsUnanswered`, a request Codex never answers waits for the process to end
        /// instead of ending it.
        func request(
            _ method: String, _ params: [String: Any], stopsUnanswered: Bool = true, traceRequest: Bool = true
        ) async throws -> [String: Any] {
            nextID += 1
            let id = nextID
            if method == "turn/start" { state.start(request: id) }
            let deadline = Task {
                guard stopsUnanswered else { return }
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled, pending[id] != nil { process.stop() }
            }
            defer { deadline.cancel() }
            let data: Data = try await withCheckedThrowingContinuation { waiter in
                pending[id] = waiter
                Task {
                    do {
                        var outgoing = params
                        // A permission change, mute or window switch can occur while a request
                        // is waiting for the pipe, including a fresh attempt after model refusal.
                        if method == "turn/start", let voice, let items = params["input"] as? [[String: Any]],
                            !items.isEmpty
                        {
                            let content = voice.input.content(access: connectorAccess)
                            var values: [[String: Any]] = [
                                ["type": "text", "text": content.prompt, "text_elements": []]
                            ]
                            values += content.pictures.map {
                                ["type": "image", "url": "data:image/jpeg;base64," + $0.base64EncodedString()]
                            }
                            outgoing["input"] = values
                        }
                        try await process.send(
                            ["id": id, "method": method, "params": outgoing], trace: traceRequest && voice == nil)
                    } catch {
                        pending.removeValue(forKey: id)?.resume(throwing: error)
                    }
                }
            }
            do { return try jsonObject(data) } catch {
                throw ExecutorFault(
                    failure: TaskFailure(.protocol, .executorUnknown),
                    message: error.localizedDescription)
            }
        }
        var selection = model
        var fallback = CodexModelFallback()
        func changeModel(after rejected: String?) async throws -> Bool {
            guard let rejected, !state.beganWork,
                selection.explicitModel == nil || selection.explicitModel == rejected,
                process.running, !process.timedOut
            else { return false }
            try checkCancellation(owner)
            let next = try await fallback.next(after: rejected) {
                try await AgentModelCatalog.codex { try await request("model/list", $0) }
            }
            try checkCancellation(owner)
            guard let next, !state.beganWork, process.running, !process.timedOut,
                connectorAccess?.valid != false
            else {
                return false
            }
            selection = ExecutorTaskModel(
                defaultModel: next.id, defaultEffort: CodexModelFallback.effort(model.explicitEffort, for: next),
                defaultServiceTier: next.supportsFast == false ? "default" : model.serviceTier)
            return true
        }
        var turnRequested = false
        var launched = false
        do {
            try launch.requireCurrent(.codex)
            try process.start(
                [launch.executable, "app-server"], launch: launch, cwd: cwd, environment: env, seconds: seconds)
            launched = true
            var client: [String: Any] = [
                "clientInfo": ["name": "openhoot", "title": "OpenHoot", "version": "0.1.0"]
            ]
            if voice != nil { client["capabilities"] = ["experimentalApi": true] }
            _ = try await request("initialize", client)
            try await process.send(["method": "initialized", "params": [String: String]()])
            var configuration: [String: Any] = ["skills.include_instructions": false]
            let sandbox = voice == nil ? "dangerFullAccess" : "readOnly"
            let approvals =
                voice != nil && connectorAccess?.availableServers.isEmpty == false
                ? "on-request" : "never"
            var thread: [String: Any] = [
                "cwd": cwd.path, "approvalPolicy": approvals, "approvalsReviewer": "user",
                "sandbox": voice == nil ? "danger-full-access" : "read-only",
                "developerInstructions": rules,
            ]
            if voice != nil {
                // This interactive executor operates through granted connectors. There is no
                // independent shell, goal worker or delegated agent in the voice conversation.
                for feature in ["multi_agent", "multi_agent_v2", "goals", "shell_tool"] {
                    configuration["features." + feature] = false
                }
                if resume == nil { thread["dynamicTools"] = [VoiceExecution.planTool] }
            }
            if ephemeral { thread["ephemeral"] = true }
            if let resume { thread["threadId"] = resume }
            var serverNames: [String] = []
            if let connectorAccess {
                guard connectorAccess.valid else { throw CoreFailure("Connector access for this task was withdrawn") }
                let servers = try AgentConnectorConfiguration.codex(connectorAccess, relay: headerRelay)
                serverNames = servers.keys.map { String($0.dropFirst("mcp_servers.".count)) }
                configuration.merge(servers) { _, direct in direct }
            }
            let opened: [String: Any]
            while true {
                configuration["model_reasoning_effort"] = selection.explicitEffort
                thread["config"] = configuration
                thread["model"] = selection.explicitModel
                thread["serviceTier"] = selection.serviceTier
                do {
                    opened = try await request(
                        resume == nil ? "thread/start" : "thread/resume", thread,
                        traceRequest: trace?.userConnectors == nil)
                    break
                } catch let refusal as CodexModelFallback.Rejection {
                    guard try await changeModel(after: refusal.model) else { throw refusal }
                }
            }
            guard opened["approvalPolicy"] as? String == approvals,
                (opened["sandbox"] as? [String: Any])?["type"] as? String == sandbox,
                let openedPath = opened["cwd"] as? String,
                URL(fileURLWithPath: openedPath).resolvingSymlinksInPath().standardizedFileURL.path
                    == cwd.resolvingSymlinksInPath().standardizedFileURL.path,
                let id = (opened["thread"] as? [String: Any])?["id"] as? String
            else {
                throw ExecutorFault(
                    failure: TaskFailure(.protocol, .executorResultDirMissing),
                    message: "Codex did not open the requested task result directory")
            }
            guard !id.isEmpty, voice == nil || resume == nil || resume == id else {
                throw CoreFailure("Codex did not restore the requested conversation.")
            }
            state.threadID = id
            voice?.opened(.init(executor: ExecutorID.codex.rawValue, id: id))
            calls?.configured(serverNames)
            turnRequested = true
            // Titling and filing the new thread goes out once its turn has started, so it never
            // holds the task up; it may be lost if the turn ends first, and it cannot fail the task.
            if let name, !ephemeral, resume == nil {
                let ask: @MainActor (String, [String: Any]) async throws -> [String: Any] = {
                    try await request($0, $1, stopsUnanswered: false)
                }
                labelWhenStarted = {
                    Task { @MainActor in
                        await self.threadSections.label(id, name: name, process: process, ask)
                    }
                }
            }
            var inputs: [[String: Any]] = [["type": "text", "text": prompt, "text_elements": []]]
            if voice == nil { inputs += pictures.map { ["type": "localImage", "path": $0.path] } }
            var turn: [String: Any] = [
                "threadId": id,
                "input": inputs,
                "approvalPolicy": approvals, "approvalsReviewer": "user",
                "sandboxPolicy": ["type": sandbox],
            ]
            var completions = turns.makeAsyncIterator()
            while true {
                repeat {
                    result = nil
                    // A failed turn can already have stored the user message and pictures. Resume it
                    // with no additional input instead of duplicating the instruction in the thread.
                    if state.acceptedInput { turn["input"] = [[String: Any]]() }
                    errors.removeAll()
                    turn["model"] = selection.explicitModel
                    turn["serviceTier"] = selection.serviceTier
                    turn["effort"] = selection.explicitEffort
                    do {
                        _ = try await request("turn/start", turn)
                        _ = await completions.next()
                        try Task.checkCancellation()
                    } catch let refusal as CodexModelFallback.Rejection {
                        state.rejectedModel = refusal.model
                        errors.append(refusal.localizedDescription)
                    } catch {
                        // An exiting CLI can have a final notification still buffered on stdout.
                        if !process.running { _ = await process.wait() }
                        if result == nil { throw error }
                    }
                } while try await changeModel(after: state.rejectedModel)
                // A fast inspection often finishes before the person stops speaking.
                // Keep the same server and thread alive for the next actual input.
                // The owner returns nil for a settled turn, cancellation or a retired pipe.
                guard result?.status == .done, let updates = voice?.updates,
                    let next = await updates.next({
                        process.running && !process.timedOut && connectorAccess?.valid != false
                    })
                else { break }
                try checkCancellation(owner)
                state.advanceInput()
                texts.removeAll(keepingCapacity: true)
                voice?.input = next
                turn["input"] = [["type": "text", "text": next.text, "text_elements": []] as [String: Any]]
            }
            process.stop()
            _ = await process.wait()
            try checkCancellation(owner)
        } catch {
            if process.started {
                process.stop()
                _ = await process.wait()
            }
            if cancelled.contains(owner) { throw error }
            // Other errors after the start are writes to a process that has gone away.
            let fault = error as? ExecutorFault
            let failure =
                process.timedOut
                ? TaskFailure(.running, .executorTimeout)
                : fault?.failure
                    ?? (launched ? Self.earlyExit(process) : TaskFailure(.spawn, .executorSpawnFailed))
            let exit = fault?.processExit ?? process.ownExit
            // A model refusal does not mean a resumed session was lost. Do not restart the task.
            if error is CodexModelFallback.Rejection {
                throw ExecutorFault(
                    failure: TaskFailure(.protocol, .executorRefused), message: error.localizedDescription,
                    processExit: exit)
            }
            if turnRequested {
                throw ExecutorFault(
                    failure: failure, message: error.localizedDescription, processExit: exit)
            }
            throw ExecutorUnavailable(
                reason: error.localizedDescription, failure: failure, processExit: exit)
        }
        if var result, result.status == .done || !result.text.isEmpty {
            if result.status == .failed {
                result.failure = Self.unfinished(.codex, errors.last)
                result.processExit = process.ownExit
            }
            if let id = state.threadID, !ephemeral {
                result.session = TaskSession(executor: ExecutorID.codex.rawValue, id: id)
            }
            return result
        }
        if result == nil, process.timedOut, let seconds {
            throw ExecutorProblem.timedOut(.codex, seconds: seconds)
        }
        guard let error = errors.last else {
            var failed = ExecutionResult(
                status: .failed, text: result == nil ? "Codex 没有返回完整结果" : "Codex 没有完成任务",
                failure: TaskFailure(.running, .executorNoResult),
                problem: CoreProblem(result == nil ? "executor.codex_incomplete" : "executor.codex_not_done", text: ""))
            failed.processExit = process.ownExit
            return failed
        }
        if ExecutorID.codex.reportsSignedOut(error) { throw ExecutorProblem.signedOut(.codex) }
        var failed = ExecutionResult(
            status: .failed, text: "Codex 没有完成任务：\(error.prefix(300))",
            failure: Self.unfinished(.codex, error),
            problem: CoreProblem(
                "executor.codex_not_done", ["detail": String(error.prefix(300))], text: ""))
        failed.processExit = process.ownExit
        return failed
    }
}

/// Shares the lookup of the OpenHoot section across concurrent Codex tasks.
@MainActor
final class CodexThreadSections {
    /// The "OpenHoot" section of the person's Codex threads, once found or made, and the lookup
    /// that finds or makes it.
    private var codexSection: String?
    private var codexSectionLookup: Task<String?, Never>?

    /// Titles a new Codex thread and files it under the person's "OpenHoot" section, creating the
    /// section the first time. Codex versions without these requests refuse them; nothing follows.
    fileprivate func label(
        _ thread: String, name: String, process: AgentProcess,
        _ request: @escaping @MainActor (String, [String: Any]) async throws -> [String: Any]
    ) async {
        // The session record may still be empty when the turn starts; Codex then refuses the name.
        for attempt in 1...5 {
            if (try? await request("thread/name/set", ["threadId": thread, "name": name])) != nil {
                break
            }
            guard attempt < 5, process.running else { break }
            try? await Task.sleep(for: .milliseconds(200 * attempt))
        }
        if let section = codexSection {
            if (try? await request(
                "thread/section/move", ["threadId": thread, "sectionId": section])) != nil
            {
                return
            }
            // The person may have removed the section; find or make it again, unless the
            // process just ended.
            guard process.running else { return }
            if codexSection == section { codexSection = nil }
        }
        guard let section = await taskSection(request) else { return }
        _ = try? await request(
            "thread/section/move", ["threadId": thread, "sectionId": section])
    }

    /// The "OpenHoot" section, found or made once even when several tasks start together.
    private func taskSection(
        _ request: @escaping @MainActor (String, [String: Any]) async throws -> [String: Any]
    ) async -> String? {
        if let codexSection { return codexSection }
        if let lookup = codexSectionLookup { return await lookup.value }
        let lookup = Task { @MainActor () -> String? in
            var cursor: String?
            for _ in 0..<10 {
                var params: [String: Any] = [:]
                if let cursor { params["cursor"] = cursor }
                guard let listed = try? await request("threadSection/list", params) else {
                    return nil
                }
                if let found = (listed["data"] as? [[String: Any]])?.first(where: {
                    $0["name"] as? String == AgentRunner.codexSectionName
                })?["id"] as? String {
                    return found
                }
                cursor = listed["nextCursor"] as? String
                if cursor == nil { break }
            }
            // Only a complete listing without one makes a new section, so none is made twice.
            guard cursor == nil else { return nil }
            let created = try? await request(
                "threadSection/create", ["name": AgentRunner.codexSectionName])
            return (created?["section"] as? [String: Any])?["id"] as? String
        }
        codexSectionLookup = lookup
        let section = await lookup.value
        codexSectionLookup = nil
        codexSection = section
        return section
    }
}
