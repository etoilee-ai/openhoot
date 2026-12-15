import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootPorts
import XCTest

@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootExecution
@testable import OpenHootSupport

/// A woken task continues its agent conversation: Claude Code keeps its session and reopens it with
/// `--resume`, Codex reopens its thread with `thread/resume`, and a conversation that cannot be
/// reopened starts afresh with what the agent reported before (docs/design/core/async-tasks.md).
/// The agents are shell scripts; nothing reaches a model.
final class AsyncTaskExecutorTests: XCTestCase {
    private var home: URL!
    private var bin: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-async-\(UUID().uuidString)")
        bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func line(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func script(_ name: String, _ source: String) throws {
        let file = bin.appendingPathComponent(name)
        try source.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }

    @MainActor
    private func runner(timeoutMS: String = "5000") throws -> AgentRunner {
        let config = try Configuration(environment: [
            "OPENHOOT_HOME": home.path, "PATH": bin.path + ":/usr/bin:/bin",
            "OPENHOOT_EXECUTOR_TIMEOUT_MS": timeoutMS,
        ])
        let wrapper = coreHelperURL()
        return AgentRunner(
            config: config, policy: try ProductPolicy.load().execution,
            makeProcess: { AgentProcess(wrapper: wrapper) })
    }

    private func task(
        _ id: String, continuation: TaskContinuation? = nil, session: TaskSession? = nil
    )
        -> TaskRecord
    {
        var task = TaskRecord(
            id: id, seq: 1, key: "notes", origin: "user", kind: "note", title: "整理纪要",
            dispatchText: "正在整理纪要", instruction: "会开完了把纪要整理成 Markdown",
            quote: "会开完了把纪要整理成 Markdown", repo: nil)
        task.revision = continuation == nil ? 1 : 3
        task.continuation = continuation
        task.session = session
        return task
    }

    /// Claude Code: records its arguments and input, answers `answer`, and fails to reopen `gone`.
    private func claude(answer: String) throws -> (arguments: URL, inputs: URL) {
        // One agent runs every task (owner 2026-12-01): Claude Code runs them once it is chosen.
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try #"{"schema":1,"preferred":"claude","executors":{}}"#.write(
            to: home.appendingPathComponent("executors.json"), atomically: true, encoding: .utf8)
        let arguments = home.appendingPathComponent("claude-arguments")
        let inputs = home.appendingPathComponent("claude-inputs")
        let result = try line([
            "type": "result", "subtype": "success", "is_error": false, "result": answer,
        ])
        try script(
            "claude",
            """
            #!/bin/sh
            if [ "$1" = auth ]; then printf '%s\\n' '{"loggedIn":true}'; exit 0; fi
            printf '%s\\n---\\n' "$*" >> \(quote(arguments.path))
            case "$*" in *"--resume gone"*) echo "No conversation found with session ID: gone" >&2; exit 1;; esac
            IFS= read -r line
            printf '%s\\n' "$line" >> \(quote(inputs.path))
            printf '%s\\n' \(quote(result))
            sleep 60
            """)
        return (arguments, inputs)
    }

    /// The prompts Claude Code received, one per run, decoded from its stream-json input.
    private func prompts(_ file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(
                (try jsonObject(Data($0.utf8))["message"] as? [String: Any])?["content"] as? String)
        }
    }

    @MainActor
    func testTimedOutLoginProbeCannotDispatchEvenWithPartialSuccessOutput() async throws {
        let started = home.appendingPathComponent("started")
        try script(
            "codex",
            """
            #!/bin/sh
            if [ "$1" = login ]; then
              echo 'Logged in using ChatGPT'
              exec /bin/sleep 5
            fi
            touch \(quote(started.path))
            """)
        let runner = try runner(timeoutMS: "150")
        let resumed = task(
            "login-timeout", continuation: TaskContinuation(reason: .timer, text: "Check again", at: 0),
            session: TaskSession(executor: "codex", id: "previous"))
        var progress: [TaskProgress] = []
        let result = await runner.run(resumed, transcript: "") { progress.append($0) }
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.problem?.code, "executor.login_check_timed_out")
        XCTAssertFalse(progress.contains { $0.problem?.code == "executor.session_restarted" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: started.path))
        await runner.shutdown()
    }

    @MainActor
    func testAReplyQueuedOnAnOlderBuildStillRequestsOneActionInTheResumedTurn() async throws {
        let files = try claude(answer: "SUMMARY: Forecast ready.")
        let runner = try runner()
        let store = ExecutorStore(home: home)
        var settings = try store.load()
        settings.taskModels = ["claude": "sonnet[1m]"]
        settings.taskTuning = ["claude": .init(effort: "high", fast: true)]
        try store.save(settings)
        let session = TaskSession(executor: "claude", id: UUID().uuidString)
        var followUp = TaskContinuation(reason: .reply, text: "They answered Athens.", at: 0)
        followUp.dispatchState = .acknowledged
        let result = await runner.run(
            task("tcity", continuation: followUp, session: session),
            transcript: "", mayDefer: true
        ) { _ in }
        let turns = try prompts(files.inputs)
        XCTAssertEqual(result.session, session)
        let arguments = try String(contentsOf: files.arguments, encoding: .utf8)
        XCTAssertTrue(arguments.contains("--model sonnet[1m]"))
        XCTAssertTrue(arguments.contains("--effort high"))
        XCTAssertTrue(arguments.contains(#"--settings {"fastMode":true,"fastModePerSessionOptIn":false}"#))
        XCTAssertEqual(turns.count, 1)
        XCTAssertTrue(turns.first?.contains(#"RESUMED: {"action":"#) == true)
        await runner.shutdown()
    }

    @MainActor
    func testClaudeCatalogDefaultLetsTheCLIChooseTheTaskModel() async throws {
        let files = try claude(answer: "SUMMARY: Done")
        let runner = try runner()
        let store = ExecutorStore(home: home)
        var settings = try store.load()
        settings.taskModels = ["claude": "default"]
        settings.taskTuning = ["claude": .init(effort: "default")]
        try store.save(settings)
        let result = await runner.run(task("cli-default"), transcript: "") { _ in }
        XCTAssertEqual(result.status, .done, result.text)
        let arguments = try String(contentsOf: files.arguments, encoding: .utf8)
        XCTAssertFalse(arguments.contains("--model"))
        XCTAssertFalse(arguments.contains("--effort"))
        XCTAssertTrue(arguments.contains(#"--settings {"fastMode":false,"fastModePerSessionOptIn":false}"#))
        await runner.shutdown()
    }

    @MainActor
    func testWokenTaskKeepsAnUnconfirmedSendWhenTheConnectorIsUnavailable() async throws {
        _ = try claude(answer: "SUMMARY: The agenda is saved.")
        let runner = try runner()
        var woken = task(
            "tmessage1", continuation: .init(reason: .timer, text: "Check delivery.", at: 0, previous: "WAIT: Delivery")
        )
        let receipt = ConnectorActionReceipt(
            connector: .official("computer-use"), id: UUID(), state: .unconfirmed,
            explanation: "Delivery unconfirmed")
        woken.actionReceipts = [receipt]
        let result = await runner.run(woken, transcript: "", mayDefer: true) { _ in }
        await runner.shutdown()
        XCTAssertEqual(result.actionReceipts, [receipt])
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(
            TaskLedger.result(status: result.status.rawValue, text: result.text).detail, "SUMMARY: The agenda is saved."
        )
    }

    @MainActor
    func testAConversationThatCannotBeReopenedStartsAfresh() async throws {
        let files = try claude(answer: "SUMMARY: 已写入 纪要.md")
        let runner = try runner()
        var progress: [TaskProgress] = []
        let woken = task(
            "tclaude3",
            continuation: TaskContinuation(
                reason: .timer, text: "The time you set has come.", at: 0,
                previous: "WAIT: 明早九点发出"),
            session: TaskSession(executor: "claude", id: "gone"))
        let result = await runner.run(
            woken, transcript: "context", mayDefer: true
        ) { progress.append($0) }
        await runner.shutdown()
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.text, "SUMMARY: 已写入 纪要.md")
        XCTAssertNotEqual(result.session?.id, "gone")
        let restarted = try XCTUnwrap(progress.first { $0.problem != nil }, "\(progress)")
        XCTAssertEqual(restarted.text, "无法接上之前的会话，重新开始")
        XCTAssertEqual(restarted.problem?.code, "executor.session_restarted")
        let arguments = try String(contentsOf: files.arguments, encoding: .utf8)
        XCTAssertTrue(arguments.contains("--resume gone"))
        XCTAssertTrue(arguments.contains("--session-id"))
        let input = try XCTUnwrap(prompts(files.inputs).last)
        XCTAssertTrue(input.contains("this turn starts afresh"), input)
        XCTAssertTrue(input.contains("WAIT: 明早九点发出"), input)
        XCTAssertTrue(input.contains("The time you set has come."), input)
    }

    @MainActor
    func testSpokenCorrectionRecoversTheQuestionAndPreparedReportAfterSessionLoss() async throws {
        let files = try claude(answer: "SUMMARY: Done")
        let ledger = TaskLedger()
        _ = try ledger.apply(
            TaskUpdate(
                action: "create", id: nil, key: "weather", origin: "user", kind: "research",
                title: "Check weather", dispatchText: "Checking weather", instruction: "Check weather",
                quote: "Check weather", repo: nil))
        let first = try XCTUnwrap(ledger.tasks.first)
        XCTAssertTrue(
            ledger.finish(
                first.id, revision: first.revision, status: "done",
                text: "ASK: Which city?\n\nThe forecast dates are ready.",
                session: TaskSession(executor: "claude", id: "gone")))
        XCTAssertEqual(ledger.reply(first.id, revision: first.revision, answer: "Seoul"), [.continued(first.id)])
        _ = try ledger.apply(
            TaskUpdate(
                action: "amend", id: first.id, key: first.key, origin: "user", kind: first.kind,
                title: "Check Busan weather", dispatchText: "Checking Busan weather",
                instruction: "Check the weather in Busan",
                quote: "Actually, Busan", repo: nil))
        let runner = try runner()
        let result = await runner.run(try XCTUnwrap(ledger.task(first.id)), transcript: "", mayDefer: true) { _ in }
        await runner.shutdown()
        XCTAssertEqual(result.status, .done)
        let prompt = try XCTUnwrap(try prompts(files.inputs).last)
        XCTAssertTrue(prompt.contains("this turn starts afresh"))
        XCTAssertTrue(prompt.contains("ASK: Which city?\n\nThe forecast dates are ready."))
        XCTAssertTrue(prompt.contains("The person changed the request"))
        XCTAssertTrue(prompt.contains("Actually, Busan"))
        XCTAssertTrue(prompt.contains("Check the weather in Busan"))
    }

    @MainActor
    func testCodexReopensTheTaskThread() async throws {
        let requests = home.appendingPathComponent("codex-requests.jsonl")
        let cwd = home.appendingPathComponent("tasks/tcodex1/work")
        let opened = try line([
            "id": 2,
            "result": [
                "approvalPolicy": "never", "sandbox": ["type": "dangerFullAccess"],
                "cwd": cwd.path, "thread": ["id": "thread-1"],
            ],
        ])
        let final = try line([
            "method": "item/completed",
            "params": [
                "item": [
                    "type": "agentMessage", "phase": "final_answer",
                    "text": "ASK: PR 已合并，现在发版？\n```openhoot\n{\"options\": [\"发版\", \"先不发\"]}\n```",
                ]
            ],
        ])
        let completed = try line([
            "method": "turn/completed", "params": ["turn": ["status": "completed"]],
        ])
        try script(
            "codex",
            """
            #!/bin/sh
            if [ "$1" = login ]; then echo 'Logged in using ChatGPT'; exit 0; fi
            IFS= read -r line
            printf '%s\\n' "$line" >> \(quote(requests.path))
            printf '%s\\n' '{"id":1,"result":{}}'
            IFS= read -r line
            IFS= read -r line
            printf '%s\\n' "$line" >> \(quote(requests.path))
            printf '%s\\n' \(quote(opened))
            IFS= read -r line
            printf '%s\\n' "$line" >> \(quote(requests.path))
            printf '%s\\n' \(quote(final)) \(quote(completed))
            sleep 60
            """)
        let runner = try runner()
        let woken = task(
            "tcodex1",
            continuation: TaskContinuation(
                reason: .timer, text: "The time you set has come.", at: 0, previous: "WAIT: 等 PR"),
            session: TaskSession(executor: "codex", id: "thread-1"))
        let store = ExecutorStore(home: home)
        var settings = try store.load()
        settings.taskModels = ["codex": "task-codex"]
        settings.taskTuning = [
            "codex": .init(effort: "default", fast: true), "claude": .init(effort: "high", fast: false),
        ]
        settings.preferred = .claude
        try store.save(settings)
        let result = await runner.run(
            woken, transcript: "context", mayDefer: true
        ) { _ in }
        await runner.shutdown()
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.session, TaskSession(executor: "codex", id: "thread-1"))
        let calls = try String(contentsOf: requests, encoding: .utf8).split(separator: "\n").map {
            try jsonObject(Data($0.utf8))
        }
        XCTAssertEqual(
            calls.compactMap { $0["method"] as? String },
            ["initialize", "thread/resume", "turn/start"])
        let thread = try XCTUnwrap(calls[1]["params"] as? [String: Any])
        XCTAssertEqual(thread["threadId"] as? String, "thread-1")
        XCTAssertEqual(thread["model"] as? String, "task-codex")
        XCTAssertEqual(thread["serviceTier"] as? String, "fast")
        XCTAssertNil((thread["config"] as? [String: Any])?["model_reasoning_effort"])
        XCTAssertEqual(thread["cwd"] as? String, cwd.path)
        XCTAssertTrue(
            (thread["developerInstructions"] as? String)?.contains("# Later work: WAIT") == true)
        let turn = try XCTUnwrap(calls[2]["params"] as? [String: Any])
        XCTAssertEqual(turn["model"] as? String, "task-codex")
        XCTAssertEqual(turn["serviceTier"] as? String, "fast")
        XCTAssertNil(turn["effort"])
        let text = try XCTUnwrap((turn["input"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(text.hasPrefix("OpenHoot continues this task: tcodex1 / revision 3"), text)
        XCTAssertTrue(text.contains("WAIT: or ASK:"), text)
    }

    func testNewAgentConversationsUseTheProductName() {
        XCTAssertEqual(AgentRunner.codexSectionName, "OpenHoot")
        XCTAssertEqual(AgentRunner.sessionName(task("t1")), "OpenHoot · 整理纪要")
    }

    @MainActor
    func testCodexModelRefusalDuringResumeDoesNotRestartTheTask() async throws {
        let requests = home.appendingPathComponent("codex-requests.jsonl")
        try script(
            "codex",
            #"""
            #!/bin/sh
            if [ "$1" = login ]; then echo 'Logged in using ChatGPT'; exit 0; fi
            n=0
            while IFS= read -r line; do
              n=$((n + 1))
              printf '%s\n' "$line" >> \#(quote(requests.path))
              case "$n" in
                1) printf '%s\n' '{"id":1,"result":{}}' ;;
                3) printf '%s\n' '{"id":2,"error":{"message":"Model `new` is not supported."}}' ;;
                4) printf '%s\n' '{"id":3,"result":{"data":[{"model":"compatible"}]}}' ;;
                5) printf '%s\n' \
                   '{"id":4,"error":{"message":"Model `compatible` is not supported."}}' ;;
              esac
            done
            """#)
        let runner = try runner()
        let woken = task(
            "tmodel", continuation: TaskContinuation(reason: .reply, text: "Yes.", at: 0),
            session: TaskSession(executor: "codex", id: "thread-1"))
        let result = await runner.run(woken, transcript: "") { _ in }
        await runner.shutdown()
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.text.contains("compatible"), result.text)
        let calls = try String(contentsOf: requests, encoding: .utf8).split(separator: "\n").map {
            try jsonObject(Data($0.utf8))
        }
        XCTAssertEqual(
            calls.compactMap { $0["method"] as? String },
            ["initialize", "initialized", "thread/resume", "model/list", "thread/resume"])
        let last = try XCTUnwrap(calls.last?["params"] as? [String: Any])
        XCTAssertEqual(last["model"] as? String, "compatible")
        XCTAssertEqual(last["threadId"] as? String, "thread-1")
    }

    /// Only a Claude Code that knows `--name` (2.1.76 and later) is given one.
    @MainActor
    func testOnlyAClaudeCodeThatKnowsNameIsGivenOne() {
        XCTAssertTrue(AgentRunner.claudeTakesName(version: "2.1.325 (Claude Code)"))
        XCTAssertTrue(AgentRunner.claudeTakesName(version: "2.1.76 (Claude Code)"))
        XCTAssertTrue(AgentRunner.claudeTakesName(version: "3.0.0-beta.1"))
        XCTAssertTrue(AgentRunner.claudeTakesName(version: nil))
        XCTAssertFalse(AgentRunner.claudeTakesName(version: "2.1.75 (Claude Code)"))
        XCTAssertFalse(AgentRunner.claudeTakesName(version: "2.0.14 (Claude Code)"))
        XCTAssertFalse(AgentRunner.claudeTakesName(version: "1.9.99"))
    }

    /// Claude Code hands a saved session to Claude Desktop itself; when that fails, the App gets
    /// the CLI's own resume to run in Terminal (#272). Like the real CLI, `--desktop` refuses to
    /// run without a terminal on its output.
    @MainActor
    func testOpenSessionHandsClaudeToDesktopOrFallsBackToItsResumeCommand() async throws {
        let calls = home.appendingPathComponent("claude-calls")
        func claude(exit status: Int) throws {
            try script(
                "claude",
                """
                #!/bin/sh
                if [ ! -t 1 ]; then
                  echo "--desktop can't run non-interactively (redirected output)." >&2
                  exit 1
                fi
                printf '%s\\n' "$*" >> \(quote(calls.path))
                exit \(status)
                """)
        }
        try claude(exit: 0)
        let runner = try runner()
        var saved = task("tdesk1")
        saved.session = TaskSession(executor: "claude", id: "s-1")
        // Opening never creates the task's folder: without one it opens from OpenHoot's home.
        let homeless = await runner.openSession(saved)
        XCTAssertTrue(homeless.opened)
        XCTAssertEqual(homeless.cwd, home.path)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: home.appendingPathComponent("tasks/tdesk1").path)
        )
        try FileManager.default.removeItem(at: calls)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("tasks/tdesk1/work"), withIntermediateDirectories: true)
        let opened = await runner.openSession(saved)
        XCTAssertTrue(opened.opened)
        XCTAssertNil(opened.problem)
        XCTAssertEqual(opened.executor, "claude")
        XCTAssertEqual(
            try String(contentsOf: calls, encoding: .utf8), "--desktop --resume s-1\n")

        try claude(exit: 1)
        let fallback = await runner.openSession(saved)
        XCTAssertFalse(fallback.opened)
        XCTAssertEqual(
            fallback.command, [bin.appendingPathComponent("claude").path, "--resume", "s-1"])
        XCTAssertEqual(fallback.cwd, home.appendingPathComponent("tasks/tdesk1/work").path)
        XCTAssertNil(fallback.url)
    }

    /// Codex opens through its app's `codex://threads/` link, with `codex resume` as the fallback;
    /// a task without a conversation, or whose agent is gone, says so.
    @MainActor
    func testOpenSessionGivesCodexItsLinkAndSaysWhenItCannot() async throws {
        let runner = try runner()
        var saved = task("tlink1")
        saved.session = TaskSession(executor: "codex", id: "th-1")
        let missing = await runner.openSession(saved)
        XCTAssertEqual(missing.problem?.code, "executor.session_unavailable")
        XCTAssertEqual(missing.problem?.params["agent"], "Codex")

        try script("codex", "#!/bin/sh\nexit 0\n")
        let handoff = await runner.openSession(saved)
        XCTAssertNil(handoff.problem)
        XCTAssertFalse(handoff.opened)
        XCTAssertEqual(handoff.url, "codex://threads/th-1")
        XCTAssertEqual(
            handoff.command, [bin.appendingPathComponent("codex").path, "resume", "th-1"])

        let none = await runner.openSession(task("tlink2"))
        XCTAssertEqual(none.problem?.code, "task.session_unavailable")
    }
}
