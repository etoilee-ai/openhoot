import Foundation

/// Copy for the core's problem codes (`CoreProblem`, docs/contracts/app-helper.md "提示与采集恢复").
/// Keep translations of legacy codes for previously saved records.
package enum CoreProblemText {
    package static func text(
        code: String, params: [String: String], previous: Bool = false, language: AppLanguage
    ) -> String {
        let body = sentence(code: code, params: params, language: language)
        guard previous else { return body }
        return language == .chinese ? "上一段采集：\(body)" : "Previous capture: \(body)"
    }

    /// Whether the code has copy here. An unknown code still renders, as a generic sentence.
    package static func knows(_ code: String) -> Bool { catalog[code] != nil }

    private static func sentence(code: String, params: [String: String], language: AppLanguage)
        -> String
    {
        guard let entry = catalog[code],
            let filled = fill(
                language == .chinese ? entry.chinese : entry.english,
                values(code: code, params: params, language: language))
        else {
            return language == .chinese ? "出了点问题（\(code)）。" : "Something went wrong (\(code))."
        }
        return filled
    }

    /// Parameters as they read in a sentence: reasons and statuses in words, an unknown machine
    /// as "the other device", an embedded problem (`name.code`, `name.<param>`) as its own
    /// sentence.
    private static func values(code: String, params: [String: String], language: AppLanguage)
        -> [String: String]
    {
        var values: [String: String] = [:]
        var embedded: [String: [String: String]] = [:]
        for (key, value) in params {
            guard let dot = key.firstIndex(of: ".") else {
                values[key] = value
                continue
            }
            let name = String(key[..<dot])
            embedded[name, default: [:]][String(key[key.index(after: dot)...])] = value
        }
        for (name, inner) in embedded {
            guard let code = inner["code"] else { continue }
            var params = inner
            params.removeValue(forKey: "code")
            // Inside another sentence an English one loses its full stop.
            var text = sentence(code: code, params: params, language: language)
            if text.hasSuffix("."), !text.hasSuffix("..") { text.removeLast() }
            values[name] = text
        }
        if code.hasPrefix("executor.") {
            values.merge(executorValues(code: code, params: values, language: language)) { $1 }
        }
        let chinese = language == .chinese
        if code == "task.action_outcome" {
            let failed = params["state"] == "failed"
            if values["detail"] == nil {
                values["detail"] =
                    chinese
                    ? (failed ? "操作失败。" : "尚未确认执行结果。")
                    : (failed ? "Action failed." : "Action outcome unconfirmed.")
            }
        }
        if code == "speech.retrying", let reason = params["reason"] {
            values["reason"] = (chinese ? reasonsChinese : reasonsEnglish)[reason] ?? reason
        }
        if code == "speech.rejected", params["status"] == "unknown" {
            values["status"] = chinese ? "未知错误" : "unknown error"
        }
        if code.hasPrefix("remote."), params["machine"] == "" {
            values["machine"] = chinese ? "另一台设备" : "the other device"
        }
        return values
    }

    /// `{name}` takes the value of `name`; a template naming a parameter that has none renders as
    /// unknown. Text in `[…]` stays only when every parameter it names has a nonempty value.
    private static func fill(_ template: String, _ values: [String: String]) -> String? {
        let placeholder = try! NSRegularExpression(pattern: #"\{([a-z]+)\}"#)
        func names(_ text: String) -> [String] {
            placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            }
        }
        var text = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            text += rest[..<open]
            let optional = String(rest[rest.index(after: open)..<close])
            if names(optional).allSatisfy({ values[$0]?.isEmpty == false }) { text += optional }
            rest = rest[rest.index(after: close)...]
        }
        text += rest
        guard names(text).allSatisfy({ values[$0] != nil }) else { return nil }
        // One pass over the template, so a value that itself contains `{…}` stays as written.
        var filled = ""
        var last = text.startIndex
        for match in placeholder.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text),
                let name = Range(match.range(at: 1), in: text)
            else { continue }
            filled += text[last..<whole.lowerBound] + (values[String(text[name])] ?? "")
            last = whole.upperBound
        }
        filled += text[last...]
        filled = filled.trimmingCharacters(in: .whitespaces)
        return filled.replacingOccurrences(
            of: #"(^|\. )the other device"#, with: "$1The other device", options: .regularExpression)
    }

    private static let reasonsChinese = [
        "connect_timeout": "连接超时", "socket_closed": "连接中断", "server_unavailable": "服务暂时不可用",
        "session_ended": "连接已结束", "buffer_full": "音频缓冲已满", "send_failed": "发送失败",
        "response_stalled": "长时间没有响应",
    ]
    private static let reasonsEnglish = [
        "connect_timeout": "connection timed out", "socket_closed": "connection dropped",
        "server_unavailable": "service is temporarily unavailable",
        "session_ended": "connection ended", "buffer_full": "audio buffer is full",
        "send_failed": "audio could not be sent", "response_stalled": "service stopped responding",
    ]

    struct Entry {
        let chinese: String
        let english: String
    }

    private static let catalog = general.merging(executorCatalog) { general, _ in general }

    /// `{name}` is a parameter; text in `[…]` is dropped when a parameter it names is absent.
    private static let general: [String: Entry] = [
        // State notices.
        "cloud.reconnecting": .init(
            chinese: "云端连接已中断，正在重连", english: "Cannot reach the cloud service. Retrying."),
        "capture.detector_unavailable": .init(
            chinese: "任务识别未能准备，请检查安装后重新开始采集",
            english: "Task detection could not start. Check the installation, then start a new capture."),
        "detect.final_timeout": .init(
            chinese: "收尾识别超时，未完成识别的转写已保留，请稍后重试",
            english: "Final task detection timed out. The transcript is kept. Try again later."),
        "detect.final_incomplete": .init(
            chinese: "最后一段转写未完成识别，内容已保留，请稍后重试",
            english: "The last part of the transcript was not checked for tasks. It is kept. Try again later."),
        "detect.updates_skipped": .init(
            chinese: "已跳过 {count} 条无法应用的任务更新",
            english: "Skipped {count} task updates that could not be applied."),
        "detect.stop_target": .init(
            chinese: "没能确定要停止哪项任务，请在任务列表中查看。",
            english: "Couldn’t tell which task to stop. Check your task list."),
        "detect.guidance_unavailable": .init(
            chinese: "无法把改动交给原任务。请查看任务进度，再选择要继续的任务。",
            english: "The original task could not take the change. Check its progress and choose a task to continue."),
        "detect.guidance_unconfirmed": .init(
            chinese: "暂时无法确认原任务是否收到改动，请先检查进度，避免重复操作。",
            english: "Delivery is uncertain. Check progress before repeating your instruction."),
        "detect.failed": .init(
            chinese: "任务识别失败，转写已保留", english: "Task detection failed. The transcript is kept."),
        "storage.task_history_unreadable": .init(
            chinese: "任务历史无法读取，已有数据已保留",
            english: "Task history could not be read. Existing data is kept."),
        "storage.task_unsaved": .init(
            chinese: "任务状态尚未保存，请检查本机存储",
            english: "Task status is not saved yet. Check local storage."),
        "storage.archive_unsaved": .init(
            chinese: "任务归档尚未保存，当前任务已保留，请检查本机存储。",
            english: "Finished tasks could not be archived. Current tasks are kept. Check local storage."),
        "storage.pages_unreadable": .init(
            chinese: "结果页面历史无法读取，已有文件已保留。",
            english: "Result page history could not be read. Existing files are kept."),
        "storage.context_unsaved": .init(
            chinese: "转写上下文尚未保存，已有文件保留；相关任务将在执行前报告错误。",
            english:
                "Transcript context is not saved yet. Existing files are kept; related tasks will report an error before they run."
        ),
        "storage.task_context_unsaved": .init(
            chinese: "任务上下文尚未保存，请检查本机存储；已有结果保留。",
            english: "Task context is not saved yet. Check local storage; existing results are kept."),
        "storage.result_decision_unsaved": .init(
            chinese: "结果展示决定尚未保存，未开始展示，请检查本机存储。",
            english: "How to show the result is not saved yet, so it is not shown. Check local storage."),
        "storage.delete_failed": .init(
            chinese: "记录未能删除，本机数据已保留",
            english: "This record could not be deleted. Nothing was removed."),
        "storage.page_unsaved": .init(
            chinese: "结果页面尚未保存，请检查本机存储。",
            english: "The result page is not saved yet. Check local storage."),
        "storage.feedback_unsaved": .init(
            chinese: "反馈尚未保存，请检查本机存储",
            english: "Your feedback is not saved yet. Check local storage."),
        // Speech.
        "speech.local_failed": .init(chinese: "本地语音输入失败：{detail}", english: "Local dictation failed: {detail}"),
        "speech.audio_lost": .init(
            chinese: "约 {seconds} 秒音频未能恢复，请补充遗漏内容",
            english: "About {seconds} s of audio could not be recovered. Repeat anything important."),
        "speech.retrying": .init(
            chinese: "语音识别{reason}，{seconds} 秒后重试（{attempt}/10）",
            english: "Transcription: {reason}. Retrying in {seconds} s ({attempt}/10)."),
        "speech.reconnecting": .init(
            chinese: "语音识别正在重连（{attempt}/10）",
            english: "Reconnecting transcription ({attempt}/10)."),
        "speech.network_unavailable": .init(
            chinese: "网络不可用，继续缓存音频，等待网络恢复",
            english: "No network. Audio is kept on this device until the network is back."),
        "speech.connection_lost_final": .init(
            chinese: "转写连接中断，最后一句可能不完整。请检查网络后重新开始",
            english:
                "Transcription disconnected. The last sentence may be incomplete. Check the network, then start again."),
        "speech.service_unavailable_final": .init(
            chinese: "转写服务暂时不可用，最后一句可能不完整。请稍后重新开始",
            english:
                "Transcription is temporarily unavailable. The last sentence may be incomplete. Start again later."),
        "speech.send_failed_final": .init(
            chinese: "转写发送失败，最后一句可能不完整。请检查网络后重新开始",
            english:
                "Audio could not be sent for transcription. The last sentence may be incomplete. Check the network, then start again."
        ),
        "speech.final_timeout": .init(
            chinese: "转写收尾超时，最后一句可能不完整",
            english: "Finishing the transcript timed out. The last sentence may be incomplete."),
        "speech.rejected": .init(
            chinese: "语音识别服务拒绝了请求（{status}）。",
            english:
                "The transcription service refused the request ({status})."
        ),
        "speech.retry_exhausted": .init(
            chinese: "语音识别重试 10 次仍未恢复，采集已停止。请检查网络后重新开始",
            english:
                "Transcription did not recover after 10 retries, so capture stopped. Check the network, then start again."
        ),
        "speech.cloud_paused": .init(
            chinese: "云端转写已暂停（{status}）；音频暂留本机",
            english: "Cloud transcription paused ({status}). Audio is kept on this device."),
        "speech.backfill_expired": .init(
            chinese: "历史音频已超过 1 小时缓存范围，请补充遗漏内容",
            english: "Audio older than 1 hour is no longer kept. Repeat anything important."),
        "speech.backfill_interrupted": .init(
            chinese: "补转写已中断，未完成的音频无法恢复",
            english: "Recovering audio was interrupted. Unfinished audio cannot be recovered."),
        "speech.backfill_failed": .init(
            chinese: "历史音频补转写失败，请补充遗漏内容；实时转写继续",
            english: "Earlier audio could not be recovered. Repeat anything important; live transcription continues."),
        "speech.audio_discarded": .init(
            chinese: "尚未转写的音频已删除。", english: "Audio that was not transcribed was deleted."),
        "speech.audio_unreadable": .init(
            chinese: "保存的音频无法读取，这部分内容未能转写。",
            english: "Saved audio could not be read, so this part was not transcribed."),
        "speech.recovery_missing": .init(
            chinese: "OpenHoot 补转写结果缺失", english: "Recovery transcript is unavailable."),
        "speech.recovery_failed": .init(chinese: "历史音频补转写失败", english: "Audio recovery failed."),
        "speech.recovery_timeout": .init(chinese: "历史音频补转写超时", english: "Audio recovery timed out."),
        "trace.capacity_reached": .init(
            chinese: "本轮请求记录不完整：已达到本地记录容量上限。旧记录已保留；调高 OPENHOOT_TRACE_MAX_BYTES 并重启可继续采集。",
            english:
                "The request trace is incomplete: the local limit was reached. Old records are kept; raise OPENHOOT_TRACE_MAX_BYTES and restart to continue."
        ),
        "trace.capacity_unknown": .init(
            chinese: "本轮请求记录不完整：无法统计旧记录容量，采集已停止。请检查记录目录的访问权限并重启。",
            english:
                "The request trace is incomplete: the size of old records could not be measured, so tracing stopped. Check folder permissions and restart."
        ),
        "trace.write_failed": .init(
            chinese: "本轮请求记录不完整：本地写入失败，请检查磁盘和目录权限。",
            english: "The request trace is incomplete: writing failed. Check disk space and folder permissions."),
        // Keep displaying stored errors from the retired cloud service.
        "cloud.connecting": .init(
            chinese: "正在连接云端，请稍后重试", english: "Connecting to the cloud service. Try again shortly."),
        "cloud.invalid_config": .init(
            chinese: "云端配置无效", english: "Invalid cloud service configuration."),
        "cloud.budget_reached": .init(
            chinese: "本月模型额度已用完，请在额度恢复后重试", english: "Monthly model budget reached."),
        "cloud.signed_out": .init(chinese: "云端登录已失效", english: "The cloud session expired."),
        "cloud.request_failed": .init(
            chinese: "云端请求失败，可稍后重试", english: "Cloud request failed. Try again later."),
        "model.intent_settings": .init(
            chinese: "意图识别模型设置无法读取，请在设置中重新选择模型。",
            english: "Intent model settings could not be read. Select the model again in Settings."),
        "model.local_failed": .init(
            chinese: "本地意图识别失败（{model}）：{reason}", english: "Intent detection with {model} failed: {reason}"),
        "model.invalid_response": .init(
            chinese: "模型响应格式无效，转写已保留", english: "Invalid model response. The transcript is kept."),
        "model.request_failed": .init(
            chinese: "云端模型请求失败，转写已保留",
            english: "Cloud model request failed. The transcript is kept."),
        "model.invalid_result_decision": .init(
            chinese: "模型结果决策无效", english: "Invalid model result decision."),
        "model.output_limit": .init(
            chinese: "模型输出达到上限，转写已保留",
            english: "The model reached its output limit. The transcript is kept."),
        "model.refused": .init(
            chinese: "模型拒绝或过滤了响应，转写已保留",
            english: "The model refused or filtered the response. The transcript is kept."),
        "model.multiple_answers": .init(
            chinese: "模型返回多个最终答案，转写已保留",
            english: "The model returned more than one final answer. The transcript is kept."),
        "model.missing_answer": .init(
            chinese: "模型没有返回最终答案，转写已保留",
            english: "The model returned no final answer. The transcript is kept."),
        "model.incomplete_response": .init(
            chinese: "模型响应未完成，转写已保留",
            english: "The model response was incomplete. The transcript is kept."),
        "model.provider_error": .init(
            chinese: "模型供应商返回错误，转写已保留",
            english: "The model provider returned an error. The transcript is kept."),
        "model.invalid_json": .init(
            chinese: "模型返回无效 JSON，转写已保留",
            english: "The model returned invalid JSON. The transcript is kept."),
        // Dictation polish: on failure the transcript is typed as it is.
        "polish.invalid_response": .init(
            chinese: "语音输入整理结果无效，已输入原文",
            english: "The dictation polish was invalid. The original text was typed."),
        // Tasks.
        "task.action_outcome": .init(chinese: "{detail}", english: "{detail}"),
        "task.interrupted": .init(
            chinese: "执行因核心退出而中断，请确认已有操作后再继续。",
            english: "OpenHoot quit while this task was running. Check what it already did before continuing."),
        "task.recovered_not_dispatched": .init(
            chinese: "补录不再派发任务，这条断网期间的历史指令没有执行。",
            english: "Recovered audio does not start tasks. This request from while offline was not run."),
        "task.proposal_lapsed": .init(
            chinese: "没有等到确认，这条任务没有执行。",
            english: "Nobody confirmed this task in time, so it was not run."),
        "task.proposal_dismissed": .init(
            chinese: "已忽略，这条任务没有执行。", english: "Ignored. This task was not run."),
        "task.blocked_missing_info": .init(
            chinese: "缺少必要的信息", english: "Some required information is missing."),
        "task.no_result": .init(
            chinese: "执行结束，但没有返回结果", english: "The task finished without a result."),
        "task.starting": .init(chinese: "正在{title}", english: "Starting: {title}"),
        "task.handling_request": .init(chinese: "正在处理你说的事", english: "Working on what you said"),
        "task.follow_up_received": .init(chinese: "已收到补充。", english: "Follow-up received."),
        "task.invalid_report": .init(
            chinese: "agent 的回报无法识别，任务没有继续",
            english: "The agent's reply could not be read, so the task did not continue."),
        "task.keep_waiting": .init(
            chinese: "这个任务已经等了 7 天（{note}），还要继续等吗？",
            english: "This task has waited 7 days ({note}). Keep waiting?"),
        "task.keep_waiting_turns": .init(
            chinese: "这个任务今天已经被定时叫醒 {count} 次（{note}），还要继续等吗？",
            english: "This task was woken {count} times today ({note}). Keep waiting?"),
        "task.session_unavailable": .init(
            chinese: "这个任务没有可以继续的 agent 会话",
            english: "This task has no agent conversation to continue."),
        "task.session_running": .init(
            chinese: "任务还在执行，结束后才能在 agent 里继续",
            english: "The task is still running. Continue it in the agent once it finishes."),
        "task.cleanup_failed": .init(
            chinese: "已取消；撤销外部安排没有完成，请手动检查：{external}",
            english:
                "Cancelled. Undoing what the agent arranged elsewhere did not finish; check it yourself: {external}"),
        "task.cleanup_done": .init(chinese: "已取消；{summary}", english: "Cancelled. {summary}"),
        "task.cleanup_interrupted": .init(
            chinese: "已取消；撤销外部安排时核心退出，请手动检查：{external}",
            english:
                "Cancelled. OpenHoot quit while undoing what the agent arranged elsewhere; check it yourself: {external}"
        ),
        "task.external_may_be_active": .init(
            chinese: "请手动检查「{external}」。本地任务已取消，这项外部安排可能仍然有效。",
            english:
                "Check “{external}” manually. The local task was cancelled, but the arrangement may still be active."),
        "task.persist_failed": .init(
            chinese: "任务或上下文未能保存，执行尚未开始，请检查本机存储。",
            english: "The task or its context could not be saved, so it did not start. Check local storage."),
        "task.result_unsaved": .init(
            chinese: "任务结果未能保存，请检查任务目录权限和可用空间。",
            english: "The task result could not be saved. Check the task folder's permissions and free space."),
        "task.context_missing": .init(
            chinese: "任务缺少转写上下文，执行尚未开始；请重新明确提出请求。",
            english: "This task has no transcript context, so it did not start. Make the request again."),
        "task.context_unsaved": .init(
            chinese: "转写上下文尚未保存，执行尚未开始，请检查本机存储。",
            english: "The transcript context is not saved, so the task did not start. Check local storage."),
        "result.routing_interrupted": .init(
            chinese: "结果整理因核心退出而中断，原始结果已保留。",
            english: "Preparing the result stopped when OpenHoot quit. The original result is kept."),
        "result.routing_failed": .init(
            chinese: "结果展示未能完成，原始结果已保留。",
            english: "The result could not be prepared for display. The original result is kept."),
        "result.decision_unsaved": .init(
            chinese: "结果展示决定未能保存，原始结果已保留。",
            english: "How to show the result could not be saved. The original result is kept."),
        "executor.start_failed": .init(
            chinese: "{agent} 无法启动[；{fallback} 也失败]",
            english: "{agent} could not start[, and {fallback} also failed]."),
        "executor.start_timed_out": .init(
            chinese: "{agent} 无法启动；任务已超时",
            english: "{agent} could not start, and the task ran out of time."),
        "executor.claude_no_result": .init(
            chinese: "Claude Code 没有返回成功结果[（{subtype}）][：{detail}]",
            english: "Claude Code did not return a successful result[ ({subtype})][: {detail}]"),
        "executor.codex_incomplete": .init(
            chinese: "Codex 没有返回完整结果", english: "Codex did not return a complete result."),
        "executor.codex_not_done": .init(
            chinese: "Codex 没有完成任务[：{detail}]",
            english: "Codex did not finish the task[: {detail}]"),
        "executor.session_unavailable": .init(
            chinese: "{agent} 现在不可用，没法打开这个任务的会话",
            english: "{agent} is not available, so this task’s conversation cannot be opened."),
        "remote.unreachable": .init(
            chinese: "没能联系上 {machine}。等它回来后再说一遍。",
            english: "Couldn't reach {machine}. Say it again when it is back."),
        "remote.busy": .init(
            chinese: "{machine} 正忙于其他任务，请稍后再说一遍。",
            english: "{machine} is busy with other tasks. Say it again in a moment."),
        "remote.no_agent": .init(
            chinese: "{machine} 上没有就绪的 agent。", english: "No agent is ready on {machine}."),
        "remote.runner_disabled": .init(
            chinese: "{machine} 不再运行你其他设备上的任务。",
            english: "{machine} no longer runs tasks from your other devices."),
        "remote.interrupted": .init(
            chinese: "{machine} 在任务运行时重启了，继续前请确认它已经做了什么。",
            english:
                "{machine} restarted while this task was running. Check what it already did before continuing."),
        "remote.dismissed": .init(
            chinese: "你已停止等待。{machine} 回来后会停止这个任务。",
            english: "You stopped waiting. {machine} will stop this task when it is back."),
        "remote.result_invalid": .init(
            chinese: "{machine} 返回的结果无法验证。",
            english: "The result from {machine} could not be verified."),
        "remote.no_machine": .init(
            chinese: "没有可运行此任务的已链接机器。", english: "No machine is linked to run this task."),
        // Result pages.
        "page.not_selected": .init(
            chinese: "此任务没有已保存的结果页面。",
            english: "This task has no saved result page."),
        "page.interrupted": .init(
            chinese: "页面生成已中断，已保留原任务结果。",
            english: "Page generation was interrupted. The task result is still available."),
        "page.history_unreadable": .init(
            chinese: "无法读取已保存的结果页面，请检查本机存储。",
            english: "Could not read saved pages. Check local storage."),
        "page.no_text": .init(
            chinese: "任务没有可生成页面的文本，未发起请求。",
            english: "This task has no text to build a page from, so no request was sent."),
        "page.state_unsaved": .init(
            chinese: "页面状态未能保存，生成尚未开始。",
            english: "The page state could not be saved, so generation did not start."),
        "page.incomplete": .init(
            chinese: "页面生成未完成，已保留原始任务结果和收到的内容。",
            english: "The page is incomplete. The task result and partial page are still available."),
        "page.cancelled": .init(
            chinese: "页面生成已取消，任务结果已保留。",
            english: "Page generation was cancelled. The task result is kept."),
        "page.buffer_too_large": .init(
            chinese: "接收缓冲区过大，已停止生成。", english: "The response was too large, so generation stopped."),
        "page.http_failed": .init(
            chinese: "OpenRouter 请求失败（HTTP {status}），请稍后重试。",
            english: "The page request failed (HTTP {status}). Try again later."),
        "page.no_stream": .init(
            chinese: "OpenRouter 未返回 SSE 数据流，请重试。",
            english: "The page service did not return a stream. Try again."),
        "page.stream_closed": .init(
            chinese: "数据流在完成信号前关闭，已保留收到的 HTML。",
            english: "The stream closed before it finished. The HTML that arrived is kept."),
        "page.signed_out": .init(
            chinese: "登录已失效或无访问权限。",
            english: "The session expired or did not have access."),
        "page.budget_reached": .init(chinese: "本月模型额度已用完。", english: "Monthly model budget reached."),
        "page.rate_limited": .init(
            chinese: "模型请求限流，请稍后重试。", english: "Too many model requests. Try again later."),
        "page.model_unavailable": .init(
            chinese: "模型暂时不可用，请稍后重试。", english: "The model is temporarily unavailable. Try again later."),
        "page.total_timeout": .init(
            chinese: "生成超过总时限，已保留收到的 HTML。",
            english: "Generation took too long. The HTML that arrived is kept."),
        "page.first_output_timeout": .init(
            chinese: "等待首段 HTML 超时，请重试。", english: "No HTML arrived in time. Try again."),
        "page.stream_stalled": .init(
            chinese: "HTML 数据流已中断，已保留收到的内容。", english: "The HTML stream stopped. What arrived is kept."),
        "page.invalid_stream": .init(
            chinese: "OpenRouter 返回了无效的数据流。", english: "The page service returned an invalid stream."),
        "page.api_error": .init(
            chinese: "OpenRouter API 返回错误。", english: "The page service returned an error."),
        "page.too_large": .init(
            chinese: "生成页面超出500KB限制，请缩小需求。", english: "The page is over the 500 KB limit. Ask for less."),
        "page.no_html": .init(chinese: "模型没有返回HTML内容。", english: "The model returned no HTML."),
        "page.refused": .init(
            chinese: "模型无法完成这次页面生成，请调整请求。",
            english: "The model could not build this page. Change the request."),
        "page.unfinished": .init(
            chinese: "本次生成未完成，已保留收到的内容。", english: "Generation did not finish. What arrived is kept."),
        "page.api_key_missing": .init(
            chinese: "请提供非空 OpenRouter API Key。", english: "Provide an OpenRouter API key."),
        "page.text_missing": .init(chinese: "请提供要展示的结果文本。", english: "Provide the result text to show."),
        "page.unavailable": .init(
            chinese: "此版本只支持查看已保存的结果页面。", english: "Only saved result pages can be opened in this version."),
        "page.in_progress": .init(
            chinese: "当前操作尚未结束，请等待或先取消。",
            english: "Another operation is still running. Wait for it or cancel it first."),
    ]
}
