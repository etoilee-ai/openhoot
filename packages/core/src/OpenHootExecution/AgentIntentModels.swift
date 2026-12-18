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
    private lazy var policy = Result { try IntentDetectionPolicy.load() }
    private lazy var replyPolicy = Result { try ReplyJudgePolicy.load() }
    private var latestSelection: UUID?
    private var preferred: Target?
    private var standby: IntentAgentConnection?
    private var live: [ObjectIdentifier: IntentAgentConnection] = [:]
    private var closed = false
    private var catalogRequests: [UUID: Task<[IntentModelOption], Error>] = [:]

    package init(
        config: Configuration, runner: AgentRunner,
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
        store = IntentModelStore(home: config.home)
    }

    private func configuration() throws -> (
        options: IntentModelSettings.Options, agent: ExecutorID,
        executors: ExecutorSettings
    ) {
        guard !closed else { throw CancellationError() }
        let settings: IntentModelSettings
        do { settings = try store.load() } catch {
            selectionChanged()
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

    /// Release a stale process when the person switches agents. The next request opens its own.
    package func selectionChanged() {
        latestSelection = nil
        prefer(nil)
    }

    /// Snapshot preferences at the capture boundary. Expensive CLI verification waits for inference.
    package func selection() throws -> LocalIntentInference? {
        let (options, agent, executors) = try configuration()
        let selection = UUID()
        latestSelection = selection
        var cached: ExecutorLaunch?
        return LocalIntentInference(provider: agent.rawValue, model: options.model) {
            messages in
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
            return try await self.complete(
                request, options: options, messages: messages)
        }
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

    private func launch(_ agent: ExecutorID, settings: ExecutorSettings? = nil, requireSignature: Bool = false)
        async throws -> ExecutorLaunch
    {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let launch = try await runner.launch(
            agent, settings: Result { try settings ?? ExecutorStore(home: config.home).load() },
            requireSignature: requireSignature)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return launch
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

    private let skydive = SkydiveCodexSession()

    package func releaseSkydive() {
        skydive.close()
    }

    package func resetSkydivePlanning() {
        skydive.close()
    }

    private func skydiveConnection(definitions: Data, selection: SkydiveCodexSelection) async throws
        -> IntentAgentConnection
    {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let settings: ExecutorSettings
        do {
            settings = try ExecutorStore(home: config.home).load()
        } catch {
            releaseSkydive()
            throw SkydiveCodexIssue.installation
        }
        return try await skydive.connection(
            settings: settings, definitions: definitions, selection: selection,
            resolve: { [self] in try await launch(.codex, settings: settings, requireSignature: true) },
            start: { [self] launch in
                let cwd = config.home.appending(path: "runtime/skydive")
                try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
                let policy = try await skydive.discover(
                    launch: launch, model: selection.model, cwd: cwd, environment: runner.environment(for: launch),
                    makeProcess: makeProcess)
                return try open(Target(kind: .codex, launch: launch), skydive: policy)
            })
    }

    /// Preparation and listening share a verified thread with the same tools and model settings.
    package func beginSkydivePlanning(_ definitions: Data, selection: SkydiveCodexSelection) async throws {
        _ = try await skydiveConnection(definitions: definitions, selection: selection)
    }

    /// Use the existing listening turn only. A transport failure is ambiguous, so the caller
    /// may queue a separate turn only on an explicit rejection or when there was no target.
    package func steerSkydive(_ text: String, context: String? = nil) async throws -> Bool {
        guard !closed, let client = skydive.client else { return false }
        return try await client.steerSkydive(text, context: context)
    }

    /// Observation can borrow an already warm process, but can never create or replace a main thread.
    package func streamSkydiveControl(
        instructions: String, prompt: String, png: Data,
        onDelta: @escaping @MainActor (String) throws -> Void
    ) async throws -> String {
        guard !closed, let client = skydive.client else { throw SkydiveCodexIssue.connection }
        return try await client.streamSkydiveControl(instructions, prompt, png, onDelta)
    }

    package func observeSkydive(_ input: String, preview: Data? = nil) async throws -> String {
        guard !closed, let client = skydive.client, client.planningReady else { throw SkydiveCodexIssue.connection }
        return try await client.observeSkydive(input, preview: preview)
    }

    package func adviseSkydive(_ input: String, mode: SkydiveAdviceMode) async throws -> String {
        guard !closed, let client = skydive.client, client.planningReady else { throw SkydiveCodexIssue.connection }
        return try await client.observeSkydive(input, advice: mode)
    }

    package func skydiveSnapshotQueued(after token: String) -> Bool {
        skydive.client?.hasQueuedSnapshot(after: token) == true
    }

    package func prepareSkydivePrediction() {
        guard !closed else { return }
        skydive.client?.prepareSkydivePrediction()
    }

    package func proposeSkydive(_ input: String) async throws -> SkydiveProposal? {
        guard !closed, let client = skydive.client else { return nil }
        return try await client.proposeSkydive(input)
    }

    /// Reuse the listening thread. Never retry a submitted turn.
    package func skydivePlan(
        _ prompt: SkydivePlanPrompt, _ definitions: Data, selection: SkydiveCodexSelection, host: @escaping SkydiveHost,
        preview: SkydivePreviewHandler? = nil, report: @escaping SkydiveCodexReporter
    ) async throws -> SkydivePlanResult {
        try Task.checkCancellation()
        let client = try await skydiveConnection(definitions: definitions, selection: selection)
        let text = try prompt(client.hasPlanningHistory)
        try SkydiveCodexPolicy.validateRequest(text)
        client.desktopHost = host
        client.reportActivity = report
        client.reportPreview = preview
        defer {
            client.desktopHost = nil
            client.reportActivity = nil
            client.reportPreview = nil
        }
        do {
            typealias Outcome = SkydiveNativeTools.Outcome
            let response = try await client.complete(
                options: SkydiveCodexSession.options(for: selection),
                instructions: skydive.instructions(for: definitions),
                schema: ("status", Outcome.schema), messages: [text])
            try Task.checkCancellation()
            return try JSONDecoder().decode(Outcome.self, from: Data(response.text.utf8)).response()
        } catch let blocked as SkydivePlannerBlocked {
            throw blocked
        } catch {
            if skydive.client === client { releaseSkydive() }
            throw error
        }
    }

    private func open(_ target: Target, skydive: SkydiveCodexPolicy? = nil) throws -> IntentAgentConnection {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let launch = target.launch
        let cwd = config.home.appending(path: skydive != nil ? "runtime/skydive" : "runtime/intent")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let timeout: Double = if case .catalog = target.kind { 15 } else { config.detectorTimeout }
        let client = IntentAgentConnection(
            kind: target.kind, process: makeProcess(), timeout: timeout, cwd: cwd, scheduleDeadline: scheduleDeadline)
        let id = ObjectIdentifier(client)
        try launch.requireCurrent(target.kind.agent)
        try client.start(launch: launch, environment: runner.environment(for: launch), skydive: skydive) {
            [weak self] in
            guard let self else { return }
            if let standby, ObjectIdentifier(standby) == id { self.standby = nil }
            self.skydive.didExit(id)
            live.removeValue(forKey: id)
        }
        live[id] = client
        return client
    }

    private func complete(
        _ target: Target, options: IntentModelSettings.Options, messages: [String]
    ) async throws -> LocalModelReply {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let prompt = try policy.get().prompt
        let client = try connection(for: target)
        defer { if client !== standby { client.retire() } }
        // Claude Code owns one conversation per process. Never share it across captures.
        if target.kind.agent == .claude, client === standby { standby = nil }
        return try await client.complete(
            options: options, instructions: prompt.instructions,
            schema: (prompt.name, prompt.schema), messages: messages)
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
        releaseSkydive()
        standby = nil
        preferred = nil
        for request in catalogRequests.values { request.cancel() }
        catalogRequests.removeAll()
        let clients = Array(live.values)
        for client in clients { client.close() }
        for client in clients { await client.finished?.value }
    }
}
