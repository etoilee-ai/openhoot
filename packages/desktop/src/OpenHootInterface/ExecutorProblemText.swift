/// Copy for the core's executor setup codes (the connect dialog, onboarding and task progress).
/// Chinese is the sentence the core writes; network problems name their route and advice by
/// parameters (`proxy`, `address`, `pac`, `curl`), which are worded here.
extension CoreProblemText {
    /// Values only executor sentences use: `reason` from curl's exit status, `via` and `advice`
    /// from the proxy, and an empty `output` in words.
    static func executorValues(code: String, params: [String: String], language: AppLanguage)
        -> [String: String]
    {
        let chinese = language == .chinese
        var values: [String: String] = [:]
        // Older core versions included the tool type in the display name.
        switch params["cli"] {
        case "Codex CLI": values["cli"] = "Codex"
        case "Claude Code CLI": values["cli"] = "Claude Code"
        default: break
        }
        if params["output"]?.isEmpty == true { values["output"] = chinese ? "没有输出" : "no output" }
        if let curl = params["curl"] { values["reason"] = curlReason(curl, language: language) }
        let summary = params["proxy"].map { source in
            text(
                code: "executor.proxy_\(source)", params: ["address": params["address"] ?? ""],
                language: language)
        }
        switch code {
        case "executor.offline_unreachable", "executor.offline_refused":
            values["via"] =
                chinese
                ? summary.map { "通过\($0) " } ?? "不走代理时"
                : summary.map { "through \($0)" } ?? "without a proxy"
            values["advice"] = advice(
                params, refused: code == "executor.offline_refused", language: language)
        case "executor.installer_unreachable":
            values["via"] =
                chinese
                ? summary.map { "，通过\($0)" } ?? "，没有走代理"
                : summary.map { ", through \($0)" } ?? ", without a proxy"
            values["advice"] = advice(params, refused: false, language: language)
        default: break
        }
        return values
    }

    /// The next step for a network that does not reach a service, worded for the proxy in use.
    private static func advice(_ params: [String: String], refused: Bool, language: AppLanguage)
        -> String
    {
        let chinese = language == .chinese
        guard let proxy = params["proxy"] else {
            if params["pac"] != nil {
                return chinese
                    ? "连接此 AI 时无法使用系统的自动代理配置（PAC）。请在代理软件里改用「系统代理」或打开「增强模式（TUN）」，然后重新检查。"
                    : "This connection cannot use the system’s automatic proxy configuration (PAC). In your proxy app, switch to the system proxy or turn on enhanced mode (TUN), then check again."
            }
            return chinese
                ? "如果你用代理上网，请在代理软件里打开「系统代理」或「增强模式（TUN）」，然后重新检查。"
                : "If you use a proxy, turn on the system proxy or enhanced mode (TUN) in your proxy app, then check again."
        }
        if refused {
            return chinese
                ? "请在代理软件里换一个支持的地区，然后重新检查。"
                : "Switch your proxy to a supported region, then check again."
        }
        if proxy == "system" {
            return chinese
                ? "请确认代理软件正在运行，然后重新检查。" : "Make sure your proxy app is running, then check again."
        }
        let shell = proxy == "shell"
        return chinese
            ? "请确认这个代理正在运行、地址和端口没变（\(shell ? "终端启动文件里的 https_proxy" : "启动 OpenHoot 时的代理变量")），然后重新检查。"
            : "Make sure this proxy is running and its address and port have not changed (\(shell ? "https_proxy in your terminal's startup files" : "the proxy variables OpenHoot was started with")), then check again."
    }

    /// curl's exit status for a failed request, in plain words.
    private static func curlReason(_ status: String, language: AppLanguage) -> String {
        let reasons: [String: (chinese: String, english: String)] = [
            "5": ("代理地址无法解析", "the proxy address could not be resolved"),
            "6": ("域名无法解析", "the host name could not be resolved"),
            "7": ("无法建立连接", "could not connect"),
            "28": ("连接超时", "connection timed out"),
            "35": ("加密连接握手失败", "the secure connection could not be set up"),
            "52": ("服务器没有返回数据", "the server returned nothing"),
            "56": ("连接被中断", "the connection was interrupted"),
            "97": ("SOCKS 代理连接失败", "could not connect to the SOCKS proxy"),
        ]
        guard let reason = reasons[status] else {
            return language == .chinese
                ? "网络请求失败（curl \(status)）" : "request failed (curl \(status))"
        }
        return language == .chinese ? reason.chinese : reason.english
    }

    /// `{name}` is a parameter, filled in by `values`; text in `[…]` is dropped when a parameter it
    /// names is absent. Activities and proxies are phrases, without a full stop.
    static let executorCatalog: [String: Entry] = [
        // Task progress.
        "executor.session_restarted": .init(
            chinese: "无法接上之前的会话，重新开始",
            english: "Could not reopen the earlier conversation. Starting afresh."),
        "executor.switching": .init(
            chinese: "{agent} 无法启动（{reason}），改用 {fallback}",
            english: "{agent} could not start ({reason}). Switching to {fallback}."),
        // Why an executor cannot run.
        "executor.agent_problem": .init(chinese: "{agent}：{reason}", english: "{agent}: {reason}."),
        "executor.saved_missing": .init(
            chinese: "保存的位置 {path} 已不存在，请在「设置 › AI 订阅」重新连接",
            english:
                "The saved copy at {path} is gone. Connect again in Settings › AI subscription."
        ),
        "executor.command_missing": .init(
            chinese: "找不到 {command} 命令，请在「设置 › AI 订阅」连接",
            english:
                "The {command} command was not found. Connect it in Settings › AI subscription."
        ),
        "executor.node_missing": .init(
            chinese: "它需要的 Node（{node}）已不存在，请在「设置 › AI 订阅」重新连接",
            english:
                "The Node it needs ({node}) is gone. Connect again in Settings › AI subscription."
        ),
        "executor.node_not_found": .init(
            chinese: "{path} 是 Node 脚本，但没有找到 Node",
            english: "{path} is a Node script, but no Node was found."),
        "executor.signed_out": .init(
            chinese: "未登录，请在「设置 › AI 订阅」登录，或在终端运行 {command}",
            english:
                "Not signed in. Sign in from Settings › AI subscription, or run {command} in "
                + "Terminal."
        ),
        "executor.timed_out": .init(
            chinese: "{seconds} 秒内没有完成，已停止",
            english: "Did not finish within {seconds} s, so it was stopped."),
        "executor.settings_unreadable": .init(
            chinese: "执行器设置无法读取（{detail}），请在「设置 › AI 订阅」重新连接",
            english:
                "Agent settings could not be read ({detail}). Connect again in Settings › "
                + "AI subscription."
        ),
        "executor.settings_version": .init(
            chinese: "未知的 executors.json 版本 {version}",
            english: "executors.json has an unknown version, {version}."),
        "executor.settings_invalid": .init(
            chinese: "{file} 无法读取：{error}", english: "{file} could not be read: {error}"),
        "executor.settings_unwritable": .init(
            chinese: "无法写入 {file}[：{error}]", english: "Could not write {file}[: {error}]"),
        "executor.invalid_model": .init(chinese: "任务模型名称无效。", english: "The task model name is invalid."),
        "executor.invalid_effort": .init(
            chinese: "此 Agent 不支持这个推理强度。", english: "This agent does not support that reasoning effort."),
        // Checks.
        "executor.cannot_run": .init(
            chinese: "无法运行 {path}：{error}", english: "Cannot run {path}: {error}"),
        "executor.version_silent": .init(
            chinese: "--version 没有响应", english: "--version did not answer."),
        "executor.version_failed": .init(
            chinese: "--version 退出码 {status}：{output}",
            english: "--version exited with code {status}: {output}"),
        "executor.found_unusable": .init(
            chinese: "找到的 {cli} 无法运行：{path}：{error}",
            english: "The {cli} found cannot run: {path}: {error}"),
        "executor.not_executable": .init(
            chinese: "{path} 不是可执行文件", english: "{path} is not an executable file."),
        "executor.offline_unreachable": .init(
            chinese: "{via}连不上 {host}（{reason}）。{advice}试运行也没有成功：{trial}",
            english:
                "Cannot reach {host} {via} ({reason}). {advice} The trial request also failed: {trial}"
        ),
        "executor.offline_refused": .init(
            chinese: "{via}访问 {host}，对方拒绝了当前网络所在的地区。{advice}试运行也没有成功：{trial}",
            english:
                "{host} refused this network's region (reached {via}). {advice} The trial request also failed: {trial}"
        ),
        "executor.trial_failed": .init(
            chinese: "试运行没有成功：{reason}", english: "The trial request failed: {reason}"),
        "executor.trial_unfinished": .init(
            chinese: "试运行没有完成", english: "The trial request did not finish."),
        // Install and sign-in.
        "executor.install_unprepared": .init(
            chinese: "无法准备安装：{error}", english: "Could not prepare the install: {error}"),
        "executor.installer_download_failed": .init(
            chinese: "下载安装程序失败（{reason}）：{url}。{output}。",
            english: "Could not download the installer from {url} ({reason}): {output}"),
        "executor.installer_unreachable": .init(
            chinese: "下载安装程序失败（{reason}{via}）：{url}。{output}。{advice}",
            english:
                "Could not download the installer from {url} ({reason}{via}): {output}. {advice}"),
        "executor.install_unfinished": .init(
            chinese: "安装没有完成：{output}", english: "The install did not finish: {output}"),
        "executor.install_failed": .init(
            chinese: "安装没有完成：{error}", english: "The install did not finish: {error}"),
        "executor.install_missing": .init(
            chinese: "安装程序已结束，但 ~/.local/bin 里没有 {command}",
            english: "The installer finished, but {command} is not in ~/.local/bin."),
        "executor.login_check_timed_out": .init(
            chinese: "检查登录状态超时，请重试。", english: "The sign-in check timed out. Try again."),
        "executor.login_check_failed": .init(
            chinese: "无法确认登录状态，请重试。", english: "Could not verify the sign-in status. Try again."),
        "executor.login_timed_out": .init(
            chinese: "10 分钟内没有完成登录", english: "The sign-in did not finish within 10 minutes."),
        "executor.login_unfinished": .init(
            chinese: "登录没有完成：{output}", english: "The sign-in did not finish: {output}"),
        // What a running install is doing.
        "executor.downloading_installer": .init(
            chinese: "正在下载 {cli} 的官方安装程序", english: "Downloading the official {cli} installer"),
        "executor.running_installer": .init(
            chinese: "正在运行官方安装程序", english: "Running the official installer"),
        "executor.downloading": .init(chinese: "正在下载 {cli}", english: "Downloading {cli}"),
        "executor.preparing": .init(
            chinese: "准备安装 {cli} {version}", english: "Preparing to install {cli} {version}"),
        "executor.installing": .init(chinese: "正在安装 {cli}", english: "Installing {cli}"),
        "executor.configuring": .init(chinese: "正在配置 {cli}", english: "Setting up {cli}"),
        "executor.installed": .init(chinese: "安装完成，正在检查", english: "Installed. Checking it now"),
        // The proxy an agent connects through.
        "executor.proxy_environment": .init(
            chinese: "启动 OpenHoot 时带的代理 {address}", english: "OpenHoot's launch proxy {address}"),
        "executor.proxy_shell": .init(
            chinese: "终端里配置的代理 {address}", english: "the terminal's proxy {address}"),
        "executor.proxy_system": .init(
            chinese: "系统代理 {address}", english: "the system proxy {address}"),
    ]
}
