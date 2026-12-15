import Foundation
import OpenHootConfiguration
import OpenHootConnectorContracts
import OpenHootConnectorExecution
import OpenHootContracts
import OpenHootIntelligence
import OpenHootPorts
import OpenHootSupport
import Synchronization
import XCTest

@testable import OpenHootApplication
@testable import OpenHootDomain
@testable import OpenHootExecution

extension DesktopCLITrust {
    // Shell fixtures can stand in for discovery candidates without a vendor's signing key.
    convenience init(verify: @escaping @Sendable (ExecutorID, URL) -> Bool) {
        self.init { id, url, file in
            verify(id, url) ? VerifiedCLI(file: file, signature: nil) : nil
        }
    }
}

/// Executor setup with fake CLIs in a temporary home. Nothing here runs a real Codex or Claude Code:
/// the login shell PATH is injected and the core's own PATH holds only system directories.
@MainActor
final class ExecutorSetupTests: XCTestCase {
    private final class Sandbox {
        let root: URL
        let openHootHome: URL
        let userHome: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(
                "openhoot-executors-\(UUID().uuidString)")
            openHootHome = root.appendingPathComponent("openhoot")
            userHome = root.appendingPathComponent("user")
            for directory in [openHootHome, userHome] {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)
            }
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func script(_ path: String, _ source: String) throws -> URL {
            let file = userHome.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try source.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file
        }

        var applications: URL { userHome.appendingPathComponent("Applications") }

        func bundledCLI(_ script: String, app: String = "ChatGPT.app", entry: String = "codex-cli/bin/codex") throws
            -> URL
        {
            let contents = "Applications/\(app)/Contents"
            let cli = try self.script("\(contents)/Resources/\(entry)", script)
            let info = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": "com.openai.codex"], format: .xml, options: 0)
            try info.write(to: userHome.appending(path: "\(contents)/Info.plist"))
            return cli
        }

        func desktopClaude(
            _ script: String, slot: String = "claude-code-fixed/a", version: String = "2.1.9",
            identifier: String = "com.anthropic.claude-code"
        ) throws -> URL {
            let contents = "Library/Application Support/Claude/\(slot)/claude.app/Contents"
            let cli = try self.script("\(contents)/MacOS/claude", script)
            let info = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version],
                format: .xml, options: 0)
            try info.write(to: userHome.appending(path: "\(contents)/Info.plist"))
            return cli
        }

        func config(_ extra: [String: String] = [:]) throws -> Configuration {
            var environment = [
                "OPENHOOT_HOME": openHootHome.path, "HOME": userHome.path, "PATH": "/usr/bin:/bin",
                "OPENHOOT_EXECUTOR_TIMEOUT_MS": "8000", "OPENAI_API_KEY": "fixture-provider-key",
            ]
            environment.merge(extra) { $1 }
            return try Configuration(environment: environment)
        }
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A Codex CLI: `--version`, `login status` (signed in once `marker` exists), `login` (prints a URL,
    /// creates `marker`) and an `app-server` that answers in `cwd`. Each extra exchange replies to
    /// the current request and captures the next one before the final success.
    private static func codexSource(
        cwd: String, marker: String?, calls: String, exchanges: [[String]] = []
    ) throws -> String {
        let opened = try jsonText([
            "id": 2,
            "result": [
                "approvalPolicy": "never", "sandbox": ["type": "dangerFullAccess"], "cwd": cwd,
                "thread": ["id": "fixture-thread"],
            ],
        ])
        let final = try jsonText([
            "method": "item/completed",
            "params": ["item": ["type": "agentMessage", "phase": "final_answer", "text": "OK"]],
        ])
        let completed = try jsonText([
            "method": "turn/completed", "params": ["turn": ["status": "completed"]],
        ])
        let replies = exchanges.map { frames in
            """
            printf '%s\\n' \(frames.map(quote).joined(separator: " "))
            IFS= read -r line || exit 65
            printf '%s\\n' "$line" >> \(quote(calls + ".turn"))
            """
        }.joined(separator: "\n")
        let signedIn = marker.map { "test -e \(quote($0))" } ?? "true"
        return """
            printf '%s\\n' "$*" >> \(quote(calls))
            test -z "${OPENAI_API_KEY+x}" || exit 70
            printf '%s\\n' "${https_proxy-}" > \(quote(calls + ".proxy"))
            case "$1" in
              --version) echo "codex-cli 9.9.9"; exit 0 ;;
              login)
                if [ "$2" = status ]; then
                  if \(signedIn); then echo "Logged in using ChatGPT"; exit 0; fi
                  echo "Not logged in"; exit 1
                fi
                echo "Open https://auth.example.test/codex?state=1 to sign in"
                \(marker.map { "touch \(quote($0))" } ?? "true")
                exit 0 ;;
              app-server) ;;
              *) exit 64 ;;
            esac
            IFS= read -r line
            printf '%s\\n' '{"id":1,"result":{}}'
            IFS= read -r line
            IFS= read -r line
            printf '%s\\n' "$line" >> \(quote(calls + ".thread"))
            printf '%s\\n' \(quote(opened))
            IFS= read -r line
            printf '%s\\n' "$line" >> \(quote(calls + ".turn"))
            \(replies)
            printf '%s\\n' '{"id":\(3 + exchanges.count),"result":{}}' \(quote(final)) \(quote(completed))
            IFS= read -r line
            """
    }

    /// A Claude Code CLI that is signed in and answers one stream-json request.
    private static func claudeSource(calls: String, answer: String = "SUMMARY: Claude finished")
        throws -> String
    {
        let result = try jsonText([
            "type": "result", "subtype": "success", "is_error": false, "result": answer,
        ])
        return """
            #!/bin/sh
            printf '%s\\n' "$*" >> \(quote(calls))
            case "$1" in
              --version) echo "2.9.9 (Claude Code)"; exit 0 ;;
              auth) printf '%s\\n' '{"loggedIn":true}'; exit 0 ;;
            esac
            IFS= read -r line
            printf '%s\\n' \(quote(result))
            # Wait for OpenHoot to stop the session without a child process holding stdout open.
            IFS= read -r line
            """
    }

    func testLocatorFollowsLoginShellAndRunsNodeScriptsWithTheirOwnNode() throws {
        let sandbox = try Sandbox()
        let old = "/.nvm/versions/node/v9.0.0/bin"
        let new = "/.nvm/versions/node/v22.11.0/bin"
        for directory in [old, new] {
            try sandbox.script("\(directory)/codex", "#!/usr/bin/env node\nconsole.log(1)\n")
            try sandbox.script("\(directory)/node", "#!/bin/sh\nexit 0\n")
        }
        let shell = try sandbox.script("shell-bin/codex", "#!/bin/sh\nexit 0\n")
        let locator = ExecutorLocator(
            userHome: sandbox.userHome, basePath: "/usr/bin:/bin", systemDirectories: [],
            readLoginShell: { nil })
        let home = sandbox.userHome.path
        let candidates = locator.candidates(
            for: .codex, shellPath: shell.deletingLastPathComponent().path)
        XCTAssertEqual(candidates, [shell.path, home + new + "/codex", home + old + "/codex"])
        XCTAssertNil(try locator.node(for: shell.path, id: .codex, shellPath: nil))
        let node = try locator.node(for: home + old + "/codex", id: .codex, shellPath: nil)
        XCTAssertEqual(node, home + old + "/node")
        let launch = locator.launch(path: home + old + "/codex", node: node, shellPath: "/opt/x")
        XCTAssertTrue(launch.searchPath.hasPrefix(home + old + ":/opt/x:/usr/bin:/bin"))

        XCTAssertEqual(ExecutorLocator.nodeInterpreter(of: home + old + "/codex"), "node")
        let pinned = try sandbox.script("pinned", "#!/opt/none/node --flag\n")
        XCTAssertEqual(ExecutorLocator.nodeInterpreter(of: pinned.path), "/opt/none/node")
        XCTAssertThrowsError(try locator.node(for: pinned.path, id: .codex, shellPath: nil)) {
            XCTAssertEqual(($0 as? ExecutorProblem)?.kind, .runtimeMissing)
        }
        let orphan = try sandbox.script("lonely/codex", "#!/usr/bin/env node\n")
        let bare = ExecutorLocator(
            userHome: sandbox.root.appendingPathComponent("empty"), basePath: "/usr/bin:/bin",
            systemDirectories: [], readLoginShell: { nil })
        if ExecutorLocator.which("node", in: "/usr/bin:/bin") == nil {
            XCTAssertThrowsError(try bare.node(for: orphan.path, id: .codex, shellPath: nil))
        }
    }

    func testCodexLooksInsideDesktopBundlesAndDeduplicatesTheBinaryOnPATH() async throws {
        let sandbox = try Sandbox()
        let wrapper = try sandbox.bundledCLI("#!/bin/sh\nexit 0\n")
        let binary = try sandbox.script(
            "Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "#!/bin/sh\nexit 0\n")
        let legacy = try sandbox.bundledCLI("#!/bin/sh\nexit 0\n", app: "Codex.app", entry: "codex")
        let standalone = try sandbox.script("bin/codex", "#!/bin/sh\nexit 0\n")
        let locator = ExecutorLocator(
            userHome: sandbox.userHome, basePath: standalone.deletingLastPathComponent().path,
            systemDirectories: [], applicationDirectories: [sandbox.applications],
            trust: DesktopCLITrust { _, _ in true }, readLoginShell: { nil })
        let candidates = locator.candidates(for: .codex, shellPath: binary.deletingLastPathComponent().path)
        XCTAssertEqual(candidates, [binary.path, wrapper.path, legacy.path, standalone.path])
        XCTAssertEqual(locator.candidates(for: .claude, shellPath: nil), [])
        let runner = AgentRunner(
            config: try sandbox.config(["PATH": standalone.deletingLastPathComponent().path]),
            policy: try ProductPolicy.load().execution, locator: locator)
        let launch = try await runner.launch(.codex, settings: .success(ExecutorSettings()))
        XCTAssertEqual(launch.executable, binary.path)
        // A task can start before the first setup check after a desktop app update.
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: standalone.path, node: sandbox.root.appending(path: "old-node").path)
        let existing = try await runner.launch(.codex, settings: .success(settings))
        XCTAssertEqual(existing.executable, binary.path)
        XCTAssertNil(existing.node)
    }

    private func setupExecutors(_ sandbox: Sandbox, trust: DesktopCLITrust = DesktopCLITrust { _, _ in true }) throws
        -> (ExecutorSetup, AgentRunner)
    {
        let config = try sandbox.config()
        let launcher = coreHelperURL()
        let locator = ExecutorLocator(
            userHome: sandbox.userHome, basePath: config.environment["PATH"] ?? "",
            systemDirectories: [], applicationDirectories: [sandbox.applications],
            trust: trust,
            readLoginShell: { nil })
        let runner = AgentRunner(
            config: config, policy: try ProductPolicy.load().execution, locator: locator,
            makeProcess: { AgentProcess(wrapper: launcher) }, systemProxy: { .none })
        let setup = ExecutorSetup(
            config: config, runner: runner, makeProcess: { AgentProcess(wrapper: launcher) })
        return (setup, runner)
    }

    private func checkedExecutor(
        _ setup: ExecutorSetup, _ id: ExecutorID = .codex, perform: () -> Void
    ) async throws
        -> ExecutorStatus
    {
        var result: ExecutorStatus?
        setup.onChange = { report in
            guard let status = report.executors.first(where: { $0.id == id }) else { return }
            if status.state != .checking { result = status }
        }
        defer { setup.onChange = { _ in } }
        perform()
        for _ in 0..<600 where result == nil { try await Task.sleep(for: .milliseconds(5)) }
        return try XCTUnwrap(result)
    }

    private static let signedOut = """
        #!/bin/sh
        case "$1" in
          --version) echo "codex-cli 1.0"; exit 0 ;;
          login) echo "Not logged in"; exit 1 ;;
          *) exit 64 ;;
        esac
        """

    private static let claudeSignedOut = """
        #!/bin/sh
        case "$1" in
          --version) echo "2.1.9 (Claude Code)"; exit 0 ;;
          auth) echo '{"loggedIn":false}'; exit 1 ;;
          *) exit 64 ;;
        esac
        """

    func testDesktopClaudeUsesFixedSlotsThenNumericVersionsAndVerifiesAliases() throws {
        let sandbox = try Sandbox()
        let fixed = try sandbox.desktopClaude(Self.claudeSignedOut)
        let older = try sandbox.desktopClaude(Self.claudeSignedOut, slot: "claude-code/2.1.9/build")
        let newer = try sandbox.desktopClaude(
            Self.claudeSignedOut, slot: "claude-code/2.1.10/build", version: "2.1.10")
        _ = try sandbox.desktopClaude(Self.claudeSignedOut, slot: "claude-code-fixed/b", identifier: "other")
        let desktop = ClaudeDesktopCLI(userHome: sandbox.userHome)
        XCTAssertEqual(desktop.paths(), [fixed.path, newer.path, older.path])
        let alias = sandbox.userHome.appending(path: "claude")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixed)
        let locator = ExecutorLocator(
            userHome: sandbox.userHome, basePath: sandbox.userHome.path, systemDirectories: [],
            readLoginShell: { nil })
        // A matching plist alone cannot qualify an unsigned CLI, even through a saved path or PATH link.
        XCTAssertNil(locator.verifiedIdentity(fixed.path, for: .claude))
        let standalone = try sandbox.script(".local/bin/claude", Self.claudeSignedOut)
        XCTAssertNil(locator.verifiedIdentity(alias.path, for: .claude))
        XCTAssertNotNil(locator.verifiedIdentity(standalone.path, for: .claude))
    }

    func testMixedCaseClaudeDirectoryStillRequiresTrustAndRejectsEscapingLinks() throws {
        let sandbox = try Sandbox()
        // Create this spelling directly so the test works on case-sensitive volumes too.
        let managed = try sandbox.script(
            "Library/Application Support/cLaUdE/claude-code-fixed/a/claude.app/Contents/MacOS/claude",
            Self.claudeSignedOut)
        let standalone = try sandbox.script(".local/bin/claude", Self.claudeSignedOut)
        let files = FileManager.default
        let support = sandbox.userHome.appending(path: "Library/Application Support")
        let standard = support.appending(path: "Claude")
        if !files.fileExists(atPath: standard.path) {
            // On a case-sensitive volume the spellings can refer to different directories.
            try files.createDirectory(at: standard, withIntermediateDirectories: false)
            let separate = ExecutorLocator(
                userHome: sandbox.userHome, basePath: "", systemDirectories: [],
                trust: DesktopCLITrust { _, _ in false }, readLoginShell: { nil })
            XCTAssertNotNil(separate.verifiedIdentity(managed.path, for: .claude))
            // Give both spellings the same directory identity for the checks below.
            try files.removeItem(at: standard)
            try files.createSymbolicLink(at: standard, withDestinationURL: support.appending(path: "cLaUdE"))
        }
        let verified = Mutex<[String]>([])
        let locator = ExecutorLocator(
            userHome: sandbox.userHome, basePath: "", systemDirectories: [],
            trust: DesktopCLITrust { _, file in
                verified.withLock { $0.append(file.path) }
                return false
            }, readLoginShell: { nil })
        XCTAssertNil(locator.verifiedIdentity(managed.path, for: .claude))
        XCTAssertEqual(verified.withLock { $0 }, [managed.resolvingSymlinksInPath().path])

        try files.removeItem(at: managed)
        try files.createSymbolicLink(at: managed, withDestinationURL: standalone)
        XCTAssertNil(locator.verifiedIdentity(managed.path, for: .claude))
        XCTAssertEqual(
            locator.candidates(for: .claude, shellPath: nil, savedPath: managed.path), [standalone.path])
        XCTAssertNotNil(locator.verifiedIdentity(standalone.path, for: .claude))
        XCTAssertEqual(verified.withLock { $0.count }, 1)
    }

    func testClaudeSignatureIsRecheckedAfterDesktopReplacesTheBinary() throws {
        let sandbox = try Sandbox()
        let fixed = try sandbox.desktopClaude(Self.claudeSignedOut)
        let original = Self.claudeSignedOut
        let trust = DesktopCLITrust { _, file in
            (try? String(contentsOf: file, encoding: .utf8)) == original
        }
        let locator = ExecutorLocator(userHome: sandbox.userHome, basePath: "", trust: trust, readLoginShell: { nil })
        XCTAssertNotNil(locator.verifiedIdentity(fixed.path, for: .claude))
        _ = try sandbox.desktopClaude("#!/bin/sh\nexit 64\n")
        XCTAssertNil(locator.verifiedIdentity(fixed.path, for: .claude))
    }

    func testClaudeCheckAndLaunchPreferDesktopEvenWithAnExistingStandalone() async throws {
        let sandbox = try Sandbox()
        let fixed = try sandbox.desktopClaude(Self.claudeSignedOut)
        let calls = sandbox.root.appending(path: "standalone-calls")
        let standalone = try sandbox.script(".local/bin/claude", Self.claudeSource(calls: calls.path))
        var settings = ExecutorSettings()
        settings[.claude] = .init(path: standalone.path, version: "old", verifiedAt: 42)
        settings[.codex] = .init(path: sandbox.userHome.appending(path: "custom/codex").path)
        settings.preferred = .codex
        settings.setTaskModel("selected-model", tuning: .init(effort: "high", fast: false), for: .claude)
        let store = ExecutorStore(home: sandbox.openHootHome)
        try store.save(settings)
        let (setup, runner) = try setupExecutors(sandbox)
        let initial = try XCTUnwrap(setup.report.executors.first { $0.id == .claude })
        XCTAssertEqual(initial.path, standalone.path)
        XCTAssertEqual(initial.version, "old")
        XCTAssertEqual(initial.verifiedAt, 42)
        let launch = try await runner.launch(.claude, settings: .success(settings))
        XCTAssertEqual(launch.executable, fixed.path)
        let status = try await checkedExecutor(setup, .claude) { setup.check(.claude) }
        XCTAssertEqual(status.state, .signedOut, status.problem?.text ?? "")
        XCTAssertEqual(status.path, fixed.path)
        XCTAssertNil(status.verifiedAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: calls.path))
        let updated = try store.load()
        XCTAssertEqual(updated[.claude]?.path, fixed.path)
        XCTAssertEqual(updated[.codex], settings[.codex])
        XCTAssertEqual(updated.preferred, .codex)
        XCTAssertEqual(updated.taskModels, settings.taskModels)
        XCTAssertEqual(updated.taskTuning, settings.taskTuning)
        await setup.shutdown()
    }

    func testClaudeSkipsBrokenFixedCopyAndLaunchesVersionedCopy() async throws {
        let sandbox = try Sandbox()
        let broken = "#!/bin/sh\nexit 64\n"
        _ = try sandbox.desktopClaude(broken)
        let slot = "claude-code/2.1.9/build"
        let versioned = try sandbox.desktopClaude(Self.claudeSignedOut, slot: slot)
        let store = ExecutorStore(home: sandbox.openHootHome)
        let (setup, runner) = try setupExecutors(sandbox)
        let first = try await checkedExecutor(setup, .claude) { setup.check(.claude) }
        XCTAssertEqual(first.path, versioned.path)
        let launch = try await runner.launch(.claude, settings: .success(store.load()))
        XCTAssertEqual(launch.executable, versioned.path)
        await setup.shutdown()
    }

    func testFailedSavedClaudeOnlyReportsItsErrorAfterTryingOtherCopies() async throws {
        let sandbox = try Sandbox()
        let broken = try sandbox.desktopClaude("#!/bin/sh\nexit 64\n")
        let store = ExecutorStore(home: sandbox.openHootHome)
        var settings = ExecutorSettings()
        settings[.claude] = .init(path: broken.path)
        try store.save(settings)
        let (setup, runner) = try setupExecutors(sandbox)
        let missing = try await checkedExecutor(setup, .claude) { setup.check(.claude) }
        XCTAssertEqual(missing.state, .missing)
        XCTAssertEqual(missing.problem?.problem?.code, "executor.cannot_run")
        XCTAssertEqual(missing.problem?.problem?.params["path"], broken.path)
        XCTAssertEqual(missing.problem?.problem?.params["error.code"], "executor.version_failed")
        do {
            _ = try await runner.launch(.claude, settings: .success(store.load()))
            XCTFail("A failed copy cannot be used again without a successful recheck or repair")
        } catch let error as ExecutorProblem {
            XCTAssertEqual(error.kind, .notFound)
        }

        let standalone = try sandbox.script(".local/bin/claude", Self.claudeSignedOut)
        let fallback = try await checkedExecutor(setup, .claude) { setup.check(.claude) }
        XCTAssertEqual(fallback.path, standalone.path)
        XCTAssertEqual(fallback.state, .signedOut)
        XCTAssertNil(fallback.problem)
        await setup.shutdown()
    }

    func testClaudeUsesStandaloneUntilDesktopIsRepairedAndCheckedAgain() async throws {
        let sandbox = try Sandbox()
        let fixed = try sandbox.desktopClaude("#!/bin/sh\nexit 64\n")
        let standalone = try sandbox.script(".local/bin/claude", Self.claudeSignedOut)
        let store = ExecutorStore(home: sandbox.openHootHome)
        let (setup, runner) = try setupExecutors(sandbox)
        let checked = try await checkedExecutor(setup, .claude) { setup.check(.claude) }
        XCTAssertEqual(checked.path, standalone.path)
        let fallback = try await runner.launch(.claude, settings: .success(store.load()))
        XCTAssertEqual(fallback.executable, standalone.path)
        _ = try sandbox.desktopClaude(Self.claudeSignedOut)
        let repaired = try await checkedExecutor(setup, .claude) { setup.check(.claude) }
        XCTAssertEqual(repaired.path, fixed.path)
        let launch = try await runner.launch(.claude, settings: .success(store.load()))
        XCTAssertEqual(launch.executable, fixed.path)
        await setup.shutdown()
    }

    func testDesktopSignaturesAreCheckedLazilyOffTheMainThread() async throws {
        let sandbox = try Sandbox()
        let fixed = try sandbox.desktopClaude(Self.claudeSignedOut)
        _ = try sandbox.desktopClaude(Self.claudeSignedOut, slot: "claude-code/2.1.9/build")
        var saved = ExecutorSettings()
        saved[.claude] = .init(path: fixed.path)
        try ExecutorStore(home: sandbox.openHootHome).save(saved)
        let calls = Mutex<[String]>([])
        let (setup, _) = try setupExecutors(
            sandbox,
            trust: DesktopCLITrust { _, url in
                calls.withLock { $0.append(url.lastPathComponent) }
                return !Thread.isMainThread
            })
        XCTAssertTrue(calls.withLock { $0.isEmpty })
        let checked = try await checkedExecutor(setup, .claude) { setup.check(.claude) }
        XCTAssertEqual(checked.path, fixed.path)
        XCTAssertEqual(calls.withLock { $0 }, ["claude"])
        await setup.shutdown()
    }

    func testLaunchRejectsAnExecutableWithTheWrongPublisher() async throws {
        let sandbox = try Sandbox()
        let marker = sandbox.root.appending(path: "unexpected-output")
        let path = "/usr/bin/touch"
        var launch = ExecutorLaunch(executable: path, node: nil, searchPath: "/usr/bin:/bin")
        // Even a current file identity cannot replace the publisher constraint at launch.
        let identity = try XCTUnwrap(CLIFileIdentity(path))
        let process = AgentProcess(wrapper: coreHelperURL())
        do {
            let signature = try await Task.detached {
                try VerifiedCLI.Signature(publisher: .codex, url: URL(fileURLWithPath: path))
            }.value
            XCTFail("The publisher check must reject the file even before macOS evaluates the launch requirement")
            launch.verification = VerifiedCLI(file: identity, signature: signature)
            XCTAssertTrue(launch.isCurrent)
            let result = try await process.runToEnd(
                [path, marker.path], launch: launch, cwd: sandbox.root,
                environment: ["PATH": launch.searchPath], seconds: 3)
            XCTAssertNotEqual(result.status, 0)
            XCTAssertFalse(result.timedOut)
        } catch {
            XCTAssertFalse(process.started)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testTerminalResumeEnforcesThePublisherWhenTheScriptFinallyRuns() async throws {
        let sandbox = try Sandbox()
        let path = "/usr/bin/true"
        let helper = coreHelperURL()
        for publisher in [DesktopCLIPublisher.codex, .claude] {
            let option = publisher == .codex ? "resume" : "--resume"
            let command = DesktopCLIResume.command(
                helper: helper.path, publisher: publisher, executable: path, arguments: [option, "thread"])
            XCTAssertEqual(command, [helper.path, "--resume-desktop-cli", publisher.rawValue, path, option, "thread"])
            let result = try await AgentProcess(wrapper: helper).runToEnd(
                command, cwd: sandbox.root, environment: ["PATH": "/usr/bin:/bin"], seconds: 3)
            XCTAssertFalse(result.timedOut)
            XCTAssertNotEqual(result.status, 0)
            XCTAssertNotEqual(result.status, 64, "The helper must parse this as a valid resume command")
        }
    }

    func testVersionProbeCannotPassItsVerificationToAReplacementCLI() async throws {
        let sandbox = try Sandbox()
        let marker = sandbox.root.appending(path: "login")
        let replacement = try sandbox.script(
            "replacement",
            """
            #!/bin/sh
            case "$1" in
              --version) echo "codex-cli 2.0" ;;
              login) touch \(Self.quote(marker.path)); echo "Not logged in"; exit 1 ;;
              *) exit 64 ;;
            esac
            """)
        _ = try sandbox.bundledCLI(
            """
            #!/bin/sh
            [ "$1" = --version ] || exit 64
            /bin/mv \(Self.quote(replacement.path)) "$0" || exit 64
            echo "codex-cli 1.0"
            """)
        let (setup, _) = try setupExecutors(sandbox)
        let first = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(first.state, .missing)
        XCTAssertEqual(first.problem?.problem?.code, "executor.found_unusable")
        XCTAssertNil(first.version)
        XCTAssertNil(try ExecutorStore(home: sandbox.openHootHome).load()[.codex])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        let second = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(second.state, .signedOut)
        XCTAssertEqual(second.version, "codex-cli 2.0")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        await setup.shutdown()
    }

    func testColdLaunchChecksOnlyTheSelectedDesktopSignatureOffTheMainThread() async throws {
        let sandbox = try Sandbox()
        let fixed = try sandbox.desktopClaude(Self.claudeSignedOut)
        _ = try sandbox.desktopClaude(Self.claudeSignedOut, slot: "claude-code/2.1.9/build")
        let checks = Mutex<[Bool]>([])
        let (setup, runner) = try setupExecutors(
            sandbox,
            trust: DesktopCLITrust { _, _ in
                checks.withLock { $0.append(Thread.isMainThread) }
                return true
            })
        XCTAssertTrue(checks.withLock { $0.isEmpty })
        let launch = try await runner.launch(.claude, settings: .success(ExecutorSettings()))
        XCTAssertEqual(launch.executable, fixed.path)
        XCTAssertEqual(checks.withLock { $0 }, [false])
        await setup.shutdown()
    }

    func testRejectedDesktopSymlinkCannotHideItsSavedStandaloneTarget() async throws {
        let sandbox = try Sandbox()
        let desktop = try sandbox.bundledCLI(Self.signedOut)
        let standalone = try sandbox.script(".local/bin/codex", Self.signedOut)
        try FileManager.default.removeItem(at: desktop)
        try FileManager.default.createSymbolicLink(at: desktop, withDestinationURL: standalone)
        let alias = sandbox.userHome.appending(path: "codex")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: standalone)
        var settings = ExecutorSettings()
        settings.shellPath = sandbox.userHome.path
        settings[.codex] = .init(path: standalone.path)
        try ExecutorStore(home: sandbox.openHootHome).save(settings)
        let (setup, runner) = try setupExecutors(sandbox, trust: DesktopCLITrust())
        XCTAssertNil(runner.locator.verifiedIdentity(desktop.path, for: .codex))
        let launch = try await runner.launch(.codex, settings: .success(settings))
        XCTAssertEqual(launch.executable, standalone.path)
        let checked = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(checked.path, standalone.path)
        XCTAssertEqual(checked.state, .signedOut)
        XCTAssertEqual(checked.candidates.filter { $0 == standalone.path || $0 == alias.path }, [standalone.path])
        await setup.shutdown()
    }

    func testRestartRetriesUnchangedCLIScriptAfterInstallingMissingNode() async throws {
        let sandbox = try Sandbox()
        let node = sandbox.userHome.appending(path: "tools/node")
        let script = try sandbox.bundledCLI("#!\(node.path)\n")
        let fallback = try sandbox.script(".local/bin/codex", Self.signedOut)
        let (setup, _) = try setupExecutors(sandbox)
        let checked = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(checked.path, fallback.path)
        await setup.shutdown()

        // Only the runtime changed. A failure of the script itself would still be remembered.
        try sandbox.script("tools/node", "#!/bin/sh\nexit 0\n")
        try FileManager.default.removeItem(at: fallback)
        let (reopened, restarted) = try setupExecutors(sandbox)
        let saved = try ExecutorStore(home: sandbox.openHootHome).load()
        let launch = try await restarted.launch(.codex, settings: .success(saved))
        XCTAssertEqual(launch.executable, script.path)
        XCTAssertEqual(launch.node, node.path)
        await reopened.shutdown()
    }

    func testUnsignedDesktopCodexCannotDisplaceSavedCopyOrReturnThroughAliases() async throws {
        let sandbox = try Sandbox()
        let unsigned = try sandbox.bundledCLI(Self.signedOut)
        let alias = sandbox.userHome.appending(path: "codex")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: unsigned)
        let standalone = try sandbox.script(".local/bin/codex", Self.signedOut)
        var settings = ExecutorSettings()
        settings.shellPath = sandbox.userHome.path
        settings[.codex] = .init(path: alias.path)
        try ExecutorStore(home: sandbox.openHootHome).save(settings)
        let (setup, runner) = try setupExecutors(sandbox, trust: DesktopCLITrust())
        XCTAssertNil(runner.locator.verifiedIdentity(alias.path, for: .codex))
        let launch = try await runner.launch(.codex, settings: .success(settings))
        XCTAssertEqual(launch.executable, standalone.path)
        let checked = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(checked.path, standalone.path)
        await setup.shutdown()
    }

    func testCheckPrefersBundledCodexOverSavedStandalone() async throws {
        let sandbox = try Sandbox()
        let bundled = try sandbox.bundledCLI(Self.signedOut)
        let standalone = try sandbox.script(".local/bin/codex", Self.signedOut)
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: standalone.path)
        let store = ExecutorStore(home: sandbox.openHootHome)
        try store.save(settings)
        let (setup, _) = try setupExecutors(sandbox)
        let status = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(status.state, .signedOut, status.problem?.text ?? "")
        XCTAssertEqual(status.path, bundled.path)
        XCTAssertEqual(try store.load()[.codex]?.path, bundled.path)
        await setup.shutdown()
    }

    func testCheckUsesBundledBinaryWhenWrapperIsBroken() async throws {
        let sandbox = try Sandbox()
        _ = try sandbox.bundledCLI("#!/bin/sh\nexit 64\n")
        let binary = try sandbox.script(
            "Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            Self.signedOut)
        let (setup, runner) = try setupExecutors(sandbox)
        let status = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(status.state, .signedOut)
        XCTAssertEqual(status.path, binary.path)
        let saved = try ExecutorStore(home: sandbox.openHootHome).load()
        let launch = try await runner.launch(.codex, settings: .success(saved))
        XCTAssertEqual(launch.executable, binary.path)
        await setup.shutdown()
    }

    func testCheckAndSubsequentLaunchSkipBrokenBundledCodex() async throws {
        let sandbox = try Sandbox()
        _ = try sandbox.bundledCLI("#!/bin/sh\nexit 64\n")
        let standalone = try sandbox.script(".local/bin/codex", Self.signedOut)
        let (setup, runner) = try setupExecutors(sandbox)
        let checked = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(checked.state, .signedOut)
        XCTAssertEqual(checked.path, standalone.path)
        let saved = try ExecutorStore(home: sandbox.openHootHome).load()
        let launch = try await runner.launch(.codex, settings: .success(saved))
        XCTAssertEqual(launch.executable, standalone.path)
        await setup.shutdown()
        let (reopened, restarted) = try setupExecutors(sandbox)
        let restored = try await restarted.launch(.codex, settings: .success(saved))
        XCTAssertEqual(restored.executable, standalone.path)
        let repaired = try sandbox.bundledCLI(Self.signedOut)
        let afterRepair = try await restarted.launch(.codex, settings: .success(saved))
        XCTAssertEqual(afterRepair.executable, repaired.path)
        await reopened.shutdown()
    }

    func testExistingCodexAutomaticallyUsesBundleAndKeepsAgentAndModelSettings() async throws {
        let sandbox = try Sandbox()
        let bundled = try sandbox.bundledCLI(Self.signedOut)
        let standalone = try sandbox.script("custom/codex", Self.signedOut)
        let store = ExecutorStore(home: sandbox.openHootHome)
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: standalone.path, version: "old", verifiedAt: 42)
        settings[.claude] = .init(path: sandbox.userHome.appending(path: "custom/claude").path)
        settings.preferred = .claude
        settings.setTaskModel("selected-model", tuning: .init(effort: "high", fast: false), for: .codex)
        try store.save(settings)
        let (setup, _) = try setupExecutors(sandbox)
        let initial = try XCTUnwrap(setup.report.executors.first { $0.id == .codex })
        XCTAssertEqual(initial.state, .unchecked)
        XCTAssertEqual(initial.path, standalone.path)
        XCTAssertEqual(initial.version, "old")
        XCTAssertEqual(initial.verifiedAt, 42)
        let checked = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(checked.path, bundled.path)
        let updated = try store.load()
        XCTAssertEqual(updated[.codex]?.path, bundled.path)
        XCTAssertEqual(updated[.claude], settings[.claude])
        XCTAssertEqual(updated.preferred, .claude)
        XCTAssertEqual(updated.taskModels, settings.taskModels)
        XCTAssertEqual(updated.taskTuning, settings.taskTuning)
        await setup.shutdown()
    }

    func testMissingSavedCodexUsesStandaloneOnPathWhenBundleIsAbsent() async throws {
        let sandbox = try Sandbox()
        let standalone = try sandbox.script(".local/bin/codex", Self.signedOut)
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: sandbox.userHome.appending(path: "removed/codex").path)
        try ExecutorStore(home: sandbox.openHootHome).save(settings)
        let runner = AgentRunner(
            config: try sandbox.config(["PATH": standalone.deletingLastPathComponent().path]),
            policy: try ProductPolicy.load().execution)
        let launch = try await runner.launch(.codex, settings: .success(settings))
        XCTAssertEqual(launch.executable, standalone.path)
        let (setup, _) = try setupExecutors(sandbox)
        let checked = try await checkedExecutor(setup) { setup.check(.codex) }
        XCTAssertEqual(checked.state, .signedOut)
        XCTAssertEqual(checked.path, standalone.path)
        await setup.shutdown()
    }

    func testBothExecutorsReportMissingWhenNoLocalCommandWorks() async throws {
        let sandbox = try Sandbox()
        let (setup, runner) = try setupExecutors(sandbox)
        for id in ExecutorID.allCases {
            let status = try await checkedExecutor(setup, id) { setup.check(id) }
            XCTAssertEqual(status.state, .missing)
            XCTAssertNil(status.path)
            XCTAssertFalse(status.saved)
            do {
                _ = try await runner.launch(id, settings: .success(ExecutorSettings()))
                XCTFail("Unexpected command for \(id)")
            } catch let error as ExecutorProblem {
                XCTAssertEqual(error.kind, .notFound)
                XCTAssertEqual(error.executor, id)
            }
        }
        await setup.shutdown()
    }

    func testOnlyConfirmedSignOutCanStartALogin() {
        for (id, signedOut, signedIn) in [
            (ExecutorID.codex, "Not logged in", "Logged in using ChatGPT"),
            (.claude, #"{"loggedIn":false}"#, #"{"loggedIn":true}"#),
        ] {
            XCTAssertNil(id.loginProblem(.init(status: 0, output: signedIn, timedOut: false)))
            XCTAssertEqual(
                id.loginProblem(.init(status: 1, output: signedIn, timedOut: false))?.explanation.code,
                "executor.login_check_failed")
            XCTAssertEqual(id.loginProblem(.init(status: 1, output: signedOut, timedOut: false))?.kind, .signedOut)
            XCTAssertEqual(
                id.loginProblem(.init(status: 1, output: signedOut, timedOut: true))?.explanation.code,
                "executor.login_check_timed_out")
            XCTAssertEqual(
                id.loginProblem(.init(status: 0, output: "unknown", timedOut: false))?.explanation.code,
                "executor.login_check_failed")
        }
    }

    func testUnrecognizedLoginStatusFailsSetupAndCanBeRetried() async throws {
        let sandbox = try Sandbox()
        let cli = try sandbox.script(
            "bin/codex",
            """
            #!/bin/sh
            case "$*" in
              --version) echo "codex-cli 9.9.9" ;;
              'login status') echo "unexpected output"; exit 2 ;;
              *) exit 64 ;;
            esac
            """)
        let (setup, runner) = try setupExecutors(sandbox)
        func codex() -> ExecutorStatus? { setup.report.executors.first { $0.id == .codex } }
        setup.select(.codex, path: cli.path)
        try await until { codex()?.state == .failed || codex()?.state == .signedOut }
        XCTAssertEqual(codex()?.state, .failed)
        XCTAssertEqual(codex()?.problem?.problem?.code, "executor.login_check_failed")
        try sandbox.script("bin/codex", "#!/bin/sh\necho 'Logged in using ChatGPT'\n")
        setup.check(.codex)
        try await until { codex()?.state == .ready }
        XCTAssertNil(codex()?.problem)
        await setup.shutdown()
        await runner.shutdown()
    }

    func testFailedClaudeStatusCannotMarkReadyOrRunATaskDespitePositiveOutput() async throws {
        let sandbox = try Sandbox()
        let started = sandbox.root.appending(path: "started")
        let cli = try sandbox.script(
            "bin/claude",
            """
            #!/bin/sh
            case "$*" in
              --version) echo '2.9.9 (Claude Code)' ;;
              'auth status') echo '{"loggedIn":true}'; exit 1 ;;
              *) touch \(Self.quote(started.path)); exit 64 ;;
            esac
            """)
        let (setup, runner) = try setupExecutors(sandbox)
        func claude() -> ExecutorStatus? { setup.report.executors.first { $0.id == .claude } }
        setup.prefer(.claude)
        setup.select(.claude, path: cli.path)
        try await until { claude()?.state == .failed || claude()?.state == .ready || claude()?.state == .signedOut }
        XCTAssertEqual(claude()?.state, .failed)
        XCTAssertEqual(claude()?.problem?.problem?.code, "executor.login_check_failed")
        let task = TaskRecord(
            id: "probe", seq: 1, key: "probe", origin: "user", kind: "note", title: "Fixture",
            dispatchText: "Fixture", instruction: "Make a note.", quote: "Make a note.", repo: nil)
        let result = await runner.run(task, transcript: "") { _ in }
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.problem?.code, "executor.login_check_failed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path))
        await setup.shutdown()
        await runner.shutdown()
    }

    func testDiscardInterruptsOnlyTheActiveCodexTurnOnASharedConnection() async throws {
        try await checkCodexCancellation(.active)
    }

    func testDiscardBeforeCodexAcknowledgesStartStillInterruptsTheTurn() async throws {
        try await checkCodexCancellation(.beforeReply)
    }

    func testLateStartStillGetsInterruptedAsTheSharedConnectionRetires() async throws {
        try await checkCodexCancellation(.lateReply)
    }

    func testTimedOutTurnIsInterruptedWhileAnotherRequestFinishes() async throws {
        try await checkCodexCancellation(.timedOut)
    }

    func testTimedOutTurnStillGetsInterruptedWhenItsStartReplyArrivesLate() async throws {
        try await checkCodexCancellation(.timedOutBeforeReply)
    }

    func testRejectedInterruptRetiresCodexAfterOtherRequestsFinish() async throws {
        try await checkCodexCancellation(.rejected)
    }

    func testUnansweredInterruptRetiresTheIdleCodexProcess() async throws {
        try await checkCodexCancellation(.unanswered)
    }

    private enum CancellationScenario {
        case active, beforeReply, lateReply, timedOut, timedOutBeforeReply, rejected, unanswered
    }

    private func checkCodexCancellation(_ scenario: CancellationScenario) async throws {
        let sandbox = try Sandbox()
        let first = sandbox.root.appending(path: "first")
        let second = sandbox.root.appending(path: "second")
        let interrupt = sandbox.root.appending(path: "interrupt")
        // The second request shares the first process. It can only finish after that process
        // receives an interrupt. In the delayed case it also releases the first turn's ID.
        let acknowledged = #"{"id":3,"result":{"turn":{"id":"discarded"}}}"#
        let started = #"{"method":"turn/started","params":{"threadId":"first","turn":{"id":"discarded"}}}"#
        let cancelEarly = scenario == .beforeReply || scenario == .lateReply
        let waitForDeadline = scenario == .lateReply || scenario == .timedOutBeforeReply
        let withholdID = cancelEarly || waitForDeadline
        let lateID = scenario == .timedOutBeforeReply ? acknowledged : started
        let interruptReply: String
        switch scenario {
        case .rejected:
            interruptReply = #"echo '{"id":6,"error":{"code":-32603,"message":"rejected"}}'"#
        case .unanswered:
            interruptReply = ""
        default:
            interruptReply = """
                echo '{"id":6,"result":{}}'
                echo '{"method":"turn/completed","params":{"threadId":"first","turn":{"status":"interrupted"}}}'
                """
        }
        let cli = try sandbox.script(
            "bin/codex",
            """
            #!/bin/sh
            set -e
            IFS= read -r line
            echo '{"id":1,"result":{}}'
            IFS= read -r line
            IFS= read -r line
            echo '{"id":2,"result":{"thread":{"id":"first"}}}'
            IFS= read -r line
            \(withholdID ? "" : "echo " + Self.quote(acknowledged))
            touch \(Self.quote(first.path))
            IFS= read -r line
            echo '{"id":4,"result":{"thread":{"id":"second"}}}'
            IFS= read -r line
            echo '{"id":5,"result":{"turn":{"id":"kept"}}}'
            touch \(Self.quote(second.path))
            \(waitForDeadline ? #"IFS= read -r line && [ "$line" = release ] || exit 65"# : "")
            \(withholdID ? "echo " + Self.quote(lateID) : "")
            IFS= read -r line
            printf '%s\\n' "$line" > \(Self.quote(interrupt.path))
            echo \(Self.quote(cancelEarly ? acknowledged : started))
            \(interruptReply)
            echo '{"method":"item/completed","params":{"threadId":"second","item":{"type":"agentMessage","text":"ok"}}}'
            echo '{"method":"turn/completed","params":{"threadId":"second","turn":{"status":"completed"}}}'
            IFS= read -r line
            """)
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: cli.path)
        try ExecutorStore(home: sandbox.openHootHome).save(settings)
        let config = try sandbox.config(["OPENHOOT_DETECTOR_TIMEOUT_MS": "5000"])
        let runner = AgentRunner(config: config, policy: try ProductPolicy.load().execution)
        // Capture each deadline before its request reaches the CLI. The real delay is only
        // a backstop if the fixture fails to respond.
        var latestDeadline: (@MainActor () -> Void)?
        let schedule: AgentDeadlineScheduler = { delay, expire in
            latestDeadline = expire
            return Task {
                try await Task.sleep(for: delay)
                expire()
            }
        }
        var processes: [AgentProcess] = []
        let models = AgentIntentModels(config: config, runner: runner, scheduleDeadline: schedule) {
            let process = AgentProcess(wrapper: coreHelperURL())
            processes.append(process)
            return process
        }
        let intent = try XCTUnwrap(models.selection())
        let discarded = Task { try await intent.respond(["discard"]) }
        func cancelFirst() async throws {
            discarded.cancel()
            do {
                _ = try await discarded.value
                XCTFail("Discarded capture returned a result")
            } catch is CancellationError {}
        }
        do {
            try await until { FileManager.default.fileExists(atPath: first.path) }
            if cancelEarly { try await cancelFirst() }
            let firstDeadline = try XCTUnwrap(latestDeadline)
            let process = try XCTUnwrap(processes.first)
            let kept = Task { try await intent.respond(["keep"]) }
            try await until { FileManager.default.fileExists(atPath: second.path) }
            switch scenario {
            case .timedOut, .timedOutBeforeReply:
                firstDeadline()
                do {
                    _ = try await discarded.value
                    XCTFail("Expected the first turn to time out")
                } catch let problem as ExecutorProblem {
                    XCTAssertEqual(problem.kind, .timedOut)
                }
            case .lateReply:
                firstDeadline()
            case .beforeReply:
                break
            case .active, .rejected, .unanswered:
                try await cancelFirst()
            }
            if waitForDeadline { try await process.send(line: "release") }
            let response = try await kept.value
            XCTAssertEqual(response.text, "ok")
            let request = try jsonObject(Data(contentsOf: interrupt))
            XCTAssertEqual(request["method"] as? String, "turn/interrupt")
            XCTAssertEqual(request["params"] as? [String: String], ["threadId": "first", "turnId": "discarded"])
            XCTAssertEqual(processes.count, 1)
            if scenario == .unanswered { try XCTUnwrap(latestDeadline)() }
            switch scenario {
            case .active, .beforeReply:
                XCTAssertTrue(process.running)
            case .lateReply, .timedOut, .timedOutBeforeReply, .rejected, .unanswered:
                try await until("Codex process did not retire", timeout: 1) { !process.running }
            }
        } catch {
            await models.shutdown()
            throw error
        }
        await models.shutdown()
    }

    func testOpenHootRequestUsesLocalIntentThenExecutesWithTaskScopedComputerUse() async throws {
        let sandbox = try Sandbox()
        let words = "帮我查一下上周的活跃用户。"
        let intent = try jsonText([
            "updates": [
                [
                    "action": "create", "id": NSNull(), "key": "weekly-active-users", "origin": "user",
                    "kind": "metric", "title": "查询上周活跃用户", "dispatchText": "正在查询上周活跃用户",
                    "instruction": "查询上周的活跃用户，按周汇总", "quote": words, "repo": NSNull(),
                ]
            ]
        ])
        let answer = try jsonText([
            "method": "item/completed",
            "params": ["threadId": "intent", "item": ["type": "agentMessage", "text": intent]],
        ])
        let calls = sandbox.root.appending(path: "calls").path
        let cli = try sandbox.script(
            "bin/codex",
            """
            #!/bin/sh
            case "$1" in
              login) echo "Logged in using ChatGPT"; exit 0 ;;
              app-server) ;;
              *) exit 64 ;;
            esac
            IFS= read -r line
            printf '%s\\n' '{"id":1,"result":{}}'
            IFS= read -r line
            IFS= read -r line
            case "$line" in
              *read-only*)
                printf '%s\\n' "$line" > \(Self.quote(calls + ".intent"))
                printf '%s\\n' '{"id":2,"result":{"thread":{"id":"intent"},"model":"fixture"}}'
                IFS= read -r line
                printf '%s\\n' "$line" > \(Self.quote(calls + ".input"))
                printf '%s\\n' \(Self.quote(answer)) '{"method":"turn/completed","params":{"threadId":"intent","turn":{"status":"completed"}}}' '{"id":3,"result":{}}' ;;
              *)
                printf '%s\\n' "$line" > \(Self.quote(calls + ".exec"))
                printf '{"id":2,"result":{"thread":{"id":"run"},"cwd":"%s","approvalPolicy":"never","sandbox":{"type":"dangerFullAccess"}}}\\n' "$PWD"
                IFS= read -r line
                printf '%s\\n' '{"id":3,"result":{}}' '{"method":"item/completed","params":{"item":{"type":"agentMessage","phase":"final_answer","text":"SUMMARY: Done"}}}' '{"method":"turn/completed","params":{"turn":{"status":"completed"}}}' ;;
            esac
            IFS= read -r line
            """)
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: cli.path)
        settings.preferred = .codex
        settings.taskModels = ["codex": "task-model"]
        try ExecutorStore(home: sandbox.openHootHome).save(settings)
        let config = try sandbox.config()
        let sessions = MCPExecutionSessions()
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:41001/openhoot_computer_use"))
        sessions.authorizeLocal(
            .init(
                userID: "local", grantID: "local",
                servers: [
                    .init(
                        name: "openhoot_computer_use", displayName: "OpenHoot Computer Use",
                        connectorID: .official("computer-use"), connectionID: UUID(),
                        transport: .http(url: endpoint, headers: ["Authorization": "Bearer private-fixture"]))
                ]))
        let runner = AgentRunner(
            config: config, policy: try ProductPolicy.load().execution, connectors: sessions,
            makeProcess: { AgentProcess(wrapper: coreHelperURL()) })
        let models = AgentIntentModels(
            config: config, runner: runner, makeProcess: { AgentProcess(wrapper: coreHelperURL()) })
        let detector = TaskDetector(config: config, selectLocal: models.selection)
        let stream = TestStream()
        let core = try CoreEngine(
            config: config, executor: runner, streamFactory: { stream }, detector: detector)
        let client = UUID()
        let statuses = Mutex<[TaskSnapshot.Status]>([])
        core.subscribe(id: client) {
            if case .task(let task) = $0 {
                XCTAssertNil(task.session)
                statuses.withLock { $0.append(task.status) }
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: calls + ".intent"))
        core.send(id: client, command: .openHootTaskStart())
        try await until { stream.started }
        stream.onTokens([SpeechToken(text: words, isFinal: true), SpeechToken(text: "<end>", isFinal: true)])
        try await until { statuses.withLock { $0.contains(.done) || $0.contains(.failed) } }
        await core.shutdown()
        await models.shutdown()
        XCTAssertTrue(statuses.withLock { $0.contains(.done) })
        func params(_ suffix: String) throws -> [String: Any] {
            let data = try Data(contentsOf: URL(fileURLWithPath: calls + suffix))
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-fixture"))
            return try XCTUnwrap(jsonObject(data)["params"] as? [String: Any])
        }
        let recognition = try params(".intent")
        XCTAssertEqual(recognition["ephemeral"] as? Bool, true)
        XCTAssertNil((recognition["config"] as? [String: Any])?["mcp_servers.openhoot_computer_use"])
        let input = try params(".input")
        XCTAssertNotNil(input["outputSchema"])
        XCTAssertTrue((input["input"] as? [[String: String]])?.first?["text"]?.contains(words) == true)
        let execution = try params(".exec")
        XCTAssertEqual(execution["ephemeral"] as? Bool, true)
        XCTAssertEqual(execution["model"] as? String, "task-model")
        let servers = try XCTUnwrap(execution["config"] as? [String: Any])
        let server = try XCTUnwrap(servers["mcp_servers.openhoot_computer_use"] as? [String: Any])
        let url = try XCTUnwrap(server["url"] as? String)
        XCTAssertTrue(url.hasPrefix("http://127.0.0.1:"))
        XCTAssertNotEqual(url, endpoint.absoluteString)
    }

    func testTaskModelSelectionPreservesExistingDefaultsAndAppliesToBothCodexRequests() async throws {
        let sandbox = try Sandbox()
        let calls = sandbox.root.appending(path: "codex-calls").path
        let task = TaskRecord(
            id: "model-test", seq: 1, key: "test", origin: "user", kind: "note",
            title: "Test", dispatchText: "Testing", instruction: "Test", quote: "Test", repo: nil)
        let cli = try sandbox.script(
            "bin/codex",
            "#!/bin/sh\n"
                + Self.codexSource(
                    cwd: sandbox.openHootHome.appending(path: "tasks/model-test/work").path, marker: nil, calls: calls))
        // An existing installation has locations and an environment override, but no model selections.
        var existing = ExecutorSettings()
        existing[.codex] = .init(path: cli.path)
        let store = ExecutorStore(home: sandbox.openHootHome)
        try store.save(existing)
        try "OPENHOOT_CODEX_MODEL=configured-codex\nOPENHOOT_CODEX_SERVICE_TIER=priority\nOPENHOOT_CODEX_EFFORT=medium"
            .write(to: sandbox.openHootHome.appending(path: ".env"), atomically: true, encoding: .utf8)
        let config = try sandbox.config()
        let runner = AgentRunner(
            config: config, policy: try ProductPolicy.load().execution,
            makeProcess: { AgentProcess(wrapper: coreHelperURL()) })
        let setup = ExecutorSetup(config: config, runner: runner)
        func model(_ id: ExecutorID) -> ExecutorTaskModel? { setup.report.executors.first { $0.id == id }?.taskModel }
        let fresh = existing.taskModel(for: .codex, environment: [:])
        XCTAssertEqual(fresh.effective, "default")
        XCTAssertNil(fresh.explicitModel)
        XCTAssertEqual(fresh.effort, "low")
        XCTAssertTrue(fresh.fast)
        let inherited = model(.codex)
        XCTAssertEqual(
            inherited, .init(defaultModel: "configured-codex", defaultEffort: "medium", defaultServiceTier: "priority"))
        XCTAssertEqual(inherited?.serviceTier, "priority")
        XCTAssertEqual(inherited?.fast, true)
        XCTAssertEqual(model(.claude), .init(defaultModel: "default", defaultEffort: "low"))
        XCTAssertEqual(model(.claude)?.fast, false)
        setup.setModel("saved-codex", for: .codex)
        setup.setModel(nil, for: .codex, tuning: .init(effort: "high"))
        setup.setModel(nil, for: .codex, tuning: .init(fast: false))
        setup.setModel("opus", for: .claude, tuning: .init(effort: "low", fast: true))
        XCTAssertEqual(model(.codex)?.effective, "saved-codex")
        XCTAssertEqual(model(.claude)?.effective, "opus")
        setup.setModel("--invalid", for: .codex)
        XCTAssertEqual(setup.report.storageError?.problem?.code, "executor.invalid_model")
        setup.setModel("other-claude", for: .claude, tuning: .init(effort: "ultra"))
        XCTAssertEqual(setup.report.storageError?.problem?.code, "executor.invalid_effort")
        XCTAssertEqual(model(.claude)?.effective, "opus")
        XCTAssertEqual(try store.load()[.codex], existing[.codex])
        XCTAssertEqual(try store.load().taskModels?["codex"], "saved-codex")

        let result = await runner.run(task, transcript: "") { _ in }
        XCTAssertEqual(result.status, .done, result.text)
        XCTAssertEqual(result.timeoutMS, 8000)
        for file in [".thread", ".turn"] {
            let request = try jsonObject(Data(contentsOf: URL(fileURLWithPath: calls + file)))
            let params = try XCTUnwrap(request["params"] as? [String: Any])
            XCTAssertEqual(params["model"] as? String, "saved-codex")
            XCTAssertEqual(params["serviceTier"] as? String, "default")
            let effort =
                file == ".thread" ? (params["config"] as? [String: Any])?["model_reasoning_effort"] : params["effort"]
            XCTAssertEqual(effort as? String, "high")
        }
        let reopened = ExecutorSetup(config: config, runner: runner)
        XCTAssertEqual(reopened.report.executors.first { $0.id == .codex }?.taskModel, model(.codex))
        setup.setModel(nil, for: .codex)
        XCTAssertNil(setup.report.storageError)
        XCTAssertEqual(model(.codex), inherited)
        XCTAssertEqual(try store.load().taskModels, ["claude": "opus"])
        XCTAssertEqual(try store.load().taskTuning, ["claude": .init(effort: "low", fast: true)])
        XCTAssertEqual(try IntentModelStore(home: sandbox.openHootHome).load(), IntentModelSettings())
        await runner.shutdown()
    }

    private func runRejectedCodexModel(
        selected: String? = nil, item: String = "userMessage", error: String? = nil, exhaust: Bool = false,
        rpcRefusal: Bool = false
    ) async throws -> (ExecutionResult, [[String: Any]]) {
        let sandbox = try Sandbox()
        let calls = sandbox.root.appending(path: "codex-calls").path
        func rejected(_ id: Int, _ model: String) throws -> [String] {
            let failure = [
                "message": error ?? "The '\(model)' model is not supported when using Codex with a ChatGPT account."
            ]
            if rpcRefusal {
                return try [jsonText(["id": id, "error": failure])]
            }
            return try [
                jsonText(["id": id, "result": ["turn": ["id": "t\(id)"]]]),
                jsonText(["method": "item/started", "params": ["item": ["type": item]]]),
                jsonText(["method": "item/completed", "params": ["item": ["type": item]]]),
                jsonText(["method": "error", "params": ["error": failure, "willRetry": false]]),
                jsonText([
                    "method": "turn/completed",
                    "params": ["turn": ["id": "t\(id)", "status": "failed", "error": failure]],
                ]),
            ]
        }
        let rows: [[String: Any]] = [
            ["model": "default"], ["model": "hidden", "hidden": true], ["model": "gpt-6.3-astra"],
            ["model": "older"], ["model": "older"],
            [
                "model": "recommended", "isDefault": true, "serviceTiers": [],
                "defaultReasoningEffort": "medium", "supportedReasoningEfforts": [["reasoningEffort": "medium"]],
            ],
            ["model": "last"],
        ]
        var exchanges = try [
            rejected(3, "gpt-6.3-astra"), [jsonText(["id": 4, "result": ["data": rows]])],
        ]
        if exhaust { exchanges += try [rejected(5, "recommended"), rejected(6, "older")] }
        let cwd = sandbox.openHootHome.appending(path: "tasks/fallback/work")
        let cli = try sandbox.script(
            "bin/codex",
            "#!/bin/sh\n" + Self.codexSource(cwd: cwd.path, marker: nil, calls: calls, exchanges: exchanges))
        let store = ExecutorStore(home: sandbox.openHootHome)
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: cli.path)
        if let selected { settings.taskModels = ["codex": selected] }
        try store.save(settings)
        let runner = AgentRunner(
            config: try sandbox.config(), policy: try ProductPolicy.load().execution,
            makeProcess: { AgentProcess(wrapper: coreHelperURL()) })
        let task = TaskRecord(
            id: "fallback", seq: 1, key: "test", origin: "user", kind: "note",
            title: "Test", dispatchText: "Testing", instruction: "Test", quote: "Test", repo: nil)
        let result = await runner.run(task, transcript: "") { _ in }
        await runner.shutdown()
        XCTAssertEqual(try store.load(), settings)
        let requests = try String(contentsOfFile: calls + ".turn", encoding: .utf8).split(separator: "\n").map {
            try jsonObject(Data($0.utf8))
        }
        return (result, requests)
    }

    func testRejectedCodexDefaultRetriesOnTheSameThreadWithCompatibleSettings() async throws {
        let (result, requests) = try await runRejectedCodexModel()
        XCTAssertEqual(result.status, .done, result.text)
        XCTAssertEqual(requests.compactMap { $0["method"] as? String }, ["turn/start", "model/list", "turn/start"])
        let first = try XCTUnwrap(requests.first?["params"] as? [String: Any])
        let retry = try XCTUnwrap(requests.last?["params"] as? [String: Any])
        XCTAssertNil(first["model"])
        XCTAssertEqual(first["threadId"] as? String, "fixture-thread")
        XCTAssertEqual(retry["model"] as? String, "recommended")
        XCTAssertEqual(retry["serviceTier"] as? String, "default")
        XCTAssertEqual(retry["effort"] as? String, "medium")
        XCTAssertEqual(retry["threadId"] as? String, "fixture-thread")
        XCTAssertEqual((first["input"] as? [Any])?.count, 1)
        XCTAssertEqual((retry["input"] as? [Any])?.count, 0)
    }

    func testCodexFollowsReorderedCatalogWhenTheAdvertisedDefaultIsRejected() async throws {
        for order in [["zeta", "alpha"], ["alpha", "zeta"]] {
            var fallback = CodexModelFallback()
            let first = try await fallback.next(after: "rejected") {
                try await AgentModelCatalog.codex { _ in
                    let rows: [[String: Any]] =
                        [["model": "rejected", "isDefault": true]] + order.map { ["model": $0] }
                    return ["data": rows]
                }
            }
            let second = try await fallback.next(after: try XCTUnwrap(first?.id)) {
                XCTFail("Only one catalog read per request")
                return ([], nil)
            }
            XCTAssertEqual([first?.id, second?.id], order)
        }
    }

    func testCodexRPCRefusalKeepsUnacceptedInputAndRecognizesJSONDetail() async throws {
        let detail = "The 'gpt-6.3-astra' model is not supported when using Codex with a ChatGPT account."
        let (result, requests) = try await runRejectedCodexModel(error: jsonText(["detail": detail]), rpcRefusal: true)
        XCTAssertEqual(result.status, .done, result.text)
        let first = try XCTUnwrap(requests.first?["params"] as? [String: Any])
        let retry = try XCTUnwrap(requests.last?["params"] as? [String: Any])
        XCTAssertEqual(retry["model"] as? String, "recommended")
        XCTAssertEqual(try jsonData(XCTUnwrap(retry["input"])), try jsonData(XCTUnwrap(first["input"])))
    }

    func testCodexTriesOnlyTwoAlternativesThenReportsTheRejection() async throws {
        let (result, requests) = try await runRejectedCodexModel(selected: "gpt-6.3-astra", exhaust: true)
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.problem?.code, "executor.codex_not_done")
        XCTAssertTrue(result.text.contains("older"), result.text)
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(
            requests.compactMap { ($0["params"] as? [String: Any])?["model"] as? String },
            ["gpt-6.3-astra", "recommended", "older"])
    }

    func testCodexDoesNotReplayAfterToolUse() async throws {
        let (result, requests) = try await runRejectedCodexModel(item: "commandExecution")
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(requests.count, 1)
    }

    func testCodexDoesNotReplayAfterOutput() async throws {
        let (result, requests) = try await runRejectedCodexModel(item: "agentMessage")
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(requests.count, 1)
    }

    func testCodexDoesNotChangeModelsOnRateLimits() async throws {
        let (result, requests) = try await runRejectedCodexModel(error: "Rate limit exceeded")
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(requests.count, 1)
    }

    func testThePreferredExecutorRunsAndASignedOutOneFailsWithoutSwitching() async throws {
        let sandbox = try Sandbox()
        let codexCalls = sandbox.root.appendingPathComponent("codex-calls").path
        let claudeCalls = sandbox.root.appendingPathComponent("claude-calls").path
        let marker = sandbox.root.appendingPathComponent("never-created").path
        let bin = sandbox.root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (name, source) in [
            (
                "codex",
                "#!/bin/sh\n"
                    + (try Self.codexSource(cwd: "/unused", marker: marker, calls: codexCalls))
            ), ("claude", try Self.claudeSource(calls: claudeCalls)),
        ] {
            let file = bin.appendingPathComponent(name)
            try source.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let config = try sandbox.config(["PATH": bin.path + ":/usr/bin:/bin"])
        let policy = try ProductPolicy.load().execution
        let wrapper = coreHelperURL()
        let runner = AgentRunner(
            config: config, policy: policy, makeProcess: { AgentProcess(wrapper: wrapper) }, systemProxy: { .none })
        func task(_ id: String) -> TaskRecord {
            TaskRecord(
                id: id, seq: 1, key: id, origin: "user", kind: "research", title: "Fixture",
                dispatchText: "Fixture", instruction: "Do it.", quote: "Do it.", repo: nil)
        }
        var updates: [TaskProgress] = []
        var result = await runner.run(task("tsignedout"), transcript: "") { updates.append($0) }
        // One agent runs every task (owner 2026-12-01): a signed-out Codex fails the task with its
        // reason, and Claude Code, though ready, never starts.
        XCTAssertEqual(result.status, .failed, result.text)
        XCTAssertEqual(
            result.text, "Codex 无法启动（未登录，请在「设置 › AI 订阅」登录，或在终端运行 codex login）")
        XCTAssertEqual(result.problem?.code, "executor.signed_out")
        XCTAssertNil(updates.first { $0.problem?.code == "executor.switching" }, "\(updates)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: claudeCalls), "Claude never started")
        XCTAssertFalse(
            try String(contentsOfFile: codexCalls, encoding: .utf8).contains("app-server"))

        var settings = ExecutorSettings()
        settings.preferred = .claude
        try ExecutorStore(home: sandbox.openHootHome).save(settings)
        try FileManager.default.removeItem(atPath: codexCalls)
        updates = []
        result = await runner.run(task("tpreferred"), transcript: "") { updates.append($0) }
        XCTAssertEqual(result.status, .done, result.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: codexCalls), "Codex never started")
        XCTAssertTrue(updates.isEmpty, "\(updates)")
        let arguments = try String(contentsOfFile: claudeCalls, encoding: .utf8)
        XCTAssertFalse(arguments.contains("--model"))
        XCTAssertTrue(arguments.contains("--effort low"))
        await runner.shutdown()
    }

    /// `--version` and `login status` print one line and exit at once; that line must not be lost
    /// when the process group is cleaned up right after the exit.
    func testProxyComesFromOpenHootThenTheTerminalThenTheSystem() {
        let system = SystemProxy(
            http: .init(host: "127.0.0.1", port: 7897), https: .init(host: "127.0.0.1", port: 7897),
            socks: .init(host: "127.0.0.1", port: 7897), exceptions: ["*.local", "169.254/16"])
        let fromSystem = ExecutorProxy.resolve(environment: [:], shell: nil, system: system)
        XCTAssertEqual(fromSystem?.source, .system)
        XCTAssertEqual(fromSystem?.variables["HTTPS_PROXY"], "http://127.0.0.1:7897")
        XCTAssertEqual(fromSystem?.variables["https_proxy"], "http://127.0.0.1:7897")
        XCTAssertEqual(fromSystem?.variables["http_proxy"], "http://127.0.0.1:7897")
        XCTAssertNil(fromSystem?.variables["ALL_PROXY"], "SOCKS only stands in for missing HTTP")
        XCTAssertEqual(
            fromSystem?.variables["no_proxy"], "localhost,127.0.0.1,::1,.local,169.254/16")
        XCTAssertEqual(fromSystem?.summary.legacyText, "系统代理 127.0.0.1:7897")
        XCTAssertEqual(
            SystemProxy(socks: .init(host: "127.0.0.1", port: 1080)).variables["ALL_PROXY"],
            "socks5h://127.0.0.1:1080")

        // The terminal's variables win over the system and keep their own spelling.
        let shell = ["HTTPS_PROXY": "http://user:secret@10.1.1.1:3128", "NO_PROXY": "corp"]
        let fromShell = ExecutorProxy.resolve(environment: [:], shell: shell, system: system)
        XCTAssertEqual(fromShell?.source, .shell)
        XCTAssertEqual(fromShell?.variables, shell)
        XCTAssertEqual(fromShell?.summary.legacyText, "终端里配置的代理 10.1.1.1:3128", "No credentials")
        // Variables OpenHoot was started with win over both.
        let own = ExecutorProxy.resolve(
            environment: ["ALL_PROXY": "socks5://127.0.0.1:1086", "PATH": "/usr/bin"],
            shell: shell, system: system)
        XCTAssertEqual(own?.source, .environment)
        XCTAssertEqual(own?.variables, ["ALL_PROXY": "socks5://127.0.0.1:1086"])
        // A bypass list alone routes nothing, and CLIs cannot follow a PAC file.
        XCTAssertNil(
            ExecutorProxy.resolve(
                environment: ["NO_PROXY": "x"], shell: ["no_proxy": "y"], system: .none))
        XCTAssertNil(
            ExecutorProxy.resolve(
                environment: [:], shell: nil, system: SystemProxy(automatic: true)))

        // The login shell reports its PATH and only the proxy variables that have a value.
        let output =
            "motd__OPENHOOT_PATH__/a:/b__OPENHOOT_PATH__HOME=/x\nhttps_proxy=http://127.0.0.1:7890\n"
            + "NO_PROXY=localhost\nhttp_proxy=\nOPENAI_API_KEY=fixture\n__OPENHOOT_PATH__"
        XCTAssertEqual(
            LoginShell.parse(output),
            LoginShellEnvironment(
                path: "/a:/b",
                proxy: ["https_proxy": "http://127.0.0.1:7890", "NO_PROXY": "localhost"]))
        XCTAssertNil(LoginShell.parse("no markers"))

    }

    func testHelperCommandOutputSurvivesAnImmediateExit() async throws {
        let wrapper = coreHelperURL()
        // Probes for both executors run at once in the core, so the exit cleanup and the output
        // reader compete for the main actor.
        let probes = (0..<30).map { _ in
            Task { @MainActor in
                (try? await AgentProcess(wrapper: wrapper).runToEnd(
                    ["/bin/echo", "codex-cli 9.9.9"], cwd: FileManager.default.temporaryDirectory,
                    environment: ["PATH": "/usr/bin:/bin"], seconds: 5))?.output ?? "failed"
            }
        }
        var outputs: [String] = []
        for probe in probes { outputs.append(await probe.value) }
        let lost = outputs.filter { $0 != "codex-cli 9.9.9" }
        XCTAssertEqual(lost, [], "Output lost in \(lost.count) of \(outputs.count) runs")
    }

    func testExecutorMessagesRoundTripTheSharedContract() throws {
        let commands: [AppMessage] = [
            .executorsCheck(nil), .executorsCheck(.claude),
            .executorLogin(.claude), .executorLoginCode(.claude, code: "fixture-code"),
            .executorSelect(.codex, path: "/opt/codex"), .executorPrefer(.claude),
            .executorSetModel(.codex, model: "chosen-model"), .executorSetModel(.claude, model: nil),
            .executorSetModel(.claude, model: nil, tuning: .init(fast: false)),
            .executorSetModel(.codex, model: "another-model", tuning: .init(effort: "default", fast: true)),
            .executorCancel(.codex),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for command in commands {
            let data = try encoder.encode(command)
            let decoded = try JSONDecoder().decode(AppMessage.self, from: data)
            XCTAssertEqual(try encoder.encode(decoded), data)
        }
        XCTAssertEqual(
            try jsonObject(encoder.encode(AppMessage.executorSelect(.codex, path: "/x")))
                as? [String: String],
            ["type": "executor.select", "executor": "codex", "path": "/x"])
        XCTAssertEqual(
            try jsonObject(encoder.encode(AppMessage.executorsCheck(nil))) as? [String: String],
            ["type": "executors.check"])
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                AppMessage.self,
                from:
                    Data(#"{"type":"executor.setModel","executor":"codex"}"#.utf8)),
            "A missing field must not reset the model")
        XCTAssertEqual(
            try jsonObject(encoder.encode(AppMessage.executorLoginCode(.claude, code: "c")))
                as? [String: String],
            ["type": "executor.loginCode", "executor": "claude", "code": "c"])
        let snapshot = ExecutorsSnapshot(
            preferred: .claude,
            executors: [
                .init(
                    id: .codex, state: .signedOut, step: nil, path: "/a/codex", saved: true,
                    node: "/a/node", version: "codex-cli 1", candidates: ["/a/codex"],
                    problem: "还没有登录", loginURL: "https://example.test", verifiedAt: 1),
                .init(
                    id: .claude, state: .signingIn, loginURL: "https://example.test",
                    acceptsCode: true, proxy: "系统代理 127.0.0.1:7890",
                    taskModel: .init(defaultModel: "sonnet", selected: "opus")),
                .init(id: .claude, state: .offline, step: .network),
            ])
        let message = CoreMessage.executors(snapshot)
        let decoded = try JSONDecoder().decode(
            CoreMessage.self, from: JSONEncoder().encode(message))
        guard case .executors(let value) = decoded else { return XCTFail("Lost executors event") }
        XCTAssertEqual(value, snapshot)
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(CoreState.initial.protocolVersion), 4,
            "Executor setup requires protocol version 4 or later")
    }
}
