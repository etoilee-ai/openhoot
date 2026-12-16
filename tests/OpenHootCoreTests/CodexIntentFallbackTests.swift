import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootPorts
import OpenHootSupport
import Synchronization
import XCTest

@testable import OpenHootExecution

@MainActor
final class CodexIntentFallbackTests: XCTestCase {
    private let refused =
        #"{"method":"turn/completed","params":{"threadId":"old","turn":{"status":"failed","error":{"message":"The \"retired\" model is not supported"}}}}"#

    func testIntentFollowsTheCatalogAcrossFailedTurnsAndThreadStarts() async throws {
        let (reply, calls) = try await infer([
            [
                #"{"method":"item/completed","params":{"threadId":"old","item":{"type":"userMessage"}}}"#,
                refused,
            ],
            [
                #"{"id":4,"result":{"data":[{"model":"retired"},{"model":"other","additionalSpeedTiers":[],"supportedReasoningEfforts":[{"reasoningEffort":"medium"}]}],"nextCursor":"next"}}"#
            ],
            [#"{"id":5,"result":{"data":[{"model":"recommended","isDefault":true}]}}"#],
            [#"{"id":6,"error":{"message":"The \"recommended\" model is not supported"}}"#],
            [#"{"id":7,"result":{"thread":{"id":"new"},"model":"other"}}"#],
            [
                #"{"method":"item/completed","params":{"threadId":"new","item":{"type":"agentMessage","text":"ok"}}}"#,
                #"{"method":"turn/completed","params":{"threadId":"new","turn":{"status":"completed"}}}"#,
            ],
        ])
        XCTAssertEqual(try reply.get(), LocalModelReply(text: "ok", model: "other"))
        XCTAssertEqual(
            calls.compactMap { $0["method"] as? String },
            [
                "initialize", "initialized", "thread/start", "turn/start", "model/list",
                "model/list", "thread/start", "thread/start", "turn/start",
            ])
        let params = calls.compactMap { $0["params"] as? [String: Any] }
        let final = try XCTUnwrap(params.last)
        XCTAssertEqual(params.compactMap { $0["model"] as? String }, ["recommended", "other"])
        XCTAssertEqual(final["threadId"] as? String, "new")
        XCTAssertEqual(final["input"] as? [[String: String]], [["type": "text", "text": "request"]])
        XCTAssertEqual(final["outputSchema"] as? [String: String], ["type": "object"])
        XCTAssertEqual(final["serviceTier"] as? String, "default")
        XCTAssertEqual(final["effort"] as? String, "medium")
    }

    func testIntentNeverReplaysAfterPartialOutput() async throws {
        let (reply, calls) = try await infer([
            [
                #"{"method":"item/agentMessage/delta","params":{"threadId":"old","delta":"partial"}}"#, refused,
            ]
        ])
        XCTAssertThrowsError(try reply.get())
        XCTAssertEqual(calls.last?["method"] as? String, "turn/start")
    }

    func testIntentDeadlineExpiresWhileWaitingForAnotherCatalogPage() async throws {
        let (reply, calls) = try await infer(
            [
                [#"{"id":3,"error":{"message":"The \"retired\" model is not supported"}}"#],
                [#"{"id":4,"result":{"data":[],"nextCursor":"more"}}"#],
                [],
            ], expire: true)
        XCTAssertThrowsError(try reply.get()) { error in
            XCTAssertEqual((error as? ExecutorProblem)?.kind, .timedOut)
        }
        XCTAssertEqual((calls.last?["params"] as? [String: Any])?["cursor"] as? String, "more")
    }

    private func intentModels(
        home: URL, trust: DesktopCLITrust, systemProxy: @escaping @Sendable () -> SystemProxy = { .none },
        makeProcess: @escaping @MainActor () -> AgentProcess = { AgentProcess(wrapper: coreHelperURL()) }
    ) throws -> AgentIntentModels {
        let cli = home.appending(path: "ChatGPT.app/Contents/Resources/codex")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 1\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: cli.path)
        try ExecutorStore(home: home).save(settings)
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "HOME": home.path, "PATH": "/usr/bin:/bin",
        ])
        let locator = ExecutorLocator(
            userHome: home, basePath: "", systemDirectories: [], trust: trust, readLoginShell: { nil })
        let runner = AgentRunner(
            config: config, policy: try ProductPolicy.load().execution, locator: locator, systemProxy: systemProxy)
        return AgentIntentModels(config: config, runner: runner, makeProcess: makeProcess)
    }

    func testSpokenTaskPreparationOnlyInitializesTheLocalClientAndReusesIt() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        var launches = 0
        let models = try intentModels(
            home: home, trust: DesktopCLITrust { _, _ in true },
            makeProcess: {
                launches += 1
                return AgentProcess(wrapper: coreHelperURL())
            })
        let calls = home.appending(path: "runtime/intent/calls")
        func methods() throws -> [String] {
            try Data(contentsOf: calls).split(separator: 10).compactMap {
                try jsonObject(Data($0))["method"] as? String
            }
        }
        do {
            try installCodex(
                at: home.appending(path: "ChatGPT.app/Contents/Resources/codex"),
                responses: [
                    [
                        #"{"method":"item/completed","params":{"threadId":"old","item":{"type":"agentMessage","text":"ok"}}}"#,
                        #"{"method":"turn/completed","params":{"threadId":"old","turn":{"status":"completed"}}}"#,
                    ]
                ])
            let capture = try XCTUnwrap(models.selection())
            XCTAssertEqual(launches, 0)
            await capture.prepare()
            try await until { (try? methods().count) == 2 }
            XCTAssertEqual(try methods(), ["initialize", "initialized"])
            let reply = try await capture.respond(["final"])
            XCTAssertEqual(reply.text, "ok")
            XCTAssertEqual(launches, 1)
            XCTAssertEqual(try methods(), ["initialize", "initialized", "thread/start", "turn/start"])
        } catch {
            await models.shutdown()
            throw error
        }
        await models.shutdown()
    }

    func testIntentResolvesTheCLIOnlyOncePerCapture() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        // Failed signature checks are never cached. Each fresh lookup visits this copy
        // before successfully resolving the standalone CLI.
        let checks = Mutex(0)
        let models = try intentModels(
            home: home,
            trust: DesktopCLITrust { _, _ in
                checks.withLock { $0 += 1 }
                return false
            })
        let cli = home.appending(path: ".local/bin/codex")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        let answer = [
            #"{"method":"item/completed","params":{"threadId":"old","item":{"type":"agentMessage","text":"ok"}}}"#,
            #"{"method":"turn/completed","params":{"threadId":"old","turn":{"status":"completed"}}}"#,
        ]
        try installCodex(
            at: cli,
            responses: [
                answer, [#"{"id":4,"result":{"thread":{"id":"old"}}}"#],
                answer, [#"{"id":6,"result":{"thread":{"id":"old"}}}"#], answer,
            ])
        do {
            let capture = try XCTUnwrap(models.selection())
            XCTAssertEqual(checks.withLock { $0 }, 0)
            for message in ["partial", "final"] {
                let reply = try await capture.respond([message])
                XCTAssertEqual(reply.text, "ok")
                XCTAssertEqual(checks.withLock { $0 }, 1)
            }
            let next = try XCTUnwrap(models.selection())
            let reply = try await next.respond(["next"])
            XCTAssertEqual(reply.text, "ok")
            XCTAssertEqual(checks.withLock { $0 }, 2)
        } catch {
            await models.shutdown()
            throw error
        }
        await models.shutdown()
    }

    func testIntentRejectsAReplacedCLIAndRechecksItOnTheNextPass() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appending(path: "ChatGPT.app/Contents/Resources/codex")
        let original = home.appending(path: "original")
        let checks = Mutex<[CLIFileIdentity]>([])
        let trust = DesktopCLITrust { _, file in
            guard let identity = CLIFileIdentity(file.path) else { return false }
            return checks.withLock {
                $0.append(identity)
                return $0.count == 1
            }
        }
        let models = try intentModels(
            home: home, trust: trust,
            systemProxy: {
                // The runner reads the proxy after verification, before returning the launch.
                do {
                    try FileManager.default.moveItem(at: cli, to: original)
                    try FileManager.default.copyItem(at: original, to: cli)
                } catch { XCTFail("Could not replace the CLI fixture: \(error)") }
                return .none
            },
            makeProcess: {
                XCTFail("A replacement must never run on the original file's signature")
                return AgentProcess(wrapper: home.appending(path: "missing-wrapper"))
            })
        let initial = try XCTUnwrap(CLIFileIdentity(cli.path))
        let capture = try XCTUnwrap(models.selection())
        for (index, message) in ["partial", "final"].enumerated() {
            do {
                _ = try await capture.respond([message])
                XCTFail("The unverified CLI must be rejected")
            } catch let problem as ExecutorProblem {
                XCTAssertEqual(problem, .missingCommand(.codex))
            }
            XCTAssertEqual(checks.withLock { $0.count }, index + 1)
        }
        let replacement = try XCTUnwrap(CLIFileIdentity(cli.path))
        XCTAssertNotEqual(initial.inode, replacement.inode)
        XCTAssertEqual(checks.withLock { $0 }, [initial, replacement])
        await models.shutdown()
    }

    func testClosingAReplyCardDuringVerificationNeverStartsTheCLI() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let verifying = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let trust = DesktopCLITrust { _, _ in
            verifying.withLock { $0 = true }
            return release.wait(timeout: .now() + 2) == .success
        }
        var started = false
        let models = try intentModels(
            home: home, trust: trust,
            makeProcess: {
                started = true
                return AgentProcess(wrapper: coreHelperURL())
            })
        _ = try models.selection()
        XCTAssertFalse(verifying.withLock { $0 }, "Selecting a model at startup must not verify the CLI")
        let judge = try models.replyJudge()
        try await until { verifying.withLock { $0 } }
        judge.close()
        release.signal()
        do {
            _ = try await judge.judge(.init(kind: .confirmation, text: "test"), "yes")
            XCTFail("A closed card must reject a late utterance")
        } catch is CancellationError {}
        XCTAssertFalse(started)
        await models.shutdown()
    }

    /// Each row supplies one request's app-server frames. A marker lets the test trigger the
    /// request deadline deterministically once the CLI has read the final request.
    private func installCodex(at cli: URL, responses: [[String]]) throws {
        let frames =
            [
                [#"{"id":1,"result":{}}"#], [],
                [#"{"id":2,"result":{"thread":{"id":"old"},"model":"retired"}}"#],
            ] + responses
        try IntentAgentFixture.install(at: cli, responses: frames)
    }

    private func infer(_ responses: [[String]], expire: Bool = false) async throws
        -> (Result<LocalModelReply, Error>, [[String: Any]])
    {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appending(path: "codex")
        try installCodex(at: cli, responses: responses)
        var timers: [@MainActor () -> Void] = []
        let client = IntentAgentConnection(
            kind: .codex, process: AgentProcess(wrapper: coreHelperURL()), timeout: 5, cwd: root
        ) { delay, expire in
            timers.append(expire)
            return Task {
                try await Task.sleep(for: delay)
                expire()
            }
        }
        defer { client.close() }
        try client.start(
            launch: .init(executable: cli.path, node: nil, searchPath: "/usr/bin:/bin"),
            environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"], onExit: {})
        let request = Task {
            try await client.complete(
                options: IntentModelSettings().codex, instructions: "classify",
                schema: ("result", #"{"type":"object"}"#), messages: ["request"])
        }
        if expire {
            try await until { FileManager.default.fileExists(atPath: root.appending(path: "pending").path) }
            try XCTUnwrap(timers.last)()
        }
        let result = await request.result
        client.close()
        await client.finished?.value
        XCTAssertEqual(timers.count, 2, "One initialization timer and one timer for the entire inference")
        let calls = try Data(contentsOf: root.appending(path: "calls")).split(separator: 10)
        return (result, try calls.map { try jsonObject(Data($0)) })
    }
}
