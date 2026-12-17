import Foundation
import OpenHootContracts
import OpenHootPorts
import OpenHootSupport
import XCTest

@testable import OpenHootApplication
@testable import OpenHootDomain

/// Problem codes (PX): every sentence the core writes for the person comes with a code, and the
/// sentence itself stays what older Apps have always shown.
@MainActor
final class CoreProblemTests: XCTestCase {
    private func update(title: String, dispatch: String) -> TaskUpdate {
        TaskUpdate(
            action: "create", id: nil, key: "fixture", origin: "user", kind: "research",
            title: title, dispatchText: dispatch, instruction: title, quote: "嘿 Catch，\(title)", repo: nil)
    }

    private func created(_ ledger: TaskLedger, title: String = "查询天气", dispatch: String = "Checking")
        throws -> TaskRecord
    {
        _ = try ledger.apply(update(title: title, dispatch: dispatch), at: 0, spoken: 0..<4)
        return try XCTUnwrap(ledger.tasks.last)
    }

    func testLedgerSentencesCarryTheirCodesAndKeepTheirText() throws {
        let ledger = TaskLedger()
        let task = try created(ledger)
        XCTAssertEqual(task.dispatchText, "正在查询天气")
        XCTAssertEqual(task.dispatchProblem?.code, "task.starting")
        XCTAssertEqual(task.dispatchProblem?.params, ["title": "查询天气"])
        XCTAssertEqual(task.dispatchProblem?.legacyText, task.dispatchText)

        let english = try created(TaskLedger(), title: "Check weather", dispatch: "Checking weather")
        XCTAssertNil(english.dispatchProblem, "the detector's own line is content")

        XCTAssertTrue(ledger.finish(task.id, revision: task.revision, status: "done", text: ""))
        let empty = try XCTUnwrap(ledger.task(task.id))
        XCTAssertEqual(empty.summary, "执行结束，但没有返回结果")
        XCTAssertEqual(empty.summaryProblem, CoreProblem("task.no_result", text: "执行结束，但没有返回结果"))

        let blocked = TaskLedger()
        let second = try created(blocked)
        XCTAssertTrue(blocked.finish(second.id, revision: second.revision, status: "done", text: "BLOCKED:"))
        XCTAssertEqual(blocked.task(second.id)?.summaryProblem?.code, "task.blocked_missing_info")
        let reasoned = TaskLedger()
        let third = try created(reasoned)
        XCTAssertTrue(reasoned.finish(third.id, revision: third.revision, status: "done", text: "BLOCKED: 需要仓库地址"))
        XCTAssertNil(reasoned.task(third.id)?.summaryProblem, "an agent's own reason is content")
    }

    /// A run's coded failure becomes the summary's code; its legacy text is the summary as the
    /// ledger cut it, so the two always agree.
    func testExecutionProblemFollowsTheLedgerSummary() throws {
        let ledger = TaskLedger()
        let task = try created(ledger)
        let text = "任务或上下文未能保存，执行尚未开始，请检查本机存储。\ndisk full"
        XCTAssertTrue(
            ledger.finish(
                task.id, revision: task.revision, status: "failed", text: text,
                problem: CoreProblem("task.persist_failed", text: "")))
        let failed = try XCTUnwrap(ledger.task(task.id))
        XCTAssertEqual(failed.summary, text)
        XCTAssertEqual(failed.summaryProblem?.code, "task.persist_failed")
        XCTAssertEqual(failed.summaryProblem?.legacyText, failed.summary)

        let agent = TaskLedger()
        let other = try created(agent)
        XCTAssertTrue(agent.finish(other.id, revision: other.revision, status: "failed", text: "lint failed"))
        XCTAssertNil(agent.task(other.id)?.summaryProblem)
    }

    func testOfflineRestoreLeavesSavedWorkUntouched() throws {
        var running = try created(TaskLedger())
        running.archived = false
        let restored = TaskLedger()
        restored.restore([running])
        XCTAssertTrue(restored.tasks.isEmpty)
        let record = try XCTUnwrap(restored.history.first)
        XCTAssertEqual(record.revision, running.revision)
        XCTAssertEqual(record.status, running.status)
        XCTAssertEqual(record.archived, running.archived)
        XCTAssertNil(record.summaryProblem)
    }

    func testHistoryExplainsInterruptionsOnlyInTheAppSnapshot() throws {
        let ledger = TaskLedger()
        var running = try created(ledger)
        running.archived = false
        var routing = try created(TaskLedger(), title: "整理结果")
        routing.status = "done"
        routing.resultMode = .pending
        routing.archived = true
        let restored = TaskLedger()
        restored.restore([running, routing])
        let interrupted = WireMapping.history(try XCTUnwrap(restored.resultTask(running.id)))
        XCTAssertEqual(interrupted.status, .failed)
        XCTAssertEqual(interrupted.summary, "执行因核心退出而中断，请确认已有操作后再继续。")
        XCTAssertEqual(interrupted.summaryProblem?.code, "task.interrupted")
        XCTAssertEqual(interrupted.summaryProblem?.legacyText, interrupted.summary)
        let result = WireMapping.history(try XCTUnwrap(restored.resultTask(routing.id)))
        XCTAssertEqual(result.resultMode, .failed)
        XCTAssertEqual(restored.history, [running, routing])
        XCTAssertEqual(result.resultError, "结果整理因核心退出而中断，原始结果已保留。")
        XCTAssertEqual(result.resultProblem?.code, "result.routing_interrupted")
    }

    func testPageErrorsCarryTheirProblem() {
        let fallback = CoreProblem("page.unavailable", text: "结果页面生成不可用。")
        let error: Error = GenerativeUIError.problem(fallback)
        XCTAssertEqual(error.localizedDescription, "结果页面生成不可用。")
        XCTAssertEqual(CoreProblem.of(error), fallback)
        XCTAssertEqual(CoreProblem.of(GenerativeUIError.operationInProgress)?.code, "page.in_progress")
        XCTAssertNil(CoreProblem.of(CoreFailure("plain")))
    }

    func testCarriedOverNoticeKeepsItsPrefixedSentence() {
        let notice = CoreProblem("speech.final_timeout", text: "转写收尾超时，最后一句可能不完整").carriedOver
        XCTAssertEqual(notice.previous, true)
        XCTAssertEqual(notice.legacyText, "上一段采集：转写收尾超时，最后一句可能不完整")
    }

    // MARK: Sources

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let sharedSources = ["packages/core/src", "packages/connectors/src"]

    private func sources(_ directories: [String]) throws -> [(path: String, lines: [String])] {
        var files: [(String, [String])] = []
        for directory in directories {
            let base = Self.root.appendingPathComponent(directory)
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let relative = String(url.path.dropFirst(Self.root.path.count + 1))
                files.append((relative, try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")))
            }
        }
        return files.sorted { $0.0 < $1.0 }
    }

    /// Files whose Chinese text is not a message to the person.
    private static let exempt: Set<String> = [
        "packages/core/src/OpenHootTransport/CoreHTTPRouter.swift",
        "packages/core/src/OpenHootDomain/Capture/WakeAcknowledgement.swift",
        // Speech grammars contain input vocabulary. Session feedback is checked separately from input.
        "packages/core/src/OpenHootApplication/Skydive/SkydiveUtterance.swift",
        "packages/core/src/OpenHootApplication/Skydive/SkydiveContinuation.swift",
        "packages/core/src/OpenHootKit/SkydiveCommandBoundary.swift",
        "packages/core/src/OpenHootDomain/Tasks/TaskClarificationWords.swift",  // spoken input vocabulary
        "packages/core/src/OpenHootDomain/Tasks/TaskFailure.swift",
        "packages/core/src/OpenHootTelemetry/LogCatalog.swift",
    ]

    /// A Chinese literal outside a `CoreProblem(…)` is either the legacy sentence of one built a
    /// few lines away, or a listed exception with its reason.
    private static let allowed: [String: String] = [
        "[零〇一二三四五六七八九十百千万两兩]": "dictation list numeral recognition, not a user-facing message",
        "无法启动（": "executor fault message; its code is set on the same fault",
        "也失败：": "executor fault message; its code is set on the same fault",
        "任务已超时": "executor fault message; its code is set on the same fault",
        "然后重新检查。":
            "network advice inside executor.offline_* and installer_unreachable legacy sentences",
        "不走代理时": "the route inside executor.offline_*'s legacy sentence; parameters proxy/address",
        "没有走代理": "the route inside executor.installer_unreachable's legacy sentence",
        "没有输出": "an empty output inside executor problems' legacy sentences; parameter output",
        "无法解析\"": "curl's reason inside executor network legacy sentences; parameter curl",
        "无法建立连接": "curl's reason inside executor network legacy sentences; parameter curl",
        "加密连接握手失败": "curl's reason inside executor network legacy sentences; parameter curl",
        "服务器没有返回数据": "curl's reason inside executor network legacy sentences; parameter curl",
        "连接被中断": "curl's reason inside executor network legacy sentences; parameter curl",
        "SOCKS 代理连接失败": "curl's reason inside executor network legacy sentences; parameter curl",
        "网络请求失败（curl": "curl's reason inside executor network legacy sentences; parameter curl",
        "已确认历史指令": "matches a summary saved by cores before 2026-11-16; never written",
        "缺少必要的信息": "legacy text of task.blocked_missing_info, built in summaryProblem",
        "执行结束，但没有返回结果": "legacy text of task.no_result, built in summaryProblem",
        "连接超时": "the reason word inside speech.retrying's legacy sentence",
        "连接中断\"": "the reason word inside speech.retrying's legacy sentence",
        "服务暂时不可用\"": "the reason word inside speech.retrying's legacy sentence",
        "连接已结束": "the reason word inside speech.retrying's legacy sentence",
        "音频缓冲已满": "the reason word inside speech.retrying's legacy sentence",
        "发送失败\"": "the reason word inside speech.retrying's legacy sentence",
        "长时间没有响应": "the reason word inside speech.retrying's legacy sentence",
        "未知错误": "status word inside speech.rejected's legacy sentence",
        "没有结果": "Claude Code's subtype fallback inside its fault message",
        "上一段采集：": "the prefix of a carried-over notice; the code keeps previous: true",
        "秒后重试（": "legacy text of speech.retrying, whose parameters fill the lines above",
        "请提供非空 OpenRouter API Key。": "GenerativeUIError's sentence; coded by its CoreProblemCarrying conformance",
        "请提供要展示的结果文本。": "GenerativeUIError's sentence; coded by its CoreProblemCarrying conformance",
        "当前操作尚未结束，请等待或先取消。": "GenerativeUIError's sentence; coded by its CoreProblemCarrying conformance",
        "本轮请求记录不完整：": "the trace status beside its errorCode (trace.*) in diagnostics",
    ]

    func testNoCoreMessageCarriesChineseOutsideAProblem() throws {
        let han = try NSRegularExpression(pattern: #""[^"\n]*\p{Han}[^"\n]*""#)
        // Providers can pair a registered code and its legacy text without importing OpenHootContracts.
        let codeLiterals = CoreProblem.codes.map { "\"\($0)\"" }
        var stray: [String] = []
        for (path, lines) in try sources(Self.sharedSources) where !Self.exempt.contains(path) {
            for (index, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                let range = NSRange(line.startIndex..., in: line)
                guard han.firstMatch(in: line, range: range) != nil else { continue }
                let window = lines[max(0, index - 4)...min(lines.count - 1, index + 4)].joined(separator: "\n")
                if window.contains("CoreProblem(") { continue }
                if path.hasPrefix("packages/connectors/"), codeLiterals.contains(where: { line.contains($0) }) {
                    continue
                }
                if Self.allowed.keys.contains(where: { line.contains($0) }) { continue }
                stray.append("\(path):\(index + 1): \(trimmed)")
            }
        }
        XCTAssertEqual(stray, [], "core text without a problem code")
    }

    func testEveryEmittedCodeIsCatalogued() throws {
        let files = try sources(Self.sharedSources)
        let text = files.flatMap(\.lines).joined(separator: "\n")
        let pattern = try NSRegularExpression(pattern: #"CoreProblem\(\s*"([a-z_]+\.[a-z_]+)""#)
        let emitted = Set(
            pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            })
        XCTAssertEqual(emitted.subtracting(CoreProblem.codes), [], "emitted but not catalogued")
        // The catalogue in CoreProblem.swift spells every code once; an emitter spells it again.
        // One pass over the sources counts every quoted code.
        let quoted = try NSRegularExpression(
            pattern: "\"("
                + CoreProblem.codes.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
                + ")\"")
        var spellings: [String: Int] = [:]
        for match in quoted.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let range = Range(match.range(at: 1), in: text) { spellings[String(text[range]), default: 0] += 1 }
        }
        let unused = CoreProblem.codes.filter { spellings[$0, default: 0] < 2 }
        // Codes written by earlier helpers still need translations when the Mac opens old records.
        let persistedCodes: Set<String> = [
            "cloud.budget_reached",
            "cloud.connecting",
            "cloud.invalid_config",
            "cloud.reconnecting",
            "cloud.signed_out",
            "executor.configuring",
            "executor.downloading",
            "executor.downloading_installer",
            "executor.install_failed",
            "executor.install_missing",
            "executor.install_unfinished",
            "executor.install_unprepared",
            "executor.installed",
            "executor.installer_download_failed",
            "executor.installer_unreachable",
            "executor.installing",
            "executor.offline_refused",
            "executor.offline_unreachable",
            "executor.preparing",
            "executor.running_installer",
            "executor.start_failed",
            "executor.start_timed_out",
            "executor.switching",
            "executor.trial_failed",
            "executor.trial_unfinished",
            "model.invalid_result_decision",
            "model.request_failed",
            "page.api_error",
            "page.budget_reached",
            "page.buffer_too_large",
            "page.first_output_timeout",
            "page.http_failed",
            "page.incomplete",
            "page.invalid_stream",
            "page.model_unavailable",
            "page.no_html",
            "page.no_stream",
            "page.no_text",
            "page.rate_limited",
            "page.refused",
            "page.signed_out",
            "page.state_unsaved",
            "page.stream_closed",
            "page.stream_stalled",
            "page.too_large",
            "page.total_timeout",
            "page.unfinished",
            "polish.invalid_response",
            "remote.busy",
            "remote.interrupted",
            "remote.no_agent",
            "remote.no_machine",
            "remote.result_invalid",
            "remote.runner_disabled",
            "remote.unreachable",
            "result.routing_failed",
            "storage.page_unsaved",
            "speech.audio_discarded",
            "speech.audio_unreadable",
            "speech.backfill_expired",
            "speech.backfill_interrupted",
            "speech.cloud_paused",
            "speech.connection_lost_final",
            "speech.final_timeout",
            "speech.network_unavailable",
            "speech.reconnecting",
            "speech.recovery_missing",
            "speech.retrying",
            "speech.send_failed_final",
            "speech.service_unavailable_final",
            "task.proposal_dismissed",
        ]
        XCTAssertEqual(Set(unused), persistedCodes)
    }
}
