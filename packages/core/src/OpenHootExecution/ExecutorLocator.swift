import Foundation
import OpenHootPorts

/// How a task starts one executor: an absolute command, the PATH its child process sees and the
/// proxy it gets.
package struct ExecutorLaunch: Sendable, Equatable {
    package let executable: String
    package let node: String?
    package let searchPath: String
    package var proxy: ExecutorProxy?
    /// The file accepted during discovery, carried across suspension and process reuse.
    var verification: VerifiedCLI?

    var isCurrent: Bool {
        guard let verification else { return false }
        return CLIFileIdentity(executable) == verification.file
    }

    /// Terminal can run the command long after the original check. Delegate the final launch
    /// of managed binaries to OpenHootCore so it applies the same macOS requirement.
    func resumeCommand(_ arguments: [String], helper: String = CommandLine.arguments[0]) -> [String] {
        guard let publisher = verification?.signature?.publisher else { return [executable] + arguments }
        return DesktopCLIResume.command(
            helper: helper, publisher: publisher, executable: executable, arguments: arguments)
    }

    func requireCurrent(_ id: ExecutorID) throws {
        guard isCurrent else { throw ExecutorProblem.missingCommand(id) }
    }

    package init(
        executable: String, node: String?, searchPath: String, proxy: ExecutorProxy? = nil
    ) {
        self.executable = executable
        self.node = node
        self.searchPath = searchPath
        self.proxy = proxy
    }
}

/// Finds agent CLIs the way the person's terminal does. An App opened from Finder does not get the
/// login shell's PATH, so CLIs from nvm, Homebrew or npm prefixes are looked up explicitly.
package struct ExecutorLocator: Sendable {
    package let userHome: URL
    /// The PATH the core itself was started with.
    package let basePath: String
    /// Machine-wide package manager directories, checked after the person's own.
    package let systemDirectories: [String]
    private let applicationDirectories: [URL]
    private let claudeDesktop: ClaudeDesktopCLI
    private let trust: DesktopCLITrust
    package let readLoginShell: @Sendable () async -> LoginShellEnvironment?

    package init(
        userHome: URL, basePath: String,
        systemDirectories: [String] = ExecutorLocator.systemDirectories,
        applicationDirectories: [URL] = [], trust: DesktopCLITrust = DesktopCLITrust(),
        readLoginShell: @escaping @Sendable () async -> LoginShellEnvironment?
    ) {
        self.userHome = userHome
        self.basePath = basePath
        self.systemDirectories = systemDirectories
        self.applicationDirectories = applicationDirectories
        claudeDesktop = ClaudeDesktopCLI(userHome: userHome)
        self.trust = trust
        self.readLoginShell = readLoginShell
    }

    package static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    package static let systemDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// Directories where the makers' installers and common Node managers put commands.
    package func knownDirectories() -> [String] {
        let home = userHome.path
        let nvm = userHome.appendingPathComponent(".nvm/versions/node")
        let versions =
            ((try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? [])
            .filter { $0.hasPrefix("v") }
            .sorted {
                Self.versionComponents($0).lexicographicallyPrecedes(Self.versionComponents($1))
            }
            .reversed()
            .map { nvm.appendingPathComponent($0).appendingPathComponent("bin").path }
        var directories = ["\(home)/.local/bin", "\(home)/.claude/local"] + versions
        directories += ["\(home)/.volta/bin", "\(home)/Library/pnpm", "\(home)/.npm-global/bin"]
        if let prefix = npmPrefix() { directories.append("\(prefix)/bin") }
        directories.append("\(home)/.bun/bin")
        return directories + systemDirectories
    }

    /// Search order: the login shell's PATH, the core's PATH, then known install locations.
    package func searchDirectories(shellPath: String?) -> [String] {
        unique(split(shellPath) + split(basePath) + knownDirectories())
    }

    private static let codexEntry = "codex-cli/bin/codex"
    private static let codexBinary = "codex-cli/CodexCLI.app/Contents/MacOS/codex"

    /// Prefer the signed native CLI. The bin entry can be an unsigned shell wrapper, and older
    /// clients put the executable directly in Resources. All entries require a publisher check.
    static func bundledCodex(in directories: [URL]) -> [String] {
        directories.flatMap { directory in
            ["ChatGPT.app", "Codex.app"].flatMap { name -> [String] in
                let app = directory.appendingPathComponent(name)
                guard let id = Bundle(url: app)?.bundleIdentifier,
                    ["com.openai.codex", "com.openai.chat"].contains(id)
                else { return [] }
                let resources = app.appendingPathComponent("Contents/Resources")
                return [codexBinary, codexEntry, "codex"]
                    .map { resources.appendingPathComponent($0).path }
                    .filter(isCommand)
            }
        }
    }

    static func isCommand(_ path: String) -> Bool {
        var directory: ObjCBool = false
        let files = FileManager.default
        return files.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
            && files.isExecutableFile(atPath: path)
    }

    func desktopCommands(for id: ExecutorID) -> [String] {
        switch id {
        case .codex: Self.bundledCodex(in: applicationDirectories)
        case .claude: claudeDesktop.paths()
        }
    }

    func verifiedIdentity(_ path: String, for id: ExecutorID, requireSignature: Bool = false) -> VerifiedCLI? {
        guard Self.isCommand(path) else { return nil }
        return trust.verifiedIdentity(path, for: id, claudeRoot: claudeDesktop.root, requireSignature: requireSignature)
    }

    /// Inventory only. Verify each executable immediately before probing or launching it.
    /// A working first copy avoids scanning signatures on older downloads.
    package func candidates(for id: ExecutorID, shellPath: String?, savedPath: String? = nil) -> [String] {
        let bundled = desktopCommands(for: id)
        let commands = searchDirectories(shellPath: shellPath).map {
            URL(fileURLWithPath: $0).appendingPathComponent(id.command).path
        }
        let saved = [savedPath].compactMap { $0 }
        var seen = Set<String>()
        return (bundled + saved + commands).filter { path in
            guard Self.isCommand(path) else { return false }
            let file = URL(fileURLWithPath: path)
            let resolved = file.resolvingSymlinksInPath()
            guard trust.allowsAlias(file, to: resolved, for: id, claudeRoot: claudeDesktop.root) else {
                return false
            }
            return seen.insert(resolved.path).inserted
        }
    }

    /// Directory traversal and code signature verification can be expensive on a cold launch.
    func resolve(
        _ id: ExecutorID, settings saved: ExecutorSettings, failures: [String: CLIFileIdentity],
        requireSignature: Bool = false
    ) throws -> ExecutorLaunch {
        let paths = candidates(for: id, shellPath: saved.shellPath, savedPath: saved[id]?.path)
        var firstError: Error?
        for path in paths {
            try Task.checkCancellation()
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if let rejected = failures[real], CLIFileIdentity(real) == rejected { continue }
            // Skip wrappers before selecting a candidate. An unsigned PATH entry must not hide
            // a publisher-signed native CLI installed further down the search path.
            guard let identity = verifiedIdentity(path, for: id, requireSignature: requireSignature),
                !requireSignature || identity.signature != nil
            else { continue }
            do {
                let node = try node(for: path, id: id, shellPath: saved.shellPath)
                if requireSignature && node != nil { continue }
                var command = launch(path: path, node: node, shellPath: saved.shellPath)
                command.verification = identity
                guard command.isCurrent else { continue }
                return command
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? ExecutorProblem.missingCommand(id)
    }

    /// The Node a script needs, preferring the one installed beside it (as nvm and npm prefixes do).
    /// Nil for native binaries; throws when a Node script has no Node to run it.
    package func node(for executable: String, id: ExecutorID, shellPath: String?) throws
        -> String?
    {
        guard let interpreter = Self.nodeInterpreter(of: executable) else { return nil }
        if interpreter.hasPrefix("/") {
            guard FileManager.default.isExecutableFile(atPath: interpreter) else {
                throw ExecutorProblem.missingNode(id, node: interpreter)
            }
            return interpreter
        }
        let link = URL(fileURLWithPath: executable)
        let beside = [
            link.deletingLastPathComponent().path,
            link.resolvingSymlinksInPath().deletingLastPathComponent().path,
        ]
        for directory in unique(beside + searchDirectories(shellPath: shellPath)) {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("node").path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        throw ExecutorProblem.noNode(id, script: executable)
    }

    package func launch(path: String, node: String?, shellPath: String?) -> ExecutorLaunch {
        Self.launch(path: path, node: node, shellPath: shellPath, basePath: basePath)
    }

    /// The child's PATH puts the script's Node first, so `#!/usr/bin/env node` cannot pick another one,
    /// then the login shell's PATH so agents find the same tools as in the person's terminal.
    package static func launch(path: String, node: String?, shellPath: String?, basePath: String)
        -> ExecutorLaunch
    {
        let first = [node, path].compactMap { $0 }.map {
            URL(fileURLWithPath: $0).deletingLastPathComponent().path
        }
        var seen = Set<String>()
        let searchPath =
            (first
            + [shellPath, basePath, systemPath].flatMap { value in
                (value ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
            })
            .filter { seen.insert($0).inserted }
            .joined(separator: ":")
        return ExecutorLaunch(executable: path, node: node, searchPath: searchPath)
    }

    /// `env node` or an absolute node path from a script's first line; nil for anything else.
    package static func nodeInterpreter(of path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 256)) ?? Data()
        guard head.starts(with: Data("#!".utf8)),
            let line = String(decoding: head, as: UTF8.self).split(separator: "\n").first
        else { return nil }
        let words = line.dropFirst(2).split(separator: " ").map(String.init)
        guard let program = words.first else { return nil }
        if program.hasSuffix("/env") {
            return words.dropFirst().first { !$0.hasPrefix("-") && !$0.contains("=") } == "node"
                ? "node" : nil
        }
        return URL(fileURLWithPath: program).lastPathComponent == "node" ? program : nil
    }

    /// Finds a command on a PATH value the way `execvp` would.
    package static func which(_ command: String, in path: String) -> String? {
        for directory in path.split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(command)
                .path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private func npmPrefix() -> String? {
        let file = userHome.appendingPathComponent(".npmrc")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            if parts.count == 2, parts[0] == "prefix", !parts[1].isEmpty {
                return (parts[1] as NSString).expandingTildeInPath
            }
        }
        return nil
    }

    private func split(_ path: String?) -> [String] {
        (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    private func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }

    private static func versionComponents(_ name: String) -> [Int] {
        name.dropFirst().split(separator: ".").map { Int($0) ?? 0 }
    }
}

/// Reads the PATH an interactive login shell sets up (where nvm and similar tools add themselves) and
/// the proxy variables its startup files export, so agents reach the network as in the terminal.
package enum LoginShell {
    private static let marker = "__OPENHOOT_PATH__"

    /// The shell starts without proxy variables, so the ones it reports come from its own setup.
    package static func read(environment: [String: String], timeout: Double = 10) async
        -> LoginShellEnvironment?
    {
        let shell = environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        var clean = ["TERM": "dumb", "SHELL": shell]
        for key in ["HOME", "USER", "LOGNAME", "LANG", "TMPDIR"] { clean[key] = environment[key] }
        let script =
            "printf '%s%s%s' \(marker) \"$PATH\" \(marker); /usr/bin/env; printf '%s' \(marker)"
        let outcome = await BoundedCommand.run(
            shell, ["-l", "-i", "-c", script], environment: clean, timeout: timeout)
        return parse(outcome.output)
    }

    /// The PATH between the first two markers; proxy variables from the `env` listing after them.
    package static func parse(_ output: String) -> LoginShellEnvironment? {
        let parts = output.components(separatedBy: marker)
        guard parts.count >= 3 else { return nil }
        let path = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        var proxy: [String: String] = [:]
        if parts.count >= 4 {
            for line in parts[2].split(separator: "\n") {
                guard let equal = line.firstIndex(of: "=") else { continue }
                let key = String(line[..<equal])
                let value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                if ExecutorProxy.keys.contains(key), !value.isEmpty { proxy[key] = value }
            }
        }
        return LoginShellEnvironment(path: path, proxy: proxy)
    }
}

/// A short helper command with merged output and a hard time limit, for work that is not an agent.
package enum BoundedCommand {
    package struct Outcome: Sendable {
        package let status: Int32
        package let output: String
        package let timedOut: Bool
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        let finished = DispatchSemaphore(value: 0)
        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }
        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }

    package static func run(
        _ executable: String, _ arguments: [String], environment: [String: String],
        timeout: Double
    ) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = environment
                process.standardInput = FileHandle.nullDevice
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                let collected = Collected()
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        collected.finished.signal()
                    } else {
                        collected.append(chunk)
                    }
                }
                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }
                do { try process.run() } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(
                        returning: Outcome(
                            status: 127, output: error.localizedDescription, timedOut: false))
                    return
                }
                var timedOut = false
                if exited.wait(timeout: .now() + timeout) == .timedOut {
                    timedOut = true
                    process.terminate()
                    if exited.wait(timeout: .now() + 2) == .timedOut {
                        kill(process.processIdentifier, SIGKILL)
                        exited.wait()
                    }
                }
                // A background child may keep the pipe open; take what arrived shortly after exit.
                _ = collected.finished.wait(timeout: .now() + 0.5)
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(
                    returning: Outcome(
                        status: process.terminationStatus, output: collected.text,
                        timedOut: timedOut))
            }
        }
    }
}
