import Foundation
import OpenHootContracts
import OpenHootSupport
import XCTest

@testable import OpenHootExecution

@MainActor
final class SkydiveCodexSessionTests: XCTestCase {
    func testListeningReusesTheVerifiedThreadUntilTheToolCatalogChanges() async throws {
        let fixture = try Fixture(warming: true)
        defer { fixture.close() }
        func tools(_ name: String) -> Data {
            Data(
                #"[{"type":"function","function":{"name":"\#(name)","parameters":{"type":"object","properties":{}}}}]"#
                    .utf8)
        }
        let initial = tools("desktop_find")
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let (blocked, release) = AsyncStream.makeStream(of: Void.self)
        let settings = Task {
            try await fixture.connect {
                signal.finish()
                for await _ in blocked {}
            }
        }
        for await _ in entered {}
        Task { release.finish() }
        let first = try await fixture.connect(definitions: initial)
        let probed = try await settings.value
        XCTAssertTrue(first === probed)
        XCTAssertTrue(first.planningReady)
        let reused = try await fixture.connect(definitions: initial)
        XCTAssertTrue(first === reused)
        XCTAssertEqual(fixture.resolved, 1)
        let calls = try Data(contentsOf: fixture.root.appending(path: "calls"))
            .split(separator: 10).map { try jsonObject(Data($0))["method"] as? String }
        XCTAssertEqual(
            calls, ["initialize", "initialized", "getAuthStatus", "model/list", "config/read", "thread/start"])
        let replacement = try await fixture.connect(definitions: tools("desktop_snapshot"))
        XCTAssertFalse(first.canReuse)
        XCTAssertFalse(first === replacement)
        XCTAssertThrowsError(try fixture.session.instructions(for: initial))
        XCTAssertEqual(fixture.started, 2)
    }

    func testChangingOnlyTheModelCannotReuseThePreviousWarmThread() async throws {
        let fixture = try Fixture(warming: true)
        defer { fixture.close() }
        let definitions = Data("[]".utf8)
        let first = try await fixture.connect(definitions: definitions)
        do {
            _ = try await fixture.connect(definitions: definitions, model: "missing")
            XCTFail("Warm thread must not hide a missing model")
        } catch let issue as SkydiveCodexIssue { XCTAssertEqual(issue, .model) }
        XCTAssertEqual(fixture.started, 2)
        XCTAssertFalse(first.canReuse)
        XCTAssertNil(fixture.session.client)
    }

    func testChangingEffortRechecksSupportInsteadOfUsingTheWarmThread() async throws {
        let fixture = try Fixture(warming: true)
        defer { fixture.close() }
        let tools = Data(
            #"[{"type":"function","function":{"name":"desktop_find","parameters":{"type":"object","properties":{}}}}]"#
                .utf8)
        let first = try await fixture.connect(definitions: tools)
        do {
            _ = try await fixture.connect(definitions: tools, effort: .high)
            XCTFail("The catalog only supports low")
        } catch let issue as SkydiveCodexIssue {
            XCTAssertEqual(issue, .model)
        }
        XCTAssertFalse(first.canReuse)
        XCTAssertNil(fixture.session.client)
        let restored = try await fixture.connect(definitions: tools)
        XCTAssertTrue(restored.planningReady)
        XCTAssertEqual(fixture.started, 3)
    }

    func testOverlappingWarmupsShareOneHandshakeEvenIfFirstCallerCancels() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let (blocked, release) = AsyncStream.makeStream(of: Void.self)
        let first = Task {
            try await fixture.connect {
                signal.finish()
                for await _ in blocked {}
            }
        }
        for await _ in entered {}
        first.cancel()
        Task { release.finish() }
        let shared = try await fixture.connect()
        do {
            _ = try await first.value
            XCTFail("A cancelled caller must not receive the shared client")
        } catch is CancellationError {}
        XCTAssertEqual(fixture.resolved, 1)
        XCTAssertEqual(fixture.started, 1)
        XCTAssertTrue(shared.canReuse)
        let warm = try await fixture.connect()
        XCTAssertTrue(warm === shared)
        XCTAssertEqual(fixture.resolved, 2)
        XCTAssertEqual(fixture.started, 1)
        let calls = try Data(contentsOf: fixture.root.appending(path: "calls"))
            .split(separator: 10).map { try jsonObject(Data($0))["method"] as? String }
        XCTAssertEqual(calls.filter { $0 == "config/read" }.count, 2)
    }

    func testConfigurationChangeAndDeadConnectionReplaceTheTransport() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let first = try await fixture.connect()
        var updated = ExecutorSettings()
        updated.shellPath = "/bin"
        let next = try await fixture.connect(updated)
        XCTAssertFalse(first.canReuse)
        XCTAssertFalse(first === next)
        next.close()
        await next.finished?.value
        let recovered = try await fixture.connect(updated)
        XCTAssertFalse(recovered === next)
        XCTAssertTrue(recovered.canReuse)
        XCTAssertEqual(fixture.started, 3)
    }

    func testStopCancelsPreparationAndLateCompletionCannotCloseTheNextSession() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let (blocked, release) = AsyncStream.makeStream(of: Void.self)
        let lookup = Task { for await _ in blocked {} }
        let stale = Task {
            try await fixture.connect {
                signal.finish()
                await lookup.value
            }
        }
        for await _ in entered {}
        fixture.session.close()
        let fresh = try await fixture.connect()
        release.finish()
        do {
            _ = try await stale.value
            XCTFail("An earlier session must not survive stop")
        } catch is CancellationError {}
        XCTAssertTrue(fixture.session.client === fresh)
        XCTAssertTrue(fresh.canReuse)
        XCTAssertEqual(fixture.started, 1)
        fixture.session.close()
        XCTAssertFalse(fresh.canReuse)
    }

    func testWarmConnectionRejectsAnExecutableReplacedSinceVerification() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let ready = try await fixture.connect()
        try "replaced".write(to: fixture.root.appending(path: "codex"), atomically: true, encoding: .utf8)
        do {
            _ = try await fixture.connect()
            XCTFail("An earlier executable identity cannot vouch for a replacement")
        } catch let error as SkydiveCodexIssue {
            XCTAssertEqual(error, .installation)
        }
        XCTAssertFalse(ready.canReuse)
        XCTAssertNil(fixture.session.client)
    }

    @MainActor
    private final class Fixture {
        let session = SkydiveCodexSession()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let launch: ExecutorLaunch
        var resolved = 0
        var started = 0

        init(warming: Bool = false) throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let configuration = try jsonText(isolatedSkydiveConfiguration())
            var responses = [[#"{"id":1,"result":{}}"#], []]
            for id in (warming ? [2] : [2, 5]) {
                responses += [
                    [#"{"id":\#(id),"result":{"authMethod":"chatgpt"}}"#],
                    [
                        #"{"id":\#(id+1),"result":{"data":[{"model":"gpt-6.1-terra","serviceTiers":[{"id":"priority"}],"supportedReasoningEfforts":[{"reasoningEffort":"low"}]}]}}"#
                    ],
                    [#"{"id":\#(id+2),"result":{"config":\#(configuration)}}"#],
                ]
            }
            if warming {
                responses.append([
                    #"{"id":5,"result":{"thread":{"id":"ready"},"model":"gpt-6.1-terra","approvalPolicy":"never","sandbox":{"type":"dangerFullAccess"},"reasoningEffort":"low","serviceTier":"priority"}}"#
                ])
            }
            try IntentAgentFixture.install(at: root.appending(path: "codex"), responses: responses)
            let locator = ExecutorLocator(
                userHome: root, basePath: root.path, systemDirectories: [], readLoginShell: { nil })
            launch = try locator.resolve(.codex, settings: .init(), failures: [:])
        }

        func connect(
            _ settings: ExecutorSettings = .init(), definitions: Data? = nil, effort: SkydiveReasoningEffort = .low,
            model: String? = nil,
            wait: @escaping @MainActor () async -> Void = {}
        ) async throws -> IntentAgentConnection {
            try await session.connection(
                settings: settings, definitions: definitions, selection: .init(model: model, effort: effort),
                resolve: { [self] in
                    resolved += 1
                    await wait()
                    return launch
                },
                start: { [self] launch in
                    started += 1
                    let client = IntentAgentConnection(
                        kind: .codex, process: AgentProcess(wrapper: coreHelperURL()), timeout: 5, cwd: root
                    ) { delay, expire in
                        Task {
                            try await Task.sleep(for: delay)
                            expire()
                        }
                    }
                    try client.start(
                        launch: launch, environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"],
                        skydive: .init(configTools: .dedicated, servers: []), onExit: {})
                    return client
                })
        }

        func close() {
            session.close()
            try? FileManager.default.removeItem(at: root)
        }
    }
}
