import Foundation
import OpenHootModelLibrary

/// The selected local server stays ready. Transcript-dependent models have an idle grace period.
package actor LocalPolishProvider {
    package enum Preference: Equatable, Sendable {
        case disabled
        case onDemand
        case selected(LocalModelConfiguration)

        package var configuration: LocalModelConfiguration? {
            if case .selected(let configuration) = self { configuration } else { nil }
        }
    }

    private let library: SpeechModelLibrary
    private let verifier = ModelFileVerifier()
    private let executable: URL
    private var preference: Preference = .onDemand
    private struct Cached {
        let server: Server
        var users = 0
        var ready = false
    }
    private var cached: Cached?
    private let servers = NSHashTable<Server>.weakObjects()
    private var expiration: Task<Void, Never>?
    private var closed = false

    package init(library: SpeechModelLibrary) {
        self.library = library
        executable = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appending(
            path: "OpenHootPolish")
    }

    package func prepare(_ next: Preference) async throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if next != preference {
            preference = next
            expiration?.cancel()
            expiration = nil
            if cached?.server.target.configuration != next.configuration { cached = nil }
        }
        if let configuration = next.configuration { _ = try await server(for: configuration) }
    }

    /// A recording keeps its prepared server alive if Settings switches to another model.
    package func prepareCapture(_ configuration: LocalModelConfiguration, prompt: PolishPrompt?) async throws
        -> @Sendable (String) async throws -> String
    {
        let prepared = try await server(for: configuration)
        return { text in try await self.clean(text, configuration: configuration, prompt: prompt, prepared: prepared) }
    }

    package func run(model: LocalSpeechModel, useGPU: Bool, text: String, prompt: PolishPrompt?) async throws -> String
    {
        try await clean(text, configuration: .init(model, useGPU: useGPU), prompt: prompt, prepared: nil)
    }

    /// Borrow an idle, already verified dictation model without loading or switching models.
    package func polishIfReady(_ text: String, modelID: String) async throws -> String? {
        guard !closed, let cached, cached.ready, cached.users == 0, cached.server.process.isRunning,
            let selected = preference.configuration, selected == cached.server.target.configuration,
            selected.model.id == modelID
        else { return nil }
        return try await clean(text, configuration: selected, prompt: nil, prepared: cached.server)
    }

    private func clean(_ text: String, configuration: LocalModelConfiguration, prompt: PolishPrompt?, prepared: Server?)
        async throws -> String
    {
        guard !closed else { throw CancellationError() }
        guard let recipe = configuration.model.polish else {
            throw OpenHootKitError.inferenceFailed("Choose a polish model.")
        }
        let effectivePrompt = try recipe.prompt(overridingWith: prompt)
        guard text.utf8.count <= 64 * 1024 else {
            throw OpenHootKitError.inferenceFailed("Polish input exceeds 64 KiB.")
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        let server: Server
        if let prepared, prepared.process.isRunning {
            server = prepared
        } else {
            server = try await self.server(for: configuration)
        }
        borrow(server)
        defer { release(server) }
        try Task.checkCancellation()
        return try await server.session.clean(text, prompt: effectivePrompt, chunkCharacters: recipe.chunkCharacters)
    }

    private func server(for configuration: LocalModelConfiguration) async throws -> Server {
        let model = configuration.model
        guard let file = model.files.first(where: { $0.role == .model })
        else { throw OpenHootKitError.inferenceFailed("Choose a polish model.") }
        let (location, identity) = try await library.prepareFiles(for: model, using: verifier)
        let target = Target(
            configuration: configuration, file: location.directory.appending(path: file.name), identity: identity)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        do { return try await ready(target, gpu: configuration.useGPU) } catch {
            try Task.checkCancellation()
            guard configuration.useGPU, !closed else { throw error }
            return try await ready(target, gpu: false)
        }
    }

    private func ready(_ target: Target, gpu: Bool) async throws -> Server {
        let server: Server
        if let existing = cached?.server, existing.target == target, existing.process.isRunning {
            server = existing
        } else {
            server = try Server(executable: executable, target: target, gpu: gpu)
            servers.add(server)
            if preference == .onDemand || preference.configuration == target.configuration {
                cached = Cached(server: server)
            }
        }
        borrow(server)
        defer { release(server) }
        if cached?.server !== server || cached?.ready != true {
            do {
                try await server.session.waitUntilReady(process: server.process)
                try Task.checkCancellation()
                guard !closed else { throw CancellationError() }
                if cached?.server === server { cached?.ready = true }
            } catch {
                if !Task.isCancelled, cached?.server === server { cached = nil }
                throw error
            }
        }
        return server
    }

    private func borrow(_ server: Server) {
        guard server === cached?.server else { return }
        expiration?.cancel()
        cached?.users += 1
    }

    private func release(_ server: Server) {
        guard server === cached?.server else { return }
        cached?.users -= 1
        guard preference == .onDemand, cached?.users == 0 else { return }
        expiration?.cancel()
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            await self?.expire()
        }
    }

    private func expire() {
        guard !Task.isCancelled, preference == .onDemand, cached?.users == 0 else { return }
        cached = nil
        expiration = nil
    }

    package func shutdown() {
        closed = true
        expiration?.cancel()
        for server in servers.allObjects { server.stop() }
        cached = nil
    }

    private struct Target: Equatable {
        let configuration: LocalModelConfiguration
        let file: URL
        let identity: [ModelFileIdentity]
    }

    private final class Server: Sendable {
        private let lifetime = Pipe()
        let target: Target
        let process: Process
        let session: PolishSession

        init(executable: URL, target: Target, gpu: Bool) throws {
            self.target = target
            let directory = URL(fileURLWithPath: "/tmp/openhoot-polish-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            session = PolishSession(socket: directory.appending(path: "llama.sock").path)
            let process = Process()
            process.executableURL = executable
            process.arguments = [
                "--model", target.file.path, "--host", session.socket, "--offline", "--no-webui",
                "--no-mmproj", "--parallel", "1", "--ctx-size", "8192", "--threads", "4",
                "--gpu-layers", gpu ? "auto" : "0", "--reasoning", "off",
            ]
            if !gpu { process.arguments?.append(contentsOf: ["--device", "none"]) }
            process.environment = ["PATH": "/usr/bin:/bin", "OPENHOOT_POLISH_PARENT_PIPE": "1"]
            process.standardInput = lifetime
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in try? FileManager.default.removeItem(at: directory) }
            do { try process.run() } catch {
                try? FileManager.default.removeItem(at: directory)
                throw OpenHootKitError.inferenceFailed("Could not launch OpenHootPolish: \(error.localizedDescription)")
            }
            self.process = process
        }

        func stop() {
            try? lifetime.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        deinit { stop() }
    }
}
