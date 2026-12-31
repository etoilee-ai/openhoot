import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

/// Owns the helper's warm local inference clients. An old capture can finish with its own model
/// even while the selected client is being replaced for the next capture.
@MainActor
package final class AgentIntentModels {
    private struct Target: Equatable {
        let kind: IntentAgentConnection.Kind
        let launch: ExecutorLaunch
    }

    private let config: Configuration
    private let runner: AgentRunner
    private let store: IntentModelStore
    private let scheduleDeadline: AgentDeadlineScheduler
    private let makeProcess: () -> AgentProcess
    private let now: () -> ContinuousClock.Instant
    private lazy var policy = Result { try IntentDetectionPolicy.load() }
    private lazy var replyPolicy = Result { try ReplyJudgePolicy.load() }
    private var latestSelection: UUID?
    private var preferred: Target?
    private var standby: IntentAgentConnection? {
        didSet { if oldValue !== standby { rewriteReady = nil } }
    }
    private var verifiedAt: Double?
    private var warming: Task<Void, Never>?
    private var rewriteReady: PreparedThread?
    package var quickTextReady: Bool { rewriteReady?.client.canReuse == true }
    private var live: [ObjectIdentifier: IntentAgentConnection] = [:]
    private var closed = false
    private var catalogRequests: [UUID: Task<[IntentModelOption], Error>] = [:]

    package init(
        config: Configuration, runner: AgentRunner,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        scheduleDeadline: @escaping AgentDeadlineScheduler = { delay, expire in
            Task {
                try await Task.sleep(for: delay)
                expire()
            }
        },
        makeProcess: @escaping @MainActor () -> AgentProcess = { AgentProcess() }
    ) {
        self.config = config
        self.runner = runner
        self.scheduleDeadline = scheduleDeadline
        self.makeProcess = makeProcess
        self.now = now
        store = IntentModelStore(home: config.home)
    }

    private func configuration() throws -> (
        options: IntentModelSettings.Options, agent: ExecutorID,
        executors: ExecutorSettings
    ) {
        guard !closed else { throw CancellationError() }
        let settings: IntentModelSettings
        do { settings = try store.load() } catch {
            invalidateSelection()
            throw CoreFailure("Cannot read intent model settings. Select a model again in Settings.")
        }
        let agent: ExecutorID = settings.source == .codex ? .codex : .claude
        let executors: ExecutorSettings
        do { executors = try ExecutorStore(home: config.home).load() } catch {
            throw ExecutorProblem.unreadableSettings(agent, error)
        }
        return (settings.options, agent, executors)
    }

    private func detectionTarget(
        _ options: IntentModelSettings.Options, agent: ExecutorID,
        launch: ExecutorLaunch
    ) throws -> Target {
        if agent == .codex { return Target(kind: .codex, launch: launch) }
        let prompt = try policy.get().prompt
        return Target(
            kind: .claude(options, system: prompt.instructions + "\n\n" + prompt.schema), launch: launch)
    }

    private func invalidateSelection() {
        latestSelection = nil
        cancelWarmup()
        prefer(nil)
    }

    package func selectionChanged() {
        invalidateSelection()
        warmStandby()
    }

    private struct PreparedThread {
        let client: IntentAgentConnection
        let thread: IntentAgentConnection.CodexThread
        let opened: ContinuousClock.Instant
        func needsRefresh(at now: ContinuousClock.Instant) -> Bool { opened.duration(to: now) > .seconds(30) }
    }

    /// The bundled app alone enables standby. A saved, verified choice can warm on launch.
    /// During onboarding wait for the first successful sign-in check.
    package func updateStandby(_ report: ExecutorReport) {
        guard !closed, let status = report.executors.first(where: { $0.id == .codex }),
            status.state != .checking
        else { return }
        let verified =
            status.saved && (status.state == .ready || status.state == .unchecked)
                && report.storageError == nil ? status.verifiedAt : nil
        guard verified != verifiedAt else { return }
        verifiedAt = verified
        cancelWarmup()
        if preferred?.kind == .codex { prefer(nil) }
        warmStandby()
    }

    private func cancelWarmup() {
        warming?.cancel()
        warming = nil
    }

    private func allowsRewrite(_ options: IntentModelSettings.Options, choice: ExecutorSettings.Choice) -> Bool {
        verifiedAt != nil && verifiedAt == choice.verifiedAt && options.model == "default"
            && options.fast && ["low", "none"].contains(options.effort)
    }

    private func warmStandby() {
        guard !closed, verifiedAt != nil, warming == nil, rewriteReady == nil,
            let current = try? configuration(), current.agent == .codex,
            let choice = current.executors[.codex], allowsRewrite(current.options, choice: choice)
        else { return }
        warming = Task {
            defer { if !Task.isCancelled { warming = nil } }
            guard let launch = try? await self.launch(.codex, settings: current.executors),
                launch.executable == choice.path, launch.node == choice.node, launch.isCurrent,
                let selected = try? configuration(), selected.agent == .codex,
                selected.options == current.options, selected.executors[.codex] == choice
            else { return }
            let target = Target(kind: .codex, launch: launch)
            prefer(target)
            guard let client = try? connection(for: target),
                let thread = try? await client.prepareRewrite()
            else { return }
            guard !Task.isCancelled, client === standby, client.canReuse, launch.isCurrent else {
                client.release(thread)
                return
            }
            rewriteReady = PreparedThread(client: client, thread: thread, opened: now())
        }
    }

    /// Claim the empty thread before suspending. Another utterance may use the general detector
    /// while the slot refills. No failure after submission may replay a request.
    private func rewrite(
        _ input: String, options: IntentModelSettings.Options, choice: ExecutorSettings.Choice
    ) async throws -> LocalModelReply? {
        try Task.checkCancellation()
        guard let ready = rewriteReady, let launch = preferred?.launch, launch.isCurrent,
            allowsRewrite(options, choice: choice), launch.executable == choice.path, launch.node == choice.node
        else { return nil }
        rewriteReady = nil
        warmStandby()
        let client = ready.client
        if ready.needsRefresh(at: now()),
            (try? await client.revalidateRewrite(ready.thread)) != true
        {
            client.release(ready.thread)
            try Task.checkCancellation()
            return nil
        }
        guard !Task.isCancelled, client === standby, client.canReuse, launch.isCurrent,
            let selected = try? configuration(), selected.agent == .codex,
            selected.options == options, selected.executors[.codex] == choice
        else {
            client.release(ready.thread)
            try Task.checkCancellation()
            return nil
        }
        return try await client.rewrite(input, prepared: ready.thread)
    }

    /// Snapshot preferences at the capture boundary. Dictation also selects a detector.
    /// Only a confirmed spoken task prepares its own general intent thread.
    package func selection() throws -> LocalIntentInference? {
        let (options, agent, executors) = try configuration()
        let selection = UUID()
        latestSelection = selection
        var cached: ExecutorLaunch?
        var preparation: Task<Void, Error>?
        var prepared: PreparedThread?
        let rewrite: (@MainActor (String) async throws -> LocalModelReply?)?
        if agent == .codex, let choice = executors[agent], allowsRewrite(options, choice: choice) {
            rewrite = { try await self.rewrite($0, options: options, choice: choice) }
        } else {
            rewrite = nil
        }
        return LocalIntentInference(
            provider: agent.rawValue, model: options.model,
            prepare: {
                guard preparation == nil else { return }
                preparation = Task {
                    let launch = try await self.launch(agent, settings: executors)
                    guard self.latestSelection == selection else { return }
                    cached = launch
                    let target = try self.detectionTarget(options, agent: agent, launch: launch)
                    self.prefer(target)
                    let client = try self.connection(for: target)
                    if rewrite != nil {
                        // Replace an idle slot while speech is in progress. The CLI may have
                        // unloaded its thread even though the process is still running.
                        if let ready = self.rewriteReady, ready.needsRefresh(at: self.now()) {
                            self.rewriteReady = nil
                            ready.client.release(ready.thread)
                        }
                        self.warmStandby()
                    }
                    if let thread = try await client.prepare(
                        options: options, instructions: self.policy.get().prompt.instructions)
                    {
                        if Task.isCancelled {
                            client.release(thread)
                        } else {
                            prepared = PreparedThread(client: client, thread: thread, opened: self.now())
                        }
                    }
                }
            },
            cancelPreparation: {
                preparation?.cancel()
                preparation = nil
                if let prepared { prepared.client.release(prepared.thread) }
                prepared = nil
            },
            rewrite: rewrite,
            respond: { messages in
                // An early release joins the lookup. Failure here precedes any turn, so the
                // ordinary path can safely check the installation and start a fresh session.
                _ = await preparation?.result
                try Task.checkCancellation()
                guard !self.closed else { throw CancellationError() }
                // One capture runs multiple detection passes. Discover the CLI once, but repeat the
                // lookup if the executable is replaced or a symlink changes underneath us.
                let launch: ExecutorLaunch
                if let cached, cached.isCurrent {
                    launch = cached
                } else {
                    launch = try await self.launch(agent, settings: executors)
                    cached = launch
                }
                let request = try self.detectionTarget(
                    options, agent: agent, launch: launch)
                // A slower lookup for an older capture must not replace the new capture's warm client.
                if self.latestSelection == selection { self.prefer(request) }
                let first = prepared
                prepared = nil
                return try await self.complete(
                    request, options: options, messages: messages, prepared: first)
            })
    }

    /// Warm the card's judge while it listens. Closing the card also cancels unfinished verification.
    package func replyJudge() throws -> SpokenReplyJudge {
        let (options, agent, executors) = try configuration()
        let prompt = try replyPolicy.get().prompt
        let kind: IntentAgentConnection.Kind =
            agent == .codex
            ? .codex : .claude(options, system: prompt.instructions + "\n\n" + prompt.schema)
        // One utterance settles the card, so no second process needs to be prewarmed.
        var prepared: IntentAgentConnection?
        let preparation = Task { [weak self] in
            guard let self else { throw CancellationError() }
            let launch = try await self.launch(agent, settings: executors)
            prepared = try self.open(Target(kind: kind, launch: launch))
        }
        return SpokenReplyJudge(
            judge: { card, heard in
                try await preparation.value
                try Task.checkCancellation()
                guard let client = prepared else { throw CancellationError() }
                let output = try await client.complete(
                    options: options, instructions: prompt.instructions, schema: (prompt.name, prompt.schema),
                    messages: [ReplyJudgePolicy.message(card, heard: heard)])
                return ReplyJudgePolicy.decision(output.text, for: card)
            },
            close: {
                preparation.cancel()
                prepared?.close()
                prepared = nil
            })
    }

    private func launch(_ agent: ExecutorID, settings: ExecutorSettings? = nil) async throws -> ExecutorLaunch {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let launch = try await runner.launch(
            agent, settings: Result { try settings ?? ExecutorStore(home: config.home).load() })
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return launch
    }

    package func generateMeeting(_ request: MeetingGenerationRequest) async throws -> MeetingGenerationResult {
        guard request.isValid else { throw CoreFailure("Invalid meeting request.") }
        let prompt = MeetingInference(request)
        let schema = try prompt.schema
        let (client, options) = try await meetingClient(prompt, schema: schema)
        defer { client.close() }
        let output = try await withTaskCancellationHandler {
            try await client.complete(
                options: options, instructions: prompt.instructions, schema: ("meeting", schema),
                messages: [prompt.message])
        } onCancel: {
            Task { @MainActor in client.close() }
        }
        try Task.checkCancellation()
        return try prompt.parse(output.text)
    }

    /// Never borrow the detector's conversation, prompt or preferred model. The CLI must match
    /// the verified choice even if discovery now finds another copy or the user changes agents.
    private func meetingClient(_ prompt: MeetingInference, schema: String) async throws
        -> (IntentAgentConnection, IntentModelSettings.Options)
    {
        let store = ExecutorStore(home: config.home)
        let saved = try store.load()
        let agent: ExecutorID = prompt.request.agent == .codex ? .codex : .claude
        guard saved.preferred == agent, let choice = saved[agent], choice.verifiedAt != nil else {
            throw CoreFailure("Choose and connect an agent first.")
        }
        // Resolve only this exact path. A new discovery could select another binary, probe
        // unrelated installations, or consult the login shell's environment.
        let locator = runner.locator
        let identity = await Task.detached { locator.verifiedIdentity(choice.path, for: agent) }.value
        try Task.checkCancellation()
        guard !closed, let identity, choice.path.hasPrefix("/"),
            choice.node.map({ $0.hasPrefix("/") && ExecutorLocator.isCommand($0) }) ?? true
        else {
            throw CoreFailure("The selected agent changed. Check the connection again.")
        }
        var command = locator.launch(path: choice.path, node: choice.node, shellPath: saved.shellPath)
        command.verification = identity
        command.proxy = runner.proxy(shell: saved.shellProxy)
        try command.requireCurrent(agent)
        let model = saved.taskModel(for: agent, environment: config.environment)
        var options = IntentModelSettings().options
        options.model = model.effective
        options.effort = model.effort ?? "default"
        options.fast = model.fast
        guard IntentModelSettings.validModel(options.model), prompt.request.agent.efforts.contains(options.effort)
        else { throw CoreFailure("Invalid meeting model settings.") }
        let kind: IntentAgentConnection.Kind
        switch agent {
        case .codex:
            kind = .codex  // The app-server checks sign-in without requesting a token.
        case .claude:
            let check = makeProcess()
            check.maximumOutputBytes = 64 * 1024
            let environment = MeetingInference.environment(runner.environment(for: command))
            let cli = command.node.map { [$0, command.executable] } ?? [command.executable]
            let outcome = try await withTaskCancellationHandler {
                try await check.runToEnd(
                    cli + ["--restricted"] + agent.loginStatusArguments, launch: command,
                    cwd: config.home, environment: environment, seconds: 10)
            } onCancel: {
                Task { @MainActor in check.stop() }
            }
            guard agent.loginProblem(outcome) == nil,
                let login = try? jsonObject(Data(outcome.output.utf8)), let method = login["authMethod"] as? String,
                ["claude.ai", "oauth_token", "api_key"].contains(method)
            else { throw CoreFailure("Check the Claude Code connection.") }
            kind = .claude(options, system: prompt.instructions + "\n" + schema)
        }
        let client = try open(Target(kind: kind, launch: command)) {
            let current = try store.load()
            guard current.preferred == agent, current[agent] == choice, command.isCurrent else {
                throw CancellationError()
            }
        }
        return (client, options)
    }

    /// Look up the current executable and account on every refresh. In particular, passing a saved
    /// --model to Claude would make it echo that value in its catalog, even for an arbitrary ID.
    package func availableModels(_ executor: ExecutorsSnapshot.ID) async throws -> [IntentModelOption] {
        guard !closed else { throw CancellationError() }
        let agent: ExecutorID = executor == .codex ? .codex : .claude
        let launch = try await launch(agent)
        let client = try open(Target(kind: .catalog(agent), launch: launch))
        defer { client.close() }
        let options = try await client.availableModels()
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return options
    }

    /// The first request exposes Claude's initialized choices; the second awaits optional
    /// settings from the same process. Each refresh has its own ID, executable and account.
    package func catalogUpdate(_ executor: ExecutorsSnapshot.ID, request: UUID) async throws -> IntentModelCatalogUpdate
    {
        guard !closed else { throw CancellationError() }
        guard executor == .claude else {
            let options = try await availableModels(executor)
            return .init(options: options, complete: true)
        }
        if let pending = catalogRequests[request] {
            defer { catalogRequests.removeValue(forKey: request) }
            let options = try await pending.value
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            return .init(options: options, complete: true)
        }
        let launch = try await launch(.claude)
        let client = try open(Target(kind: .catalog(.claude), launch: launch))
        let initial: [IntentModelOption]
        do {
            initial = try await client.initializedClaudeModels()
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
        } catch {
            client.close()
            throw error
        }
        catalogRequests[request] = Task {
            defer { client.close() }
            return try await client.availableModels()
        }
        // A closed settings page may never request the enrichment. Retain results briefly,
        // then release them; the process itself is bounded by its 15-second lifetime.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.catalogRequests.removeValue(forKey: request)
        }
        return .init(options: initial, complete: false)
    }

    private func prefer(_ target: Target?) {
        if preferred != target {
            let old = standby
            standby = nil
            preferred = target
            old?.retire()
        }
    }

    private func open(_ target: Target, checkMeetingSelection: (() throws -> Void)? = nil) throws
        -> IntentAgentConnection
    {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let launch = target.launch
        let cwd: URL
        let timeout: Double
        var environment = runner.environment(for: launch)
        let meeting = checkMeetingSelection != nil
        if meeting {
            timeout = 70
            environment = MeetingInference.environment(environment)
            cwd = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(
                at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } else {
            timeout = if case .catalog = target.kind { 15 } else { config.detectorTimeout }
            cwd = config.home.appending(path: "runtime/intent")
            try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        }
        let client = IntentAgentConnection(
            kind: target.kind, process: makeProcess(), timeout: timeout, cwd: cwd, scheduleDeadline: scheduleDeadline,
            checkMeetingSelection: checkMeetingSelection)
        let id = ObjectIdentifier(client)
        do {
            try launch.requireCurrent(target.kind.agent)
            try client.start(launch: launch, environment: environment) { [weak self] in
                if meeting { try? FileManager.default.removeItem(at: cwd) }
                guard let self else { return }
                if let standby, ObjectIdentifier(standby) == id { self.standby = nil }
                live.removeValue(forKey: id)
            }
        } catch {
            if meeting { try? FileManager.default.removeItem(at: cwd) }
            throw error
        }
        live[id] = client
        return client
    }

    private func complete(
        _ target: Target, options: IntentModelSettings.Options, messages: [String], prepared: PreparedThread?
    ) async throws -> LocalModelReply {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let prompt = try policy.get().prompt
        let client = try connection(for: target)
        if let prepared, prepared.client !== client { prepared.client.release(prepared.thread) }
        defer { if client !== standby { client.retire() } }
        // Claude Code owns one conversation per process. Never share it across captures.
        if target.kind.agent == .claude, client === standby { standby = nil }
        return try await client.complete(
            options: options, instructions: prompt.instructions,
            schema: (prompt.name, prompt.schema), messages: messages,
            prepared: prepared?.client === client ? prepared?.thread : nil)
    }

    private func connection(for target: Target) throws -> IntentAgentConnection {
        if target == preferred, let standby, standby.canReuse { return standby }
        let client = try open(target)
        if target == preferred {
            standby?.retire()
            standby = client
        }
        return client
    }

    package func shutdown() async {
        closed = true
        cancelWarmup()
        standby = nil
        preferred = nil
        for request in catalogRequests.values { request.cancel() }
        catalogRequests.removeAll()
        let clients = Array(live.values)
        for client in clients { client.close() }
        for client in clients { await client.finished?.value }
    }
}
