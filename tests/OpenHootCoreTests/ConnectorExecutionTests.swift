import Foundation
import OpenHootApplication
import OpenHootConfiguration
import OpenHootConnectorContracts
import OpenHootConnectorExecution
import OpenHootContracts
import OpenHootPersistence
import OpenHootPorts
import OpenHootSupport
import OpenHootTransport
import XCTest

@testable import OpenHootDomain
@testable import OpenHootExecution

@MainActor
final class ConnectorExecutionTests: XCTestCase {
    func testSessionRelayUsesTheEmbeddedMacToolAndChecksAccessAgainAfterApproval() async throws {
        let connection = UUID()
        let server = MCPServerBinding(
            name: "openhoot_computer_use", displayName: "OpenHoot Computer Use", connectorID: .official("computer-use"),
            connectionID: connection, transport: .http(url: URL(string: "http://127.0.0.1:1234/local")!, headers: [:]))
        let access = AgentConnectorAccess(servers: [server])
        func message(_ tool: String) -> Data {
            Data(#"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"\#(tool)","arguments":{}},"id":1}"#.utf8)
        }
        let read = await MCPHeaderRelay.reviewVoiceCall(message("inspect"), access: access) { _, _, _ in
            XCTFail("A read does not ask to control the Mac")
            return false
        }
        guard case .forward = read else { return XCTFail("Read unavailable") }
        let rejected = await MCPHeaderRelay.reviewVoiceCall(message("gesture"), access: access) { tool, id, _ in
            XCTAssertEqual(id, connection)
            XCTAssertEqual(tool, "gesture")
            return false
        }
        guard case .respond(let refusal) = rejected else { return XCTFail("Forwarded after denial") }
        XCTAssertTrue(String(decoding: refusal.data, as: UTF8.self).contains("No action sent"))
        let unknown = await MCPHeaderRelay.reviewVoiceCall(message("other"), access: access) { _, _, _ in
            XCTFail("Unregistered tool")
            return true
        }
        guard case .respond = unknown else { return XCTFail("Unknown tool reached relay") }
        let permitted = await MCPHeaderRelay.reviewVoiceCall(message("act"), access: access) { _, _, _ in true }
        guard case .forward(let forwarded, _) = permitted else { return XCTFail("Missing approved call") }
        XCTAssertEqual(forwarded, message("act"))
        let revoked = await MCPHeaderRelay.reviewVoiceCall(message("computer_commands"), access: access) { _, _, _ in
            access.revoke()
            return true
        }
        guard case .respond = revoked else { return XCTFail("Revoked call reached relay") }
    }

    func testSpeechDraftRelayChecksExactNavigationArgumentsBeforeForwarding() async throws {
        let server = computerUse()
        let access = AgentConnectorAccess(servers: [server])
        func message(_ args: String, name: String = "act") -> Data {
            Data(
                #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"\#(name)","arguments":\#(args)},"id":1}"#
                    .utf8)
        }
        let valid = #"{"draft":7,"element":"e1","action":"scroll_to"}"#
        let accepted = await MCPHeaderRelay.reviewVoiceCall(message(valid), access: access) { name, id, draft in
            XCTAssertEqual(name, "act")
            XCTAssertEqual(id, server.connectionID)
            XCTAssertEqual(draft, 7)
            return draft == 7
        }
        guard case .forward = accepted else { return XCTFail("Valid navigation blocked") }
        for invalid in [
            message(valid, name: "type_text"),
            message(valid.replacingOccurrences(of: "scroll_to", with: "press")),
            message(valid.replacingOccurrences(of: "7", with: "true")),
            message(valid.replacingOccurrences(of: "7", with: "0")),
            message(valid.replacingOccurrences(of: "7", with: "7.5")),
            message(#"{"draft":7,"element":"e1","action":"scroll_to","value":"hey"}"#),
            message(#"{"draft":7,"element":"e1","action":"scroll_to","approval":"other"}"#),
            message(#"{"draft":7,"action":"scroll_to"}"#),
        ] {
            let denied = await MCPHeaderRelay.reviewVoiceCall(invalid, access: access) { _, _, _ in
                XCTFail("Malformed draft reached the permission prompt")
                return true
            }
            guard case .respond = denied else { return XCTFail("Invalid navigation forwarded") }
        }
    }

    func testOnlySentDraftPicturesAreDeduplicatedAndFinalStillHasRecentHistory() {
        let access = AgentConnectorAccess(servers: [computerUse()])
        let frames = VoiceInput.FrameAccess()
        let screen = TaskScreen(app: "Example", bundleID: nil, window: "Window", focused: nil, selection: nil)
        let a = Data([255, 216, 255, 1, 255, 217])
        let b = Data([255, 216, 255, 2, 255, 217])
        func content(_ stage: VoiceInput.Stage, _ pictures: [Data]) -> [Data] {
            let snapshots = pictures.map { VoiceInput.Frame(capturedAt: 1000, screen: screen, image: $0) }
            return VoiceInput(revision: 1, text: "Read", frames: snapshots, frameAccess: frames, stage: stage)
                .content(access: access, now: 1001).pictures
        }
        XCTAssertEqual(content(.preview(1), [a]), [a])
        XCTAssertEqual(content(.preview(1), [a]), [])
        XCTAssertEqual(content(.preview(1), [a, b]), [b])
        XCTAssertEqual(content(.settled(1), [a, b]), [a, b])
        XCTAssertEqual(content(.preview(4), [b]), [b])
        frames.revoke()
        XCTAssertEqual(content(.settled(4), [b]), [])
    }

    private let projects = [
        FixtureProject(id: 17, name: "Alpha", organizationName: "Example"),
        FixtureProject(id: 29, name: "Beta", organizationName: "Example"),
    ]
    private let owner = (userID: "fixture", grantID: "grant")

    private func binding(_ scope: [FixtureProject], token: String? = "provider-fixture")
        -> FixtureGrant
    {
        .init(
            connectionID: UUID(), userID: owner.userID, grantID: owner.grantID, projects: scope,
            accessToken: token, expiresAt: Date().addingTimeInterval(300))
    }

    private func catalog(_ binding: FixtureGrant) -> ConnectorBindings {
        .init(userID: binding.userID, grantID: binding.grantID, servers: binding.mcpServers)
    }

    private func computerUse(token: String = "fixture") -> MCPServerBinding {
        MCPServerBinding(
            name: "openhoot_computer_use", displayName: "OpenHoot Computer Use",
            connectorID: .official("computer-use"),
            connectionID: UUID(),
            transport: .http(
                url: URL(string: "http://127.0.0.1:41001/openhoot_computer_use")!,
                headers: ["Authorization": "Bearer " + token]))
    }

    private func task(_ id: String = "sample") -> TaskRecord {
        var task = TaskRecord(
            id: id, seq: 1, key: "usage", origin: "user", kind: "metric", title: "Beta 昨天的人数",
            dispatchText: "正在查询", instruction: "查 Beta 昨天的人数", quote: "查 Beta 昨天的人数", repo: nil)
        task.startedAt = 1_794_989_000_000
        return task
    }

    func testLocalParentCanOnlyGrantItsLoopbackComputerUseServer() throws {
        let sessions = MCPExecutionSessions()
        let local = computerUse()
        sessions.authorizeLocal(.init(userID: "local", grantID: "local", servers: [local]))
        let access = try XCTUnwrap(sessions.begin(task()))
        XCTAssertTrue(access.valid)
        sessions.authorizeLocal(.init(userID: "other", grantID: "local", servers: [local]))
        XCTAssertFalse(access.valid)
        XCTAssertNil(sessions.begin(task()))

        let external = MCPServerBinding(
            name: local.name, displayName: local.displayName, connectorID: local.connectorID,
            connectionID: local.connectionID,
            transport: .http(url: try XCTUnwrap(URL(string: "http://example.invalid:41001/mcp")), headers: [:]))
        for servers in [[external], [local, external], catalog(binding(projects)).servers] {
            sessions.authorizeLocal(.init(userID: "local", grantID: "local", servers: servers))
            XCTAssertNil(sessions.begin(task()))
        }
    }

    func testSessionsHandOutOnlyTheSelectedServersAndOldBindingsStillDecode() throws {
        let sessions = MCPExecutionSessions()
        let org = "00000000-0000-4000-8000-000000000001"
        sessions.authorize(catalog(binding([FixtureProject(id: 29, name: "Beta", organizationID: org)])))
        let access = try XCTUnwrap(sessions.begin(task()))
        let server = try XCTUnwrap(access.servers.first)
        XCTAssertEqual(server.name, "posthog_29")
        XCTAssertEqual(server.connectorID?.rawValue, "official-posthog")
        var wire = try jsonObject(JSONEncoder().encode(server))
        XCTAssertEqual(wire.removeValue(forKey: "connectorID") as? String, "official-posthog")
        let legacy = try JSONDecoder().decode(MCPServerBinding.self, from: jsonData(wire))
        XCTAssertNil(legacy.connectorID)
        XCTAssertEqual(legacy.transport, server.transport)
        guard case .http(let url, let headers) = server.transport else {
            return XCTFail("Expected HTTP")
        }
        XCTAssertEqual(headers["Authorization"], "Bearer provider-fixture")
        XCTAssertTrue(url.absoluteString.contains("organization_id=" + org))
        XCTAssertFalse(url.absoluteString.contains("provider-fixture"))
        sessions.end(access)
        XCTAssertFalse(access.valid)
    }

    func testProjectQuestionCanContinueAcrossFourButtonPagesInAMetricTurn() throws {
        let policy = try ProductPolicy.load().execution
        let sources = try AgentConnectorConfiguration.instructions(for: .init(servers: binding(projects).mcpServers))
        XCTAssertTrue(policy.questionRules.contains("ASK:"))
        XCTAssertTrue(sources.contains("posthog_17") && sources.contains("posthog_29"))
        let reply = TaskContinuation(reason: .reply, text: "Next projects", at: 0, previous: "ASK: Which project?")
        let continued = AgentRunner.continuation(task(), reply, transcript: "", mayDefer: false, mayAsk: true)
        XCTAssertTrue(continued.contains("Use ASK:"))
        let text =
            "ASK: Which project?\n```openhoot\n{\"options\":[\"#17 Alpha\",\"#29 Alpha\",\"#37 Alpha\",\"Next projects\"]}\n```"
        guard case .ask(let question, _) = TaskReport.parse(text) else { return XCTFail("Missing project choices") }
        XCTAssertEqual(question.options, ["#17 Alpha", "#29 Alpha", "#37 Alpha", "Next projects"])
    }

    func testRevocationRevisionWithdrawalAndScopeStopOnlyTheirActiveClients() throws {
        let sessions = MCPExecutionSessions()
        let bound = binding(projects)
        sessions.authorize(catalog(bound))
        var firstTask = task()
        let first = try XCTUnwrap(sessions.begin(firstTask))
        var stopped = 0
        first.onRevoke = { stopped += 1 }
        firstTask.revision += 1
        let next = try XCTUnwrap(sessions.begin(firstTask))
        XCTAssertFalse(first.valid)
        XCTAssertEqual(stopped, 1)
        XCTAssertNil(sessions.begin(task()))
        sessions.end(first)
        XCTAssertTrue(next.valid)
        sessions.authorize(catalog(bound))
        XCTAssertTrue(next.valid)
        next.onRevoke = { stopped += 1 }
        sessions.authorize(catalog(binding([projects[1]])))
        XCTAssertFalse(next.valid)
        XCTAssertEqual(stopped, 2)
        let selection = try XCTUnwrap(sessions.begin(task()))
        XCTAssertEqual(selection.servers.map(\.name), ["posthog_29"])
        sessions.authorize(nil)
        XCTAssertFalse(selection.valid)
        XCTAssertNil(sessions.begin(task()))
        sessions.authorize(catalog(binding(projects, token: nil)))
        XCTAssertNil(sessions.begin(task()))
        sessions.authorize(catalog(bound))
        var cleanup = task()
        cleanup.cleanup = true
        XCTAssertNil(sessions.begin(cleanup))
    }

    func testUnavailableLoopbackGrantSkipsNewTasksAndRecoversForExistingOnes() throws {
        let sessions = MCPExecutionSessions()
        let loopback = computerUse()
        func publish(unavailable: Set<UUID>) {
            sessions.authorize(
                .init(
                    userID: owner.userID, grantID: owner.grantID, servers: [loopback],
                    unavailableGrants: unavailable))
        }
        publish(unavailable: [])
        let existing = try XCTUnwrap(sessions.begin(task()))
        let instructions = try AgentConnectorConfiguration.instructions(for: existing)
        XCTAssertTrue(
            instructions.contains("openhoot_computer_use reads and operates the apps on this computer")
        )
        XCTAssertTrue(instructions.contains("OpenHoot handles action reviews during tool calls."))
        publish(unavailable: [loopback.connectionID])
        XCTAssertTrue(existing.valid)
        XCTAssertNil(sessions.begin(task("during-outage")))
        publish(unavailable: [])
        XCTAssertTrue(existing.valid)
        XCTAssertEqual(sessions.begin(task("after-recovery"))?.servers, [loopback])
        sessions.authorize(nil)
        XCTAssertFalse(existing.valid)
    }

    func testInvalidProjectSetAndShorterGrantStopRunningAccess() throws {
        let sessions = MCPExecutionSessions()
        sessions.authorize(catalog(binding([projects[0], projects[0]])))
        XCTAssertNil(sessions.begin(task()))
        let bound = binding(projects)
        sessions.authorize(catalog(bound))
        let first = try XCTUnwrap(sessions.begin(task()))
        let shorter = FixtureGrant(
            connectionID: bound.connectionID, userID: bound.userID, grantID: bound.grantID,
            projects: bound.projects, accessToken: bound.accessToken,
            expiresAt: Date().addingTimeInterval(30))
        sessions.authorize(catalog(shorter))
        XCTAssertFalse(first.valid)
        let next = try XCTUnwrap(sessions.begin(task()))
        XCTAssertEqual(next.servers.compactMap(\.expiresAt), Array(repeating: shorter.expiresAt, count: projects.count))
        sessions.end(next)
    }

    func testProviderExpiryIsLocalToTheIssuedServerWhileConsentAndAccountRevocationStopTheClient() async throws {
        let sessions = MCPExecutionSessions()
        let grant = UUID()
        let local = MCPServerBinding(
            name: "local", displayName: "Local", connectionID: UUID(),
            transport: .stdio(command: "/opt/fixture", arguments: [], environment: [:]))
        func provider(_ token: String, until: Date) -> MCPServerBinding {
            MCPServerBinding(
                name: "remote", displayName: "Remote", connectionID: grant,
                transport: .http(
                    url: URL(string: "https://provider.invalid/mcp")!, headers: ["Authorization": "Bearer " + token]),
                expiresAt: until)
        }
        func publish(_ servers: [MCPServerBinding], unavailable: Set<UUID> = []) {
            sessions.authorize(
                .init(userID: owner.userID, grantID: owner.grantID, servers: servers, unavailableGrants: unavailable))
        }
        let expires = Date().addingTimeInterval(0.15)
        publish([local, provider("first-fixture", until: expires)])
        let running = try XCTUnwrap(sessions.begin(task("running")))
        var stops = 0
        running.onRevoke = { stops += 1 }
        publish([local, provider("renewed-fixture", until: .now.addingTimeInterval(300))])
        try await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow) + 0.02))
        XCTAssertTrue(running.valid)
        XCTAssertEqual(try Set(AgentConnectorConfiguration.codex(running).keys), ["mcp_servers.local"])
        XCTAssertEqual(try Set(AgentConnectorConfiguration.claude(running).keys), ["local"])
        let renewed = try XCTUnwrap(sessions.begin(task("renewed")))
        XCTAssertEqual(renewed.availableServers.map(\.name), ["local", "remote"])
        publish([local], unavailable: [grant])
        XCTAssertFalse(renewed.valid, "A still-valid issued token was withdrawn")
        XCTAssertTrue(running.valid, "Expiry without a replacement leaves unrelated work running")
        XCTAssertEqual(try XCTUnwrap(sessions.begin(task("later"))).servers.map(\.name), ["local"])
        XCTAssertEqual(stops, 0)
        publish([local])
        XCTAssertEqual(stops, 1, "Removing consent must still stop an issued client after provider expiry")
        let localOnly = try XCTUnwrap(sessions.begin(task("local-only")))
        sessions.authorize(nil)
        XCTAssertFalse(localOnly.valid)
    }

    func testRedactionRespectsOrdinarySettingsAndShortCredentialBoundaries() throws {
        let remote = MCPServerBinding(
            name: "remote", displayName: "Remote", connectionID: UUID(),
            transport: .http(
                url: URL(string: "https://docs.invalid/mcp")!,
                headers: ["Authorization": "Bearer x9", "X-Workspace": "Docs", "X-Custom": "private-fixture"]),
            plainSettings: ["X-Workspace", "Authorization"])
        let local = MCPServerBinding(
            name: "local", displayName: "Local", connectionID: UUID(),
            transport: .stdio(
                command: "/opt/fixture", arguments: [], environment: ["DEBUG": "1", "REGION": "east", "PIN": "123456"]))
        let catalog = ConnectorBindings(
            userID: owner.userID, grantID: owner.grantID, servers: [local, remote], unavailableGrants: [UUID()])
        let decoded = try JSONDecoder().decode(ConnectorBindings.self, from: JSONEncoder().encode(catalog))
        XCTAssertEqual(decoded, catalog)
        let access = AgentConnectorAccess(servers: decoded.servers)
        XCTAssertEqual(
            access.redacted("128 users, 1 debug, east, Docs, /91234567/x90?pin=123456; Bearer x9; x9; private-fixture"),
            "128 users, 1 debug, east, Docs, /91234567/x90?pin=[redacted]; [redacted]; [redacted]; [redacted]")
        XCTAssertTrue(access.hasPrivateSettings)
    }

    func testTaskCanFinishAfterItsOnlyProviderExpiresAndANewRevisionStillSupersedesIt() async throws {
        let sessions = MCPExecutionSessions()
        let expiry = Date().addingTimeInterval(0.15)
        let provider = MCPServerBinding(
            name: "remote", displayName: "Remote", connectionID: UUID(),
            transport: .http(
                url: URL(string: "https://docs.invalid/mcp")!, headers: ["Authorization": "Bearer fixture"]),
            expiresAt: expiry)
        sessions.authorize(.init(userID: owner.userID, grantID: owner.grantID, servers: [provider]))
        let finishing = try XCTUnwrap(sessions.begin(task("finishing")))
        var revision = task("changing")
        let superseded = try XCTUnwrap(sessions.begin(revision))
        try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow) + 0.02))
        sessions.authorize(
            .init(userID: owner.userID, grantID: owner.grantID, servers: [], unavailableGrants: [provider.connectionID])
        )
        XCTAssertTrue(finishing.availableServers.isEmpty)
        XCTAssertTrue(finishing.valid)
        revision.revision += 1
        XCTAssertNil(sessions.begin(revision))
        XCTAssertFalse(superseded.valid)
        XCTAssertTrue(finishing.valid)
        sessions.end(finishing)
    }

    func testParentPipeDeduplicatesSharedCredentialsAndRejectsAnInvalidReference() throws {
        let grant = catalog(binding(projects))
        let wire = try JSONEncoder().encode(grant)
        XCTAssertEqual(try JSONDecoder().decode(ConnectorBindings.self, from: wire), grant)
        XCTAssertEqual(String(decoding: wire, as: UTF8.self).components(separatedBy: "provider-fixture").count, 2)
        var corrupt = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        corrupt["indices"] = [0, 12]
        XCTAssertThrowsError(
            try JSONDecoder().decode(ConnectorBindings.self, from: JSONSerialization.data(withJSONObject: corrupt)))
    }

    func testRemoteTasksGetNoConnectorWhileLocalTasksGetEveryServer() throws {
        let sessions = MCPExecutionSessions()
        let remoteMCP = binding(projects).mcpServers
        let custom = MCPServerBinding(
            name: "files", displayName: "Files", connectorID: .custom(UUID()), connectionID: UUID(),
            transport: .stdio(command: "/fixture", arguments: [], environment: [:]))
        let catalog = ConnectorBindings(
            userID: owner.userID, grantID: owner.grantID,
            servers: remoteMCP + [custom, computerUse()])
        sessions.authorize(catalog)
        let local = try XCTUnwrap(sessions.begin(task("local-task")))
        XCTAssertEqual(local.servers, catalog.servers)
        sessions.authorize(nil)
        XCTAssertFalse(local.valid)
    }

    func testMixedCatalogRevokesOnlyIssuedServersAndAnotherOwnerStopsRuns() throws {
        let sessions = MCPExecutionSessions()
        let local = MCPServerBinding(
            name: "local", displayName: "Files", connectionID: UUID(),
            transport: .stdio(
                command: "/opt/catalog", arguments: ["two words"], environment: ["FILES_KEY": "local-secret"]))
        let direct = MCPServerBinding(
            name: "docs", displayName: "Docs", connectionID: UUID(),
            transport: .http(
                url: URL(string: "https://docs.invalid/mcp")!, headers: ["Authorization": "Bearer docs-secret"]))
        func bindings(_ servers: [MCPServerBinding]) -> ConnectorBindings {
            .init(userID: owner.userID, grantID: owner.grantID, servers: servers)
        }
        sessions.authorize(bindings([local]))
        let first = try XCTUnwrap(sessions.begin(task("first")))
        sessions.authorize(bindings([local, direct]))
        XCTAssertTrue(first.valid)
        let second = try XCTUnwrap(sessions.begin(task("second")))
        XCTAssertEqual(second.servers.map(\.name), ["local", "docs"])
        for config in try [AgentConnectorConfiguration.codex(second), AgentConnectorConfiguration.claude(second)] {
            let isCodex = config["mcp_servers.local"] != nil
            let localConfig = try XCTUnwrap(config[isCodex ? "mcp_servers.local" : "local"] as? [String: Any])
            XCTAssertEqual(localConfig["env"] as? [String: String], ["FILES_KEY": "local-secret"])
            let httpConfig = try XCTUnwrap(config[isCodex ? "mcp_servers.docs" : "docs"] as? [String: Any])
            XCTAssertEqual(
                httpConfig[isCodex ? "http_headers" : "headers"] as? [String: String],
                ["Authorization": "Bearer docs-secret"])
        }
        XCTAssertEqual(second.redacted("local-secret and docs-secret"), "[redacted] and [redacted]")
        let directory = try AgentConnectorConfiguration.instructions(for: second)
        for privateValue in ["local-secret", "docs-secret", "docs.invalid", "/opt/catalog"] {
            XCTAssertFalse(directory.contains(privateValue))
        }
        sessions.authorize(bindings([local]))
        XCTAssertFalse(second.valid)
        XCTAssertTrue(first.valid)
        // Another owner's connections end every run that holds the previous owner's.
        sessions.authorize(.init(userID: owner.userID, grantID: "other", servers: [local]))
        XCTAssertFalse(first.valid)
        XCTAssertEqual(sessions.begin(task("third"))?.servers.map(\.name), ["local"])
    }

    func testClaudeOnlyConfiguresTheEnabledTaskServers() async throws {
        let required = MCPServerBinding(
            name: "required", displayName: "Required", connectionID: UUID(),
            transport: .stdio(command: "/fixture", arguments: [], environment: [:]))
        let access = AgentConnectorAccess(servers: [required])
        var requests: [String] = []
        let added = try await AgentConnectorConfiguration.connectClaude(access: access, relay: nil) { request in
            requests.append(try XCTUnwrap(request["subtype"] as? String))
            guard let servers = request["servers"] as? [String: Any] else { return [:] }
            XCTAssertEqual(Array(servers.keys), ["required"])
            return ["added": ["required"]]
        }
        XCTAssertEqual(requests, ["initialize", "mcp_set_servers"])
        XCTAssertEqual(added, ["required"])
    }

    func testCodexAppsCallsKeepTheirServerWithoutClaimingTheOpenHootGitHubConnection() throws {
        let github = FixtureAccount(
            id: UUID(), login: "fixture", expiresAt: nil, token: "fixture-token"
        ).server
        var calls: [ExecutorToolCall] = []
        let trace = ConnectorCallTrace(
            access: AgentConnectorAccess(servers: [github]), environment: [:],
            revision: 1, executionID: "test", executor: "codex"
        ) { calls.append($0) }
        trace.configured([github.name])
        trace.codex(
            method: "item/completed",
            item: [
                "type": "mcpToolCall", "id": "apps",
                "server": "codex_apps", "tool": "github.search_installed_repositories_v2", "status": "completed",
            ])
        let summary = try XCTUnwrap(calls.last?.summary)
        XCTAssertEqual(summary.server, "codex_apps")
        XCTAssertEqual(summary.kind, .tool)
        XCTAssertNil(summary.connectorID)
        XCTAssertNil(summary.connectionID)
    }

    func testToolContentPreservesStructureAndRedactsSecretsBeforeBothStores() throws {
        let server = FixtureAccount(
            id: UUID(), login: "fixture", expiresAt: nil, token: "saved-fixture-pat"
        ).server
        var calls: [ExecutorToolCall] = []
        let trace = ConnectorCallTrace(
            access: AgentConnectorAccess(servers: [server]),
            environment: ["DEMO_API_KEY": "environment-fixture"], revision: 2, executionID: "test", executor: "claude"
        ) {
            calls.append($0)
        }
        trace.configured([server.name])
        trace.claude([
            "type": "assistant",
            "message": [
                "content": [
                    [
                        "type": "tool_use", "id": "first",
                        "name": "mcp__openhoot_github__get_me", "input": ["count": 7, "secret": "field-fixture"],
                    ]
                ]
            ],
        ])
        trace.claude([
            "type": "user",
            "message": [
                "content": [
                    [
                        "type": "tool_result", "tool_use_id": "first", "is_error": true,
                        "content": [
                            [
                                "type": "text",
                                "text":
                                    #"{"password":"nested-fixture","body":"saved-fixture-pat environment-fixture"}"#,
                            ],
                            ["type": "image", "mimeType": "image/png", "data": "binary-fixture"],
                        ],
                    ]
                ]
            ],
        ])
        XCTAssertEqual(calls.map(\.summary.state), [.started, .failed])
        XCTAssertEqual(calls.first?.summary.id, calls.last?.summary.id)
        XCTAssertTrue(calls.last?.input?.contains("7") == true)
        let record = String(decoding: try JSONEncoder().encode(calls), as: UTF8.self)
        for secret in ["saved-fixture-pat", "environment-fixture", "nested-fixture", "field-fixture", "binary-fixture"]
        {
            XCTAssertFalse(record.contains(secret))
        }
        XCTAssertTrue(record.contains("[redacted]"))
    }

    func testInterruptedCommandsKeepTheirReportedOutputAndRedactAcrossDeltaBoundaries() {
        var calls: [ExecutorToolCall] = []
        let trace = ConnectorCallTrace(
            access: nil, environment: ["LOCAL_API_KEY": "fixture-secret"],
            revision: 1, executionID: "run", executor: "codex"
        ) { calls.append($0) }
        let start: [String: Any] = ["id": "command", "type": "commandExecution", "command": "example"]
        XCTAssertTrue(trace.codexNotification(method: "item/started", params: ["item": start]))
        for delta in ["output: fixture-", "secret"] {
            XCTAssertTrue(
                trace.codexNotification(
                    method: "item/commandExecution/outputDelta",
                    params: ["itemId": "command", "delta": delta]))
        }
        trace.finish()
        XCTAssertEqual(calls.map(\.summary.state), [.started, .unconfirmed])
        XCTAssertEqual(calls.last?.output, "output: [redacted]")
    }

    func testShortEnvironmentSecretsPreserveIdentifiersInTaskHistoryAndJournal() throws {
        let environment = ["FIXTURE_API_KEY": "p7", "DEMO_TOKEN": "123"]
        let command = "echo /tmp/p7_file p70 91234 中文p7 p7, 123."
        let expected = "echo /tmp/p7_file p70 91234 中文p7 [redacted], [redacted]."
        var calls: [ExecutorToolCall] = []
        let trace = ConnectorCallTrace(
            access: nil, environment: environment, revision: 1,
            executionID: "run", executor: "codex"
        ) { calls.append($0) }
        trace.codex(
            method: "item/completed",
            item: [
                "id": "tool", "type": "commandExecution",
                "command": command, "aggregatedOutput": command, "status": "completed",
            ])
        let call = try XCTUnwrap(calls.first)
        XCTAssertEqual(call.summary.label, expected)
        XCTAssertEqual(call.output, expected)
        let input = try XCTUnwrap(call.input)
        XCTAssertEqual(try jsonObject(Data(input.utf8))["command"] as? String, expected)

        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try XCTUnwrap(
            RequestTrace.write(
                home: home, environment: environment, name: "executor-tool-call",
                payload: ["toolOutput": call.output ?? ""]))
        let saved = try jsonObject(Data(contentsOf: URL(fileURLWithPath: file)))
        XCTAssertEqual(saved["toolOutput"] as? String, expected)
    }

    func testConnectorTraceIgnoresOtherServersAndLeavesMissingOutcomesUnconfirmed() {
        let server = FixtureAccount(
            id: UUID(), login: "fixture", expiresAt: nil, token: "github-fixture"
        ).server
        var calls: [ExecutorToolCall] = []
        let trace = ConnectorCallTrace(
            access: AgentConnectorAccess(servers: [server]), environment: [:], revision: 1,
            executionID: "run", executor: "codex"
        ) { if $0.summary.kind == .mcp { calls.append($0) } }
        trace.configured([server.name])
        trace.codex(
            method: "item/completed",
            item: [
                "type": "mcpToolCall", "id": "other",
                "server": "other_github", "tool": "list_issues", "status": "completed",
            ])
        trace.claude([
            "type": "assistant",
            "message": [
                "content": [
                    ["type": "text", "text": "called mcp__openhoot_github__get_me"],
                    ["type": "tool_use", "id": "other", "name": "mcp__other_github__get_me"],
                ]
            ],
        ])
        XCTAssertTrue(calls.isEmpty)
        trace.claude([
            "type": "assistant",
            "message": [
                "content": [
                    ["type": "tool_use", "id": "private-call-id", "name": "mcp__openhoot_github__github-fixture"]
                ]
            ],
        ])
        trace.claude(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "other"]]]])
        trace.finish()
        XCTAssertEqual(calls.map { $0.summary.state.rawValue }, ["started", "unconfirmed"])
        XCTAssertEqual(calls.map { $0.summary.tool }, ["[redacted]", "[redacted]"])
        XCTAssertTrue(calls.allSatisfy { $0.summary.id != "private-call-id" })
        let completion: [String: Any] = [
            "type": "mcpToolCall", "id": "codex-call", "server": server.name,
            "tool": "get_me", "status": "completed", "result": ["isError": true],
        ]
        trace.codex(method: "item/completed", item: completion)
        trace.codex(method: "item/completed", item: completion)
        XCTAssertEqual(calls.map { $0.summary.state.rawValue }, ["started", "unconfirmed", "failed"])
    }
}
