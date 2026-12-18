import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import OpenHootPresentation
import SwiftUI

struct SkydiveSettingsView: View {
    nonisolated static let title = "Skydive Beta"
    let model: ActivityOverlayModel
    let inputDevices: AudioInputDevices
    let hotkey: HotkeyMonitor
    let speechModels: TranscriptionModels
    let permissions: SystemPermissions
    let openExperiment: (ExperimentPage) -> Void

    private var session: SkydivePresentation { model.skydive }
    private var captureBusy: Bool { session.active || model.capturing || model.core.capture != .off }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            listening
            SkydiveCodexControls(session: session, plan: .shared)
            SkydiveModelSettings(session: session, speechModels: speechModels) {
                openExperiment(.skydiveLearning)
            }
            VStack(alignment: .leading, spacing: 12) {
                EnvironmentHeading(title: L10n.text("权限", "Permissions"))
                SkydivePermissions(permissions: permissions, session: session)
            }
        }
        .onDisappear { if hotkey.recordingSkydive { hotkey.cancelRecording() } }
    }

    private var listening: some View {
        SettingsSection(L10n.text("监听", "Listening")) {
            SkydiveListeningControls(session: session, hotkey: hotkey, captureBusy: captureBusy)
            SettingsDivider()
            MicrophoneSettingsRow(inputDevices: inputDevices, captureBusy: captureBusy)
            SettingsDivider()
            SkydiveChatHistoryRow(history: session.history) { openExperiment(.skydiveHistory) }
        }
    }

}

struct SkydiveModelSettings: View {
    let session: SkydivePresentation
    let speechModels: TranscriptionModels
    let openLearning: () -> Void

    var body: some View {
        SettingsSection(L10n.text("本地语音识别", "Local speech recognition")) {
            SkydiveSpeechModelRow(models: speechModels)
        }
        SettingsSection(L10n.text("截图与视觉", "Screenshots & vision")) {
            SkydiveVisionControls(session: session).lineLimit(3)
        }
        SettingsSection(ExperimentPage.skydiveLearning.title) {
            SkydiveLearningControls(session: session, open: openLearning).lineLimit(3)
        }
    }
}

struct SkydiveCodexControls: View {
    let session: SkydivePresentation
    let plan: ChatGPTPlan

    private var usesOpenRouter: Bool { session.usesOpenRouter }
    private var loadingModels: Bool { !usesOpenRouter && plan.busy }

    private var selected: IntentModelOption? {
        if usesOpenRouter {
            let terra = SkydiveCodexSelection()
            return .init(
                id: terra.model, name: terra.title, efforts: SkydiveReasoningEffort.allCases.map(\.rawValue),
                supportsFast: true, supportsImages: true)
        }
        return plan.modelOptions.first { $0.id == session.codexSelection.model }
    }

    var body: some View {
        SettingsSection(L10n.text("指令模型", "Command model")) {
            #if DEBUG
                if SkydiveRouterAccount.shared.available {
                    providerPicker
                    SettingsDivider()
                }
                if usesOpenRouter { routerKey }
            #endif
            if !usesOpenRouter {
                SkydiveSubscriptionRow(session: session, plan: plan)
                    .task { plan.loadIfNeeded() }
                    .onChange(of: plan.busy) { _, busy in
                        if !busy, plan.errorMessage == nil, !session.active {
                            session.codexReady = nil
                            session.codexIssue = nil
                        }
                    }
                if plan.isConnected {
                    SettingsDivider()
                    modelPicker
                }
            }
            if usesOpenRouter || plan.isConnected {
                SettingsDivider()
                effortPicker
                SettingsDivider()
                fastToggle
            }
        }
        .disabled(session.active)
    }

    #if DEBUG
        private var providerPicker: some View {
            let title = L10n.text("服务商", "Provider")
            let current = usesOpenRouter ? "OpenRouter" : "Codex"
            return SettingsControlRow(
                title,
                description: L10n.text(
                    "仅本次启动有效。开发版检测到 .env.local 密钥时默认使用 OpenRouter。",
                    "For this launch only. Dev defaults to OpenRouter when .env.local has a key.")
            ) {
                MainMenuButton(title: current) {
                    Button("OpenRouter") { session.setOpenRouter(true) }
                    Button("Codex") { session.setOpenRouter(false) }
                }
                .disabled(plan.authorizing)
                .accessibilityLabel(title)
                .accessibilityValue(current)
                .accessibilityIdentifier("skydive.responses.provider")
            }
        }

        private var routerKey: some View {
            @Bindable var account = SkydiveRouterAccount.shared
            let title = L10n.text("API 密钥", "API key")
            return SettingsControlRow(
                "OpenRouter · \(session.codexSelection.title)",
                description: L10n.text(
                    "按密钥计费。转写和共享的预览经 OpenRouter 发给 OpenAI。修改或清除密钥仅本次启动有效。",
                    "Billed to this key. OpenRouter forwards transcripts and shared previews to OpenAI. Key edits last until quit."
                )
            ) {
                HStack(spacing: 8) {
                    SecureField(title, text: $account.entry)
                        .privacySensitive()
                        .frame(width: 164)
                        .accessibilityIdentifier("skydive.responses.openrouter.key")
                    Button(L10n.text("清除", "Clear")) { account.entry = "" }
                        .disabled(account.entry.isEmpty)
                        .accessibilityIdentifier("skydive.responses.openrouter.clear")
                }
            }
            .accessibilityIdentifier("skydive.responses.openrouter")
        }
    #endif

    private var modelPicker: some View {
        let title = L10n.text("模型", "Model")
        let current = session.codexSelection
        let name = selected?.name ?? current.title
        let detail =
            selected != nil
            ? L10n.text("可使用当前 ChatGPT 订阅中的视觉模型。", "Vision models available with your ChatGPT plan.")
            : L10n.text("当前订阅未列出所选模型。请刷新列表或更换模型。", "This model isn’t listed. Refresh the list or choose another model.")
        return SettingsControlRow(title, description: detail, warning: selected == nil) {
            HStack(spacing: 8) {
                Button {
                    plan.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain).help(L10n.text("刷新模型列表", "Refresh model list"))
                .accessibilityLabel(L10n.text("刷新模型列表", "Refresh model list"))
                .accessibilityIdentifier("skydive.responses.refresh")
                MainMenuButton(title: name) {
                    ForEach(plan.modelOptions) { option in
                        Toggle(
                            option.name,
                            isOn: Binding(
                                get: { option.id == current.model },
                                set: { if $0 { session.setCodexModel(option) } }))
                    }
                }
                .accessibilityLabel(title)
                .accessibilityValue(name)
                .accessibilityIdentifier("skydive.codex.model")
                .disabled(plan.modelOptions.isEmpty)
            }
            .disabled(plan.busy)
        }
    }

    private func supports(_ effort: SkydiveReasoningEffort) -> Bool {
        guard let selected else { return false }
        return SkydiveReasoningEffort.available(for: selected).contains(effort)
    }

    private var effortPicker: some View {
        let title = L10n.text("推理强度", "Reasoning effort")
        let description =
            selected == nil || supports(session.reasoningEffort)
            ? L10n.text(
                "默认不额外推理。提高强度可让主模型多花时间思考。并行观察优先选择“无”。",
                "The default is None. Higher levels give the main model more time to reason. Parallel observation prefers None when available."
            )
            : L10n.text(
                "当前模型列表不支持已选强度。Skydive 会保留此选择，不会自动降低强度。",
                "The current catalog doesn’t list this level. Skydive keeps your selection without lowering it.")
        return SettingsControlRow(
            title, description: description, warning: selected != nil && !supports(session.reasoningEffort)
        ) {
            MainMenuPicker(
                title, options: SkydiveReasoningEffort.allCases.map { .init($0, $0.title.text, enabled: supports($0)) },
                selection: Binding(get: { session.reasoningEffort }, set: { session.setReasoningEffort($0) }),
                width: 132
            )
            .disabled(loadingModels || selected == nil)
            .accessibilityValue(session.reasoningEffort.title.text)
            .accessibilityIdentifier("skydive.codex.effort")
        }
    }

    private var fastToggle: some View {
        let supported = selected?.supportsFast != false
        let detail: String
        if usesOpenRouter {
            detail = L10n.text(
                "请求优先处理，费用可能更高。实际速度由服务端决定。",
                "Request priority processing when available. Additional charges may apply.")
        } else if supported {
            detail = L10n.text(
                "优先请求更快的响应，可能消耗更多额度。实际速度档位由服务端决定。",
                "Request faster responses when available. This can use more of your plan allowance.")
        } else {
            detail = L10n.text("当前模型不支持 Fast。", "Fast is unavailable for this model.")
        }
        return SettingsControlRow("Fast", description: detail, warning: !supported && session.codexSelection.fast) {
            Toggle("Fast", isOn: Binding(get: { session.codexSelection.fast }, set: { session.setFast($0) }))
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .disabled(loadingModels || selected == nil || (!supported && !session.codexSelection.fast))
                .accessibilityIdentifier("skydive.codex.fast")
        }
    }
}

private struct SkydiveSubscriptionRow: View {
    let session: SkydivePresentation
    let plan: ChatGPTPlan

    private var issue: String? {
        if let error = plan.errorMessage { return error }
        guard plan.isConnected, !plan.busy, session.codexReady == false,
            plan.supports(session.codexSelection)
        else { return nil }
        return session.codexProblem.text
    }

    var body: some View {
        SettingsControlRow(
            L10n.text("ChatGPT 订阅", "ChatGPT plan"),
            description: issue ?? detail, warning: issue != nil
        ) {
            if plan.authorizing {
                Button(L10n.text("取消", "Cancel"), action: { plan.cancelSignIn() }).buttonStyle(MainButtonStyle())
            } else if plan.busy {
                ProgressView().controlSize(.small)
            } else if plan.isConnected {
                let connected = L10n.text("已连接", "Connected")
                MainMenuButton(title: connected) {
                    if let label = plan.accountLabel { Text(label).privacySensitive() }
                    Button(L10n.text("查看用量", "Manage usage"), action: { plan.manageUsage() })
                    Button(L10n.text("刷新模型", "Refresh models"), action: { plan.refresh() })
                    Button(L10n.text("断开连接", "Disconnect"), action: { plan.signOut() })
                }
                .accessibilityLabel(L10n.text("ChatGPT 账户", "ChatGPT account"))
                .accessibilityValue(connected)
                .accessibilityIdentifier("skydive.responses.account")
            } else {
                Button(L10n.text("使用 ChatGPT 登录", "Sign in with ChatGPT"), action: { plan.signIn() })
                    .buttonStyle(MainButtonStyle(primary: true))
                    .accessibilityIdentifier("skydive.responses.connect")
            }
        }
    }

    private var detail: String {
        if plan.authorizing { return L10n.text("请在浏览器中完成授权。", "Finish signing in through your browser.") }
        if plan.busy { return L10n.text("正在更新账户…", "Updating account…") }
        if !plan.isConnected {
            return L10n.text(
                "登录后，Skydive 使用你的 ChatGPT 订阅额度。",
                "Sign in to use your ChatGPT plan with Skydive.")
        }
        return L10n.text(
            "Skydive 通过此订阅处理语音指令和已授权的屏幕内容。",
            "Skydive uses this plan for commands and shared screen context.")
    }
}

struct SkydivePermissions: View {
    let permissions: SystemPermissions
    let session: SkydivePresentation

    var body: some View {
        PermissionsSection(
            permissions: permissions, surface: "settings",
            kinds: session.screenshotsEnabled
                ? [.microphone, .accessibility, .screenRecording] : [.microphone, .accessibility],
            forSkydive: true)
    }
}

struct SkydiveVisionControls: View {
    let session: SkydivePresentation

    var body: some View {
        let routed = session.usesOpenRouter
        let provider = routed ? "OpenAI" : "ChatGPT"
        let cost = routed ? L10n.text("额外计费。", "Additional charges apply.") : L10n.text("会额外消耗额度。", "Uses extra quota.")
        let title = L10n.text("允许截图", "Allow screenshots")
        SettingsControlRow(
            title,
            description: L10n.text(
                "按需截图定位控件、核对结果。需要 macOS「屏幕录制」权限，不录制视频。",
                "Use screenshots to find controls and check results. Requires Screen Recording permission. No video is recorded."
            )
        ) {
            Toggle(
                title, isOn: Binding(get: { session.screenshotsEnabled }, set: { session.setScreenshotsEnabled($0) })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle()).accessibilityIdentifier("skydive.vision.enabled")
        }
        SettingsDivider()
        let previews =
            routed
            ? L10n.text("通过 OpenRouter 共享截图预览", "Share screenshot previews via OpenRouter")
            : L10n.text("向 ChatGPT 发送截图预览", "Send screenshot previews to ChatGPT")
        SettingsControlRow(
            previews,
            description: L10n.text(
                "工作区预览可能包含隐私。关闭后仍向 \(provider) 发送文字和控件位置。",
                "Workspace previews may show private information. When off, \(provider) still gets text and control positions."
            )
        ) {
            Toggle(
                previews,
                isOn: Binding(get: { session.usesCodexVision }, set: { session.setCodexVisionEnabled($0) })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle()).disabled(!session.screenshotsEnabled)
            .accessibilityIdentifier("skydive.vision.codex")
        }
        SettingsDivider()
        let live = L10n.text("实时窗口感知", "Live window context")
        SettingsControlRow(
            live,
            description: L10n.text(
                "监听时在本机持续查看当前窗口，不上传视频。关闭后仍可按需截图。",
                "Follow the active window locally while listening. No video is sent. When off, screenshots remain available on request."
            )
        ) {
            Toggle(live, isOn: Binding(get: { session.usesLiveWindow }, set: { session.setLiveWindowEnabled($0) }))
                .labelsHidden().toggleStyle(MainSwitchStyle()).disabled(!session.screenshotsEnabled)
                .accessibilityIdentifier("skydive.vision.live")
        }
        SettingsDivider()
        let nativeWindow = L10n.text("共享前台原生应用窗口", "Share the active native app window")
        SettingsControlRow(
            nativeWindow,
            description: L10n.text(
                "没有可读取的焦点控件时，\(provider) 可在查看和操作时看到整个窗口，可能包含私密聊天。浏览器除外。",
                "When no focused control is available, \(provider) can see the whole window during inspections and actions, including private chats. Excludes browsers."
            )
        ) {
            Toggle(
                nativeWindow,
                isOn: Binding(get: { session.sharesNativeWindow }, set: { session.setNativeWindowSharingEnabled($0) })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle()).disabled(!session.canShareNativeWindow)
            .accessibilityIdentifier("skydive.vision.nativeWindow")
        }
        SettingsDivider()
        let observer = L10n.text("并行观察", "Parallel observation")
        SettingsControlRow(
            observer,
            description: L10n.text(
                "只读 \(provider) 会话同步检查控件和已共享的预览，不接收音频。\(cost)",
                "A read-only \(provider) session checks controls and shared previews in parallel. \(cost) No audio is sent."
            )
        ) {
            Toggle(
                observer,
                isOn: Binding(get: { session.usesCodexObserver }, set: { session.setCodexObserverEnabled($0) })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle()).accessibilityIdentifier("skydive.codex.observer")
        }
        SettingsDivider()
        let speculation = L10n.text("说话时提前推理", "Plan while I speak")
        SettingsControlRow(
            speculation,
            description: L10n.text(
                "需开启并行观察。\(provider) 根据转写草稿和上下文提前规划，指令定稿后才执行。\(cost)",
                "With parallel observation, \(provider) plans from draft text and context. Actions wait for the final command. \(cost)"
            )
        ) {
            Toggle(
                speculation,
                isOn: Binding(get: { session.usesCodexSpeculation }, set: { session.setCodexSpeculationEnabled($0) })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle()).disabled(!session.usesCodexObserver)
            .accessibilityIdentifier("skydive.codex.speculation")
        }
    }
}

/// Speech recognition stays on this Mac and has its own model selection.
struct SkydiveSpeechModelRow: View {
    let models: TranscriptionModels
    private var model: LocalSpeechModel { .skydiveTranscription }
    private var busy: Bool { models.busyID == model.id }
    private var installed: Bool { models.installed[model.id] != nil }
    private var download: Bool { models.needsDownload(model) }
    private var error: String? {
        models.skydiveSpeechError ?? (models.failedID == model.id ? models.error : nil)
    }

    var body: some View {
        SettingsControlRow(
            model.variantName, description: error ?? modelStatus, warning: error != nil
        ) {
            if busy {
                if models.received != nil {
                    Button(L10n.text("取消", "Cancel")) { models.cancel() }.buttonStyle(MainButtonStyle())
                } else {
                    ProgressView().controlSize(.small)
                }
            } else if download {
                let partial = models.partialDownloadIDs.contains(model.id)
                let title =
                    installed
                    ? L10n.text("修复", "Repair")
                    : (partial ? L10n.text("继续下载", "Resume") : L10n.text("下载", "Download"))
                Button(title) { models.prepareSkydiveSpeech(model, installing: true) }
                    .buttonStyle(MainButtonStyle()).disabled(models.busyID != nil)
                    .accessibilityIdentifier("skydive.speech.download")
            }
        }
        if busy, let received = models.received {
            ProgressView(value: Double(received), total: Double(model.bytes))
                .padding(.horizontal, 20).padding(.bottom, 14)
        }
    }

    private var modelStatus: String {
        let size = ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)
        if busy {
            guard let bytes = models.received, bytes < model.bytes else {
                return L10n.text("正在校验模型…", "Verifying model…")
            }
            return "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) / \(size)"
        }
        return download
            ? L10n.text(
                "本机语音识别。开始监听前需下载 \(size)，听写设置保持不变。",
                "Local speech recognition. Download \(size) to start listening. Dictation settings stay unchanged.")
            : L10n.text(
                "已安装。Skydive 在本机识别语音，听写设置保持不变。",
                "Installed for local speech recognition in Skydive. Dictation settings stay unchanged.")
    }

}

/// Fixed in the page header so stopping a session never requires scrolling.
struct SkydiveSessionControls: View {
    let session: SkydivePresentation
    let hotkey: HotkeyMonitor

    private var symbol: String {
        switch session.phase {
        case .off: "mic.slash"
        case .listening: "waveform"
        case .acting: "cursorarrow"
        case .codex: "sparkles"
        case .preparing, .understanding: "ellipsis.circle"
        }
    }

    var body: some View {
        if session.enabled {
            Label(session.status, systemImage: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(session.active ? MainTheme.done : MainTheme.muted)
                .accessibilityIdentifier("skydive.status")
            if session.canCancel {
                Button(L10n.text("取消指令", "Cancel")) { session.onCancel?() }
                    .buttonStyle(MainButtonStyle())
                    .accessibilityIdentifier("skydive.cancel")
                    .help(L10n.text("取消当前指令 (Esc)", "Cancel current command (Esc)"))
            }
            Button(session.toggleTitle) { session.onToggle?() }
                .buttonStyle(MainButtonStyle(primary: !session.active))
                .disabled(hotkey.recording && !session.active)
                .fixedSize()
                .accessibilityIdentifier("skydive.toggle")
        }
    }
}

/// Enabling the experiment prepares the selected models without opening the microphone.
struct SkydiveListeningControls: View {
    let session: SkydivePresentation
    let hotkey: HotkeyMonitor
    let captureBusy: Bool

    private var description: String {
        if session.usesOpenRouter {
            return L10n.text(
                "语音在本机识别。指令、相关对话、前台应用信息和工具结果经 OpenRouter 发给 OpenAI。提前推理还会发送转写草稿。监听时可直接操作电脑、发消息和运行 Shell 命令，无需确认。按 Esc 中断。",
                "Speech stays on this Mac. OpenRouter forwards commands, relevant dialogue, app context and tool results to OpenAI. Early planning also shares draft text. While listening, Skydive can control your Mac, send messages and run shell commands without confirmation. Press Esc to interrupt."
            )
        }
        return L10n.text(
            "语音由本机 Qwen3-ASR 识别。ChatGPT 会收到指令、相关对话、前台应用信息和工具结果。默认开启「说话时提前推理」，会向 ChatGPT 发送未定稿的文字。监听时，Skydive 拥有最高权限（YOLO），可以直接操作电脑、发送消息、运行 Shell 命令和联网搜索，无需确认。按 Esc 可中断。",
            "Qwen3-ASR recognizes speech on this Mac. ChatGPT receives commands, relevant dialogue, foreground app context and tool results. Plan while I speak is on by default and sends draft text to ChatGPT. While listening, Skydive has full access (YOLO) to control your Mac, send messages, run Shell commands and search the web without confirmation. Press Esc to interrupt."
        )
    }

    var body: some View {
        let enable = L10n.text("启用 Skydive Beta", "Enable Skydive Beta")
        SettingsControlRow(enable, description: description) {
            Toggle(enable, isOn: Binding(get: { session.enabled }, set: { session.setEnabled($0) }))
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .accessibilityIdentifier("skydive.enable")
        }
        if session.enabled {
            SettingsDivider()
            shortcut
        }
    }

    private var shortcut: some View {
        let recording = hotkey.recordingSkydive
        let problem = hotkey.skydiveNotice ?? hotkey.skydiveProblem
        let prompt = L10n.text("请按下组合键，按 Esc 取消。", "Press a key combination, or Esc to cancel.")
        let hint = L10n.text(
            "再按一次停止监听。按 Esc 仅取消当前指令。", "Press again to stop listening. Esc cancels only the current command.")
        return SettingsControlRow(
            L10n.text("全局快捷键", "Global shortcut"),
            description: recording ? prompt : (problem?.text ?? hint), warning: !recording && problem != nil
        ) {
            HStack(spacing: 8) {
                Button(recording ? L10n.text("取消", "Cancel") : hotkey.skydiveTitle?.text ?? L10n.text("录制", "Record")) {
                    if recording { hotkey.cancelRecording() } else { hotkey.recordSkydiveShortcut() }
                }
                .buttonStyle(MainButtonStyle())
                .accessibilityIdentifier("skydive.shortcut")
                if !recording {
                    if hotkey.skydiveShortcut != nil {
                        Button(L10n.text("清除", "Clear")) { hotkey.clearSkydiveShortcut() }
                            .buttonStyle(MainButtonStyle())
                    }
                    Button(L10n.text("恢复默认", "Reset")) { hotkey.resetSkydiveShortcut() }
                        .buttonStyle(MainButtonStyle())
                }
            }
            .disabled(captureBusy)
        }
    }
}

private struct SkydiveLearningControls: View {
    let session: SkydivePresentation
    let open: () -> Void

    var body: some View {
        let memory = session.learning
        let provider = session.usesOpenRouter ? "OpenAI" : "ChatGPT"
        let title = L10n.text("学习应用和网站的操作", "Learn apps and websites")
        SettingsControlRow(
            title,
            description: L10n.text(
                "本机学习控件和操作，向 \(provider) 提供提示，不保存输入值。关闭后保留记录，助手不再读取或学习。",
                "Learn controls and actions locally for \(provider) hints. Typed values are excluded. When off, the assistant neither reads nor updates saved knowledge."
            )
        ) {
            HStack {
                if memory.failed {
                    Text(L10n.text("无法访问本地记录", "Local records unavailable")).foregroundStyle(.red)
                } else if memory.cleared {
                    Text(L10n.text("已清空", "Cleared")).foregroundStyle(.secondary)
                }
                Button(L10n.text("管理…", "Manage…"), action: open)
                    .buttonStyle(MainButtonStyle())
                    .accessibilityIdentifier("skydive.learning.open")
                Toggle(title, isOn: Binding(get: { memory.enabled }, set: { session.setLearningEnabled($0) }))
                    .labelsHidden().toggleStyle(MainSwitchStyle())
                    .disabled(memory.busy)
            }.disabled(session.active)
        }
    }
}
