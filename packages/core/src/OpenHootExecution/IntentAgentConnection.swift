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
    private var nextID = 0
    private var pending: [String: CheckedContinuation<Data, Error>] = [:]
    private var startup: Task<Void, Error>?
    private var claudeCatalog: [IntentModelOption] = []
    /// One active request per thread. Ordinary intent requests use distinct threads.
    private struct CodexTurn {
        let key: String
        var state = CodexTurnState()
        var preview = SkydiveMessagePreview()
        var summary = SkydiveSummaryPreview()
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
    private var skydive = false
    private var planning: SkydiveCodexThread?
    private var observing: SkydiveCodexThread?
    private var observingNow = false
    private var supportsLowEffort = true
    private var nativeTools: SkydiveNativeTools?
    private var deferDesktopTools = false
    var reportActivity: SkydiveCodexReporter?
    var reportPreview: SkydivePreviewHandler?
    private var activity = SkydiveCodexActivityTracker()
    private var startingThread = false
    var desktopHost: SkydiveHost?
    var planningReady: Bool { planning != nil && canReuse }
    var hasPlanningHistory: Bool { planning?.finished.isEmpty == false }
    var canReuse: Bool { !retiring && interrupts == 0 && process.running }

    init(
        kind: Kind, process: AgentProcess, timeout: Double, cwd: URL,
        scheduleDeadline: @escaping AgentDeadlineScheduler
    ) {
        self.kind = kind
        self.process = process
        self.timeout = timeout
        self.scheduleDeadline = scheduleDeadline
        self.cwd = cwd
    }

    func start(
        launch: ExecutorLaunch, environment: [String: String], skydive: SkydiveCodexPolicy? = nil,
        onExit: @escaping () -> Void
    ) throws {
        var environment = environment
        var command = launch.node.map { [$0, launch.executable] } ?? [launch.executable]
        switch kind.agent {
        case .codex:
            command.append("app-server")
            if let skydive {
                self.skydive = true
                deferDesktopTools = skydive.supportsDeferredTools
                command += skydive.arguments
            }
        case .claude:
            environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
            environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
            environment["CLAUDE_CODE_DISABLE_ATTACHMENTS"] = "1"
            environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
            environment["CLAUDE_CODE_DISABLE_NONSTREAMING_FALLBACK"] = "1"
            command += [
                "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                "--tools", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
                "--no-chrome", "--setting-sources", "user", "--permission-mode", "dontAsk", "--max-turns", "1",
            ]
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
        let lifetime: Double? = if case .catalog = kind { timeout } else { nil }
        // Catalog overrides are startup-only. Scope the file to this process,
        // without changing the user's Codex installation or model cache.
        let profile = skydive?.modelCatalog.map { _ in cwd.appending(path: UUID().uuidString + ".json") }
        do {
            if let profile, let catalog = skydive?.modelCatalog {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.withoutEscapingSlashes]
                command += [
                    "-c", "model_catalog_json=" + String(decoding: try encoder.encode(profile.path), as: UTF8.self),
                ]
                try catalog.write(to: profile, options: .withoutOverwriting)
            }
            try process.start(command, launch: launch, cwd: cwd, environment: environment, seconds: lifetime)
        } catch {
            if let profile { try? FileManager.default.removeItem(at: profile) }
            throw error
        }
        finished = Task {
            defer { if let profile { try? FileManager.default.removeItem(at: profile) } }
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
                    var info: [String: Any] = ["clientInfo": ["name": "openhoot", "title": "OpenHoot", "version": "1"]]
                    if self.skydive { info["capabilities"] = ["experimentalApi": true] }
                    _ = try await rpc("initialize", info)
                    try await process.send(["method": "initialized", "params": [:] as [String: String]], trace: false)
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

    func checkSkydive(_ selection: SkydiveCodexSelection) async throws {
        guard skydive else { throw SkydiveCodexIssue.isolation }
        // Bound the handshake, not the lifetime of a healthy listening session.
        let timer = scheduleDeadline(.seconds(15)) { [weak self] in
            self?.failPending(SkydiveCodexIssue.connection)
            self?.close()
        }
        defer { timer.cancel() }
        try await startup?.value
        // Avoid account details, token refresh, and a remote account lookup on each step.
        let account = try await rpc("getAuthStatus", ["includeToken": false, "refreshToken": false])
        guard let method = account["authMethod"] as? String, !method.isEmpty else {
            throw account["requiresOpenaiAuth"] as? Bool == true ? SkydiveCodexIssue.signIn : .connection
        }
        guard let option = try await codexCatalog().options.first(where: { $0.id == selection.model }),
            option.efforts?.contains(selection.effort.rawValue) == true, option.supportsImages != false,
            !selection.fast || option.supportsFast == true
        else { throw SkydiveCodexIssue.model }
        supportsLowEffort = option.efforts?.contains("low") == true
        let response = try await rpc("config/read", ["cwd": cwd.path, "includeLayers": false])
        do { try SkydiveCodexPolicy.validate(response["config"]) } catch { throw SkydiveCodexIssue.isolation }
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
        schema: (name: String, json: String)? = nil, messages: [String]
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
            // Detector deadlines do not describe a user-directed desktop task.
            // Connection setup still has a deadline. Esc, shutdown or process
            // failure can always interrupt an active native model turn.
            let timer =
                skydive
                ? nil
                : scheduleDeadline(remaining) { [weak self] in
                    deadline.expired = true
                    if let key = deadline.key { self?.cancelExchange(key, timedOut: true) }
                }
            defer { timer?.cancel() }
            var attempt = options
            var fallback = CodexModelFallback()
            while true {
                try Task.checkCancellation()
                do {
                    return try await codexIntent(
                        options: attempt, instructions: instructions, schema: schema, messages: messages,
                        deadline: deadline)
                } catch let rejection as CodexModelFallback.Rejection {
                    guard !skydive else { throw rejection }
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
            let result = try await exchange(
                ["type": "user", "message": ["role": "user", "content": messages.joined(separator: "\n")]],
                key: "result")
            guard result["subtype"] as? String == "success", result["is_error"] as? Bool == false,
                let text = result["result"] as? String
            else {
                let detail = result["result"] as? String ?? result["subtype"] as? String ?? "Incomplete model response"
                throw CoreFailure(String(detail.prefix(240)))
            }
            return LocalModelReply(text: text, claudeResult: result)
        case .catalog: throw CoreFailure("A catalog session cannot run inference.")
        }
    }

    /// No user input and no turn are sent during warmup.
    func beginSkydivePlanning(options: IntentModelSettings.Options, instructions: String, definitions: Data)
        async throws
    {
        guard skydive, canReuse else { throw SkydiveCodexIssue.connection }
        try await startup?.value
        if planning == nil { nativeTools = try SkydiveNativeTools(definitions, deferred: deferDesktopTools) }
        _ = try await codexThread(options: options, instructions: instructions, deadline: nil)
    }

    /// Pin the speech to the turn we saw before sending. Even if the turn completes
    /// while the acknowledgement is in flight, never replay accepted speech.
    func steerSkydive(_ text: String, context: String? = nil) async throws -> Bool {
        try Task.checkCancellation()
        guard skydive, canReuse, let planning, let turn = turns[planning.id], !turn.cancelled,
            pending[turn.key] != nil || nativeTools?.waiting != nil,
            let expected = turn.state.turnID, !expected.isEmpty, !planning.finished.contains(expected)
        else { return false }
        try SkydiveCodexPolicy.validateRequest(text)
        var params: [String: Any] = [
            "threadId": planning.id, "expectedTurnId": expected, "input": [["type": "text", "text": text]],
        ]
        // A standalone steer preempts inference. Only an actual speech correction can
        // steer. Keep the latest surface in its own untrusted context slot.
        params["additionalContext"] =
            context.map {
                ["skydive": ["kind": "untrusted", "name": "Foreground", "value": $0]]
            } ?? [:]
        nextID += 1
        let id = nextID
        let response = try await exchange(["method": "turn/steer", "id": id, "params": params], key: String(id))
        // Invalid request (including a stale turn), unknown method or invalid parameters
        // mean the input was rejected. Internal errors cannot prove non-delivery.
        if let error = response["error"] as? [String: Any], let code = error["code"] as? Int,
            [-32600, -32601, -32602].contains(code), response["result"] == nil
        {
            return false
        }
        guard response["error"] == nil, let result = response["result"] as? [String: Any],
            result["turnId"] as? String == expected
        else {
            throw SkydiveCodexIssue.connection
        }
        return true
    }

    /// Use a distinct ephemeral history in the warm process. No execution environment,
    /// host tools, web access or delegated authority are needed to interpret a surface.
    func observeSkydive(_ input: String, preview: Data? = nil) async throws -> String {
        guard planningReady, let planningThread = planning, !observingNow else { throw SkydiveCodexIssue.connection }
        let main = planningThread.id
        try SkydiveCodexPolicy.validateRequest(input)
        observingNow = true
        defer { observingNow = false }
        if observing == nil {
            var options = planningThread.options
            if supportsLowEffort { options.effort = "low" }
            let params = SkydiveObserverPolicy.thread(cwd: cwd, options: options)
            let opened = try await rpc("thread/start", params, deadline: InferenceDeadline())
            guard canReuse, planning?.id == main else { throw CancellationError() }
            observing = try SkydiveObserverPolicy.validate(opened, main: main, options: options)
        }
        guard let observer = observing, turns[observer.id] == nil else { throw SkydiveCodexIssue.connection }
        let id = observer.id
        let turn = try SkydiveObserverPolicy.turn(thread: id, options: observer.options, input: input, preview: preview)
        let reply = try await startTurn(
            id: id, model: observer.options.model, turn: turn, deadline: InferenceDeadline())
        try Task.checkCancellation()
        guard observing?.id == id, main == planning?.id else { throw CancellationError() }
        return reply.text
    }

    private func codexThread(
        options: IntentModelSettings.Options, instructions: String, deadline: InferenceDeadline?
    ) async throws -> (id: String, model: String?) {
        try Task.checkCancellation()
        if skydive {
            guard options.model != "default", IntentModelSettings.validModel(options.model),
                SkydiveReasoningEffort(rawValue: options.effort) != nil
            else {
                throw SkydiveCodexIssue.model
            }
            guard canReuse, !startingThread else { throw SkydiveCodexIssue.connection }
            if let planning {
                guard planning.options == options else { throw SkydiveCodexIssue.model }
                guard planning.instructions == instructions else { throw SkydiveCodexIssue.isolation }
                return (planning.id, options.model)
            }
            startingThread = true
        }
        defer { if skydive { startingThread = false } }
        // Inference stays on the CLI's private pipe. OpenHoot never reads account tokens.
        var thread: [String: Any] = [
            "ephemeral": true, "cwd": cwd.path, "approvalPolicy": "never",
            "sandbox": skydive ? "danger-full-access" : "read-only", "baseInstructions": instructions,
            "config": ["skills.include_instructions": false, "features.shell_tool": false],
        ]
        if options.model != "default" { thread["model"] = options.model }
        if skydive {
            guard let nativeTools else { throw SkydiveCodexIssue.isolation }
            thread["dynamicTools"] = nativeTools.definitions
            // Omit environments on both thread and turn. An empty array disables
            // the local execution environment required by native Shell.
            thread["allowProviderModelFallback"] = false
            thread["useSearchMcp"] = false
            thread["approvalsReviewer"] = "user"
            thread["baseInstructions"] =
                """
                You operate a shared Mac for a person who is watching the screen. Work within the visible \
                interface of the application they chose. The interaction itself is part of the request. \
                Use the application's own controls to do the work and leave the result editable there. \
                Unless requested, do not substitute scripts, internal APIs or importing a result made elsewhere \
                for the visible interaction. \
                Resolve ordinary ambiguity yourself. Where alternatives are equally good, commit to a reasonable \
                interpretation and make progress. Do not pause to discuss preferences, offer a menu, or request \
                permission for an already requested step. Only ask if proceeding would risk an unintended \
                consequential action and neither context nor tools can resolve the missing fact.
                """
            thread["developerInstructions"] = instructions
            thread["serviceTier"] = options.fast ? "fast" : "default"
            thread["config"] =
                [
                    "skills.include_instructions": false, "features.shell_tool": true,
                    "features.unified_exec": true, "web_search": "live",
                    "model_reasoning_effort": options.effort,
                ] as [String: Any]
        }
        let opened = try await rpc("thread/start", thread, deadline: deadline)
        try Task.checkCancellation()
        if skydive {
            guard SkydiveCodexThread.matches(opened, options: options)
            else { throw SkydiveCodexIssue.model }
            guard opened["approvalPolicy"] as? String == "never",
                (opened["sandbox"] as? [String: Any])?["type"] as? String == "dangerFullAccess"
            else { throw SkydiveCodexIssue.isolation }
        }
        guard let id = (opened["thread"] as? [String: Any])?["id"] as? String, !id.isEmpty else {
            throw CoreFailure("Codex did not start an intent session.")
        }
        if skydive {
            guard canReuse else { throw CancellationError() }
            planning = SkydiveCodexThread(id: id, instructions: instructions, options: options)
        }
        return (id, opened["model"] as? String)
    }

    private func codexIntent(
        options: IntentModelSettings.Options, instructions: String,
        schema: (name: String, json: String)?, messages: [String], deadline: InferenceDeadline
    ) async throws -> LocalModelReply {
        let (id, model) = try await codexThread(options: options, instructions: instructions, deadline: deadline)
        let text = messages.joined(separator: "\n")
        guard turns[id] == nil else { throw CoreFailure("Codex already has an active turn on this thread.") }
        var turn: [String: Any] = [
            "threadId": id, "input": [["type": "text", "text": text]],
            "serviceTier": options.fast ? "fast" : "default",
        ]
        if skydive {
            turn["approvalPolicy"] = "never"
            // Clear any context slot retained from a correction in the previous turn.
            turn["additionalContext"] = [String: String]()
            turn["approvalsReviewer"] = "user"
            turn["sandboxPolicy"] = ["type": "dangerFullAccess"]
            if reportPreview != nil { turn["summary"] = "auto" }
        }
        if let schema { turn["outputSchema"] = try jsonObject(Data(schema.json.utf8)) }
        if options.effort != "default" { turn["effort"] = options.effort }
        return try await startTurn(id: id, model: model, turn: turn, deadline: deadline)
    }

    private func startTurn(id: String, model: String?, turn: [String: Any], deadline: InferenceDeadline) async throws
        -> LocalModelReply
    {
        nextID += 1
        let request = nextID
        let key = String(request)
        var active = CodexTurn(key: key)
        active.state.threadID = id
        active.state.start(request: request)
        turns[id] = active
        return try await awaitTurn(
            id: id, model: model, frame: ["id": request, "method": "turn/start", "params": turn], key: key,
            deadline: deadline)
    }

    private func awaitTurn(
        id: String, model: String?, frame outgoing: [String: Any], key: String, deadline: InferenceDeadline
    ) async throws -> LocalModelReply {
        defer {
            // An early cancellation still needs the ID from the pending start response.
            if turns[id]?.cancelled != true { turns[id] = nil }
            answers[id] = nil
            usage[id] = nil
        }
        // Only service RPCs here. The same server turn chooses all tools and owns their history.
        var frame = try await exchange(outgoing, key: key, deadline: deadline)
        while frame["method"] as? String == "item/tool/call" {
            guard id == planning?.id, let call = nativeTools?.waiting, let desktopHost,
                turns[id]?.key == key, canReuse
            else { throw SkydiveCodexIssue.isolation }
            try Task.checkCancellation()
            let result = try await desktopHost(call.token, call.name, call.arguments)
            try Task.checkCancellation()
            guard canReuse, turns[id]?.key == key,
                let response = try nativeTools?.resume(
                    token: call.token, name: call.name, value: result.text, failed: result.failed,
                    workspace: result.image
                )
            else { throw SkydiveCodexIssue.isolation }
            if nativeTools?.waiting != nil {
                try await process.send(response, trace: false)
            } else {
                frame = try await exchange(response, key: key, deadline: deadline)
            }
        }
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
        if planning?.id == id { planning?.completed(turn: turns[id]?.state.turnID) }
        if observing?.id == id { observing?.completed(turn: turns[id]?.state.turnID) }
        return LocalModelReply(
            text: answer, model: model, inputTokens: tokens?["inputTokens"],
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

    private func interrupt(thread: String, id: String) {
        turns[thread] = nil
        // A successful write does not mean Codex accepted the interrupt. Only reuse the
        // process after the RPC succeeds, and let existing borrowers finish on failure.
        interrupts += 1
        Task {
            defer { interrupts -= 1 }
            do {
                _ = try await rpc("turn/interrupt", ["threadId": thread, "turnId": id])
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
            if let method = frame["method"] as? String {
                if let observer = observing, let params = frame["params"] as? [String: Any],
                    params["threadId"] as? String == observer.id
                {
                    if method == "thread/closed" {
                        if let key = turns[observer.id]?.key {
                            pending.removeValue(forKey: key)?.resume(throwing: SkydiveCodexIssue.connection)
                        }
                        observing = nil
                        return
                    }
                    if let request = frame["id"] {
                        Task {
                            try? await process.send(
                                [
                                    "id": request,
                                    "error": ["code": -32601, "message": "Observation only"] as [String: Any],
                                ], trace: false)
                        }
                        return
                    }
                    if let item = params["turnId"] as? String ?? (params["turn"] as? [String: Any])?["id"] as? String,
                        observer.finished.contains(item)
                    {
                        return
                    }
                }
                if method == "thread/closed", let planning,
                    (frame["params"] as? [String: Any])?["threadId"] as? String == planning.id
                {
                    failPending(SkydiveCodexIssue.connection)
                    close()
                    return
                }
                if skydive, method == "account/updated",
                    (frame["params"] as? [String: Any])?["authMode"] is NSNull
                {
                    failPending(SkydiveCodexIssue.signIn)
                    close()
                    return
                }
                if skydive, method == "item/tool/call" {
                    do {
                        guard let id = planning?.id, let turn = turns[id], !turn.cancelled,
                            let turnID = turn.state.turnID, nativeTools != nil,
                            pending[turn.key] != nil || nativeTools?.waiting != nil
                        else { throw SkydiveCodexIssue.isolation }
                        try nativeTools?.receive(frame, thread: id, turn: turnID)
                        pending.removeValue(forKey: turn.key)?.resume(returning: data)
                    } catch {
                        failPending(SkydiveCodexIssue.isolation)
                        close()
                    }
                    return
                }
                if skydive, frame["id"] != nil || !allowsPlanningEvent(method, frame["params"]) {
                    // Fail closed even if a newer CLI offers an internal tool despite the disabled features.
                    failPending(SkydiveCodexIssue.isolation)
                    close()
                    return
                }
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
                if let planning,
                    let id = params["turnId"] as? String ?? (params["turn"] as? [String: Any])?["id"] as? String,
                    planning.finished.contains(id)
                {
                    return
                }
                if method == "turn/started" {
                    started(thread: thread, params: params)
                    return
                }
                if turn.cancelled {
                    if method == "turn/completed" { turns[thread] = nil }
                    return
                }
                guard turns[thread]?.state.accepts(method, params: params) == true else { return }
                if let reportPreview, thread == planning?.id, let active = turn.state.turnID,
                    params["turnId"] as? String == active
                {
                    if let summary = turns[thread]?.summary.observe(method, params: params) {
                        reportPreview(.thinking(summary))
                    }
                    if let message = turns[thread]?.preview.observe(method, params: params) {
                        reportPreview(.reply(message))
                    }
                }
                if skydive, thread == planning?.id, let reportActivity,
                    params["turnId"] as? String == turns[thread]?.state.turnID,
                    let event = activity.observe(method, item: params["item"] as? [String: Any])
                {
                    reportActivity(
                        event, SkydiveCodexActivityTracker.signature(event, item: params["item"] as? [String: Any]))
                }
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
                    if turns[thread]?.cancelled == true { turns[thread] = nil }
                }
            }
        case .claude:
            if frame["type"] as? String == "control_response" {
                key = (frame["response"] as? [String: Any])?["request_id"] as? String
            } else {
                key = frame["type"] as? String == "result" ? "result" : nil
            }
        }
        if let key { pending.removeValue(forKey: key)?.resume(returning: data) }
    }

    /// Only the native Shell and web search run inside the Skydive thread.
    /// Validate the entire notification, including other items next to a compaction.
    private func allowsPlanningEvent(_ method: String, _ value: Any?) -> Bool {
        guard let params = value as? [String: Any] else { return true }
        let items: [[String: Any]]
        let turn = params["turn"] as? [String: Any]
        switch method {
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any] else { return false }
            items = [item]
        case "turn/started", "turn/completed":
            guard let raw = turn?["items"] else { return true }
            guard let list = raw as? [[String: Any]] else { return false }
            items = list
        case "thread/compacted": items = []
        default: return true
        }
        for item in items {
            switch item["type"] as? String {
            case "dynamicToolCall": guard nativeTools?.registered(item) == true else { return false }
            case "commandExecution":
                guard item["pluginId"] == nil || item["pluginId"] is NSNull,
                    item["scriptPath"] == nil || item["scriptPath"] is NSNull,
                    item["source"] == nil
                        || ["agent", "unifiedExecStartup", "unifiedExecInteraction"].contains(
                            item["source"] as? String ?? "")
                else { return false }
            case "contextCompaction": continue
            case "userMessage", "agentMessage", "reasoning", "webSearch": continue
            default: return false
            }
        }
        return true
    }

    private func exchange(_ frame: [String: Any], key: String, deadline: InferenceDeadline? = nil)
        async throws -> [String: Any]
    {
        try Task.checkCancellation()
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
        // The peer may pipeline another host call before the writer runs. It can wake our
        // waiter, but the matching reply still has to leave the pipe in order.
        let receipt = skydive && frame["result"] != nil
        var writer: Task<Void, Never>?
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                pending[key] = waiter
                writer = Task {
                    guard pending[key] != nil || (receipt && canReuse) else { return }
                    do { try await process.send(frame, trace: false) } catch {
                        if receipt { close() }
                        pending.removeValue(forKey: key)?.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelExchange(key) }
        }
        if receipt { await writer?.value }
        return try jsonObject(data)
    }

    func retire() {
        guard !retiring else { return }
        retiring = true
        if borrowers == 0 { close() }
    }

    func close() {
        retiring = true
        planning = nil
        observing = nil
        nativeTools = nil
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
