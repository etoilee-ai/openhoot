import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootPorts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootConfiguration
@testable import OpenHootDomain
@testable import OpenHootPersistence
@testable import OpenHootSupport

/// Waiting and asking tasks: the agent's `WAIT:`/`ASK:` reports, the ledger's transitions, the
/// wake-ups and the continued executor conversation.
final class AsyncTaskTests: XCTestCase {
    private static let start = 1_800_000_000_000.0

    // MARK: Reports

    @MainActor
    func testPendingSendPreservesTheNextTurnAndOtherWork() throws {
        let receipt = ConnectorActionReceipt(
            connector: .official("computer-use"), id: UUID(), state: .unconfirmed,
            explanation: "No delivery receipt")
        for (report, state) in [
            ("WAIT: Check delivery\n```openhoot\n{\"listen\":true}\n```\nSaved the note.", TaskRecord.waiting),
            (
                "ASK: Keep waiting?\n```openhoot\n{\"options\":[\"Yes\",\"No\"]}\n```\nSaved the note.",
                TaskRecord.asking
            ),
        ] {
            let (ledger, id) = try runningTask()
            let task = try XCTUnwrap(ledger.task(id))
            var result = ExecutionResult(status: .done, text: report)
            result.applyActionReceipts([receipt])
            XCTAssertTrue(
                ledger.finish(
                    task.id, revision: task.revision, status: result.status.rawValue,
                    text: result.text, actionReceipts: result.actionReceipts))
            XCTAssertEqual(ledger.task(task.id)?.status, state)
            XCTAssertEqual(ledger.task(task.id)?.detail, "Saved the note.")
            if state == TaskRecord.waiting {
                _ = ledger.wake(task.id, reason: .run, text: "Check the same receipt")
            } else {
                _ = try ledger.apply(
                    TaskUpdate(
                        action: "amend", id: task.id, key: "notes", origin: "user",
                        kind: "note", title: "Delivery and note", dispatchText: "Check the same receipt",
                        instruction: "Check delivery and save the note", quote: "Save the note too", repo: nil))
                XCTAssertEqual(ledger.task(task.id)?.continuation?.reason, .amend)
            }
            let continued = try XCTUnwrap(ledger.task(task.id))
            XCTAssertEqual(continued.actionReceipts, [receipt])
            var final = ExecutionResult(status: .done, text: "SUMMARY: Also saved the note.")
            final.applyActionReceipts(continued.actionReceipts ?? [])
            XCTAssertTrue(
                ledger.finish(
                    task.id, revision: continued.revision, status: final.status.rawValue,
                    text: final.text, actionReceipts: final.actionReceipts))
            XCTAssertEqual(ledger.task(task.id)?.blocker, "No delivery receipt")
            XCTAssertEqual(ledger.task(task.id)?.detail, "SUMMARY: Also saved the note.")
        }
    }

    func testEarlierContinuationRemainsReadableWithoutRegisteringAWake() throws {
        let data = Data(#"{"reason":"meeting.ended","text":"Previous request","at":123}"#.utf8)
        let turn = try JSONDecoder().decode(TaskContinuation.self, from: data)
        XCTAssertEqual(turn.reason, .legacyMeetingEnded)
        XCTAssertEqual(turn.text, "Previous request")
        let saved = Data(#"{"note":"Earlier reminder","on":["meeting.ended"],"listen":false}"#.utf8)
        let wait = try JSONDecoder().decode(TaskWait.self, from: saved)
        XCTAssertEqual(wait.note, "Earlier reminder")
        XCTAssertFalse(wait.listen)
        XCTAssertNil(wait.wakeAt)
    }

    func testWaitReportReadsItsOpenHootBlock() throws {
        let text = """
            WAIT: 等你确认后整理纪要

            ```openhoot
            {"wakeAt": "2026-11-19T09:00:00+08:00",
             "listen": true, "checkpointQuestion": {"text": "到广州了吗？", "options": ["到了", "还没", "到了"]},
             "external": "Lark scheduled message 42"}
            ```

            已读完目前的转写。
            """
        guard case .wait(let wait, let detail) = try XCTUnwrap(TaskReport.parse(text)) else {
            return XCTFail("not a wait")
        }
        XCTAssertEqual(wait.note, "等你确认后整理纪要")
        XCTAssertEqual(wait.wakeAt, 1_795_050_000_000)
        XCTAssertTrue(wait.listen)
        XCTAssertEqual(
            wait.checkpointQuestion, TaskQuestion(text: "到广州了吗？", options: ["到了", "还没"]))
        XCTAssertEqual(wait.external, "Lark scheduled message 42")
        // What the person reads is what the agent prepared, without the protocol lines.
        XCTAssertEqual(detail, "已读完目前的转写。")
    }

    /// An agent on a Mac in Dubai is told Dubai time, the hour the person means by "6 点".
    func testAgentsAreToldTheMacsLocalTime() throws {
        let dubai = try XCTUnwrap(TimeZone(identifier: "Asia/Dubai"))
        let at = Date(timeIntervalSince1970: 1_795_010_321)
        XCTAssertEqual(AgentClock.now(at, in: dubai), "2026-11-18T17:58:41+04:00 (Asia/Dubai)")
        XCTAssertEqual(AgentClock.local(1_795_010_321_000, in: dubai), "2026-11-18T17:58:41+04:00")
        // A local time is read with the offset of its own date: 9:00 the morning after Berlin
        // moves to summer time is 09:00+02:00, though the day before was +01:00.
        guard
            case .wait(let wait, _) = TaskReport.parse(
                "WAIT: 明早九点\n```openhoot\n{\"wakeAt\": \"2026-03-29T09:00:00\"}\n```",
                zone: try XCTUnwrap(TimeZone(identifier: "Europe/Berlin")))
        else { return XCTFail("not a wait") }
        XCTAssertEqual(wait.wakeAt, 1_774_767_600_000)
    }

    func testReportsOpenHootCannotActOnAreInvalid() throws {
        XCTAssertNil(TaskReport.parse("SUMMARY: done"))
        XCTAssertNil(TaskReport.parse("BLOCKED: missing repository"))
        func reason(_ text: String) -> String? {
            guard case .invalid(let problem) = TaskReport.parse(text) else { return nil }
            XCTAssertEqual(problem.code, "task.invalid_report")
            return problem.params["reason"]
        }
        XCTAssertEqual(reason("WAIT: 等着\n\n```openhoot\n{\"on\": []}\n```"), "no_wake")
        XCTAssertEqual(reason("WAIT: 等着\n\n```openhoot\n{\"wakeAt\": \"tomorrow\"}\n```"), "bad_time")
        XCTAssertEqual(reason("ASK:\n```openhoot\n{\"options\":[]}\n```"), "no_question")
        XCTAssertEqual(reason(#"ASK: {"options":[]}"#), "no_question")
        XCTAssertEqual(reason("WAIT:"), "no_note")
        // A time without an offset is the Mac's local time, wherever the Mac is.
        let naive = "wait: 明早九点\n```json\n{\"wakeAt\": \"2026-11-19T09:00\"}\n```"
        guard
            case .wait(let shanghai, _) = TaskReport.parse(
                naive, zone: try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))),
            case .wait(let dubai, _) = TaskReport.parse(
                naive, zone: try XCTUnwrap(TimeZone(identifier: "Asia/Dubai")))
        else { return XCTFail("not a wait") }
        XCTAssertEqual(shanghai.wakeAt, 1_795_050_000_000)
        XCTAssertEqual(dubai.wakeAt, 1_795_064_400_000)
        guard
            case .ask(let question, _) = TaskReport.parse(
                "ASK: 给冰发：我到了？\n```openhoot\n{\"options\": [\"发送\", \"先不发\"]}\n```")
        else { return XCTFail("not an ask") }
        XCTAssertEqual(question, TaskQuestion(text: "给冰发：我到了？", options: ["发送", "先不发"]))
    }

    func testQuestionsKeepWorkingWhenSuggestedAnswersAreUnusable() {
        let question = "您现在在哪个城市或区县？"
        let open = TaskReport.ask(TaskQuestion(text: question, options: []), detail: "")
        for body in [
            "```openhoot\n{\"options\":\"城市\"}\n```", "```openhoot\n{not JSON}\n```",
            "```openhoot\n{broken", #"{"options":["一","二","三","四","五"]}"#,
            #"{"options":["一",null]}"#, #"{"options":[" ","一"]}"#,
        ] {
            XCTAssertEqual(TaskReport.parse("ASK: " + question + "\n" + body), open, body)
        }
        XCTAssertEqual(TaskReport.parse("ASK：\n\n" + question), open)
        XCTAssertEqual(TaskReport.parse("**ASK:** " + question), open)
        XCTAssertEqual(TaskReport.parse("ASK:\n```json\n{\"question\":\"" + question + "\"}\n```"), open)
        XCTAssertEqual(TaskReport.parse("ASK: {\"question\":\"" + question + "\"}"), open)
        XCTAssertEqual(
            TaskReport.parse("ASK: 保存到哪个位置？\n{\"options\":[\"本地\",\"备忘录\"]}\n可用位置已检查。"),
            .ask(TaskQuestion(text: "保存到哪个位置？", options: ["本地", "备忘录"]), detail: "可用位置已检查。"))
        XCTAssertNil(TaskReport.parse("SUMMARY: 已确认城市。"))
    }

    func testOpenQuestionKeepsExplanatoryCodeAlongsideOptionalSuggestions() {
        let text = "使用哪份配置？"
        let prefix = "ASK: " + text + "\n"
        let fields = "{\"region\":\"east\",\"display\":{\"options\":[1]}}"
        for example in [
            "```json\n" + fields + "\n```", "```\nexample: true\n```",
            "```json\n" + fields, fields + "\n这份配置已在使用。",
        ] {
            XCTAssertEqual(
                TaskReport.parse(prefix + example), .ask(TaskQuestion(text: text, options: []), detail: example))
        }
        let example = "```json\n" + fields + "\n```"
        let options = "```openhoot\n{\"options\":[\"本地\",\"团队\"]}\n```"
        XCTAssertEqual(
            TaskReport.parse(prefix + example + "\n" + options),
            .ask(TaskQuestion(text: text, options: ["本地", "团队"]), detail: example))
        let broken = "```json\n{\"options\": [oops\n```"
        XCTAssertEqual(
            TaskReport.parse(prefix + example + "\n" + broken),
            .ask(TaskQuestion(text: text, options: []), detail: example))
        XCTAssertEqual(
            TaskReport.parse(prefix + "已核实位置。" + options + "稍后可改。"),
            .ask(TaskQuestion(text: text, options: ["本地", "团队"]), detail: "已核实位置。稍后可改。"))
        let wait = TaskReport.parse("WAIT: 等你确认\n说明```openhoot\n{\"on\":[\"meeting.ended\"]}\n```.")
        guard case .invalid = wait else { return XCTFail("A retired event cannot wake a task") }
    }

    // MARK: Ledger

    @MainActor
    func testAthensIsAlreadyInTheFirstDispatchWhenOnlyTheInstructionResolvesTheCity() throws {
        let action = "查询希腊首都雅典最近的天气。"
        for (title, generic) in [
            ("查询最近天气", "查询最近天气"), ("查询最近天气", "查看天气预报"),
            ("查看天气预报", "正在查询天气"), ("查询希腊天气", "正在查询希腊天气"),
        ] {
            let ledger = TaskLedger()
            _ = try ledger.apply(
                TaskUpdate(
                    action: "create", id: nil, key: "weather", origin: "user",
                    kind: "research", title: "查询最近天气", dispatchText: "正在查询最近天气",
                    instruction: "查询最近的天气", quote: "帮我查一下最近的天气", repo: nil))
            let first = try XCTUnwrap(ledger.tasks.first)
            XCTAssertTrue(ledger.finish(first.id, revision: first.revision, status: "done", text: "ASK: 想查哪个城市的天气？"))
            let effects = try ledger.apply(
                TaskUpdate(
                    action: "resume", id: first.id, key: "weather", origin: "user",
                    kind: "research", title: title, dispatchText: generic,
                    instruction: action, quote: "嗯，希腊的首都。", repo: nil))
            let wire = WireMapping.task(try XCTUnwrap(ledger.task(first.id)))
            XCTAssertEqual(effects, [.restart(first.id)])
            XCTAssertEqual(wire.title, action)
            XCTAssertEqual(wire.dispatchText, action)
            XCTAssertEqual(wire.revision, first.revision + 1)
            XCTAssertEqual(wire.spokenFollowUp, "嗯，希腊的首都。")
            XCTAssertNil(wire.clarificationAnswer)
        }
    }

    @MainActor
    func testSpokenFollowUpKeepsCompactLabelsAndLeavesTheFullInstructionWithTheExecutor() throws {
        for (previous, quote, title, announcement, instruction) in [
            (
                "Check the weather", "Seoul", "Check Seoul weather", "Checking the weather in Seoul",
                "Check the weather in Seoul, South Korea for the next week. Include highs and lows."
            ),
            (
                "查询天气", "首尔", "查询首尔天气", "正在查询首尔天气。",
                "查询韩国首尔最近一周的天气，并按天列出最高温度、最低温度、湿度和降雨概率。"
            ),
            (
                "查询天气", "韩国首尔", "查询韩国首尔天气", "正在查询韩国首尔天气。",
                "查询韩国首尔最近一周的天气，并按天列出最高温度、最低温度、湿度和降雨概率。"
            ),
        ] {
            let ledger = TaskLedger()
            _ = try ledger.apply(
                TaskUpdate(
                    action: "create", id: nil, key: "weather", origin: "user",
                    kind: "research", title: previous, dispatchText: previous, instruction: previous, quote: previous,
                    repo: nil))
            let initial = try XCTUnwrap(ledger.tasks.first)
            XCTAssertTrue(
                ledger.finish(initial.id, revision: initial.revision, status: "done", text: "ASK: Which city?"))
            _ = try ledger.apply(
                TaskUpdate(
                    action: "resume", id: initial.id, key: "weather", origin: "user",
                    kind: "research", title: title, dispatchText: announcement, instruction: instruction, quote: quote,
                    repo: nil))
            let task = try XCTUnwrap(ledger.task(initial.id))
            XCTAssertEqual(task.title, title)
            XCTAssertEqual(task.dispatchText, announcement)
            XCTAssertEqual(task.instruction, instruction)
            XCTAssertNil(task.continuation?.dispatchState)
        }
    }

    func testDetailedInstructionsDoNotBecomeTheFirstSpokenDispatch() {
        let old = TaskRecord(
            id: "t1", seq: 1, key: "weather", origin: "user", kind: "research",
            title: "Check weather", dispatchText: "Checking weather", instruction: "Check weather",
            quote: "Check weather")
        for instruction in [
            "Check Seoul weather. Include highs and lows.",
            "Check the weather in Seoul for next week including daily highs and lows in Celsius",
        ] {
            func update(title: String) -> TaskUpdate {
                TaskUpdate(
                    action: "resume", id: old.id, key: old.key, origin: "user", kind: old.kind,
                    title: title, dispatchText: "Looking up the forecast", instruction: instruction, quote: "Seoul",
                    repo: nil)
            }
            XCTAssertNil(TaskDispatchDescription.spoken(update(title: "Check weather"), previous: old))
            let concrete = TaskDispatchDescription.spoken(update(title: "Check Seoul weather"), previous: old)
            XCTAssertEqual(concrete?.dispatchText, "Check Seoul weather")
        }
    }

    func testLongInstructionStillChecksEverySpokenCondition() {
        let old = TaskRecord(
            id: "t1", seq: 1, key: "weather", origin: "user", kind: "research",
            title: "Check the weather", dispatchText: "Checking the weather", instruction: "Check the weather",
            quote: "Weather")
        func update(_ title: String, _ dispatch: String) -> TaskUpdate {
            TaskUpdate(
                action: "resume", id: old.id, key: old.key, origin: "user", kind: old.kind, title: title,
                dispatchText: dispatch,
                instruction:
                    "Check the weather in the capital of Greece, Athens, for next week including highs and lows",
                quote: "the capital of Greece", repo: nil)
        }
        XCTAssertNil(
            TaskDispatchDescription.spoken(update("Check Greece weather", "Checking Greek weather"), previous: old))
        let precise = TaskDispatchDescription.spoken(
            update("Check the capital of Greece", "Checking weather in the capital of Greece"), previous: old)
        XCTAssertEqual(precise?.title, "Check the capital of Greece")
        XCTAssertEqual(precise?.dispatchText, "Checking weather in the capital of Greece")
        let preciseAnnouncement = TaskDispatchDescription.spoken(
            update("Check Greece weather", "Checking weather in the capital of Greece"), previous: old)
        XCTAssertEqual(preciseAnnouncement?.title, "Checking weather in the capital of Greece")
        XCTAssertEqual(preciseAnnouncement?.dispatchText, preciseAnnouncement?.title)
        let cityOnly = TaskUpdate(
            action: "resume", id: old.id, key: old.key, origin: "user", kind: old.kind,
            title: "查询首尔天气", dispatchText: "正在查询首尔天气。", instruction: "查询韩国首尔最近一周的天气，并按天列出最高温度和最低温度。",
            quote: "韩国首尔", repo: nil)
        XCTAssertNil(TaskDispatchDescription.spoken(cityOnly, previous: old))
    }

    func testAbbreviationsSurviveProgressOptionsAndSpokenDispatches() throws {
        let action = "Check the weather in St. Louis"
        XCTAssertEqual(
            TaskDispatchDescription.progress(#"RESUMED: {"action":"Check the weather in St. Louis"}"#)?.dispatchText,
            action)
        XCTAssertNil(TaskDispatchDescription.progress(#"RESUMED: {"action":"Check St. Louis. Include daily highs."}"#))
        XCTAssertEqual(TaskSpokenReply.select("St. Louis is sunny. Bring a coat."), "St. Louis is sunny. Bring a coat.")
        XCTAssertEqual(
            TaskSpokenReply.select("Check the U.S. forecast with Dr. Smith.", maximumSentences: 1),
            "Check the U.S. forecast with Dr. Smith.")
        let template = try XCTUnwrap(
            TaskDispatchDescription.template([
                "title": "Weather in {answer}", "dispatchText": "Checking {answer} weather",
            ]))
        XCTAssertEqual(template.filling(option: "St. Louis")?.dispatchText, "Checking St. Louis weather")
        let old = TaskRecord(
            id: "t1", seq: 1, key: "weather", origin: "user", kind: "research",
            title: "Check weather", dispatchText: "Checking weather", instruction: "Check weather", quote: "Weather")
        let update = TaskUpdate(
            action: "resume", id: old.id, key: old.key, origin: "user", kind: old.kind,
            title: "Check St. Louis weather", dispatchText: "Checking weather in St. Louis", instruction: action,
            quote: "St. Louis", repo: nil)
        XCTAssertEqual(
            TaskDispatchDescription.spoken(update, previous: old)?.dispatchText, "Checking weather in St. Louis")
    }

    func testPoliteCityAnswersDispatchImmediatelyAndKeepTheirConstraints() {
        for (previous, quote, title, dispatch, instruction, accepted) in [
            (
                "Check next week's weather, including daily highs and lows", "In Seoul please", "Check Seoul weather",
                "Checking Seoul weather",
                "Please check next week's weather in Seoul, including daily highs and lows", true
            ),
            (
                "查询近期天气", "嗯，在首尔吧", "查询首尔天气", "正在查询首尔天气。",
                "请在首尔查一周的天气并列出每天的最高温和最低温吧。", true
            ),
            (
                "Check the weather", "In the capital of Greece please", "Check Greece weather",
                "Checking Greece weather",
                "Please check the weather in the capital of Greece, Athens, for next week", false
            ),
            (
                "Check the weather", "Seoul without weekends please", "Check Seoul weekends", "Checking Seoul weekends",
                "Please check the forecast in Seoul without weekends and include high and low temperatures", false
            ),
            (
                "Update email settings", "Opt in please", "Opt for emails", "Opt for emails",
                "Please opt in to the product emails for future weekly reports", false
            ),
        ] {
            let old = TaskRecord(
                id: "t1", seq: 1, key: "task", origin: "user", kind: "research",
                title: previous, dispatchText: previous, instruction: previous, quote: previous)
            let update = TaskUpdate(
                action: "resume", id: old.id, key: old.key, origin: "user", kind: old.kind,
                title: title, dispatchText: dispatch, instruction: instruction, quote: quote, repo: nil)
            let description = TaskDispatchDescription.spoken(update, previous: old)
            XCTAssertEqual(description?.title, accepted ? title : nil, quote)
            XCTAssertEqual(description?.dispatchText, accepted ? dispatch : nil, quote)
        }
    }

    @MainActor
    func testOpenWeatherQuestionAcceptsASpokenCityInTheSameTask() throws {
        let question = "想查询哪个城市的近期天气？"
        let report = "ASK: " + question + "\n```openhoot\n{\"options\":[]}\n```"
        let open = TaskReport.ask(TaskQuestion(text: question, options: []), detail: "")
        XCTAssertEqual(TaskReport.parse(report), open)
        XCTAssertEqual(TaskReport.parse("ASK: " + question), open)
        let detail = "会议内容未提到地点；当前时区也不足以确定所在城市。"
        let explained = "ASK: " + question + "\n\n" + detail
        XCTAssertEqual(TaskReport.parse(explained), .ask(TaskQuestion(text: question, options: []), detail: detail))
        XCTAssertEqual(TaskReport.parse(report + "\n" + detail), TaskReport.parse(explained))
        let suggested = "ASK: " + question + "\r\n```openhoot\r\n{\"options\":[\"南京\",\"苏州\"]}\r\n```\r\n" + detail
        XCTAssertEqual(
            TaskReport.parse(suggested),
            .ask(TaskQuestion(text: question, options: ["南京", "苏州"]), detail: detail))

        let ledger = TaskLedger()
        _ = try ledger.apply(
            TaskUpdate(
                action: "create", id: nil, key: "weather", origin: "user",
                kind: "research", title: "查询近期天气", dispatchText: "正在查询近期天气",
                instruction: "查询近期天气", quote: "查一下最近的天气", repo: nil), at: Self.start)
        let id = try XCTUnwrap(ledger.tasks.first?.id)
        let revision = try XCTUnwrap(ledger.task(id)).revision
        let session = TaskSession(executor: "codex", id: "weather-conversation")
        XCTAssertTrue(
            ledger.finish(
                id, revision: revision, status: "done", text: explained,
                session: session, at: Self.start))
        XCTAssertEqual(ledger.task(id)?.status, TaskRecord.asking)
        XCTAssertEqual(ledger.task(id)?.ask?.options, [])
        XCTAssertEqual(ledger.task(id)?.detail, detail)
        XCTAssertNil(ledger.task(id)?.spokenResult)

        let effect = try ledger.apply(
            TaskUpdate(
                action: "resume", id: id, key: "weather", origin: "user",
                kind: "research", title: "查询近期天气", dispatchText: "正在查询近期天气",
                instruction: "查询韩国首尔的近期天气", quote: "呃，韩国首尔。", repo: nil), at: Self.start + 1)
        let resumed = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(effect, [.restart(id)])
        XCTAssertEqual(resumed.title, "查询韩国首尔的近期天气")
        XCTAssertEqual(resumed.dispatchText, resumed.instruction)
        XCTAssertEqual(resumed.instruction, "查询韩国首尔的近期天气")
        XCTAssertEqual(resumed.quote, "呃，韩国首尔。")
        XCTAssertEqual(resumed.revision, revision + 1)
        XCTAssertEqual(resumed.continuation?.reason, .speech)
        XCTAssertEqual(resumed.session, session)

        // A second question narrows the range. A subsequent correction changes only the city.
        XCTAssertTrue(
            ledger.finish(id, revision: resumed.revision, status: "done", text: "ASK: 哪段时间？", session: session))
        XCTAssertEqual(ledger.reply(id, revision: resumed.revision, answer: "周末"), [.continued(id)])
        let weekend = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(weekend.continuation?.text, #"You asked the person: "哪段时间？". They answered: "周末"."#)
        XCTAssertTrue(weekend.instruction.contains("韩国首尔") && weekend.instruction.contains("周末"))
        _ = try ledger.apply(
            TaskUpdate(
                action: "amend", id: id, key: "weather", origin: "user",
                kind: "research", title: "查询釜山周末天气", dispatchText: "正在查询韩国釜山周末的天气。",
                instruction: "查询韩国釜山周末的天气", quote: "改成釜山", repo: nil))
        let corrected = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(corrected.session, session)
        XCTAssertEqual(corrected.title, "查询釜山周末天气")
        XCTAssertEqual(corrected.dispatchText, "正在查询韩国釜山周末的天气。")
        XCTAssertEqual(corrected.continuation?.followUpText, "改成釜山")
        let stale = try XCTUnwrap(
            TaskDispatchDescription.progress(#"RESUMED: {"title":"首尔天气","dispatchText":"正在查询首尔天气。"}"#))
        XCTAssertFalse(ledger.describeReply(id, revision: weekend.revision, description: stale))
    }

    @MainActor
    func testFreeReplyKeepsTheOrderedChoicesWithoutAnAgentSession() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        let question = "ASK: 用哪个地址？\n" + #"{"options":["公司","家里"]}"#
        XCTAssertTrue(ledger.finish(id, revision: revision, status: "done", text: question))
        let answer = "第二个，但门牌号改成 302。"
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: answer), [.continued(id)])
        let task = try XCTUnwrap(ledger.task(id))
        XCTAssertNil(task.session)
        let continuation = try XCTUnwrap(task.continuation)
        XCTAssertEqual(continuation.followUpText, answer)
        XCTAssertTrue(continuation.text.contains("用哪个地址？"))
        XCTAssertTrue(continuation.text.contains(#"1. "公司", 2. "家里""#))
        XCTAssertTrue(continuation.text.contains(answer))
    }

    @MainActor
    func testOnlyMatchingOptionsRenderTemplatesAndOnlyFirstConcreteProgressEarnsACue() throws {
        let options =
            #"{"options":["工作日历","家庭日历"],"replyDispatch":{"title":"查看{answer}","dispatchText":"正在查看{answer}。"}}"#
        for answer in ["家庭日历", "这两个都不要", "改到明天"] {
            let (ledger, id) = try runningTask()
            let revision = try XCTUnwrap(ledger.task(id)?.revision)
            XCTAssertTrue(ledger.finish(id, revision: revision, status: "done", text: "ASK: 查看哪个日历？\n" + options))
            XCTAssertEqual(ledger.reply(id, revision: revision, answer: answer), [.continued(id)])
            let task = try XCTUnwrap(ledger.task(id))
            XCTAssertTrue(ledger.reply(id, revision: revision, answer: answer).isEmpty)
            XCTAssertEqual(WireMapping.task(task).clarificationAnswer, answer)
            if answer == "家庭日历" {
                XCTAssertEqual(task.title, "查看家庭日历")
                XCTAssertEqual(task.dispatchText, "正在查看家庭日历。")
                XCTAssertNil(task.continuation?.dispatchState)
            } else {
                XCTAssertEqual(task.continuation?.dispatchState, .pending)
                XCTAssertEqual(task.dispatchText, "已收到补充。")
                XCTAssertEqual(task.dispatchProblem?.code, "task.follow_up_received")
                let description = try XCTUnwrap(
                    TaskDispatchDescription.progress(
                        #"RESUMED: {"title":"核对日程","dispatchText":"正在核对日程。"}"#))
                XCTAssertTrue(ledger.describeReply(id, revision: task.revision, description: description))
                XCTAssertFalse(ledger.describeReply(id, revision: task.revision, description: description))
                XCTAssertEqual(ledger.task(id)?.dispatchText, "正在核对日程。")
                XCTAssertNil(ledger.task(id)?.dispatchProblem)
            }
        }
        XCTAssertNil(TaskDispatchDescription.progress(#"RESUMED: {"title":"天气","dispatchText":"https://example.org"}"#))
        XCTAssertNil(TaskDispatchDescription.progress("RESUMED: {}\nSUMMARY: ok"))
        let bad = options.replacingOccurrences(of: "{answer}。", with: "日历。")
        guard case .ask(let question, _) = TaskReport.parse("ASK: 查看哪个日历？\n" + bad) else {
            return XCTFail("Question lost")
        }
        XCTAssertEqual(question.options, ["工作日历", "家庭日历"])
        XCTAssertNil(question.replyDispatch)
    }

    @MainActor
    func testAddingARequirementWhileAskingDoesNotClaimTheCityWasAnswered() throws {
        let (ledger, _) = try runningTask()
        let first = try XCTUnwrap(ledger.tasks.first)
        XCTAssertTrue(ledger.finish(first.id, revision: first.revision, status: "done", text: "ASK: Which city?"))
        _ = try ledger.apply(
            TaskUpdate(
                action: "amend", id: first.id, key: first.key, origin: "user", kind: first.kind,
                title: "Weather and wind", dispatchText: "Checking the weather and wind",
                instruction: "Include wind speed in the forecast",
                quote: "Also include wind speed", repo: nil))
        let wire = WireMapping.task(try XCTUnwrap(ledger.task(first.id)))
        XCTAssertNil(wire.clarificationAnswer)
        XCTAssertEqual(wire.spokenFollowUp, "Also include wind speed")
    }

    @MainActor
    private func runningTask() throws -> (TaskLedger, String) {
        let ledger = TaskLedger()
        let update = TaskUpdate(
            action: "create", id: nil, key: "notes", origin: "user", kind: "note",
            title: "整理纪要", dispatchText: "正在整理纪要", instruction: "会开完了把纪要整理成 Markdown",
            quote: "会开完了把纪要整理成 Markdown", repo: nil)
        let context = TaskTranscriptContext(
            meetingID: "m1", sentences: [], provisional: [], quote: update.quote)
        let effects = try ledger.apply(update, at: Self.start, context: context)
        let id = try XCTUnwrap(ledger.tasks.first?.id)
        XCTAssertEqual(effects, [.start(id)])
        return (ledger, id)
    }

    @MainActor
    func testPresentationAmendmentsKeepTheLatestLocalRequestAndCompletedSession() throws {
        let (ledger, id) = try runningTask()
        func update(_ format: String) -> TaskUpdate {
            TaskUpdate(
                action: "amend", id: id, key: "notes", origin: "user", kind: "note",
                title: "Minutes", dispatchText: "Formatting minutes", instruction: "Present the minutes as " + format,
                quote: format, repo: nil, presentationOnly: true)
        }
        for format in ["a table", "plain text", "a table"] {
            XCTAssertEqual(try ledger.apply(update(format)), [.revisePresentation(id)])
        }
        XCTAssertTrue(try ledger.apply(update("a table")).isEmpty)
        let revision = try XCTUnwrap(ledger.task(id)).revision
        let session = TaskSession(executor: "codex", id: "original-conversation")
        ledger.preparePresentation(id, revision: revision, report: "Findings", session: session)
        XCTAssertEqual(try ledger.apply(update("a chart")), [.revisePresentation(id)])
        XCTAssertEqual(ledger.task(id)?.session, session)
        XCTAssertEqual(ledger.task(id)?.continuation?.previous, "Findings")
        let recovered = TaskLedger()
        recovered.restore([try XCTUnwrap(ledger.task(id))])
        let interrupted = try XCTUnwrap(recovered.resultTask(id))
        XCTAssertTrue(recovered.tasks.isEmpty)
        XCTAssertNil(interrupted.failure)
        XCTAssertEqual(interrupted.detail, "Findings")
        XCTAssertEqual(ledger.cancel(id), [.cancel(id)])
        XCTAssertEqual(ledger.task(id)?.detail, "Findings")
        XCTAssertNil(ledger.task(id)?.resultMode)
    }

    @MainActor
    func testPresentationRequestInFlightAtCompletionResumesOnlyTheObservedRevision() throws {
        let (ledger, id) = try runningTask()
        let task = try XCTUnwrap(ledger.task(id))
        let session = TaskSession(executor: "claude", id: "original")
        let report = "SUMMARY: " + String(repeating: "Inspection ", count: 40) + "\nREADME.md changed."
        XCTAssertTrue(ledger.finish(task.id, revision: task.revision, status: "done", text: report, session: session))
        let format = TaskUpdate(
            action: "amend", id: task.id, key: task.key, origin: "user", kind: task.kind,
            title: task.title, dispatchText: "Formatting", instruction: "Present the findings in a table",
            quote: "make it a table", repo: nil, presentationOnly: true)
        XCTAssertTrue(try ledger.apply(format).isEmpty)
        XCTAssertTrue(try ledger.apply(format, completedPresentation: (task.revision - 1, report)).isEmpty)
        XCTAssertEqual(
            try ledger.apply(format, completedPresentation: (task.revision, report)), [.revisePresentation(task.id)])
        let revised = try XCTUnwrap(ledger.task(task.id))
        XCTAssertEqual(revised.session, session)
        XCTAssertEqual(revised.continuation?.previous, report)
        XCTAssertEqual(revised.detail, report)
        XCTAssertEqual(revised.revision, task.revision + 1)
    }

    private let waitReport = """
        WAIT: 等你确认
        ```openhoot
        {"listen": true}
        ```
        """

    @MainActor
    func testWaitReportParksTheTaskAndKeepsItOnTheIsland() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        let session = TaskSession(executor: "codex", id: "thread-1")
        XCTAssertTrue(
            ledger.finish(
                id, revision: revision, status: "done", text: waitReport, session: session,
                at: Self.start + 10))
        let task = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(task.status, TaskRecord.waiting)
        XCTAssertEqual(task.summary, "等你确认")
        XCTAssertEqual(task.wait?.listen, true)
        XCTAssertEqual(task.session, session)
        XCTAssertEqual(task.waitingSince, Self.start + 10)
        XCTAssertNil(task.finishedAt)
        XCTAssertNil(task.resultMode)
        XCTAssertTrue(ledger.finishedForArchive.isEmpty)

        let restored = TaskLedger()
        restored.restore([task])
        XCTAssertTrue(restored.tasks.isEmpty)
        XCTAssertEqual(restored.history, [task])
        XCTAssertTrue(restored.reply(task.id, revision: revision, answer: nil).isEmpty)
        XCTAssertEqual(WireMapping.history(task).summary, task.summary)
        XCTAssertNil(WireMapping.history(task).summaryProblem)
    }

    @MainActor
    func testArchivedWaitAndQuestionWarnWithoutUndoingExternalWork() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text: "WAIT: 等待发送\n```openhoot\n{\"listen\":true,\"external\":\"Lark #42\"}\n```",
            at: Self.start)
        let waiting = try XCTUnwrap(ledger.task(id))
        _ = ledger.wake(id, reason: .run, text: "Check delivery.", at: Self.start + 1)
        let next = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: next, status: "done",
            text: "ASK: 还要发吗？\n```openhoot\n{\"options\":[\"发\",\"不发\"]}\n```",
            at: Self.start + 2)
        let asking = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(waiting.status, TaskRecord.waiting)
        XCTAssertEqual(asking.status, TaskRecord.asking)
        XCTAssertNil(asking.wait)
        for saved in [waiting, asking] {
            let restored = TaskLedger()
            restored.restore([saved])
            let snapshot = WireMapping.history(try XCTUnwrap(restored.resultTask(id)))
            XCTAssertEqual(snapshot.status, .cancelled)
            XCTAssertNil(snapshot.wait)
            XCTAssertNil(snapshot.ask)
            XCTAssertEqual(snapshot.summaryProblem?.code, "task.external_may_be_active")
            XCTAssertEqual(snapshot.summaryProblem?.params["external"], "Lark #42")
            XCTAssertEqual(snapshot.summary, "请手动检查「Lark #42」。本地任务已取消，这项外部安排可能仍然有效。")
            XCTAssertTrue(restored.cancel(id).isEmpty)
            XCTAssertTrue(restored.tasks.isEmpty)
            XCTAssertEqual(restored.history, [saved])
        }
    }

    /// Saved waiting and asking tasks read back; a store that refused them would lose all history.
    @MainActor
    func testWaitingAndAskingTasksAreSavedAndReadBack() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = LocalTaskRepository(home: home, store: SQLiteStore(home: home))
        let (ledger, id) = try runningTask()
        ledger.onTask = {
            do { try repository.save($0) } catch { XCTFail("\(error)") }
        }
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done", text: waitReport,
            session: TaskSession(executor: "claude", id: "s-1"), at: Self.start)
        var saved = try repository.loadTasks()
        XCTAssertEqual(saved.first?.status, TaskRecord.waiting)
        XCTAssertEqual(saved.first?.wait?.listen, true)
        XCTAssertEqual(saved.first?.session, TaskSession(executor: "claude", id: "s-1"))
        XCTAssertTrue(
            ledger.askToKeepWaiting(
                id, question: CoreProblem("task.keep_waiting", ["note": "等你确认"], text: "还要等吗？")))
        saved = try repository.loadTasks()
        XCTAssertEqual(saved.first?.status, TaskRecord.asking)
        XCTAssertEqual(saved.first?.ask?.by, .openhoot)
    }

    @MainActor
    func testWakeStartsTheNextTurnWithWhatHappened() throws {
        let (ledger, id) = try runningTask()
        let first = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(id, revision: first, status: "done", text: waitReport, at: Self.start)
        XCTAssertEqual(
            ledger.wake(
                id, reason: .timer, text: "The time you set has come.", at: Self.start + 1),
            [.continued(id)])
        let task = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(task.status, "running")
        XCTAssertEqual(task.revision, first + 1)
        XCTAssertEqual(task.continuation?.reason, .timer)
        XCTAssertEqual(task.continuation?.previous, "WAIT: 等你确认")
        XCTAssertEqual(task.timerTurns, [Self.start + 1])
        XCTAssertNil(task.wait)
        // Only a waiting or asking task wakes.
        XCTAssertEqual(ledger.wake(id, reason: .timer, text: "again"), [])

        // Its next report ends the wait; done clears everything that only meant waiting.
        XCTAssertTrue(
            ledger.finish(
                id, revision: task.revision, status: "done", text: "SUMMARY: 已写入 纪要.md",
                at: Self.start + 2))
        let done = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(done.status, "done")
        XCTAssertNil(done.continuation)
        XCTAssertNil(done.waitingSince)
        XCTAssertNil(done.timerTurns)
        XCTAssertEqual(done.resultMode, .pending)
    }

    @MainActor
    func testAnswersContinueTheAgentAndOpenHootWaitingOptionsAreHandledLocally() throws {
        let (ledger, id) = try runningTask()
        var revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text: "ASK: 给冰发：我到了？\n```openhoot\n{\"options\": [\"发送\", \"先不发\"]}\n```", at: Self.start)
        XCTAssertEqual(ledger.task(id)?.status, TaskRecord.asking)
        XCTAssertEqual(ledger.task(id)?.ask?.by, .agent)
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: "  "), [])
        XCTAssertEqual(ledger.reply(id, revision: revision - 1, answer: "发送"), [])
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: "发送"), [.continued(id)])
        XCTAssertEqual(ledger.task(id)?.continuation?.reason, .reply)
        XCTAssertTrue(ledger.task(id)?.continuation?.text.contains("\"发送\"") == true)

        // Run now for a waiting task.
        revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(id, revision: revision, status: "done", text: waitReport, at: Self.start)
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: "x"), [])
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: nil), [.continued(id)])
        XCTAssertEqual(ledger.task(id)?.continuation?.reason, .run)

        // OpenHoot's own question: keep waiting without a turn, or cancel.
        revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(id, revision: revision, status: "done", text: waitReport, at: Self.start)
        XCTAssertTrue(
            ledger.askToKeepWaiting(
                id,
                question: CoreProblem("task.keep_waiting", ["note": "等你确认"], text: "还要继续等吗？"),
                at: Self.start + 5))
        XCTAssertEqual(ledger.task(id)?.summaryProblem?.code, "task.keep_waiting")
        XCTAssertEqual(ledger.task(id)?.ask?.by, .openhoot)
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: "  \n"), [])
        XCTAssertEqual(ledger.task(id)?.status, TaskRecord.asking)
        XCTAssertEqual(
            ledger.reply(id, revision: revision, answer: TaskAsk.keepWaiting, at: Self.start + 6),
            [])
        XCTAssertEqual(ledger.task(id)?.status, TaskRecord.waiting)
        XCTAssertEqual(ledger.task(id)?.keptAt, Self.start + 6)
        XCTAssertEqual(ledger.task(id)?.summary, "等你确认")
        ledger.askToKeepWaiting(
            id, question: CoreProblem("task.keep_waiting", ["note": "等你确认"], text: "还要继续等吗？"))
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: TaskAsk.stopWaiting), [])
        XCTAssertEqual(ledger.task(id)?.status, "cancelled")
        XCTAssertNil(ledger.task(id)?.wait)
    }

    @MainActor
    func testLiteralWaitingControlNamesResumeTheAgentWithoutSelectingButtons() throws {
        for text in [TaskAsk.keepWaiting, TaskAsk.stopWaiting] {
            let (ledger, id) = try runningTask()
            let revision = try XCTUnwrap(ledger.task(id)).revision
            ledger.finish(id, revision: revision, status: "done", text: waitReport, at: Self.start)
            let question = CoreProblem("task.keep_waiting", text: "Keep waiting?")
            XCTAssertTrue(ledger.askToKeepWaiting(id, question: question))
            let questionID = try XCTUnwrap(ledger.task(id)?.ask?.id)
            XCTAssertEqual(
                ledger.reply(id, revision: revision, answer: text, questionID: questionID, replyKind: .text),
                [.continued(id)])
            XCTAssertEqual(ledger.task(id)?.continuation?.followUpText, text)
        }
    }

    @MainActor
    func testAReplyCannotMoveToAnotherQuestionInTheSameRevision() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text: #"WAIT: Waiting"# + "\n" + #"```openhoot"# + "\n"
                + #"{"listen":true,"checkpointQuestion":{"text":"Ready?","options":["Yes","No"]}}"#
                + "\n```", at: Self.start)
        let question = CoreProblem("task.keep_waiting", text: "Keep waiting?")
        XCTAssertTrue(ledger.askToKeepWaiting(id, question: question, at: Self.start))
        let first = try XCTUnwrap(ledger.task(id)?.ask?.id)
        XCTAssertEqual(
            ledger.reply(
                id, revision: revision, answer: TaskAsk.keepWaiting, questionID: first, replyKind: .option),
            [])
        XCTAssertEqual(ledger.task(id)?.status, TaskRecord.waiting)
        XCTAssertTrue(ledger.askAtCheckpoint(id, at: Self.start))
        let second = try XCTUnwrap(ledger.task(id)?.ask?.id)
        XCTAssertNotEqual(first, second)
        for kind in [TaskReplyKind.text, .option] {
            XCTAssertEqual(ledger.reply(id, revision: revision, answer: "Yes", questionID: first, replyKind: kind), [])
        }
        XCTAssertEqual(ledger.task(id)?.ask?.id, second)
        XCTAssertEqual(
            ledger.reply(id, revision: revision, answer: "Yes", questionID: second, replyKind: .option),
            [.continued(id)])
    }

    @MainActor
    func testFreeReplyToKeepWaitingContinuesTheOriginalSession() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        let session = TaskSession(executor: "codex", id: "thread-1")
        ledger.finish(id, revision: revision, status: "done", text: waitReport, session: session, at: Self.start)
        let question = CoreProblem("task.keep_waiting", ["note": "等你确认"], text: "还要继续等吗？")
        XCTAssertTrue(ledger.askToKeepWaiting(id, question: question))

        let answer = "再等到明天早上，先把进度发给我。"
        XCTAssertEqual(ledger.reply(id, revision: revision - 1, answer: answer), [])
        XCTAssertEqual(ledger.task(id)?.status, TaskRecord.asking)
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: answer), [.continued(id)])
        let task = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(task.status, "running")
        XCTAssertEqual(task.session, session)
        XCTAssertEqual(task.revision, revision + 1)
        XCTAssertNil(task.wait)
        XCTAssertNil(task.ask)
        let continuation = try XCTUnwrap(task.continuation)
        XCTAssertEqual(continuation.reason, .reply)
        XCTAssertEqual(continuation.previous, "WAIT: 等你确认")
        XCTAssertEqual(continuation.followUpText, answer)
        XCTAssertTrue(continuation.text.contains(question.legacyText))
        XCTAssertTrue(continuation.text.contains(answer))
        XCTAssertTrue(task.instruction.contains(continuation.text))
    }

    @MainActor
    func testCheckpointQuestionIsPutAtMostOnceAnHour() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text:
                "WAIT: 等你到广州\n```openhoot\n{\"listen\": true, \"checkpointQuestion\": {\"text\": \"到广州了吗？\", \"options\": [\"到了\", \"还没\"]}}\n```",
            at: Self.start)
        XCTAssertTrue(ledger.askAtCheckpoint(id, at: Self.start))
        XCTAssertEqual(ledger.task(id)?.ask?.question, "到广州了吗？")
        XCTAssertEqual(ledger.task(id)?.ask?.by, .agent)
        // The answer continues the agent; until then the wait (listen) is kept.
        XCTAssertEqual(ledger.task(id)?.wait?.listen, true)
        XCTAssertEqual(ledger.reply(id, revision: revision, answer: "还没"), [.continued(id)])
        let next = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: next, status: "done",
            text:
                "WAIT: 等你到广州\n```openhoot\n{\"checkpointQuestion\": {\"text\": \"到广州了吗？\", \"options\": [\"到了\"]}}\n```",
            at: Self.start + 10)
        XCTAssertTrue(ledger.askAtCheckpoint(id, at: Self.start + 20))
    }

    @MainActor
    func testCancelEndsAWaitOrUndoesWhatTheAgentArranged() throws {
        let (ledger, id) = try runningTask()
        var revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(id, revision: revision, status: "done", text: waitReport, at: Self.start)
        XCTAssertEqual(ledger.cancel(id), [])
        XCTAssertEqual(ledger.task(id)?.status, "cancelled")
        XCTAssertNil(ledger.task(id)?.wait)

        let (second, secondID) = try runningTask()
        revision = try XCTUnwrap(second.task(secondID)).revision
        second.finish(
            secondID, revision: revision, status: "done",
            text:
                "WAIT: 明早九点发出\n```openhoot\n{\"wakeAt\": \"2026-11-19T09:00:00+08:00\", \"external\": \"Lark 定时消息 42\"}\n```",
            at: Self.start)
        XCTAssertEqual(second.cancel(secondID, at: Self.start + 1), [.continued(secondID)])
        let cleanup = try XCTUnwrap(second.task(secondID))
        XCTAssertEqual(cleanup.status, "running")
        XCTAssertEqual(cleanup.cleanup, true)
        XCTAssertEqual(cleanup.continuation?.reason, .cancel)
        XCTAssertTrue(cleanup.continuation?.text.contains("Lark 定时消息 42") == true)
        // The clean-up turn's own report never makes it wait or finish as done.
        XCTAssertTrue(
            second.finish(
                secondID, revision: cleanup.revision, status: "done", text: "SUMMARY: 已撤销定时消息",
                at: Self.start + 2))
        XCTAssertEqual(second.task(secondID)?.status, "cancelled")
        XCTAssertEqual(second.task(secondID)?.summary, "已取消；已撤销定时消息")
        // The prefix is the core's, the rest the agent's: the code keeps them apart.
        XCTAssertEqual(
            second.task(secondID)?.summaryProblem,
            CoreProblem("task.cleanup_done", ["summary": "已撤销定时消息"], text: "已取消；已撤销定时消息"))
        XCTAssertNil(second.task(secondID)?.resultMode)

        // The warning lives in the App snapshot. Opening history cannot run another cleanup.
        let restored = TaskLedger()
        restored.restore([cleanup])
        XCTAssertTrue(restored.tasks.isEmpty)
        XCTAssertEqual(restored.history, [cleanup])
        let warning = WireMapping.history(try XCTUnwrap(restored.resultTask(secondID)))
        XCTAssertEqual(warning.status, .cancelled)
        XCTAssertEqual(warning.summaryProblem?.code, "task.cleanup_interrupted")
    }

    @MainActor
    func testDetectorResumesAndAmendsAWaitingTaskInItsConversation() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(id, revision: revision, status: "done", text: waitReport, at: Self.start)
        let speech = TaskTranscriptContext(
            meetingID: "m2", sentences: [], provisional: [], quote: "我到广州了")
        let effects = try ledger.apply(
            TaskUpdate(
                action: "resume", id: id, key: "notes", origin: "user", kind: "note",
                title: "整理纪要", dispatchText: "正在整理纪要", instruction: "会开完了把纪要整理成 Markdown",
                quote: "我到广州了", repo: nil), at: Self.start + 1, context: speech)
        XCTAssertEqual(effects, [.restart(id)])
        let task = try XCTUnwrap(ledger.task(id))
        XCTAssertEqual(task.continuation?.reason, .speech)
        XCTAssertEqual(task.continuation?.previous, "WAIT: 等你确认")
        XCTAssertTrue(task.continuation?.text.contains("capture m2") == true)
        XCTAssertTrue(task.continuation?.text.contains("我到广州了") == true)
        XCTAssertEqual(task.contexts?.last?.meetingID, "m2")

        // An amend of a running task is a fresh request, as before.
        _ = try ledger.apply(
            TaskUpdate(
                action: "amend", id: id, key: "notes", origin: "user", kind: "note",
                title: "整理纪要", dispatchText: "正在整理纪要", instruction: "纪要只写决定",
                quote: "只写决定", repo: nil), at: Self.start + 2)
        XCTAssertNil(ledger.task(id)?.continuation)

        // An amend of a waiting task continues its conversation with the new request.
        let next = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(id, revision: next, status: "done", text: waitReport, at: Self.start + 3)
        _ = try ledger.apply(
            TaskUpdate(
                action: "amend", id: id, key: "notes", origin: "user", kind: "note",
                title: "整理纪要", dispatchText: "正在整理纪要", instruction: "纪要只写决定和负责人",
                quote: "再加上负责人", repo: nil), at: Self.start + 4)
        XCTAssertEqual(ledger.task(id)?.continuation?.reason, .amend)
        XCTAssertTrue(
            ledger.task(id)?.continuation?.text.contains("纪要只写决定和负责人") == true)
    }

    @MainActor
    func testAReportOpenHootCannotUseFailsTheTask() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        XCTAssertTrue(
            ledger.finish(
                id, revision: revision, status: "done", text: "WAIT: 等等", at: Self.start))
        XCTAssertEqual(ledger.task(id)?.status, "failed")
        XCTAssertEqual(ledger.task(id)?.summaryProblem?.code, "task.invalid_report")
        XCTAssertTrue(CoreProblem.codes.contains("task.invalid_report"))
    }

    /// Review fixes (PR 237): outside arrangements outlive a wake, and a running turn's cancel
    /// still undoes them.
    @MainActor
    func testOutsideArrangementsAreUndoneAfterLaterTurns() throws {
        let (ledger, id) = try runningTask()
        var revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text:
                "WAIT: 明早九点发出\n```openhoot\n{\"wakeAt\": \"2026-11-19T09:00:00+08:00\", \"external\": \"Lark 定时消息 42\"}\n```",
            at: Self.start)
        _ = ledger.wake(
            id, reason: .timer, text: "The time you set has come.", at: Self.start + 1)
        revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text: "ASK: 还要发吗？\n```openhoot\n{\"options\": [\"发\", \"不发\"]}\n```",
            at: Self.start + 2)
        XCTAssertEqual(ledger.task(id)?.external, "Lark 定时消息 42")
        XCTAssertEqual(ledger.cancel(id, at: Self.start + 3), [.continued(id)])
        XCTAssertEqual(ledger.task(id)?.cleanup, true)
        XCTAssertTrue(ledger.task(id)?.continuation?.text.contains("Lark 定时消息 42") == true)

        // A turn still running is stopped first, then the clean-up turn runs.
        let (second, secondID) = try runningTask()
        revision = try XCTUnwrap(second.task(secondID)).revision
        second.finish(
            secondID, revision: revision, status: "done",
            text: "WAIT: 等着\n```openhoot\n{\"listen\": true, \"external\": \"日历提醒\"}\n```",
            at: Self.start)
        _ = second.wake(secondID, reason: .run, text: "Do it now.", at: Self.start + 1)
        XCTAssertEqual(second.cancel(secondID, at: Self.start + 2), [.cancel(secondID), .continued(secondID)])
        let cleanup = try XCTUnwrap(second.task(secondID))
        XCTAssertTrue(
            second.finish(
                secondID, revision: cleanup.revision, status: "done", text: "SUMMARY: 已删除日历提醒",
                at: Self.start + 3))
        XCTAssertEqual(second.task(secondID)?.status, "cancelled")
        XCTAssertNil(second.task(secondID)?.external)
    }

    /// A checkpoint question must preserve the last report for the next local turn.
    @MainActor
    func testCheckpointQuestionsKeepTheWaitReport() throws {
        let (ledger, id) = try runningTask()
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text:
                "WAIT: 等你到广州\n```openhoot\n{\"checkpointQuestion\": {\"text\": \"到广州了吗？\", \"options\": [\"到了\"]}}\n```",
            at: Self.start)
        ledger.askAtCheckpoint(id, at: Self.start)
        _ = ledger.wake(
            id, reason: .timer, text: "The time you set has come.", at: Self.start + 1)
        XCTAssertEqual(ledger.task(id)?.continuation?.previous, "WAIT: 等你到广州")

    }

    // MARK: Wake-ups

    @MainActor
    private final class Clock {
        var now = AsyncTaskTests.start
        var sleeps: [Double] = []
        var waiters: [CheckedContinuation<Void, Error>] = []
        func sleep(_ ms: Double) async throws {
            sleeps.append(ms)
            try await withCheckedThrowingContinuation { waiters.append($0) }
        }
        func advance(to time: Double) {
            now = time
            let pending = waiters
            waiters = []
            for waiter in pending { waiter.resume() }
        }
        func release() {
            let pending = waiters
            waiters = []
            for waiter in pending { waiter.resume(throwing: CancellationError()) }
        }
    }

    @MainActor
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @MainActor
    func testTimerWakesTheTaskAndSaysWhenItIsLate() async throws {
        let (ledger, id) = try runningTask()
        let clock = Clock()
        var effects: [TaskEffect] = []
        let wakeups = TaskWakeups(
            ledger: ledger, now: { clock.now }, sleep: { try await clock.sleep($0) },
            handle: { effects += $0 })
        let revision = try XCTUnwrap(ledger.task(id)).revision
        let wakeAt = Self.start + 3_600_000
        ledger.finish(
            id, revision: revision, status: "done",
            text: "WAIT: 一小时后\n```openhoot\n{\"wakeAt\": \"\(AgentClock.local(wakeAt))\"}\n```",
            at: Self.start)
        wakeups.changed()
        await settle()
        XCTAssertEqual(clock.sleeps, [3_600_000])
        clock.advance(to: wakeAt + 30 * 60_000)
        await settle()
        XCTAssertEqual(effects, [.continued(id)])
        let text = try XCTUnwrap(ledger.task(id)?.continuation?.text)
        XCTAssertTrue(text.contains("passed 30 minutes ago"), text)
        XCTAssertTrue(text.contains("still makes sense now"), text)
        // The agent's own tools take outside steps unconfirmed: a late turn asks first.
        XCTAssertTrue(text.contains("ASK before a step with outside effects"), text)
        XCTAssertEqual(
            TaskWakeups.timerText(wakeAt, at: wakeAt + 60_000),
            "The time you set has come (\(AgentClock.local(wakeAt))).")
        wakeups.shutdown()
        clock.release()
    }

    /// Exercise the live transitions that accumulate timer turns, without restoring saved work.
    @MainActor
    private func waitingTask(timerTurns: [Double], checkpoint: Bool = false) throws -> (TaskLedger, String) {
        let (ledger, id) = try runningTask()
        let question = checkpoint ? #","checkpointQuestion":{"text":"到广州了吗？","options":["到了"]}"# : ""
        let report = """
            WAIT: 等你到广州
            ```openhoot
            {"wakeAt":"\(AgentClock.local(Self.start - 60_000))"\(question)}
            ```
            """
        for time in timerTurns {
            let revision = try XCTUnwrap(ledger.task(id)?.revision)
            XCTAssertTrue(ledger.finish(id, revision: revision, status: "done", text: report, at: time))
            XCTAssertEqual(ledger.wake(id, reason: .timer, text: "Check again", at: time), [.continued(id)])
        }
        let revision = try XCTUnwrap(ledger.task(id)?.revision)
        XCTAssertTrue(ledger.finish(id, revision: revision, status: "done", text: report, at: Self.start))
        return (ledger, id)
    }

    @MainActor
    func testTimerTurnsAreSpacedAndLimitedToADay() async throws {
        let clock = Clock()
        var effects: [TaskEffect] = []
        var asked: [String] = []
        let (spaced, _) = try waitingTask(timerTurns: [Self.start - 60_000])
        let spacedWakeups = TaskWakeups(
            ledger: spaced, now: { clock.now }, sleep: { try await clock.sleep($0) },
            handle: { effects += $0 })
        spacedWakeups.changed()
        await settle()
        XCTAssertEqual(effects, [])
        XCTAssertEqual(clock.sleeps, [TaskLedger.timerSpacing - 60_000])
        spacedWakeups.shutdown()
        clock.release()

        // A day's turns used up: OpenHoot asks instead of starting another.
        let turns = (1...TaskLedger.timerTurnsPerDay).reversed().map {
            Self.start - Double($0) * TaskLedger.timerSpacing
        }
        let (capped, id) = try waitingTask(timerTurns: turns)
        let cappedWakeups = TaskWakeups(
            ledger: capped, now: { clock.now }, sleep: { try await clock.sleep($0) },
            handle: { effects += $0 }, asked: { asked.append($0) })
        cappedWakeups.checkpoint(.woke)
        XCTAssertEqual(effects, [])
        XCTAssertEqual(capped.task(id)?.status, TaskRecord.asking)
        XCTAssertEqual(capped.task(id)?.ask?.by, .openhoot)
        XCTAssertEqual(asked, [id])
        cappedWakeups.shutdown()
        clock.release()
    }

    /// A task asking its agent's checkpoint question after a day's timer turns keeps the question
    /// and runs its timer once the oldest counted turn leaves the day.
    @MainActor
    func testACappedTimerBehindACheckpointQuestionRunsWhenTheDayFreesUp() async throws {
        let clock = Clock()
        var effects: [TaskEffect] = []
        let oldest = Self.start - TaskLedger.day + 300_000
        let turns = (0..<TaskLedger.timerTurnsPerDay).map {
            oldest + Double($0) * TaskLedger.timerSpacing
        }
        let (capped, id) = try waitingTask(timerTurns: turns, checkpoint: true)
        XCTAssertTrue(capped.askAtCheckpoint(id, at: Self.start))
        let wakeups = TaskWakeups(
            ledger: capped, now: { clock.now }, sleep: { try await clock.sleep($0) },
            handle: { effects += $0 })
        wakeups.changed()
        await settle()
        XCTAssertEqual(effects, [])
        XCTAssertEqual(capped.task(id)?.ask?.by, .agent)
        XCTAssertEqual(clock.sleeps, [300_000])
        clock.advance(to: oldest + TaskLedger.day)
        await settle()
        XCTAssertEqual(effects, [.continued(id)])
        wakeups.shutdown()
        clock.release()
    }

    @MainActor
    func testTimerRunsDuringACheckpointQuestion() throws {
        let (ledger, id) = try runningTask()
        var now = Self.start
        var effects: [TaskEffect] = []
        let wakeups = TaskWakeups(
            ledger: ledger, now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(60)) },
            handle: { effects += $0 })
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text:
                "WAIT: 等你到广州\n```openhoot\n{\"wakeAt\": \"\(AgentClock.local(Self.start + 3_600_000))\", \"checkpointQuestion\": {\"text\": \"到广州了吗？\", \"options\": [\"到了\"]}}\n```",
            at: Self.start)
        XCTAssertTrue(ledger.askAtCheckpoint(id, at: Self.start))
        XCTAssertTrue(try XCTUnwrap(ledger.task(id)).timerRuns)
        now = Self.start + 3_600_000
        wakeups.checkpoint(.woke)
        XCTAssertEqual(effects, [.continued(id)])
        XCTAssertEqual(ledger.task(id)?.continuation?.reason, .timer)
        wakeups.shutdown()
    }

    @MainActor
    func testCheckpointPutsQuestionsAndConfirmsAWeekLongWait() throws {
        let (ledger, id) = try runningTask()
        var asked: [String] = []
        var now = Self.start
        let wakeups = TaskWakeups(
            ledger: ledger, now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(60)) },
            handle: { _ in }, asked: { asked.append($0) })
        let revision = try XCTUnwrap(ledger.task(id)).revision
        ledger.finish(
            id, revision: revision, status: "done",
            text:
                "WAIT: 等你到广州\n```openhoot\n{\"listen\": true, \"checkpointQuestion\": {\"text\": \"到广州了吗？\", \"options\": [\"到了\", \"还没\"]}}\n```",
            at: Self.start)
        wakeups.checkpoint(.woke)
        XCTAssertEqual(ledger.task(id)?.ask?.question, "到广州了吗？")
        XCTAssertEqual(asked, [id])

        // A week later OpenHoot itself asks whether to keep waiting.
        let (second, secondID) = try runningTask()
        let secondRevision = try XCTUnwrap(second.task(secondID)).revision
        second.finish(
            secondID, revision: secondRevision, status: "done",
            text: "WAIT: 等 PR 合并\n```openhoot\n{\"listen\": true}\n```", at: Self.start)
        let later = TaskWakeups(
            ledger: second, now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(60)) },
            handle: { _ in }, asked: { asked.append($0) })
        now = Self.start + TaskLedger.keepAliveAfter
        later.checkpoint(.captureStarted)
        XCTAssertEqual(second.task(secondID)?.ask?.by, .openhoot)
        XCTAssertEqual(second.task(secondID)?.ask?.options, [TaskAsk.keepWaiting, TaskAsk.stopWaiting])
        XCTAssertEqual(
            second.reply(secondID, revision: secondRevision, answer: TaskAsk.keepWaiting, at: now), [])
        later.checkpoint(.woke)
        XCTAssertEqual(second.task(secondID)?.status, TaskRecord.waiting)
        wakeups.shutdown()
        later.shutdown()
    }

    // MARK: Contract

    func testWireCarriesWaitingAndAskingTasksAndTheirCommands() throws {
        var snapshot = TaskSnapshot(
            id: "t1", seq: 1, origin: .user, kind: .action, title: "发消息", dispatchText: "正在发消息",
            status: .asking, startedAt: 1)
        snapshot.wait = TaskWaitSnapshot(note: "等你到广州", listens: true, checkpointQuestion: "到广州了吗？")
        let questionID = UUID()
        snapshot.ask = TaskAskSnapshot(question: "到广州了吗？", options: ["到了", "还没"], by: "agent", id: questionID)
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(TaskSnapshot.self, from: data), snapshot)
        let object = try jsonObject(data)
        XCTAssertEqual(object["status"] as? String, "asking")
        XCTAssertEqual((object["ask"] as? [String: Any])?["by"] as? String, "agent")

        for command in [
            AppMessage.taskReply(id: "t1", revision: 3, answer: "到了"),
            .taskReply(id: "t1", revision: 3, answer: "到了", questionID: questionID, replyKind: .option),
            .taskReply(id: "t1", revision: 3, answer: "等一下", questionID: questionID, replyKind: .text),
            .taskReply(id: "t1", revision: 3, answer: nil), .systemWoke,
        ] {
            let encoded = try JSONEncoder().encode(command)
            let decoded = try JSONDecoder().decode(AppMessage.self, from: encoded)
            // Key order is not stable between encodings; compare the objects.
            XCTAssertEqual(
                try jsonObject(JSONEncoder().encode(decoded)) as NSDictionary,
                try jsonObject(encoded) as NSDictionary)
        }
        XCTAssertEqual(
            try jsonObject(JSONEncoder().encode(AppMessage.systemWoke))["type"] as? String,
            "system.woke")
        XCTAssertEqual(
            try JSONDecoder().decode(Cue.self, from: Data("\"asking\"".utf8)), .asking)
    }

    func testDeferRulesShipWithTheExecutionPolicy() throws {
        let policy = try ProductPolicy.load()
        XCTAssertTrue(policy.execution.deferRules.contains("WAIT"))
        XCTAssertFalse(policy.execution.deferRules.contains("meeting.ended"))
        XCTAssertTrue(
            policy.execution.deferRules.contains("came late or its condition was inferred"),
            "A late or inferred turn asks before an outside step its own tools would not confirm")
        XCTAssertFalse(policy.execution.commonRules.contains("WAIT:"))
    }
}
