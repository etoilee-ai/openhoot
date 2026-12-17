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
    let fetchCatalog: IntentModels.FetchCatalog?
    @Environment(\.scenePhase) private var scenePhase
    @State private var catalog = IntentModels.Catalog.idle
    @State private var refreshID = UUID()
    let openPage: (SettingsPage) -> Void

    private var session: SkydivePresentation { model.skydive }
    private var captureBusy: Bool { session.active || model.capturing || model.core.capture != .off }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            listening
            SkydiveCodexControls(session: session, catalog: catalog, refresh: { refreshID = UUID() }) {
                openPage(.subscription)
            }
            SkydiveModelSettings(session: session, speechModels: speechModels)
            VStack(alignment: .leading, spacing: 12) {
                EnvironmentHeading(title: L10n.text("权限", "Permissions"))
                SkydivePermissions(permissions: permissions, session: session)
            }
        }
        .task(id: refreshID) { await loadModels(refreshID) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refreshID = UUID() } }
        .onDisappear { if hotkey.recordingSkydive { hotkey.cancelRecording() } }
    }

    // Use a separate, read-only catalog even when ordinary tasks use another agent.
    private func loadModels(_ request: UUID) async {
        catalog = .loading
        do {
            guard let fetchCatalog else { throw URLError(.cannotConnectToHost) }
            let update: @MainActor ([IntentModelOption]) -> Void = { choices in
                guard !Task.isCancelled, refreshID == request else { return }
                catalog = .ready(choices.filter { SkydivePresentation.supportsModel($0) })
            }
            let choices = try await fetchCatalog(.codex, update)
            update(choices)
        } catch {
            guard !Task.isCancelled, refreshID == request else { return }
            if case .ready = catalog { return }
            catalog = .failed(error.localizedDescription)
        }
    }

    private var listening: some View {
        SettingsSection(L10n.text("监听", "Listening")) {
            SkydiveListeningControls(session: session, hotkey: hotkey, captureBusy: captureBusy)
            SettingsDivider()
            MicrophoneSettingsRow(inputDevices: inputDevices, captureBusy: captureBusy)
            SettingsDivider()
            SkydiveChatHistoryRow(history: session.history)
        }
    }

}

struct SkydiveModelSettings: View {
    let session: SkydivePresentation
    let speechModels: TranscriptionModels

    var body: some View {
        SettingsSection(L10n.text("本地语音识别", "Local speech recognition")) {
            SkydiveSpeechModelRow(models: speechModels)
        }
        SettingsSection(L10n.text("截图与视觉", "Screenshots & vision")) {
            SkydiveVisionControls(session: session)
        }
        SettingsSection(L10n.text("本地学习", "Local learning")) {
            SkydiveLearningControls(session: session)
        }
    }
}

struct SkydiveCodexControls: View {
    let session: SkydivePresentation
    var catalog = IntentModels.Catalog.idle
    var refresh: () -> Void = {}
    let openConnection: () -> Void

    var body: some View {
        SettingsSection(L10n.text("指令模型", "Command model")) {
            SettingsLinkRow(
                session.codexSelection.fast ? "Codex app-server · Fast" : "Codex app-server",
                description: codexDescription, action: openConnection
            )
            .accessibilityIdentifier("skydive.codex.status")
            SettingsDivider()
            AgentModelPickerRow(
                agent: .codex, current: session.codexSelection.model, catalog: catalog, refresh: refresh,
                select: session.setCodexModel, allowsDefault: false, identifier: "skydive.codex.model"
            )
            .disabled(session.active)
            SettingsDivider()
            effortPicker
        }
    }

    /// A cached catalog is a hint. The helper checks the exact selection during preparation.
    private func supports(_ effort: SkydiveReasoningEffort) -> Bool {
        if effort == session.reasoningEffort && session.codexReady == true { return true }
        return catalog.choices.first { $0.id == session.codexSelection.model }?.efforts?.contains(effort.rawValue)
            ?? true
    }

    private var effortPicker: some View {
        let title = L10n.text("推理强度", "Reasoning effort")
        let description =
            supports(session.reasoningEffort)
            ? L10n.text(
                "低强度通常响应更快。提高强度可让主模型多花时间思考。并行观察优先使用低强度。",
                "Low usually responds faster. Higher levels give the main model more time to reason. Parallel observation uses Low when available."
            )
            : L10n.text(
                "当前模型列表不支持已选强度。Skydive 会保留此选择，不会自动降低强度。",
                "The current catalog doesn’t list this level. Skydive keeps your selection without lowering it.")
        return SettingsControlRow(title, description: description) {
            MainMenuPicker(
                title, options: SkydiveReasoningEffort.allCases.map { .init($0, $0.title.text, enabled: supports($0)) },
                selection: Binding(get: { session.reasoningEffort }, set: { session.setReasoningEffort($0) }),
                width: 132
            )
            .disabled(session.active)
            .accessibilityValue(session.reasoningEffort.title.text)
            .accessibilityIdentifier("skydive.codex.effort")
        }
    }

    private var codexDescription: String {
        if let ready = session.codexReady {
            return ready
                ? L10n.text("Codex app-server 已就绪。", "Codex app-server is ready.")
                : session.codexProblem.text
        }
        return session.enabled
            ? L10n.text("准备监听时会检查 Codex 连接。", "Skydive checks the Codex connection when preparing to listen.")
            : L10n.text("启用 Skydive 后会连接 Codex app-server。", "Skydive connects to Codex app-server when enabled.")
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
        let title = L10n.text("允许截图", "Allow screenshots")
        SettingsControlRow(
            title,
            description: L10n.text(
                "Skydive 可读取截图，定位控件并核对操作结果。模型可按需再次截图。需要 macOS「屏幕录制」权限，不录制视频。",
                "Skydive uses screenshots to locate controls and verify results. The model can request a fresh screenshot when needed. macOS requires Screen Recording permission. Skydive never records video."
            )
        ) {
            Toggle(
                title, isOn: Binding(get: { session.screenshotsEnabled }, set: { session.setScreenshotsEnabled($0) })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle()).accessibilityIdentifier("skydive.vision.enabled")
        }
        SettingsDivider()
        let previews = L10n.text("向 Codex 发送截图预览", "Send screenshot previews to Codex")
        SettingsControlRow(
            previews,
            description: L10n.text(
                "Codex 执行时可收到前台文档区域的预览，可能包含私人信息。关闭后仍会发送文字和控件位置。更改设置会停止监听。",
                "While acting, Codex can see the front document area, which may contain private information. When off, Codex still gets text and positions. Changes stop listening."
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
                "监听时，在本机读取当前窗口，不保存或发送视频。允许共享预览时，操作结果可附带工作区图片。关闭实时感知后仍可按需截图。",
                "Read the active window locally while listening. No video is saved or sent. With sharing on, action results can include a work area preview. Turning live context off still allows screenshots on request."
            )
        ) {
            Toggle(live, isOn: Binding(get: { session.usesLiveWindow }, set: { session.setLiveWindowEnabled($0) }))
                .labelsHidden().toggleStyle(MainSwitchStyle()).disabled(!session.screenshotsEnabled)
                .accessibilityIdentifier("skydive.vision.live")
        }
        SettingsDivider()
        let observer = L10n.text("并行观察", "Parallel observation")
        SettingsControlRow(
            observer,
            description: L10n.text(
                "说话时在本机预读控件，指令定稿并匹配后交给主模型。Codex 分析应用、窗口、焦点和附近控件的辅助功能文本。另一个只读会话可同时核对结果。只有共享预览时，它才会收到转写完成的指令和主模型收到的同一张工作区裁剪图。两项观察都不会额外截图或接收音频，会消耗额外 Codex 额度。",
                "Skydive reads controls locally as you speak and shares the list with the main model when your final command matches. Codex analyzes Accessibility text for the app, window, focus and nearby controls. A separate read-only thread can check results in parallel. Only when a preview is shared can it receive the finalized command and the same cropped workspace preview as the main model. Each observer takes no extra screenshots, receives no audio and uses extra Codex quota."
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
                "需开启并行观察。Skydive 可将未定稿的语音文字、近期对话、应用名和匹配的控件发给只读 Codex，提前规划第一步。执行时只读会话可根据定稿、修正和工具名并行分析下一步和失败原因。只有最终指令和当前窗口都匹配，才会执行。会额外消耗 Codex 额度。更改设置会停止监听。",
                "Requires parallel observation. A read-only Codex session can use unfinished speech transcripts, recent dialogue, the app name and matching controls to plan the first step. Read-only threads can use the final command, corrections and tool names to anticipate next steps and analyze failures. Skydive acts only if the final command and window match. Uses extra Codex quota. Changes stop listening."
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
        L10n.text(
            "语音由本机 Qwen3-ASR 识别。Codex 会收到指令、相关对话、前台应用信息和工具结果。默认开启「说话时提前推理」，会向 Codex 发送未定稿的文字。监听时，Codex 拥有最高权限（YOLO），可以直接操作电脑、发送消息、运行 Shell 命令和联网搜索，无需确认。按 Esc 可中断。",
            "Qwen3-ASR recognizes speech on this Mac. Codex receives commands, relevant dialogue, foreground app context and tool results. Plan while I speak is on by default and sends draft text to Codex. While listening, Codex has full access (YOLO) to control your Mac, send messages, run Shell commands and search the web without confirmation. Press Esc to interrupt."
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
    @State private var confirming = false

    var body: some View {
        let memory = session.learning
        let title = L10n.text("记住有效操作", "Remember successful actions")
        SettingsControlRow(
            title,
            description: L10n.text(
                "只在本机保存按应用版本区分的操作类型、控件类型和效果评分。相关提示会提供给 Codex。关闭后保留已有记录。",
                "Keep action types, control roles and scores on this Mac by app version. Codex receives relevant hints. Turning this off keeps saved records."
            )
        ) {
            HStack {
                if memory.failed {
                    Text(L10n.text("无法访问本地记录", "Local records unavailable")).foregroundStyle(.red)
                } else if memory.cleared {
                    Text(L10n.text("已清空", "Cleared")).foregroundStyle(.secondary)
                }
                Button(L10n.text("清空…", "Clear…")) { confirming = true }
                    .confirmationDialog(
                        L10n.text("清空所有已学习的操作？", "Clear all learned actions?"),
                        isPresented: $confirming
                    ) {
                        Button(L10n.text("清空", "Clear"), role: .destructive) { memory.clear() }
                    }
                Toggle(title, isOn: Binding(get: { memory.enabled }, set: { memory.setEnabled($0) }))
                    .labelsHidden().toggleStyle(MainSwitchStyle())
            }.disabled(session.active)
        }
    }
}
