import Foundation
import OpenHootConfiguration
import OpenHootPorts
import OpenHootSupport

import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.ExecutorTaskTuning

/// Find a locally installed CLI and check its login status without running an inference request.
/// Both executors prefer a working CLI supplied by the desktop client, even after an update.
@MainActor
package final class ExecutorSetup: ExecutorSetting {
    private let config: Configuration
    private let runner: AgentRunner
    private let store: ExecutorStore
    private let locator: ExecutorLocator
    private let makeProcess: @MainActor () -> AgentProcess
    private var statuses: [ExecutorID: ExecutorStatus] = [:]
    private var savedSettings: ExecutorSettings?
    private var storageError: ExecutorText?
    /// Executors whose latest check failed only because the saved choices could not be read.
    private var settingsFailures: Set<ExecutorID> = []
    private var operations: [ExecutorID: Task<Void, Never>] = [:]
    private var processes: [ExecutorID: AgentProcess] = [:]
    private var generations: [ExecutorID: Int] = [:]
    private var shellLookup: (task: Task<LoginShellEnvironment?, Never>, at: Date)?
    private var closing = false
    package var onChange: @MainActor (ExecutorReport) -> Void = { _ in }

    package init(
        config: Configuration, runner: AgentRunner,
        makeProcess: @escaping @MainActor () -> AgentProcess = { AgentProcess() }
    ) {
        self.config = config
        self.runner = runner
        locator = runner.locator
        self.makeProcess = makeProcess
        store = ExecutorStore(home: config.home)
        for id in ExecutorID.allCases { statuses[id] = ExecutorStatus(id: id, state: .unchecked) }
        do {
            let settings = try store.load()
            savedSettings = settings
            for id in ExecutorID.allCases { statuses[id] = restored(id, settings: settings) }
        } catch {
            storageError = ExecutorText(error)
        }
    }

    package var report: ExecutorReport {
        let executors = ExecutorID.allCases.compactMap { id -> ExecutorStatus? in
            guard var status = statuses[id] else { return nil }
            status.taskModel = savedSettings?.taskModel(for: id, environment: config.environment)
            return status
        }
        return ExecutorReport(
            preferred: savedSettings?.preferred ?? .codex, executors: executors, storageError: storageError,
            hasExplicitPreference: savedSettings?.preferred != nil)
    }

    // MARK: Commands

    package func check(_ id: ExecutorID?) {
        for target in id.map({ [$0] }) ?? ExecutorID.allCases {
            begin(target) { setup, generation in await setup.runCheck(target, generation) }
        }
    }

    package func login(_ id: ExecutorID) {
        begin(id) { setup, generation in await setup.runLogin(id, generation) }
    }

    package func submitLoginCode(_ id: ExecutorID, code: String) {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, statuses[id]?.state == .signingIn, statuses[id]?.acceptsCode == true,
            let process = processes[id]
        else { return }
        Task { try? await process.send(line: code) }
    }

    package func select(_ id: ExecutorID, path: String) {
        begin(id) { setup, generation in await setup.runSelect(id, path: path, generation) }
    }

    package func prefer(_ id: ExecutorID) {
        do {
            try mutateSettings(replacingUnreadable: true) { $0.preferred = id }
            // Starting over from an unreadable file ends the failures checks reported for it; other
            // failures, such as a missing executable, stay.
            for other in settingsFailures where operations[other] == nil {
                let candidates = statuses[other]?.candidates ?? []
                statuses[other] = restored(other, settings: savedSettings)
                statuses[other]?.candidates = candidates
            }
            settingsFailures.removeAll()
        } catch {
            storageError = ExecutorText(error)
        }
        publish()
    }

    package func setModel(_ model: String?, for id: ExecutorID, tuning: ExecutorTaskTuning? = nil) {
        do {
            try mutateSettings { $0.setTaskModel(model, tuning: tuning, for: id) }
        } catch {
            storageError = ExecutorText(error)
        }
        publish()
    }

    package func cancel(_ id: ExecutorID) {
        stopOperation(id)
        settingsFailures.remove(id)
        let settings = try? store.load()
        let candidates = statuses[id]?.candidates ?? []
        statuses[id] = restored(id, settings: settings)
        statuses[id]?.candidates = candidates
        publish()
    }

    package func shutdown() async {
        closing = true
        let running = Array(operations.values)
        for id in ExecutorID.allCases { stopOperation(id) }
        for operation in running { await operation.value }
    }

    // MARK: Operations

    private func begin(
        _ id: ExecutorID,
        _ work: @escaping @MainActor @Sendable (ExecutorSetup, Int) async -> Void
    ) {
        guard !closing else { return }
        stopOperation(id)
        settingsFailures.remove(id)
        let generation = generations[id, default: 0]
        operations[id] = Task { [weak self] in
            guard let self else { return }
            await work(self, generation)
            if self.generations[id] == generation { self.operations.removeValue(forKey: id) }
        }
    }

    private func stopOperation(_ id: ExecutorID) {
        generations[id, default: 0] += 1
        operations.removeValue(forKey: id)?.cancel()
        processes.removeValue(forKey: id)?.stop()
    }

    private func runCheck(_ id: ExecutorID, _ generation: Int) async {
        guard
            update(
                id, generation,
                {
                    $0.state = .checking
                    $0.step = .locate
                    $0.problem = nil
                    $0.activity = nil
                    $0.percent = nil
                    $0.proxy = nil
                    $0.loginURL = nil
                    $0.acceptsCode = false
                })
        else { return }
        let shell = await loginShell()
        guard current(id, generation) else { return }
        var settings: ExecutorSettings
        do {
            settings = try store.load()
            if let shell {
                let proxy = shell.proxy.isEmpty ? nil : shell.proxy
                if settings.shellPath != shell.path || settings.shellProxy != proxy {
                    try mutateSettings {
                        $0.shellPath = shell.path
                        $0.shellProxy = proxy
                    }
                    settings.shellPath = shell.path
                    settings.shellProxy = proxy
                }
            }
        } catch {
            settingsUnreadable(id, generation, error)
            return
        }
        let locator = locator
        let shellPath = settings.shellPath
        let savedPath = settings[id]?.path
        // Keep directory enumeration and cold signature checks off the helper’s main actor.
        let candidates = await Task.detached {
            locator.candidates(for: id, shellPath: shellPath, savedPath: savedPath)
        }.value
        guard current(id, generation) else { return }
        update(id, generation) { $0.candidates = candidates }

        // Check the bundle first even if the old saved path is still executable.
        update(id, generation) { $0.step = .version }
        var found: (ExecutorSettings.Choice, ExecutorLaunch)?
        var failures: [(path: String, error: ExecutorText)] = []
        var rejected: [String: CLIFileIdentity] = [:]
        for path in candidates {
            let identity = await Task.detached { locator.verifiedIdentity(path, for: id) }.value
            guard current(id, generation) else { return }
            guard let identity else { continue }
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            var probedIdentity: CLIFileIdentity?
            do {
                let node = try locator.node(for: path, id: id, shellPath: settings.shellPath)
                // A missing interpreter can be installed without changing the script. Remember
                // only failures of an actual version probe.
                var launch = locator.launch(path: path, node: node, shellPath: settings.shellPath)
                launch.verification = identity
                probedIdentity = identity.file
                let version = try await version(id, launch: launch)
                let previous = settings[id]
                let choice = ExecutorSettings.Choice(
                    path: path, node: node, version: version,
                    verifiedAt: previous?.path == path && previous?.node == node ? previous?.verifiedAt : nil)
                found = (choice, launch)
                break
            } catch {
                guard current(id, generation) else { return }
                rejected[real] = probedIdentity
                failures.append((path, ExecutorText(error)))
            }
        }
        guard current(id, generation) else { return }
        runner.failedCopies[id] = rejected
        guard var (choice, launch) = found else {
            update(id, generation) {
                $0.state = .missing
                $0.step = nil
                $0.path = nil
                $0.saved = false
                $0.version = nil
                $0.node = nil
                $0.verifiedAt = nil
                // Nothing found is the state itself; only copies that would not run need explaining.
                $0.problem = failures.first.map { path, error in
                    let params = ["path": path].merging(error.embedded(as: "error")) { $1 }
                    if path == savedPath {
                        return ExecutorText(
                            CoreProblem(
                                "executor.cannot_run", params,
                                text: "无法运行 \(path)：\(error.text)"))
                    }
                    return ExecutorText(
                        CoreProblem(
                            "executor.found_unusable", params.merging(["cli": id.displayName]) { $1 },
                            text: "找到的 \(id.displayName) 无法运行：\(path)：\(error.text)"))
                }
            }
            return
        }
        choice.failedCopies = rejected.isEmpty ? nil : rejected
        do {
            try mutateSettings { $0[id] = choice }
        } catch {
            settingsUnreadable(id, generation, error)
            return
        }
        launch.proxy = runner.proxy(shell: settings.shellProxy)
        update(id, generation) {
            $0.step = .login
            $0.path = choice.path
            $0.saved = true
            $0.node = choice.node
            $0.version = choice.version
            $0.verifiedAt = choice.verifiedAt
            $0.proxy = launch.proxy?.summary
        }

        do {
            let outcome = try await probe(
                id, [launch.executable] + id.loginStatusArguments, launch: launch, seconds: 20)
            guard current(id, generation) else { return }
            if let problem = id.loginProblem(outcome) {
                guard problem.kind == .signedOut else { throw problem }
                update(id, generation) {
                    $0.state = .signedOut
                    $0.step = nil
                    $0.problem = nil
                }
                return
            }
            let verifiedAt = nowMS()
            try mutateSettings { $0[id]?.verifiedAt = verifiedAt }
            update(id, generation) {
                $0.state = .ready
                $0.step = nil
                $0.problem = nil
                $0.loginURL = nil
                $0.verifiedAt = verifiedAt
            }
        } catch {
            guard current(id, generation) else { return }
            update(id, generation) {
                $0.state = .failed
                $0.step = nil
                $0.problem = Self.reason(error)
            }
        }
    }

    /// The saved choices could not be read: the executor fails until they are repaired, and a
    /// preference that starts the file over ends this failure.
    private func settingsUnreadable(_ id: ExecutorID, _ generation: Int, _ error: Error) {
        storageError = ExecutorText(error)
        let failed = update(id, generation) {
            $0.state = .failed
            $0.step = nil
            $0.problem = ExecutorText(ExecutorProblem.unreadableSettings(id, error).explanation)
        }
        if failed { settingsFailures.insert(id) }
    }

    private func runLogin(_ id: ExecutorID, _ generation: Int) async {
        let settings: ExecutorSettings
        do { settings = try store.load() } catch {
            settingsUnreadable(id, generation, error)
            return
        }
        let launch: ExecutorLaunch
        do {
            launch = try await runner.launch(id, settings: .success(settings))
        } catch {
            update(id, generation) {
                $0.state = .missing
                $0.step = nil
                $0.problem = Self.reason(error)
            }
            return
        }
        guard
            update(
                id, generation,
                {
                    $0.state = .signingIn
                    $0.step = nil
                    $0.problem = nil
                    $0.loginURL = nil
                    $0.acceptsCode = id.loginAcceptsCode
                })
        else { return }
        let process = makeProcess()
        processes[id] = process
        var lines: [String] = []
        process.onLine = { [weak self] line in
            lines.append(line)
            guard let self, self.statuses[id]?.loginURL == nil, let url = Self.firstURL(in: line)
            else { return }
            self.update(id, generation) { $0.loginURL = url }
        }
        var failure: ExecutorText?
        do {
            // Stdin stays open: a login may wait for its browser callback or for a pasted code.
            let cwd = workDirectory(id)
            let env = environment(launch)
            try launch.requireCurrent(id)
            try process.start(
                [launch.executable] + id.loginArguments, launch: launch, cwd: cwd,
                environment: env, seconds: 600, mergeErrors: true)
            let status = await process.wait()
            if status != 0 {
                let output = Self.tail(lines.joined(separator: "\n"))
                failure = ExecutorText(
                    process.timedOut
                        ? CoreProblem("executor.login_timed_out", text: "10 分钟内没有完成登录")
                        : CoreProblem(
                            "executor.login_unfinished", ["output": output],
                            text: "登录没有完成：\(Self.legacy(output))"))
            }
        } catch {
            failure = ExecutorText(error)
        }
        if processes[id] === process { processes.removeValue(forKey: id) }
        guard current(id, generation) else { return }
        await runCheck(id, generation)
        if let failure, statuses[id]?.state == .signedOut {
            update(id, generation) { $0.problem = failure }
        }
    }

    private func runSelect(_ id: ExecutorID, path: String, _ generation: Int) async {
        let path = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
            .path
        guard
            update(
                id, generation,
                {
                    $0.state = .checking
                    $0.step = .version
                    $0.path = path
                    $0.saved = false
                    $0.problem = nil
                })
        else { return }
        let shellPath = try? store.load().shellPath
        do {
            let locator = locator
            let identity = await Task.detached { locator.verifiedIdentity(path, for: id) }.value
            guard current(id, generation) else { return }
            guard let identity else {
                throw CoreFailure(
                    CoreProblem("executor.not_executable", ["path": path], text: "\(path) 不是可执行文件"))
            }
            let node = try locator.node(for: path, id: id, shellPath: shellPath)
            var launch = locator.launch(path: path, node: node, shellPath: shellPath)
            launch.verification = identity
            let version = try await version(id, launch: launch)
            guard current(id, generation) else { return }
            try launch.requireCurrent(id)
            try mutateSettings(replacingUnreadable: true) {
                $0[id] = .init(path: path, node: node, version: version)
            }
        } catch {
            guard current(id, generation) else { return }
            update(id, generation) {
                $0.path = savedSettings?[id]?.path
                $0.saved = $0.path != nil
                $0.state = .failed
                $0.step = nil
                $0.problem = Self.reason(error)
            }
            return
        }
        await runCheck(id, generation)
    }

    // MARK: Helpers

    private func version(_ id: ExecutorID, launch: ExecutorLaunch) async throws -> String {
        let outcome = try await probe(id, [launch.executable, "--version"], launch: launch, seconds: 20)
        guard outcome.status == 0, !outcome.timedOut else {
            let output = Self.tail(outcome.output)
            throw CoreFailure(
                outcome.timedOut
                    ? CoreProblem("executor.version_silent", text: "--version 没有响应")
                    : CoreProblem(
                        "executor.version_failed",
                        ["status": "\(outcome.status)", "output": output],
                        text: "--version 退出码 \(outcome.status)：\(Self.legacy(output))"))
        }
        let line =
            outcome.output.split(separator: "\n").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.first { !$0.isEmpty } ?? ""
        return String(line.prefix(80))
    }

    private func probe(
        _ id: ExecutorID, _ command: [String], launch: ExecutorLaunch, seconds: Double
    ) async throws -> BoundedCommand.Outcome {
        let process = makeProcess()
        processes[id] = process
        defer { if processes[id] === process { processes.removeValue(forKey: id) } }
        let cwd = workDirectory(id)
        let env = environment(launch)
        try launch.requireCurrent(id)
        let result = try await process.runToEnd(
            command, launch: launch, cwd: cwd, environment: env, seconds: seconds)
        // A desktop update during the probe invalidates its version and login status.
        try launch.requireCurrent(id)
        return result
    }

    /// Why a step failed, without the executor's name: an `ExecutorProblem`'s own explanation.
    private static func reason(_ error: Error) -> ExecutorText {
        (error as? ExecutorProblem).map { ExecutorText($0.explanation) } ?? ExecutorText(error)
    }

    private func environment(_ launch: ExecutorLaunch) -> [String: String] {
        runner.environment(for: launch)
    }

    private func workDirectory(_ id: ExecutorID) -> URL {
        let directory = config.home.appendingPathComponent("runtime/executor-trial/\(id.rawValue)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Codex and Claude checks share one login shell lookup when they start together.
    private func loginShell() async -> LoginShellEnvironment? {
        if let lookup = shellLookup, Date().timeIntervalSince(lookup.at) < 30 {
            return await lookup.task.value
        }
        let read = locator.readLoginShell
        let task = Task { await read() }
        shellLookup = (task, Date())
        return await task.value
    }

    private func missing(_ id: ExecutorID, choice: ExecutorSettings.Choice) -> ExecutorProblem? {
        if !FileManager.default.isExecutableFile(atPath: choice.path) {
            return .missingSaved(id, path: choice.path)
        }
        if let node = choice.node, !FileManager.default.isExecutableFile(atPath: node) {
            return .missingNode(id, node: node)
        }
        return nil
    }

    private func restored(_ id: ExecutorID, settings: ExecutorSettings?) -> ExecutorStatus {
        // A snapshot describes the previous selection only. Do not hash desktop executables
        // synchronously while starting the helper. Checks and launches choose the actual CLI.
        guard let choice = settings?[id] else { return ExecutorStatus(id: id, state: .unchecked) }
        let problem = missing(id, choice: choice)
        return ExecutorStatus(
            id: id, state: problem == nil ? .unchecked : .missing, path: choice.path, saved: true,
            node: choice.node, version: choice.version,
            problem: problem.map { ExecutorText($0.explanation) },
            verifiedAt: choice.verifiedAt)
    }

    /// Load, change and save without suspending, so concurrent checks never overwrite each other.
    /// An explicit choice (select or prefer) may start over from an unreadable file; the store
    /// keeps that file beside the new one. Checks never replace it.
    private func mutateSettings(
        replacingUnreadable: Bool = false, _ change: (inout ExecutorSettings) -> Void
    ) throws {
        var settings: ExecutorSettings
        do { settings = try store.load() } catch {
            guard replacingUnreadable else { throw error }
            settings = ExecutorSettings()
        }
        change(&settings)
        try store.save(settings)
        savedSettings = settings
        storageError = nil
    }

    private func current(_ id: ExecutorID, _ generation: Int) -> Bool {
        !closing && generations[id] == generation
    }

    @discardableResult
    private func update(
        _ id: ExecutorID, _ generation: Int, _ change: (inout ExecutorStatus) -> Void
    ) -> Bool {
        guard current(id, generation), var status = statuses[id] else { return false }
        change(&status)
        statuses[id] = status
        publish()
        return true
    }

    private func publish() { onChange(report) }

    /// The last lines of a command's output, without the progress bars the curl shim adds; empty
    /// when there were none.
    private static func tail(_ output: String) -> String {
        let lines = output.split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter {
            !$0.isEmpty && !$0.allSatisfy { "#=O-\r ".contains($0) }
        }
        return String(lines.suffix(3).joined(separator: " ").suffix(300))
    }

    /// A command's output as the legacy sentences quote it.
    private static func legacy(_ output: String) -> String { output.isEmpty ? "没有输出" : output }

    private static func firstURL(in line: String) -> String? {
        guard let range = line.range(of: #"https://[^\s"'<>]+"#, options: .regularExpression)
        else { return nil }
        return String(line[range])
    }
}
