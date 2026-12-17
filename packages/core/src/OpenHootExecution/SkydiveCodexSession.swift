import Foundation
import OpenHootConfiguration
import OpenHootContracts

/// Settings, listening and the first command can all ask for Codex together.
/// Only a verified listening thread may skip repeated readiness probes.
@MainActor
final class SkydiveCodexSession {
    static func options(for selection: SkydiveCodexSelection) -> IntentModelSettings.Options {
        var options = IntentModelSettings().codex
        options.model = selection.model
        options.effort = selection.effort.rawValue
        options.fast = selection.fast
        return options
    }
    private var settings: ExecutorSettings?
    private var selection: SkydiveCodexSelection?
    private var catalog: (definitions: Data, instructions: String)?
    private var preparing: Task<IntentAgentConnection, Error>?
    private var server: (launch: ExecutorLaunch, client: IntentAgentConnection)?
    private var probe: AgentProcess?
    private var configTools = SkydiveCodexPolicy.ConfigTools.dedicated
    var client: IntentAgentConnection? { server?.client }

    func close() {
        preparing?.cancel()
        preparing = nil
        probe?.stop()
        probe = nil
        client?.close()
        server = nil
        settings = nil
        selection = nil
        catalog = nil
    }

    func didExit(_ id: ObjectIdentifier) {
        if let client, ObjectIdentifier(client) == id { server = nil }
    }

    func connection(
        settings: ExecutorSettings, definitions: Data? = nil, selection: SkydiveCodexSelection = .init(),
        resolve: @escaping @MainActor () async throws -> ExecutorLaunch,
        start: @escaping @MainActor (ExecutorLaunch) async throws -> IntentAgentConnection
    ) async throws -> IntentAgentConnection {
        try Task.checkCancellation()
        if self.settings != settings || self.selection != selection
            || (definitions != nil && catalog != nil && catalog?.definitions != definitions)
        {
            close()
            self.settings = settings
            self.selection = selection
        }
        if let definitions {
            if catalog == nil {
                catalog = (definitions, try SkydiveCodexPolicy.planInstructions(definitions: definitions))
            }
            if preparing == nil, let server, server.client.planningReady, server.launch.isCurrent {
                return server.client
            }
        }
        let task: Task<IntentAgentConnection, Error>
        if let preparing {
            task = preparing
        } else {
            task = Task {
                // close() clears a cancelled preparation and may already have installed its successor.
                defer { if !Task.isCancelled { preparing = nil } }
                let launch: ExecutorLaunch
                do {
                    try Task.checkCancellation()
                    launch = try await resolve()
                    try Task.checkCancellation()
                    try launch.requireCurrent(.codex)
                } catch {
                    try Task.checkCancellation()
                    client?.close()
                    server = nil
                    throw SkydiveCodexIssue.installation
                }
                if server?.launch != launch || client?.canReuse != true {
                    client?.close()
                    server = nil
                    let opened = try await start(launch)
                    guard !Task.isCancelled else {
                        opened.close()
                        throw CancellationError()
                    }
                    server = (launch, opened)
                }
                guard let client else { throw CancellationError() }
                do {
                    try await client.checkSkydive(selection)
                    // A listening request may have joined a settings probe while the
                    // handshake was in flight. Include thread/start in the shared work.
                    if let catalog {
                        try await client.beginSkydivePlanning(
                            options: Self.options(for: selection), instructions: catalog.instructions,
                            definitions: catalog.definitions)
                    }
                    try Task.checkCancellation()
                    try launch.requireCurrent(.codex)
                    guard client.canReuse else { throw CancellationError() }
                    return client
                } catch {
                    if self.client === client { server = nil }
                    client.close()
                    throw error
                }
            }
            preparing = task
        }
        // Cancelling one caller must not tear down another caller's preparation.
        let ready = try await task.value
        try Task.checkCancellation()
        guard client === ready, ready.canReuse else { throw CancellationError() }
        return ready
    }

    func instructions(for definitions: Data) throws -> String {
        guard let catalog, catalog.definitions == definitions else { throw CancellationError() }
        return catalog.instructions
    }

    func discover(
        launch: ExecutorLaunch, model: String, cwd: URL, environment: [String: String], makeProcess: () -> AgentProcess
    ) async throws -> SkydiveCodexPolicy {
        var policy = try await SkydiveCodexPolicy.discover(preferred: configTools) { flags in
            let process = makeProcess()
            probe = process
            defer { if probe === process { probe = nil } }
            return try await process.runToEnd(
                [launch.executable, "mcp", "list", "--json"] + flags,
                launch: launch, cwd: cwd, environment: environment, seconds: 5, mergeErrors: false)
        }
        try Task.checkCancellation()
        configTools = policy.configTools
        let process = makeProcess()
        probe = process
        defer { if probe === process { probe = nil } }
        let result = try await process.runToEnd(
            [launch.executable, "debug", "models", "--bundled"], launch: launch, cwd: cwd,
            environment: environment, seconds: 5, mergeErrors: false)
        try Task.checkCancellation()
        guard !result.timedOut, result.status == 0 else { throw SkydiveCodexIssue.isolation }
        policy.modelCatalog = try SkydiveCodexPolicy.isolatedCatalog(Data(result.output.utf8), model: model)
        return policy
    }
}
