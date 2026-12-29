import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Settings' main page, in parts: a name at the left and its rows at the right.
struct MainSettingsView: View {
    /// The part whose rows open the pages about models.
    static let modelsID = "ai-models"

    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @Environment(UsageSharing.self) private var usageSharing: UsageSharing?
    let model: ActivityOverlayModel
    let inputs: AudioInputSnapshot
    let hotkey: HotkeyMonitor
    let speechModels: TranscriptionModels
    let intentModels: IntentModels
    let openDebug: () -> Void
    let permissions: SystemPermissions
    let launchAtLogin: LaunchAtLoginModel
    let openPage: (SettingsPage) -> Void
    @AppStorage(AppPreferences.dictationSystemAudioKey) private var dictationSystemAudio = false
    @AppStorage(AppPreferences.microphoneKey) private var microphoneUID = ""
    @AppStorage(AppPreferences.keepRecordingsKey) private var keepRecordings = false
    @AppStorage(AppPreferences.astraDictationReviewKey) private var proofreading = true
    /// The chosen language; none follows the system, as before the person chooses (owner 2026-12-04).
    @AppStorage(AppPreferences.languageKey) private var chosenLanguage: String?

    private var captureBusy: Bool { model.capturing || model.core.capture != .off }

    /// The language in use: the chosen one, else the system's.
    private var language: AppLanguage {
        chosenLanguage.flatMap(AppLanguage.init(rawValue:)) ?? AppPreferences.systemLanguage()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 36) {
            SettingsSection(L10n.text("采集", "Capture")) {
                shortcut(.openHootInput)
                SettingsDivider()
                shortcut(.openHootTask)
                SettingsDivider()
                SettingsControlRow(L10n.text("麦克风", "Microphone"), description: microphoneDescription) {
                    MainMenuPicker(
                        L10n.text("麦克风", "Microphone"), options: microphoneOptions,
                        selection: $microphoneUID
                    ).disabled(captureBusy)
                }
                SettingsDivider()
                SpeakingDisplaySetting()
                SettingsDivider()
                let systemAudioTitle = L10n.text("语音输入时录制系统音频", "Include system audio in dictation")
                SettingsControlRow(
                    systemAudioTitle,
                    description: L10n.text(
                        "系统音频转出文字时，麦克风标为 You，系统音频标为 Them。",
                        "When system speech is transcribed, label the microphone as You and system audio as Them.")
                ) {
                    Toggle(systemAudioTitle, isOn: $dictationSystemAudio)
                        .labelsHidden().toggleStyle(MainSwitchStyle()).disabled(captureBusy)
                }
                SettingsDivider()
                ProofreadingSetting(
                    enabled: Binding(get: { proofreading }, set: { AppPreferences.setProofreading($0) }),
                    connected: model.codexConnected,
                    supported: speechModels.supportsAstraReview && !dictationSystemAudio,
                    captureBusy: captureBusy)
                SettingsDivider()
                let keepTitle = L10n.text("保留录音", "Keep recordings")
                let keepNote = L10n.text(
                    "每段录音在这台 Mac 上存一份，留 7 天，可以在「语音记录」里回放。这一份不会上传。"
                        + "密码框里的、录了系统音频的和超过 30 分钟的不留。关掉以后，已经留下的满 7 天才删除。",
                    "Keep a copy of each recording on this Mac for 7 days, so you can play it back in History. "
                        + "The copy is never uploaded. Nothing is kept from password fields, dictations with system "
                        + "audio or recordings over 30 minutes. After you turn this off, copies already kept are "
                        + "deleted when their 7 days end.")
                SettingsControlRow(keepTitle, description: keepNote) {
                    Toggle(keepTitle, isOn: $keepRecordings)
                        .labelsHidden().toggleStyle(MainSwitchStyle())
                        .accessibilityHint(keepNote).accessibilityIdentifier("dictation.keepRecordings")
                }
            }
            SettingsSection(L10n.text("AI 模型", "AI models")) {
                SettingsLinkRow(
                    SubscriptionSettingsView.title,
                    value: SubscriptionSettingsView.summary(
                        model.currentExecutors,
                        inUse: intentModels.agent ?? model.currentExecutors?.preferred)
                ) { openPage(.subscription) }
                SettingsDivider()
                SettingsLinkRow(TranscriptionModelSettings.title, value: speechModels.dictationSummary) {
                    openPage(.transcription)
                }
                SettingsDivider()
                SettingsLinkRow(L10n.text("意图识别", "Intent detection"), value: intentModels.summary) {
                    openPage(.intentDetection)
                }
                SettingsDivider()
                SettingsLinkRow(
                    L10n.text("任务执行", "Agent tasks"),
                    value: TaskModelSettingsView.summary(model.currentExecutors)
                ) {
                    openPage(.taskExecution)
                }
            }
            .id(Self.modelsID)
            SettingsSection(L10n.text("权限", "Permissions")) {
                PermissionsSection(permissions: permissions, surface: "settings")
            }
            AppIconSettings()
            SettingsSection(L10n.text("通用", "General")) {
                SettingsControlRow(
                    L10n.text("语言", "Language"),
                    description: L10n.text(
                        "默认跟随系统，切换后立即更新应用界面",
                        "Follows the system unless you choose; the interface updates at once")
                ) {
                    MainMenuPicker(
                        L10n.text("界面语言", "Interface language"),
                        options: [.init(nil, L10n.text("跟随系统", "System"))]
                            + AppLanguage.allCases.map {
                                MainMenuPicker<AppLanguage?>.Option($0, $0.name)
                            },
                        selection: Binding(
                            get: { chosenLanguage.flatMap(AppLanguage.init(rawValue:)) },
                            set: { chosenLanguage = $0?.rawValue }))
                }
                SettingsDivider()
                let loginTitle = L10n.text("开机自动启动", "Launch OpenHoot at login")
                SettingsControlRow(loginTitle, description: launchAtLogin.description) {
                    Toggle(
                        loginTitle,
                        isOn: Binding(get: { launchAtLogin.on }, set: { launchAtLogin.set($0) })
                    )
                    .labelsHidden().toggleStyle(MainSwitchStyle())
                    .disabled(launchAtLogin.state == .unavailable)
                }
                SettingsDivider()
                if let usageSharing, usageSharing.available {
                    UsageSharingRow(sharing: usageSharing)
                    SettingsDivider()
                }
                if let updates {
                    AppUpdateRow(updates: updates).id("app-updates")
                    SettingsDivider()
                }
                SettingsDisclosureRow(title: L10n.text("构建信息", "Build information")) { buildInformation }
                // Only builds made on this Mac open the core's diagnostics page (owner 2026-12-04).
                if DesktopRuntime.localBuild {
                    SettingsDivider()
                    SettingsControlRow(
                        L10n.text("调试页面", "Diagnostics page"),
                        description: L10n.text(
                            "在浏览器里打开本机 core 的调试页面，只在本地构建里显示",
                            "Opens the local core's diagnostics page in the browser; local builds only"
                        )
                    ) {
                        Button(L10n.text("打开", "Open"), action: openDebug).buttonStyle(PageButtonStyle())
                    }
                }
            }
        }
        // macOS keeps the login item: it may have changed in System Settings.
        .onAppear(perform: launchAtLogin.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    /// One use of the shortcut: what it does and its keys, which record a new shortcut when clicked.
    private func shortcut(_ use: ShortcutPurpose) -> some View {
        let description = use.description(
            hotkey, recordingHere: hotkey.recordingPurpose == use)
        return SettingsControlRow(use.title, description: description.text, warning: description.warns) {
            CaptureShortcutButton(hotkey: hotkey, use: use)
        }
    }

    @ViewBuilder private var buildInformation: some View {
        if let info = DesktopRuntime.info, let build = info.build {
            VStack(alignment: .leading, spacing: 8) {
                buildField("运行环境", "Runtime environment", info.environment.rawValue)
                buildField("构建环境", "Build environment", build.buildEnvironment.rawValue)
                buildField("产品版本", "Version", build.version)
                buildField("构建号", "Build number", build.buildNumber)
                buildField("发布渠道", "Release channel", build.releaseChannel?.rawValue)
                buildField("构建 ID", "Build ID", build.buildId)
                buildField("提交", "Commit", build.commitSha)
                buildField("构建时间 (UTC)", "Built at (UTC)", build.builtAt)
                buildField(
                    "源码状态", "Source changes",
                    build.dirty.map {
                        $0
                            ? L10n.text("包含未提交修改", "Uncommitted changes")
                            : L10n.text("无未提交修改", "Clean")
                    })
                buildField("产品端", "Platform", info.platform.rawValue)
                buildField(
                    "系统 / 架构", "System / architecture",
                    "\(info.os?.rawValue ?? "—") / \(info.arch?.rawValue ?? "—")")
            }
            .font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(L10n.text("构建信息不可用", "Build information unavailable"))
                .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
        }
    }

    /// "Follow system", every connected input, and the chosen one while it is disconnected.
    private var microphoneOptions: [MainMenuPicker<String>.Option] {
        var options: [MainMenuPicker<String>.Option] = [
            .init("", L10n.text("跟随系统", "Follow system"))
        ]
        options += inputs.devices.map { .init($0.uid, $0.name) }
        if !microphoneUID.isEmpty, !inputs.devices.contains(where: { $0.uid == microphoneUID }) {
            options.append(
                .init(
                    microphoneUID, L10n.text("所选设备未连接", "Selected device disconnected"),
                    enabled: false))
        }
        return options
    }

    private var microphoneDescription: String {
        if captureBusy { return L10n.text("停止采集后可切换麦克风", "Stop capture to change the microphone") }
        guard let device = try? inputs.selectedDevice(uid: microphoneUID) else {
            return microphoneUID.isEmpty
                ? L10n.text("没有可用的系统默认输入设备", "No system default input is available")
                : L10n.text("重新连接该设备，或选择其他麦克风", "Reconnect this device or select another microphone")
        }
        let selection =
            microphoneUID.isEmpty
            ? L10n.text("系统输入：\(device.name)", "System input: \(device.name)")
            : L10n.text("下次采集使用所选输入设备", "Use this input for the next capture")
        guard device.transport == "bluetooth" else { return selection }
        return selection
            + L10n.text("。使用蓝牙耳机麦克风时，播放音质可能下降。", ". Using a Bluetooth headset microphone can reduce playback quality.")
    }

    private func buildField(_ chinese: String, _ english: String, _ value: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(L10n.text(chinese, english)).foregroundStyle(MainTheme.muted)
                .frame(width: 160, alignment: .leading)
            Text(value ?? L10n.text("不可用", "Unavailable"))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ProofreadingSetting: View {
    @Binding var enabled: Bool
    let connected: Bool
    let supported: Bool
    let captureBusy: Bool

    private var hint: String {
        if !connected {
            return L10n.text(
                "当前仅在本机转写。连接 ChatGPT（Codex）后可用。",
                "Dictation stays on this Mac until you connect ChatGPT (Codex).")
        }
        if !supported {
            return L10n.text(
                "请使用麦克风和 GPU 加速。支持 Qwen3-ASR 1.7B 或 0.6B（中文、英文或自动）及 Parakeet Unified English 0.6B，均为 Q4_K_M。",
                "Use a microphone and GPU acceleration with Q4_K_M models. Choose Qwen3-ASR 1.7B or 0.6B (Chinese, English or Auto) or Parakeet Unified English 0.6B."
            )
        }
        return L10n.text(
            "发现疑似错误时，将录音和转写发给您订阅的 AI 校对。",
            "Send the recording and transcript to your subscribed AI service to check for likely errors.")
    }

    var body: some View {
        let title = L10n.text("开启校对", "Enable proofreading")
        SettingsControlRow(title, description: hint) {
            Toggle(title, isOn: $enabled)
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .accessibilityHint(hint).accessibilityIdentifier("dictation.proofreading")
                .disabled(!enabled && captureBusy)
        }
    }
}
