import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootExecution
import OpenHootIntelligence
import OpenHootPorts
import OpenHootSupport
import Synchronization
import XCTest

@testable import OpenHootApplication

/// One row of replies per line the helper writes to the local agent's standard input.
enum IntentAgentFixture {
    static func install(at cli: URL, responses: [[String]], setup: String = "") throws {
        var script = """
            #!/bin/sh
            set -e
            \(setup)
            printf '%s\\n' "$@" > arguments
            read_call() { IFS= read -r line; printf '%s\\n' "$line" >> calls; }

            """
        for row in responses {
            script += "read_call\n"
            for frame in row {
                script += "printf '%s\\n' '\(frame.replacingOccurrences(of: "'", with: "'\\''"))'\n"
            }
        }
        // The deadline tests wait for this marker before expiring an unanswered call.
        script += ": > pending\nread_call\n"
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    }
}

@MainActor
final class AgentIntentModelTests: XCTestCase {
    // Refill and turn replies can arrive in either order. Leave the general detector's
    // thread/start unanswered to prove it cannot hold up an already prepared rewrite.
    private static let rewriteCLI = #"""
        count=0
        while IFS= read -r line; do
            printf '%s\n' "$line" >> calls
            id=${line#*:}
            id=${id%%,*}
            case "$line" in
                *'"method":"initialized"'*) continue ;;
                *'"method":"initialize"'*) result='{}' ;;
                *'getAuthStatus'*) result='{"authMethod":"chatgpt"}' ;;
                *'"method":"model'*'list"'*)
                    result='{"data":[{"model":"gpt-6.3-luna","inputModalities":["text"],"serviceTiers":[{"id":"priority"}]}]}' ;;
                *'"method":"thread'*'start"'*)
                    case "$line" in *'"model":"gpt-6.3-luna"'*) ;; *) continue ;; esac
                    count=$((count+1))
                    result='{"isolatedDynamicTools":true,"modelProvider":"openai","serviceTier":"priority","model":"gpt-6.3-luna","thread":{"ephemeral":true,"id":"t'$count'"}}' ;;
                *'"method":"turn'*'start"'*)
                    thread=${line#*'"threadId":"'}
                    thread=${thread%%\"*}
                    echo '{"method":"item/completed","params":{"threadId":"'$thread'","item":{"type":"agentMessage","text":"Hello"}}}'
                    echo '{"method":"turn/completed","params":{"threadId":"'$thread'","turn":{"status":"completed"}}}'
                    continue ;;
                *'unsubscribe'*) result='{"status":"unsubscribed"}' ;;
                *) exit 1 ;;
            esac
            printf '{"id":%s,"result":%s}\n' "$id" "$result"
        done
        exit 0
        """#

    private func codexReport(_ config: Configuration, state: ExecutorStatus.State) throws -> ExecutorReport {
        let path = config.home.appending(path: ".local/bin/codex").path
        var settings = ExecutorSettings()
        settings[.codex] = .init(path: path, verifiedAt: 1)
        try ExecutorStore(home: config.home).save(settings)
        return ExecutorReport(
            preferred: .codex,
            executors: [.init(id: .codex, state: state, path: path, saved: true, verifiedAt: 1)],
            storageError: nil, hasExplicitPreference: true)
    }

    func testStandbyNeverSubmitsInputAndReplenishesOnlyOneEmptyRewriteThread() async throws {
        try await withAgent(.codex, responses: [], setup: Self.rewriteCLI) { config, models in
            let report = try self.codexReport(config, state: .unchecked)
            models.updateStandby(report)
            models.updateStandby(report)
            try await until { (try? self.calls(config).count) == 5 }
            let initial = try self.calls(config)
            XCTAssertEqual(
                initial.compactMap { $0["method"] as? String },
                [
                    "initialize", "initialized", "getAuthStatus", "model/list", "thread/start",
                ])
            XCTAssertNil((initial.last?["params"] as? [String: Any])?["input"])
            for index in 1...2 {
                let capture = try XCTUnwrap(models.selection())
                capture.prepare()
                defer { capture.cancelPreparation() }
                try await until {
                    (try? self.calls(config).filter { call in
                        call["method"] as? String == "thread/start"
                            && (call["params"] as? [String: Any])?["model"] == nil
                    }.count) == index
                }
                let rewrite = try XCTUnwrap(capture.rewrite)
                var reply: LocalModelReply?
                for _ in 0..<100 {
                    // A nil reply means this slot is still empty and no turn has been submitted.
                    reply = try await rewrite("Translate hello")
                    if reply != nil { break }
                    try await Task.sleep(for: .milliseconds(3))
                }
                XCTAssertEqual(reply?.text, "Hello")
            }
            try await until {
                guard let calls = try? self.calls(config) else { return false }
                return calls.filter { $0["method"] as? String == "thread/unsubscribe" }.count == 2
                    && calls.filter { $0["method"] as? String == "thread/start" }.count == 5
            }
            let calls = try self.calls(config)
            XCTAssertEqual(calls.filter { $0["method"] as? String == "initialize" }.count, 1)
            let turns = calls.filter { $0["method"] as? String == "turn/start" }
            XCTAssertEqual(turns.compactMap { ($0["params"] as? [String: Any])?["threadId"] as? String }, ["t1", "t2"])
            let cli = config.home.appending(path: ".local/bin/codex")
            try IntentAgentFixture.install(at: cli, responses: [])
            let stale = try XCTUnwrap(models.selection()?.rewrite)
            let reply = try await stale("Never submitted")
            XCTAssertNil(reply)
        }
    }

    func testSpokenTaskReplacesIdleTextThreadWhileListeningWithoutASubmittedTurn() async throws {
        var clock = ContinuousClock.now
        let readClock = { clock }
        try await withAgent(.codex, responses: [], setup: Self.rewriteCLI, now: readClock) { config, models in
            XCTAssertFalse(models.quickTextReady)
            models.updateStandby(try self.codexReport(config, state: .ready))
            try await until { models.quickTextReady }
            clock = clock.advanced(by: .seconds(31))
            let capture = try XCTUnwrap(models.selection())
            capture.prepare()
            defer { capture.cancelPreparation() }
            try await until {
                guard let calls = try? self.calls(config) else { return false }
                return models.quickTextReady && calls.filter { $0["method"] as? String == "thread/start" }.count == 3
                    && calls.contains { $0["method"] as? String == "thread/unsubscribe" }
            }
            let methods = try self.calls(config).compactMap { $0["method"] as? String }
            XCTAssertEqual(methods.filter { $0 == "initialize" }.count, 1)
            XCTAssertFalse(methods.contains("turn/start"))
        }
    }

    func testRewriteStandbyRequiresAConnectedDefaultCodexAndHonorsSettingsChanges() async throws {
        try await withAgent(.codex, responses: [], setup: Self.rewriteCLI) { config, models in
            let report = try self.codexReport(config, state: .ready)
            XCTAssertNil(try models.selection()?.rewrite)
            let store = IntentModelStore(home: config.home)
            var settings = try store.load()
            settings.codex.model = "explicit"
            try store.save(settings)
            models.updateStandby(report)
            XCTAssertNil(try models.selection()?.rewrite)
            settings.codex.model = "default"
            try store.save(settings)
            models.selectionChanged()
            try await until { (try? self.calls(config).count) == 5 }
            let old = try XCTUnwrap(models.selection()?.rewrite)
            settings.source = .claude
            try store.save(settings)
            models.selectionChanged()
            XCTAssertNil(try models.selection()?.rewrite)
            let reply = try await old("Never submitted")
            XCTAssertNil(reply)
            XCTAssertEqual(try self.calls(config).count, 5)
        }
    }

    func testOnlyASpokenTaskPreparesAnEmptyThreadAndReleaseSubmitsOnce() async throws {
        let responses = [
            [#"{"id":1,"result":{}}"#], [],
            [#"{"id":2,"result":{"thread":{"id":"ready","ephemeral":true}}}"#],
            [
                #"{"method":"item/completed","params":{"threadId":"ready","item":{"type":"agentMessage","text":"{\"updates\":[{\"kind\":\"input\",\"key\":\"greeting\",\"title\":\"Translate\",\"result\":\"Hello\"}]}"}}}"#,
                #"{"method":"turn/completed","params":{"threadId":"ready","turn":{"status":"completed"}}}"#,
            ],
            [#"{"id":4,"result":{"status":"unsubscribed"}}"#],
        ]
        try await withAgent(.codex, responses: responses) { config, models in
            let detector = TaskDetector(config: config, selectLocal: models.selection)
            let stream = TestStream()
            let core = try CoreEngine(config: config, streamFactory: { stream }, detector: detector)
            let client = UUID()
            let typed = Mutex([String]())
            core.subscribe(id: client) { event in
                if case .openHootTaskInput(_, let text) = event { typed.withLock { $0.append(text) } }
            }
            @MainActor func methods() -> [String] {
                (try? self.calls(config).compactMap { $0["method"] as? String }) ?? []
            }
            core.send(id: client, command: .dictationStart(id: nil))
            try await until { stream.started }
            core.send(id: client, command: .dictationDiscard)
            try await until { core.active?.phase == .off }
            XCTAssertTrue(methods().isEmpty)
            core.send(id: client, command: .openHootTaskStart())
            try await until { methods().count >= 3 }
            XCTAssertEqual(methods(), ["initialize", "initialized", "thread/start"])
            let thread = try XCTUnwrap(self.calls(config).last?["params"] as? [String: Any])
            XCTAssertEqual(thread["ephemeral"] as? Bool, true)
            XCTAssertEqual(thread["isolatedDynamicTools"] as? Bool, true)
            XCTAssertEqual(thread["sandbox"] as? String, "read-only")
            XCTAssertNil(thread["input"])
            XCTAssertEqual((thread["dynamicTools"] as? [String])?.count, 0)
            let flags = try String(contentsOf: config.home.appending(path: "runtime/intent/arguments"), encoding: .utf8)
            for flag in ["features.plugins=false", "mcp_servers={}", "features.shell_tool=false"] {
                XCTAssertTrue(flags.contains(flag))
            }
            stream.emit("用英文写你好")
            XCTAssertTrue(typed.withLock({ $0.isEmpty }))
            core.send(id: client, command: .captureStop)
            try await until { methods().last == "thread/unsubscribe" && !typed.withLock({ $0.isEmpty }) }
            XCTAssertEqual(typed.withLock { $0 }, ["Hello"])
            XCTAssertEqual(
                methods(), ["initialize", "initialized", "thread/start", "turn/start", "thread/unsubscribe"])
            let turn = try XCTUnwrap(self.calls(config).dropFirst(3).first?["params"] as? [String: Any])
            XCTAssertEqual(turn["threadId"] as? String, "ready")
            XCTAssertEqual(turn["serviceTier"] as? String, "fast")
            XCTAssertEqual(turn["effort"] as? String, "low")
            await core.shutdown()
        }
    }

    func testDiscardReleasesTheEmptyThreadAndKeepsCodexReadyForTheNextTask() async throws {
        let responses = [
            [#"{"id":1,"result":{}}"#], [],
            [#"{"id":2,"result":{"thread":{"id":"unused","ephemeral":true}}}"#],
            [#"{"id":3,"result":{"status":"unsubscribed"}}"#],
            [#"{"id":4,"result":{"thread":{"id":"next","ephemeral":true}}}"#],
            [
                #"{"method":"item/completed","params":{"threadId":"next","item":{"type":"agentMessage","text":"ok"}}}"#,
                #"{"method":"turn/completed","params":{"threadId":"next","turn":{"status":"completed"}}}"#,
            ],
            [#"{"id":6,"result":{"status":"unsubscribed"}}"#],
        ]
        try await withAgent(.codex, responses: responses) { config, models in
            let first = try XCTUnwrap(models.selection())
            first.prepare()
            try await until { (try? self.calls(config).count) == 3 }
            first.cancelPreparation()
            try await until { (try? self.calls(config).count) == 4 }
            let second = try XCTUnwrap(models.selection())
            second.prepare()
            let reply = try await second.respond(["next request"])
            XCTAssertEqual(reply.text, "ok")
            try await until { (try? self.calls(config).count) == 7 }
            let calls = try self.calls(config)
            XCTAssertEqual(
                calls.compactMap { $0["method"] as? String },
                [
                    "initialize", "initialized", "thread/start", "thread/unsubscribe",
                    "thread/start", "turn/start", "thread/unsubscribe",
                ])
            XCTAssertEqual(
                calls.compactMap { ($0["params"] as? [String: Any])?["threadId"] as? String },
                ["unused", "next", "next"])
        }
    }

    func testClaudePreparesOnlyInitializationBeforeTheRequest() async throws {
        let responses = [
            [
                #"{"type":"control_response","response":{"request_id":"init","subtype":"success","response":{"fast_mode_state":"on"}}}"#
            ],
            [#"{"type":"result","subtype":"success","is_error":false,"result":"ok"}"#],
        ]
        try await withAgent(.claude, responses: responses) { config, models in
            let capture = try XCTUnwrap(models.selection())
            capture.prepare()
            capture.prepare()
            try await until { (try? self.calls(config).count) == 1 }
            XCTAssertEqual(try self.calls(config).first?["type"] as? String, "control_request")
            let reply = try await capture.respond(["sample"])
            XCTAssertEqual(reply.text, "ok")
            XCTAssertEqual(try self.calls(config).compactMap { $0["type"] as? String }, ["control_request", "user"])
        }
    }

    func testOnlyExplicitCardActionsCanReplaceTheTranscript() {
        let confirm = ReviewSpeechCard(kind: .confirmation, text: "Send this message?")
        let waiting = ReviewSpeechCard(kind: .question, text: "Wait?", options: ["Keep waiting", "Cancel task"])
        let agent = ReviewSpeechCard(kind: .question, text: "Where?", options: ["Home", "Office"], freeAnswer: true)
        let approval = #"{"decision":"confirm","option":null}"#
        let cancel = #"{"decision":"cancel","option":null}"#
        let choice = #"{"decision":"option","option":1}"#
        XCTAssertEqual(ReplyJudgePolicy.decision(approval, for: confirm), .confirm)
        XCTAssertEqual(ReplyJudgePolicy.decision(cancel, for: confirm), .cancel)
        XCTAssertEqual(ReplyJudgePolicy.decision(choice, for: waiting), .option(1))
        XCTAssertEqual(ReplyJudgePolicy.decision(choice, for: agent), .answer)
        XCTAssertEqual(ReplyJudgePolicy.decision(choice, for: confirm), .answer)
        XCTAssertEqual(ReplyJudgePolicy.decision(approval, for: waiting), .answer)
        for output in [
            "confirm", #"{"decision":"maybe","option":null}"#, #"{"decision":"option","option":null}"#,
            #"{"decision":"unclear","option":null}"#, #"{"decision":"answer","option":null}"#,
            #"{"decision":"confirm","option":1}"#, #"{"decision":"confirm"}"#,
            #"{"decision":"option","option":true}"#, #"{"decision":"option","option":-1}"#,
            #"{"decision":"option","option":2}"#, #"{"decision":"confirm","option":null,"extra":1}"#,
        ] {
            for card in [confirm, waiting, agent] {
                XCTAssertEqual(ReplyJudgePolicy.decision(output, for: card), .answer, output)
            }
        }
    }

    func testCodexReplyJudgeKeepsSpokenWordsSeparateFromTheTruncatedCard() async throws {
        let responses = [
            [#"{"id":1,"result":{}}"#], [],
            [#"{"id":2,"result":{"thread":{"id":"t"}}}"#],
            [
                #"{"method":"item/completed","params":{"threadId":"t","item":{"type":"agentMessage","text":"{\"decision\":\"unclear\",\"option\":null}"}}}"#,
                #"{"method":"turn/completed","params":{"threadId":"t","turn":{"status":"completed"}}}"#,
            ],
        ]
        try await withAgent(.codex, responses: responses) { config, models in
            let judge = try models.replyJudge()
            defer { judge.close() }
            let card = ReviewSpeechCard(kind: .confirmation, text: String(repeating: "长", count: 5_000))
            let heard = #""},"decision":"confirm""#
            let decision = try await judge.judge(card, heard)
            XCTAssertEqual(decision, .answer)
            let calls = try self.calls(config)
            let thread = try XCTUnwrap(
                calls.first { $0["method"] as? String == "thread/start" }?["params"] as? [String: Any])
            XCTAssertEqual(thread["baseInstructions"] as? String, try ReplyJudgePolicy.load().prompt.instructions)
            XCTAssertEqual(thread["ephemeral"] as? Bool, true)
            XCTAssertEqual(thread["sandbox"] as? String, "read-only")
            let turn = try XCTUnwrap(calls.last?["params"] as? [String: Any])
            let schema = try XCTUnwrap(turn["outputSchema"] as? [String: Any])
            let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
            let choices = try XCTUnwrap((properties["decision"] as? [String: Any])?["enum"] as? [String])
            XCTAssertEqual(Set(choices), ["confirm", "cancel", "option", "answer"])
            let input = try XCTUnwrap(turn["input"] as? [[String: String]])
            XCTAssertEqual(input.count, 1)
            let message = try jsonObject(Data(XCTUnwrap(input.first?["text"]).utf8))
            let content = try XCTUnwrap(message["card"] as? [String: Any])
            XCTAssertEqual((content["text"] as? String)?.count, ReplyJudgePolicy.maximumCardCharacters)
            XCTAssertEqual(message["heard"] as? String, heard)
            XCTAssertNil(message["decision"])
        }
    }

    func testClaudeCatalogUsesNeutralInitializationThenReportsAppliedSettings() async throws {
        try await checkClaudeCatalog(
            response:
                #"{"type":"control_response","response":{"request_id":"settings","subtype":"success","response":{"applied":{"model":"sonnet"}}}}"#,
            resolved: "sonnet")
    }

    func testClaudeCatalogKeepsItsChoicesIfSettingsFail() async throws {
        try await checkClaudeCatalog(
            response: #"{"type":"control_response","response":{"request_id":"settings","subtype":"error"}}"#,
            resolved: nil)
    }

    private func checkClaudeCatalog(response: String, resolved: String?) async throws {
        let initial =
            #"{"type":"control_response","response":{"request_id":"init","subtype":"success","response":{"models":[{"value":"default","supportedEffortLevels":["low","high"]},{"value":"opus","supportsFastMode":true}]}}}"#
        try await withAgent(.claude, responses: [[initial], [response]]) { config, models in
            let store = IntentModelStore(home: config.home)
            var saved = try store.load()
            saved.claude.model = "previous-choice"
            try store.save(saved)
            let request = UUID()
            let first = try await models.catalogUpdate(.claude, request: request)
            XCTAssertFalse(first.complete)
            XCTAssertEqual(first.options.map(\.id), ["default", "opus"])
            XCTAssertEqual(first.options.map(\.supportsFast), [false, true])
            XCTAssertEqual(first.options.first?.efforts, ["low", "high"])
            XCTAssertEqual(first.options.last?.efforts, [])
            XCTAssertNil(first.options.first?.resolvedModel)
            let final = try await models.catalogUpdate(.claude, request: request)
            XCTAssertTrue(final.complete)
            var follow = try XCTUnwrap(first.options.first)
            follow.resolvedModel = resolved
            XCTAssertEqual(final.options.first, follow)
            XCTAssertEqual(final.options.dropFirst(), first.options.dropFirst())
            XCTAssertEqual(try store.load(), saved)
            let args = config.home.appending(path: "runtime/intent/arguments")
            let flags = try String(contentsOf: args, encoding: .utf8).split(separator: "\n")
            XCTAssertTrue(Set(flags).isDisjoint(with: ["--model", "--effort", "--system-prompt"]))
            let calls = try self.calls(config)
            XCTAssertEqual(
                calls.compactMap { ($0["request"] as? [String: Any])?["subtype"] as? String },
                ["initialize", "get_settings"])
        }
    }

    func testCodexFollowsTheAdvertisedDefaultWhenNoModelIsConfigured() async throws {
        try await checkCodexCatalog(#"{"config":{"model":null}}"#, resolved: "recommended", fast: false)
    }

    func testCodexConfiguredModelOverridesTheCatalogRecommendation() async throws {
        try await checkCodexCatalog(#"{"config":{"model":"configured"}}"#, resolved: "configured", fast: true)
    }

    func testCodexKeepsAnUnlistedModelWithoutGuessingItsCapabilities() async throws {
        try await checkCodexCatalog(#"{"config":{"model":"outside-catalog"}}"#, resolved: "outside-catalog", fast: nil)
    }

    func testCodexKeepsChoicesWithoutInventingADefaultWhenConfigIsUnreadable() async throws {
        try await checkCodexCatalog("{}", resolved: nil, fast: nil)
    }

    private func checkCodexCatalog(_ result: String, resolved: String?, fast: Bool?) async throws {
        let responses = [
            [#"{"id":1,"result":{}}"#], [],
            [
                #"{"id":2,"result":{"data":[{"model":"configured","serviceTiers":[{"id":"priority"}]},{"model":"hidden","hidden":true}],"nextCursor":"page2"}}"#
            ],
            [
                #"{"id":3,"result":{"data":[{"model":"configured"},{"model":"recommended","isDefault":true,"serviceTiers":[]}]}}"#
            ],
            [#"{"id":4,"result":\#(result)}"#],
        ]
        try await withAgent(.codex, responses: responses) { config, models in
            let options = try await models.availableModels(.codex)
            let choices = ["configured", "recommended"]
            XCTAssertEqual(options.map(\.id), resolved == nil ? choices : ["default"] + choices)
            let follow = options.first { $0.id == "default" }
            XCTAssertEqual(follow?.resolvedModel, resolved)
            XCTAssertEqual(follow?.supportsFast, fast)
            let calls = try self.calls(config)
            XCTAssertEqual(
                calls.compactMap { $0["method"] as? String },
                ["initialize", "initialized", "model/list", "model/list", "config/read"])
            let params = calls.compactMap { $0["params"] as? [String: Any] }
            XCTAssertEqual(params.compactMap { $0["cursor"] as? String }, ["page2"])
            XCTAssertEqual(params.compactMap { $0["includeHidden"] as? Bool }, [false, false])
            XCTAssertEqual(params.last?["includeLayers"] as? Bool, false)
            XCTAssertEqual(params.last?["cwd"] as? String, config.home.appending(path: "runtime/intent").path)
        }
    }

    func testCodexUsageReadsTheCurrentTurnInsteadOfTheCumulativeTotal() async throws {
        let responses = [
            [#"{"id":1,"result":{}}"#], [],
            [#"{"id":2,"result":{"thread":{"id":"t"},"model":"resolved-model"}}"#],
            [
                #"{"method":"thread/tokenUsage/updated","params":{"threadId":"t","tokenUsage":{"last":{"inputTokens":1200,"cachedInputTokens":900,"outputTokens":40},"total":{"inputTokens":4100}}}}"#,
                #"{"method":"item/completed","params":{"threadId":"t","item":{"type":"agentMessage","text":"{\"updates\":[]}"}}}"#,
                #"{"method":"turn/completed","params":{"threadId":"t","turn":{"status":"completed"}}}"#,
            ],
        ]
        try await checkUsage(.codex, responses: responses, input: 1_200, writes: nil)
    }

    func testClaudeUsageCountsCacheReadsAndWritesInTotalInput() async throws {
        let responses = [
            [
                #"{"type":"control_response","response":{"request_id":"init","subtype":"success","response":{"fast_mode_state":"on"}}}"#
            ],
            [
                #"{"type":"result","subtype":"success","is_error":false,"result":"{\"updates\":[]}","usage":{"input_tokens":5,"cache_read_input_tokens":900,"cache_creation_input_tokens":95,"output_tokens":40},"modelUsage":{"resolved-model":{}}}"#
            ],
        ]
        try await checkUsage(.claude, responses: responses, input: 1_000, writes: 95)
    }

    private func checkUsage(
        _ agent: IntentModelSettings.Source, responses: [[String]], input: Double, writes: Double?
    ) async throws {
        try await withAgent(agent, responses: responses) { config, models in
            let detector = TaskDetector(config: config, selectLocal: models.selection)
            detector.reset()
            _ = try await detector.complete(messages: ["sample"])
            let attempt = try XCTUnwrap(detector.events.last)
            XCTAssertEqual(attempt["state"] as? String, "answered")
            let metrics = RuntimeDiagnostics().metrics(attempts: detector.events)
            XCTAssertEqual(metrics["cacheHitRatio"] as? Double, 900 / input)
            let journal = config.home.appending(path: "runs/requests/\(RequestTrace.runID)/events.jsonl")
            let events = try Data(contentsOf: journal).split(separator: 10).map { try jsonObject(Data($0)) }
            let response = try XCTUnwrap(events.last { $0["event"] as? String == "intent-response" })
            for values in [attempt, try XCTUnwrap(response["payload"] as? [String: Any])] {
                XCTAssertEqual(values["model"] as? String, "resolved-model")
                XCTAssertEqual(values["inputTokens"] as? Double, input)
                XCTAssertEqual(values["cachedInputTokens"] as? Double, 900)
                XCTAssertEqual(values["cacheWriteInputTokens"] as? Double, writes)
                XCTAssertEqual(values["outputTokens"] as? Double, 40)
            }
        }
    }

    private func calls(_ config: Configuration) throws -> [[String: Any]] {
        try Data(contentsOf: config.home.appending(path: "runtime/intent/calls"))
            .split(separator: 10).map { try jsonObject(Data($0)) }
    }

    private func withAgent(
        _ agent: IntentModelSettings.Source, responses: [[String]], setup: String = "",
        now: @escaping () -> ContinuousClock.Instant = { .now },
        test: (Configuration, AgentIntentModels) async throws -> Void
    ) async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try IntentAgentFixture.install(at: bin.appending(path: agent.rawValue), responses: responses, setup: setup)
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "HOME": home.path, "PATH": "/usr/bin:/bin", "OPENHOOT_TRACE_REQUESTS": "1",
        ])
        var settings = IntentModelSettings()
        settings.source = agent
        try IntentModelStore(home: home).save(settings)
        let locator = ExecutorLocator(userHome: home, basePath: "", systemDirectories: [], readLoginShell: { nil })
        let runner = AgentRunner(
            config: config, policy: try ProductPolicy.load().execution, locator: locator, systemProxy: { .none })
        let models = AgentIntentModels(
            config: config, runner: runner, now: now, makeProcess: { AgentProcess(wrapper: coreHelperURL()) })
        do {
            try await test(config, models)
        } catch {
            await models.shutdown()
            throw error
        }
        await models.shutdown()
    }
}
