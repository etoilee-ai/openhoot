import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootPorts
import OpenHootSupport

package typealias AgentDeadlineScheduler =
    @MainActor (Duration, @escaping @MainActor () -> Void) -> Task<Void, Error>

/// Private stdio channel for model inference. Neither direction goes through executor tracing.
@MainActor
final class IntentAgentConnection {
    enum Kind: Equatable {
        case codex
        case claude(IntentModelSettings.Options, system: String)
        /// A short-lived metadata session, opened without a selected model or an inference request.
        case catalog(ExecutorID)

        var agent: ExecutorID {
            switch self {
            case .codex: .codex
            case .claude: .claude
            case .catalog(let id): id
            }
        }
    }

    let kind: Kind
    let process: AgentProcess
    private let timeout: Double
    private let scheduleDeadline: AgentDeadlineScheduler
    private let cwd: URL
    private let checkMeetingSelection: (() throws -> Void)?
    private var isMeeting: Bool { checkMeetingSelection != nil }
    // Keep tools, plugins and their instructions out of text-only inference.
    // Model discovery keeps the user's configuration.
    private static let textOnlyArguments = [
        "-c", "features.shell_tool=false", "-c", "features.apps=false",
        "-c", "mcp_servers={}", "-c", "features.view_image=false", "-c", "features.image_generation=false",
        "-c", "features.plugins=false", "-c", "web_search=\"disabled\"", "-c", "features.multi_agent=false",
        "-c", "features.hooks=false", "-c", "features.memories=false", "-c", "history.persistence=\"none\"",
        "-c", "notify=[]", "-c", "analytics.enabled=false", "-c", "otel.log_user_prompt=false",
    ]
    private var nextID = 0
    private var pending: [String: CheckedContinuation<Data, Error>] = [:]
    private var startup: Task<Void, Error>?
    private var claudeCatalog: [IntentModelOption] = []
    /// Each intent request has its own ephemeral thread on the shared Codex process.
    private struct CodexTurn {
        let key: String
        let thread: CodexThread
        var state = CodexTurnState()
        var cancelled = false
    }
    /// A shared CLI may have multiple inferences in flight. Only expire the exchange
    /// belonging to this request, even when it moves on to a catalog page or another turn.
    private final class InferenceDeadline {
        var key: String?
        var expired = false
    }

    private var turns: [String: CodexTurn] = [:]
    private var answers: [String: String] = [:]
    private var usage: [String: [String: Int]] = [:]
    private(set) var finished: Task<Void, Never>?
    private var borrowers = 0
    private var interrupts = 0
    private var retiring = false
    var canReuse: Bool { !retiring && interrupts == 0 && process.running }

    init(
        kind: Kind, process: AgentProcess, timeout: Double, cwd: URL,
        scheduleDeadline: @escaping AgentDeadlineScheduler, checkMeetingSelection: (() throws -> Void)? = nil
    ) {
        self.kind = kind
        self.process = process
        self.timeout = timeout
        self.scheduleDeadline = scheduleDeadline
        self.cwd = cwd
        self.checkMeetingSelection = checkMeetingSelection
    }

    func start(
        launch: ExecutorLaunch, environment: [String: String],
        onExit: @escaping () -> Void
    ) throws {
        var environment = environment
        var command = launch.node.map { [$0, launch.executable] } ?? [launch.executable]
        switch kind.agent {
        case .codex:
            command.append("app-server")
            if isMeeting { command += ["--log-dir", cwd.path] }
            if kind == .codex { command += Self.textOnlyArguments }
        case .claude:
            environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
            environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
            environment["CLAUDE_CODE_DISABLE_ATTACHMENTS"] = "1"
            environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
            environment["CLAUDE_CODE_DISABLE_NONSTREAMING_FALLBACK"] = "1"
            command += [
                "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                "--tools", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
                "--no-chrome",
            ]
            command += isMeeting ? ["--restricted"] : ["--setting-sources", "user"]
            command += ["--permission-mode", "dontAsk", "--max-turns", "1"]
            var settings = ["disableAllHooks": true]
            if case .claude(let options, let system) = kind {
                if options.model != "default" { command += ["--model", options.model] }
                if options.effort != "default" { command += ["--effort", options.effort] }
                command += ["--system-prompt", system]
                settings["fastMode"] = options.fast
                settings["fastModePerSessionOptIn"] = false
            }
            command += ["--settings", try jsonText(settings)]
        }
        process.onLine = { [weak self] line in self?.receive(line) }
        if isMeeting { process.maximumOutputBytes = 4 * 1024 * 1024 }
        let lifetime: Double? = if case .catalog = kind { timeout } else { isMeeting ? timeout : nil }
        try process.start(command, launch: launch, cwd: cwd, environment: environment, seconds: lifetime)
        finished = Task {
            // Drain stdout first: a CLI can exit immediately after writing its final reply.
            _ = await process.wait()
            if process.timedOut {
                failPending(ExecutorProblem.timedOut(kind.agent, seconds: timeout))
            } else {
                failPending(
                    CoreFailure("The local agent exited before responding. Check its installation and sign-in."))
            }
            onExit()
        }
        startup = Task {
            do {
                switch kind.agent {
                case .codex:
                    var params: [String: Any] = [
                        "clientInfo": ["name": "openhoot", "title": "OpenHoot", "version": "1"]
                    ]
                    if kind == .codex { params["capabilities"] = ["experimentalApi": true] }
                    _ = try await rpc("initialize", params)
                    try await process.send(["method": "initialized", "params": [:] as [String: String]], trace: false)
                    if isMeeting {
                        let status = try await rpc("getAuthStatus", ["includeToken": false, "refreshToken": false])
                        guard let method = status["authMethod"] as? String,
                            ["chatgpt", "chatgptAuthTokens", "apikey"].contains(method)
                        else { throw CoreFailure("Codex is not signed in.") }
                    }
                case .claude:
                    let response = try await exchange(
                        [
                            "type": "control_request", "request_id": "init",
                            "request": ["subtype": "initialize"],
                        ], key: "init")
                    guard let envelope = response["response"] as? [String: Any],
                        envelope["subtype"] as? String == "success"
                    else {
                        throw CoreFailure("Claude Code did not accept initialization. Check your Claude Code version.")
                    }
                    let info = envelope["response"] as? [String: Any] ?? [:]
                    guard case .claude(let options, _) = kind else {
                        claudeCatalog = try AgentModelCatalog.claude(info)
                        return
                    }
                    if options.fast && !["on", "cooldown"].contains(info["fast_mode_state"] as? String ?? "") {
                        throw CoreFailure(
                            "Fast mode is unavailable for this Claude model or account. Turn off Fast or choose a supported model."
                        )
                    }
                    if options.effort != "default",
                        let models = info["models"] as? [[String: Any]],
                        let model = models.first(where: { $0["value"] as? String == options.model })
                    {
                        if model["supportsEffort"] as? Bool != true
                            || (model["supportedEffortLevels"] as? [String])?.contains(options.effort) == false
                        {
                            throw CoreFailure(
                                "This Claude model does not support the selected reasoning effort. Select Model default or another effort."
                            )
                        }
                    }
                }
            } catch {
                process.stop()
                throw error
            }
        }
    }

    func initializedClaudeModels() async throws -> [IntentModelOption] {
        try await startup?.value
        try Task.checkCancellation()
        return claudeCatalog
    }

    func availableModels() async throws -> [IntentModelOption] {
        try await startup?.value
        try Task.checkCancellation()
        switch kind {
        case .catalog(.codex):
            let catalog = try await codexCatalog()
            let model: String?
            do {
                model = try await codexConfiguredModel() ?? catalog.defaultModel
            } catch {
                // An older CLI may list models but not support config/read. Keep its choices.
                try Task.checkCancellation()
                return catalog.options
            }
            guard let model, model != "default" else { return catalog.options }
            let match = catalog.options.first { $0.id == model }
            let follow = IntentModelOption(
                id: "default", name: "Default", efforts: match?.efforts,
                defaultEffort: match?.defaultEffort, supportsFast: match?.supportsFast,
                resolvedModel: model)
            return [follow] + catalog.options.filter { $0.id != "default" }
        case .catalog(.claude):
            var options = claudeCatalog
            do {
                // Desktop callers already have the initialized choices. Keep this optional
                // enrichment alive for delayed replies, bounded by the catalog lifetime.
                let response = try await exchange(
                    [
                        "type": "control_request", "request_id": "settings",
                        "request": ["subtype": "get_settings"],
                    ], key: "settings")
                if let envelope = response["response"] as? [String: Any], envelope["subtype"] as? String == "success",
                    let settings = envelope["response"] as? [String: Any],
                    let applied = settings["applied"] as? [String: Any],
                    let model = applied["model"] as? String, model != "default", IntentModelSettings.validModel(model)
                {
                    if let index = options.firstIndex(where: { $0.id == "default" }) {
                        options[index].resolvedModel = model
                    } else {
                        options.insert(.init(id: "default", name: "Default", resolvedModel: model), at: 0)
                    }
                }
            } catch {
                // Older CLIs can ignore or reject get_settings. The initialized catalog is still usable.
                try Task.checkCancellation()
            }
            return options
        default: throw CoreFailure("Model discovery requires a catalog session.")
        }
    }

    private func codexCatalog(deadline: InferenceDeadline? = nil) async throws
        -> (options: [IntentModelOption], defaultModel: String?)
    {
        try await AgentModelCatalog.codex { try await self.rpc("model/list", $0, deadline: deadline) }
    }

    /// A missing model in a successful config read permits using the catalog default.
    private func codexConfiguredModel() async throws -> String? {
        let response = try await rpc("config/read", ["cwd": cwd.path, "includeLayers": false])
        guard let config = response["config"] as? [String: Any] else {
            throw CoreFailure("Codex did not return its model configuration.")
        }
        if let value = config["model"], !(value is NSNull) {
            guard let model = value as? String, model != "default", IntentModelSettings.validModel(model) else {
                throw CoreFailure("Codex returned an invalid configured model.")
            }
            return model
        }
        return nil
    }

    /// `schema` asks for structured output under its name where the provider takes one (Codex);
    /// Claude Code has its schema in the system prompt.
    func complete(
        options: IntentModelSettings.Options, instructions: String,
        schema: (name: String, json: String)? = nil, messages: [String],
        prepared: CodexThread? = nil
    ) async throws -> LocalModelReply {
        guard !retiring else { throw CancellationError() }
        borrowers += 1
        defer {
            borrowers -= 1
            if retiring && borrowers == 0 { close() }
        }
        let expires = ContinuousClock.now.advanced(by: .seconds(timeout))
        try await startup?.value
        try Task.checkCancellation()
        switch kind {
        case .codex:
            let remaining = ContinuousClock.now.duration(to: expires)
            guard remaining > .zero else { throw ExecutorProblem.timedOut(.codex, seconds: timeout) }
            let deadline = InferenceDeadline()
            let timer = scheduleDeadline(remaining) { [weak self] in
                deadline.expired = true
                if let key = deadline.key { self?.cancelExchange(key, timedOut: true) }
            }
            defer { timer.cancel() }
            var attempt = options
            var fallback = CodexModelFallback()
            var first = prepared
            while true {
                try Task.checkCancellation()
                do {
                    return try await codexIntent(
                        options: attempt, instructions: instructions, schema: schema, messages: messages,
                        deadline: deadline, prepared: first)
                } catch let rejection as CodexModelFallback.Rejection {
                    guard prepared?.isRewrite != true else { throw rejection }
                    first = nil
                    guard !isMeeting else { throw CoreFailure("Codex refused the selected meeting model.") }
                    guard attempt.model == "default" || attempt.model == rejection.model else { throw rejection }
                    let next = try await fallback.next(after: rejection.model) {
                        try await self.codexCatalog(deadline: deadline)
                    }
                    // Catalog errors normally preserve the original refusal. An expired request is terminal.
                    if deadline.expired { throw ExecutorProblem.timedOut(.codex, seconds: timeout) }
                    guard let next else { throw rejection }
                    attempt.model = next.id
                    attempt.effort = CodexModelFallback.effort(options.effort, for: next) ?? "default"
                    attempt.fast = options.fast && next.supportsFast != false
                }
            }
        case .claude:
            try checkMeetingSelection?()
            let result = try await exchange(
                ["type": "user", "message": ["role": "user", "content": messages.joined(separator: "\n")]],
                key: "result")
            guard result["subtype"] as? String == "success", result["is_error"] as? Bool == false,
                let text = result["result"] as? String
            else {
                if isMeeting { throw CoreFailure("Claude Code did not return a meeting response.") }
                let detail = result["result"] as? String ?? result["subtype"] as? String ?? "Incomplete model response"
                throw CoreFailure(String(detail.prefix(240)))
            }
            return LocalModelReply(text: text, claudeResult: result)
        case .catalog: throw CoreFailure("A catalog session cannot run inference.")
        }
    }

    struct CodexThread {
        let id: String
        let model: String?
        let ephemeral: Bool
        var isRewrite = false
    }

    private func signedInForRewrite() async throws -> Bool {
        let login = try await rpc("getAuthStatus", ["includeToken": false, "refreshToken": false])
        guard let method = login["authMethod"] as? String else { return false }
        return method == "chatgpt" || method == "chatgptAuthTokens"
    }

    /// Like dictation, park one empty text thread. No turn, history, selection or transcript is sent.
    func prepareRewrite() async throws -> CodexThread? {
        try await startup?.value
        guard canReuse, kind == .codex, !isMeeting, try await signedInForRewrite() else { return nil }
        var newest: (id: String, version: [UInt])?
        _ = try await AgentModelCatalog.codex { params in
            let page = try await self.rpc("model/list", params)
            for row in page["data"] as? [[String: Any]] ?? [] {
                guard let model = LunaTextModel.candidate(row) else { continue }
                if let best = newest, !best.version.lexicographicallyPrecedes(model.version) { continue }
                newest = model
            }
            return page
        }
        guard let newest, canReuse else { return nil }
        var options = IntentModelSettings().options
        options.model = newest.id
        let instructions = try IntentDetectionPolicy.load().rewriteInstructions
        try Task.checkCancellation()
        return try await Task {
            try await openThread(options: options, instructions: instructions, deadline: nil, rewrite: true)
        }.value
    }

    func revalidateRewrite(_ thread: CodexThread) async throws -> Bool {
        guard canReuse, thread.isRewrite, try await signedInForRewrite() else { return false }
        var params: [String: Any] = [:]
        var seen = Set<String>()
        while true {
            let result = try await rpc("thread/loaded/list", params)
            guard let ids = result["data"] as? [String] else { return false }
            if ids.contains(thread.id) { return true }
            guard let cursor = result["nextCursor"] as? String, !cursor.isEmpty, seen.insert(cursor).inserted
            else { return false }
            params["cursor"] = cursor
        }
    }

    func rewrite(_ input: String, prepared: CodexThread) async throws -> LocalModelReply {
        guard prepared.isRewrite, let model = prepared.model else { throw CoreFailure("Invalid text session.") }
        var options = IntentModelSettings().options
        options.model = model
        options.effort = "none"
        return try await complete(options: options, instructions: "", messages: [input], prepared: prepared)
    }

    /// Initialize the selected CLI and at most one empty thread. No user input or turn is sent.
    func prepare(options: IntentModelSettings.Options, instructions: String) async throws -> CodexThread? {
        try await startup?.value
        try Task.checkCancellation()
        guard canReuse, kind == .codex, !isMeeting else { return nil }
        // Once thread/start is written, keep its bounded reply alive even on Esc. The caller
        // needs the returned ID to unsubscribe an unused thread on the resident process.
        return try await Task {
            try await openThread(options: options, instructions: instructions, deadline: nil)
        }.value
    }

    func release(_ thread: CodexThread) {
        guard thread.ephemeral, !retiring else { return }
        Task { _ = try? await rpc("thread/unsubscribe", ["threadId": thread.id]) }
    }

    private func openThread(
        options: IntentModelSettings.Options, instructions: String, deadline: InferenceDeadline?, rewrite: Bool = false
    ) async throws -> CodexThread {
        // Inference stays on the CLI's private pipe. OpenHoot never reads account tokens.
        var thread: [String: Any] = [
            "ephemeral": true, "cwd": cwd.path, "approvalPolicy": "never",
            "sandbox": "read-only", "baseInstructions": instructions,
            "config": ["skills.include_instructions": false, "features.shell_tool": false],
            "isolatedDynamicTools": true, "dynamicTools": [], "selectedCapabilityRoots": [],
            "environments": [], "developerInstructions": "Output only the requested JSON.",
        ]
        if options.model != "default" { thread["model"] = options.model }
        if rewrite {
            thread["serviceTier"] = "priority"
            thread["modelProvider"] = "openai"
            thread["allowProviderModelFallback"] = false
            thread["developerInstructions"] = "Return only the transformed text."
        } else if isMeeting {
            thread["allowProviderModelFallback"] = false
        } else {
            thread["serviceTier"] = options.fast ? "fast" : "default"
        }
        let opened = try await rpc("thread/start", thread, deadline: deadline)
        if let checkMeetingSelection {
            try MeetingInference.validate(opened)
            try checkMeetingSelection()
        }
        guard let info = opened["thread"] as? [String: Any], let id = info["id"] as? String, !id.isEmpty else {
            throw CoreFailure("Codex did not start an intent session.")
        }
        let session = CodexThread(
            id: id, model: opened["model"] as? String, ephemeral: info["ephemeral"] as? Bool == true,
            isRewrite: rewrite)
        if rewrite {
            guard session.ephemeral, session.model == options.model, opened["modelProvider"] as? String == "openai",
                opened["serviceTier"] as? String == "priority", opened["isolatedDynamicTools"] as? Bool == true
            else {
                release(session)
                throw CoreFailure("Codex could not prepare an isolated priority text session.")
            }
        }
        return session
    }

    /// Give each attempt its own ephemeral thread so an echoed input cannot be sent twice on one thread.
    private func codexIntent(
        options: IntentModelSettings.Options, instructions: String,
        schema: (name: String, json: String)?, messages: [String], deadline: InferenceDeadline,
        prepared: CodexThread?
    ) async throws -> LocalModelReply {
        let thread: CodexThread
        if let prepared {
            thread = prepared
        } else {
            thread = try await openThread(options: options, instructions: instructions, deadline: deadline)
        }
        let id = thread.id
        var turn: [String: Any] = [
            "threadId": id, "input": [["type": "text", "text": messages.joined(separator: "\n")]],
            "serviceTier": thread.isRewrite ? "priority" : (options.fast ? "fast" : "default"),
        ]
        if thread.isRewrite { turn["model"] = thread.model }
        if let schema { turn["outputSchema"] = try jsonObject(Data(schema.json.utf8)) }
        if options.effort != "default" { turn["effort"] = options.effort }
        nextID += 1
        let request = nextID
        let key = String(request)
        var active = CodexTurn(key: key, thread: thread)
        active.state.threadID = id
        active.state.start(request: request)
        turns[id] = active
        defer {
            // An early cancellation still needs the ID from the pending start response.
            if turns[id]?.cancelled == false { finishThread(id) }
            answers[id] = nil
            usage[id] = nil
        }
        // Register the waiter before sending. A fast CLI may finish before its RPC acknowledgement.
        let frame = try await exchange(
            ["id": request, "method": "turn/start", "params": turn], key: key, deadline: deadline)
        let reply = (frame["params"] as? [String: Any])?["turn"] as? [String: Any]
        if let state = turns[id]?.state, !state.beganWork {
            if frame["error"] != nil, let rejected = Self.rejectedModel(frame) {
                throw CodexModelFallback.Rejection(model: rejected)
            }
            if let reply, reply["status"] as? String == "failed" {
                let model = reply["error"] as? [String: Any] == nil ? state.rejectedModel : Self.rejectedModel(reply)
                if let model { throw CodexModelFallback.Rejection(model: model) }
            }
        }
        guard reply?["status"] as? String == "completed",
            let answer = answers[id], !answer.isEmpty
        else { throw CoreFailure("Codex did not return a complete intent response.") }
        let tokens = usage[id]
        return LocalModelReply(
            text: answer, model: thread.model, inputTokens: tokens?["inputTokens"],
            outputTokens: tokens?["outputTokens"], cachedInputTokens: tokens?["cachedInputTokens"])
    }

    private static func rejectedModel(_ params: [String: Any]) -> String? {
        let message = (params["error"] as? [String: Any])?["message"] as? String ?? params["message"] as? String
        return message.flatMap { CodexModelFallback.rejectedModel(in: $0) }
    }

    private func rpc(_ method: String, _ params: [String: Any], deadline: InferenceDeadline? = nil)
        async throws -> [String: Any]
    {
        nextID += 1
        let id = nextID
        let response = try await exchange(
            ["method": method, "id": id, "params": params], key: String(id), deadline: deadline)
        if method == "thread/start", response["error"] != nil, let model = Self.rejectedModel(response) {
            throw CodexModelFallback.Rejection(model: model)
        }
        guard response["error"] == nil, let result = response["result"] as? [String: Any] else {
            throw CoreFailure("Codex app-server rejected \(method). Check your Codex version and sign-in.")
        }
        return result
    }

    private func cancelExchange(_ key: String, timedOut: Bool = false) {
        guard let waiter = pending.removeValue(forKey: key) else { return }
        defer {
            if timedOut {
                retire()
                waiter.resume(throwing: ExecutorProblem.timedOut(kind.agent, seconds: timeout))
            } else {
                waiter.resume(throwing: CancellationError())
            }
        }
        // Retiring a shared process can take time. Stop this turn as soon as its ID is known.
        guard let (thread, turn) = turns.first(where: { $0.value.key == key }) else { return }
        if let id = turn.state.turnID {
            interrupt(thread: thread, id: id)
        } else {
            turns[thread]?.cancelled = true
            guard !timedOut else { return }
            // Keep listening for a late ID while other requests finish. No new borrowers
            // may keep this process alive indefinitely after the deadline.
            _ = scheduleDeadline(.seconds(timeout)) { [weak self] in
                guard let self, self.turns[thread]?.key == key else { return }
                self.retire()
            }
        }
    }

    /// Either turn/started or the turn/start response can arrive first.
    private func started(thread: String, params: [String: Any]?) {
        guard let turn = params?["turn"] as? [String: Any], let id = turn["id"] as? String else { return }
        if turns[thread]?.cancelled == true {
            interrupt(thread: thread, id: id)
        } else {
            turns[thread]?.state.turnID = id
        }
    }

    private func finishThread(_ id: String) {
        if let finished = turns.removeValue(forKey: id), !isMeeting { release(finished.thread) }
    }

    private func interrupt(thread: String, id: String) {
        guard let interrupted = turns.removeValue(forKey: thread) else { return }
        // A successful write does not mean Codex accepted the interrupt. Only reuse the
        // process after the RPC succeeds, and let existing borrowers finish on failure.
        interrupts += 1
        Task {
            defer { interrupts -= 1 }
            do {
                _ = try await rpc("turn/interrupt", ["threadId": thread, "turnId": id])
                if !isMeeting { release(interrupted.thread) }
            } catch {
                retire()
            }
        }
    }

    private func receive(_ line: String) {
        let data = Data(line.utf8)
        guard let frame = try? jsonObject(data) else { return }
        let key: String?
        switch kind.agent {
        case .codex:
            if isMeeting && !MeetingInference.allowsCodex(frame) {
                close()
                return
            }
            if let method = frame["method"] as? String {
                if let request = frame["id"] {
                    let thread = (frame["params"] as? [String: Any])?["threadId"] as? String
                    for id in turns.keys where thread == nil || thread == id {
                        turns[id]?.state.beganWork = true
                    }
                    Task {
                        try? await process.send(
                            ["id": request, "error": ["code": -32601, "message": "Unsupported"]], trace: false)
                    }
                    return
                }
                guard let params = frame["params"] as? [String: Any],
                    let thread = params["threadId"] as? String, let turn = turns[thread]
                else { return }
                if method == "turn/started" {
                    started(thread: thread, params: params)
                    return
                }
                if turn.cancelled {
                    if method == "turn/completed" { finishThread(thread) }
                    return
                }
                guard turns[thread]?.state.accepts(method, params: params) == true else { return }
                if method == "error", params["willRetry"] as? Bool != true {
                    turns[thread]?.state.rejectedModel = Self.rejectedModel(params)
                }
                if method == "thread/tokenUsage/updated",
                    let report = params["tokenUsage"] as? [String: Any],
                    let counts = report["last"] as? [String: Int]
                {
                    usage[thread] = counts.filter { $0.value >= 0 }
                }
                if method == "item/completed", let item = params["item"] as? [String: Any],
                    item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary"
                {
                    answers[thread] = item["text"] as? String
                }
                guard method == "turn/completed" else { return }
                key = turn.key
            } else {
                key = (frame["id"] as? Int).map(String.init)
                if let key, let thread = turns.first(where: { $0.value.key == key })?.key {
                    if frame["error"] == nil {
                        started(thread: thread, params: frame["result"] as? [String: Any])
                        return
                    }
                    if turns[thread]?.cancelled == true { finishThread(thread) }
                }
            }
        case .claude:
            if isMeeting && !MeetingInference.allowsClaude(frame) {
                close()
                return
            }
            if frame["type"] as? String == "control_response" {
                key = (frame["response"] as? [String: Any])?["request_id"] as? String
            } else {
                key = frame["type"] as? String == "result" ? "result" : nil
            }
        }
        if let key { pending.removeValue(forKey: key)?.resume(returning: data) }
    }

    private func exchange(_ frame: [String: Any], key: String, deadline: InferenceDeadline? = nil)
        async throws -> [String: Any]
    {
        try Task.checkCancellation()
        if isMeeting && retiring { throw CancellationError() }
        guard process.running else { throw CoreFailure("The local agent is no longer running.") }
        let timer: Task<Void, Error>?
        if let deadline {
            guard !deadline.expired else { throw ExecutorProblem.timedOut(kind.agent, seconds: timeout) }
            deadline.key = key
            timer = nil
        } else {
            timer = scheduleDeadline(.seconds(timeout)) { [weak self] in
                self?.cancelExchange(key, timedOut: true)
            }
        }
        defer {
            deadline?.key = nil
            timer?.cancel()
        }
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                pending[key] = waiter
                Task {
                    guard pending[key] != nil else { return }
                    do { try await process.send(frame, trace: false) } catch {
                        pending.removeValue(forKey: key)?.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelExchange(key) }
        }
        return try jsonObject(data)
    }

    func retire() {
        guard !retiring else { return }
        retiring = true
        if borrowers == 0 { close() }
    }

    func close() {
        retiring = true
        startup?.cancel()
        failPending(CancellationError())
        process.stop()
    }

    private func failPending(_ error: Error) {
        let waiters = pending.values
        pending.removeAll()
        for waiter in waiters { waiter.resume(throwing: error) }
    }
}
