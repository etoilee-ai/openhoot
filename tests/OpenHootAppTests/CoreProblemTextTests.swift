import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// Core problem codes render on the Mac through the shared catalogue; an older core's sentences
/// are still shown as written.
@MainActor
struct CoreProblemTextTests {
    private func model() -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 500, topY: 900, screenWidth: 1000))
    }

    /// Parameters each code needs; a code missing here would render as unknown.
    private static let samples: [String: [String: String]] = [
        "detect.updates_skipped": ["count": "2"], "speech.audio_lost": ["seconds": "20"],
        "speech.local_failed": ["detail": "Model file is missing."],
        "model.local_failed": ["model": "gpt-6-luna", "reason": "Sign in to Codex again."],
        "speech.retrying": ["reason": "connect_timeout", "seconds": "4", "attempt": "3"],
        "speech.reconnecting": ["attempt": "3"], "speech.rejected": ["status": "401"],
        "speech.cloud_paused": ["status": "BUDGET"], "task.starting": ["title": "查询天气"],
        "executor.start_failed": ["agent": "Claude Code"], "executor.start_timed_out": ["agent": "Codex"],
        "executor.session_unavailable": ["agent": "Claude Code"],
        "page.http_failed": ["status": "500"],
        "task.cleanup_failed": ["external": "日历提醒"],
        "task.cleanup_interrupted": ["external": "日历提醒"],
        "task.external_may_be_active": ["external": "日历提醒"],
        "task.keep_waiting": ["note": "等报价"],
        "task.keep_waiting_turns": ["note": "等报价", "count": "6"],
        "task.cleanup_done": ["summary": "已撤销定时消息"],
        "executor.switching": [
            "agent": "Codex", "fallback": "Claude Code", "reason": "spawn failed",
        ],
        "executor.agent_problem": [
            "agent": "Codex", "reason.code": "executor.timed_out", "reason.seconds": "120",
        ],
        "executor.saved_missing": ["path": "/a/codex"],
        "executor.command_missing": ["command": "codex"],
        "executor.node_missing": ["node": "/a/node"],
        "executor.node_not_found": ["path": "/a/codex"],
        "executor.signed_out": ["command": "codex login"], "executor.timed_out": ["seconds": "120"],
        "executor.settings_unreadable": [
            "detail.code": "executor.settings_version", "detail.version": "2",
        ],
        "executor.settings_version": ["version": "2"],
        "executor.settings_invalid": ["file": "/h/executors.json", "error": "bad JSON"],
        "executor.settings_unwritable": ["file": "/h/executors.json"],
        "executor.cannot_run": ["path": "/a/codex", "error.code": "executor.version_silent"],
        "executor.version_failed": ["status": "1", "output": ""],
        "executor.found_unusable": [
            "cli": "Codex CLI", "path": "/a/codex", "error": "exec format error",
        ],
        "executor.not_executable": ["path": "/a/codex"],
        "executor.offline_unreachable": [
            "host": "api.openai.com", "curl": "28", "trial": "stream disconnected",
        ],
        "executor.offline_refused": [
            "host": "api.openai.com", "proxy": "system", "address": "1.2.3.4:80", "trial": "x",
        ],
        "executor.trial_failed": ["reason.code": "executor.trial_unfinished"],
        "executor.install_unprepared": ["error": "disk full"],
        "executor.installer_download_failed": [
            "curl": "22", "url": "https://x.test", "output": "404",
        ],
        "executor.installer_unreachable": [
            "curl": "7", "url": "https://x.test", "output": "", "pac": "1",
        ],
        "executor.install_unfinished": ["output": "failed"],
        "executor.install_failed": ["error": "Operation not permitted"],
        "executor.install_missing": ["command": "codex"],
        "executor.login_unfinished": ["output": ""],
        "executor.downloading_installer": ["cli": "Codex CLI"],
        "executor.downloading": ["cli": "Codex CLI"],
        "executor.preparing": ["cli": "Codex CLI", "version": "0.168.0"],
        "executor.installing": ["cli": "Codex CLI"], "executor.configuring": ["cli": "Codex CLI"],
        "executor.proxy_environment": ["address": "127.0.0.1:1086"],
        "executor.proxy_shell": ["address": "127.0.0.1:7890"],
        "executor.proxy_system": ["address": "127.0.0.1:7890"],
    ]

    @Test func everyCodeHasChineseAndEnglishCopy() {
        for code in CoreProblem.codes {
            #expect(CoreProblemText.knows(code), "\(code)")
            var params = Self.samples[code] ?? [:]
            if code.hasPrefix("remote."), code != "remote.no_machine" { params["machine"] = "Studio" }
            for language in AppLanguage.allCases {
                let text = CoreProblemText.text(code: code, params: params, language: language)
                #expect(!text.contains("{"), "\(code) \(language)")
                #expect(!text.contains("Something went wrong") && !text.contains("出了点问题"), "\(code)")
                if language == .english { #expect(!text.contains("!"), "\(code): no exclamation marks") }
            }
        }
    }

    /// Chinese is the sentence the core writes, so a coded notice reads as it always did.
    @Test func chineseMatchesTheCoreSentence() {
        let cases: [(CoreProblem, String)] = [
            (CoreProblem("cloud.reconnecting", text: "云端连接已中断，正在重连"), "云端连接已中断，正在重连"),
            (
                CoreProblem("speech.retrying", ["reason": "socket_closed", "seconds": "4", "attempt": "3"], text: ""),
                "语音识别连接中断，4 秒后重试（3/10）"
            ),
            (
                CoreProblem("speech.rejected", ["status": "unknown"], text: ""),
                "语音识别服务拒绝了请求（未知错误）。"
            ),
            (CoreProblem("task.starting", ["title": "查询天气"], text: ""), "正在查询天气"),
            (CoreProblem("page.http_failed", ["status": "503"], text: ""), "OpenRouter 请求失败（HTTP 503），请稍后重试。"),
            (
                CoreProblem("executor.start_failed", ["agent": "Claude Code", "fallback": "Codex"], text: ""),
                "Claude Code 无法启动；Codex 也失败"
            ),
            (CoreProblem("executor.start_failed", ["agent": "Codex"], text: ""), "Codex 无法启动"),
        ]
        for (problem, chinese) in cases {
            #expect(problem.appText.chinese == chinese)
        }
    }

    /// Executor setup reads in Chinese exactly as the core wrote it, including sentences it embeds
    /// and the route and advice a network problem names by parameters. The sentences are the ones
    /// the core tests build.
    @Test func executorChineseMatchesTheCoreSentence() {
        let cases: [(String, [String: String], String)] = [
            (
                "executor.agent_problem",
                [
                    "agent": "Claude Code", "reason.code": "executor.command_missing",
                    "reason.command": "claude",
                ],
                "Claude Code：找不到 claude 命令，请在「设置 › AI 订阅」连接"
            ),
            (
                "executor.settings_unreadable",
                ["detail.code": "executor.settings_version", "detail.version": "2"],
                "执行器设置无法读取（未知的 executors.json 版本 2），请在「设置 › AI 订阅」重新连接"
            ),
            (
                "executor.offline_refused",
                [
                    "host": "api.anthropic.com", "proxy": "system", "address": "127.0.0.1:7897",
                    "trial.code": "executor.timed_out", "trial.seconds": "30",
                ],
                "通过系统代理 127.0.0.1:7897 访问 api.anthropic.com，对方拒绝了当前网络所在的地区。请在代理软件里换一个支持的地区，然后重新检查。试运行也没有成功：30 秒内没有完成，已停止"
            ),
            (
                "executor.offline_unreachable",
                ["host": "api.openai.com", "curl": "28", "trial": "stream disconnected"],
                "不走代理时连不上 api.openai.com（连接超时）。如果你用代理上网，请在代理软件里打开「系统代理」或「增强模式（TUN）」，然后重新检查。试运行也没有成功：stream disconnected"
            ),
            (
                "executor.offline_unreachable",
                [
                    "host": "api.openai.com", "curl": "28", "proxy": "shell",
                    "address": "127.0.0.1:7890",
                    "trial": "boom",
                ],
                "通过终端里配置的代理 127.0.0.1:7890 连不上 api.openai.com（连接超时）。请确认这个代理正在运行、地址和端口没变（终端启动文件里的 https_proxy），然后重新检查。试运行也没有成功：boom"
            ),
            (
                "executor.installer_download_failed",
                ["curl": "37", "url": "file:///absent.sh", "output": ""],
                "下载安装程序失败（网络请求失败（curl 37））：file:///absent.sh。没有输出。"
            ),
            (
                "executor.installer_unreachable",
                [
                    "curl": "7", "url": "https://claude.ai/install.sh",
                    "output": "curl: (7) Failed",
                    "proxy": "shell", "address": "10.1.1.1:3128",
                ],
                "下载安装程序失败（无法建立连接，通过终端里配置的代理 10.1.1.1:3128）：https://claude.ai/install.sh。curl: (7) Failed。请确认这个代理正在运行、地址和端口没变（终端启动文件里的 https_proxy），然后重新检查。"
            ),
            (
                "executor.switching",
                [
                    "agent": "Codex", "fallback": "Claude Code",
                    "reason.code": "executor.signed_out",
                    "reason.command": "codex login",
                ],
                "Codex 无法启动（未登录，请在「设置 › AI 订阅」登录，或在终端运行 codex login），改用 Claude Code"
            ),
            ("executor.proxy_system", ["address": "127.0.0.1:7890"], "系统代理 127.0.0.1:7890"),
            ("executor.configuring", ["cli": "Claude Code CLI"], "正在配置 Claude Code"),
            ("executor.claude_no_result", ["detail": "boom"], "Claude Code 没有返回成功结果：boom"),
            ("executor.codex_not_done", [:], "Codex 没有完成任务"),
            ("task.cleanup_done", ["summary": "已撤销定时消息"], "已取消；已撤销定时消息"),
        ]
        for (code, params, chinese) in cases {
            #expect(
                CoreProblemText.text(code: code, params: params, language: .chinese) == chinese,
                "\(code)")
        }
    }

    @Test func executorEnglishNamesTheCauseRouteAndAdvice() {
        func english(_ code: String, _ params: [String: String] = [:]) -> String {
            CoreProblemText.text(code: code, params: params, language: .english)
        }
        #expect(
            english(
                "executor.trial_failed",
                ["reason.code": "executor.timed_out", "reason.seconds": "120"])
                == "The trial request failed: Did not finish within 120 s, so it was stopped")
        #expect(
            english(
                "executor.switching",
                ["agent": "Codex", "fallback": "Claude Code", "reason": "spawn ENOENT"])
                == "Codex could not start (spawn ENOENT). Switching to Claude Code.")
        #expect(
            english(
                "executor.offline_unreachable",
                [
                    "host": "api.openai.com", "curl": "28", "proxy": "system",
                    "address": "127.0.0.1:7890",
                    "trial.code": "executor.trial_unfinished",
                ])
                == "Cannot reach api.openai.com through the system proxy 127.0.0.1:7890 (connection timed out). Make sure your proxy app is running, then check again. The trial request also failed: The trial request did not finish"
        )
        #expect(
            english(
                "executor.installer_download_failed",
                ["curl": "22", "url": "https://x.test", "output": ""])
                == "Could not download the installer from https://x.test (request failed (curl 22)): no output"
        )
        #expect(
            english("executor.settings_unwritable", ["file": "/h/e.json"])
                == "Could not write /h/e.json")
        #expect(
            english(
                "executor.settings_unwritable", ["file": "/h/e.json", "error": "Permission denied"])
                == "Could not write /h/e.json: Permission denied")
        #expect(
            english("executor.proxy_shell", ["address": "127.0.0.1:7890"])
                == "the terminal's proxy 127.0.0.1:7890")
        #expect(
            english("task.cleanup_done", ["summary": "Removed the reminder."])
                == "Cancelled. Removed the reminder.")
        #expect(
            english("executor.claude_no_result", ["subtype": "error_max_turns"])
                == "Claude Code did not return a successful result (error_max_turns)")
        // An embedded sentence keeps a value that looks like a placeholder as written.
        #expect(
            english("executor.install_unfinished", ["output": "unexpected {token}"])
                == "The install did not finish: unexpected {token}")
    }

    @Test func savedTaskProgressPrefersTheLocalizedCode() {
        var task = TaskSnapshot(
            id: "t1", seq: 1, origin: .user, kind: .code, title: "Fix", dispatchText: "正在修复",
            status: .running, progress: "Reading files", startedAt: 1)
        #expect(task.progressLine(in: .english) == "Reading files", "an agent's own line")
        task.progress = "无法接上之前的会话，重新开始"
        task.progressProblem = CoreProblem("executor.session_restarted", text: "")
        #expect(
            task.progressLine(in: .english)
                == "Could not reopen the earlier conversation. Starting afresh.")
        #expect(task.progressLine(in: .chinese) == "无法接上之前的会话，重新开始")
    }

    @Test func englishFollowsTheInteractionCopy() {
        func english(_ code: String, _ params: [String: String] = [:]) -> String {
            CoreProblemText.text(code: code, params: params, language: .english)
        }
        #expect(english("cloud.reconnecting") == "Cannot reach the cloud service. Retrying.")
        #expect(english("detect.failed") == "Task detection failed. The transcript is kept.")
        #expect(
            english("speech.audio_lost", ["seconds": "20"])
                == "About 20 s of audio could not be recovered. Repeat anything important.")
        #expect(
            english("remote.unreachable", ["machine": "Studio"])
                == "Couldn't reach Studio. Say it again when it is back.")
        #expect(
            english("remote.dismissed", ["machine": ""])
                == "You stopped waiting. The other device will stop this task when it is back.")
        #expect(
            english("executor.start_failed", ["agent": "Claude Code", "fallback": "Codex"])
                == "Claude Code could not start, and Codex also failed.")
        #expect(english("executor.start_failed", ["agent": "Codex"]) == "Codex could not start.")
        #expect(english("storage.delete_failed") == "This record could not be deleted. Nothing was removed.")
        #expect(english("brand.new") == "Something went wrong (brand.new).")
        #expect(
            CoreProblemText.text(code: "brand.new", params: [:], language: .chinese) == "出了点问题（brand.new）。")
        #expect(english("remote.busy") == "Something went wrong (remote.busy).", "missing parameter")
        #expect(
            CoreProblemText.text(code: "speech.final_timeout", params: [:], previous: true, language: .english)
                == "Previous capture: Finishing the transcript timed out. The last sentence may be incomplete.")
    }

    @Test func islandShowsCodedNoticesInTheInterfaceLanguageAndOldOnesAsWritten() throws {
        var state = CoreState.initial
        state.error = "云端连接已中断，正在重连"
        state.problems = [CoreProblem("cloud.reconnecting", text: "")]
        #expect(state.problemText?.text(in: .english) == "Cannot reach the cloud service. Retrying.")
        #expect(state.problemText?.text(in: .chinese) == "云端连接已中断，正在重连")

        var older = CoreState.initial
        older.error = "某个旧核心的句子"
        #expect(older.problemText?.text(in: .english) == "某个旧核心的句子")

        let model = model()
        model.apply(.state(state))
        let toast = try #require(model.toast)
        #expect(toast.row(in: .english) == .problem("Cannot reach the cloud service. Retrying.", action: nil))
        #expect(toast.row(in: .chinese) == .problem("云端连接已中断，正在重连", action: nil))
    }

    /// Toasts announce a notice once: the same code and parameters again is not new; a retry
    /// whose counter moved on is.
    @Test func newNoticesCompareByCodeAndParameters() {
        func retrying(_ attempt: String) -> CoreProblem {
            CoreProblem("speech.retrying", ["reason": "socket_closed", "seconds": "4", "attempt": attempt], text: "")
        }
        var before = CoreState.initial
        before.problems = [CoreProblem("cloud.reconnecting", text: ""), retrying("1")]
        var after = before
        #expect(after.newProblemNotice(comparedTo: before) == nil)
        after.problems = [CoreProblem("cloud.reconnecting", text: ""), retrying("2")]
        #expect(
            after.newProblemNotice(comparedTo: before)?.text(in: .english)
                == "Transcription: connection dropped. Retrying in 4 s (2/10).")

        var oldBefore = CoreState.initial
        oldBefore.error = "甲"
        var oldAfter = oldBefore
        oldAfter.error = "甲；乙"
        #expect(oldAfter.newProblemNotice(comparedTo: oldBefore)?.text(in: .english) == "乙")
    }

    @Test func archivedTaskWarnsAboutExternalWorkInBothLanguages() {
        let warning = CoreProblem("task.external_may_be_active", ["external": "Lark #42"], text: "")
        #expect(warning.appText.chinese == "请手动检查「Lark #42」。本地任务已取消，这项外部安排可能仍然有效。")
        #expect(
            warning.appText.english
                == "Check “Lark #42” manually. The local task was cancelled, but the arrangement may still be active.")
    }

    @Test func taskAndRecordFieldsPreferTheirCodes() {
        var task = TaskSnapshot(
            id: "t1", seq: 1, origin: .user, kind: .code, title: "Fix", dispatchText: "正在修复",
            status: .failed, summary: "任务做到一半时 OpenHoot 退出了，请先确认已完成的操作再继续。", startedAt: 1,
            resultError: "结果展示未能完成，原始结果已保留。")
        #expect(task.summaryText(in: .english) == task.summary, "no code: shown as written")
        task.summaryProblem = CoreProblem("task.interrupted", text: "")
        task.resultProblem = CoreProblem("result.routing_failed", text: "")
        task.dispatchProblem = CoreProblem("task.starting", ["title": "修复"], text: "")
        #expect(
            task.summaryText(in: .english)
                == "OpenHoot quit while this task was running. Check what it already did before continuing.")
        #expect(task.summaryText(in: .chinese) == "任务做到一半时 OpenHoot 退出了，请先确认已完成的操作再继续。")
        #expect(
            task.resultErrorText(in: .english)
                == "The result could not be prepared for display. The original result is kept.")
        #expect(task.dispatchLine(in: .english) == "Starting: 修复")
        #expect(task.dispatchLine(in: .chinese) == "正在修复")
    }
}
