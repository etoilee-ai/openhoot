import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

package struct MainSettingsView: View {
    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @Environment(UsageSharing.self) private var usageSharing: UsageSharing?
    package let model: ActivityOverlayModel
    package let inputDevices: AudioInputDevices
    package let hotkey: HotkeyMonitor
    package let speechModels: TranscriptionModels
    package let intentModels: IntentModels
    package let openDebug: () -> Void
    package let permissions: SystemPermissions
    package let launchAtLogin: LaunchAtLoginModel
    package let openPage: (SettingsPage) -> Void
    @AppStorage(AppPreferences.dictationSystemAudioKey) private var dictationSystemAudio = false
    @AppStorage(AppPreferences.microphoneKey) private var microphoneUID = ""
    @AppStorage(AppPreferences.capsuleLiveTextKey) private var capsuleLiveText = false
    @AppStorage(AppPreferences.astraDictationReviewKey) private var proofreading: Bool?
    @AppStorage(AppPreferences.reviewOwnDraftKey) private var reviewOwnDraft: Bool?
    /// The chosen language; none follows the system, as before the person chooses (owner 2026-12-04).
    @AppStorage(AppPreferences.languageKey) private var chosenLanguage: String?

    private var captureBusy: Bool { model.capturing || model.core.capture != .off }

    /// The language in use: the chosen one, else the system's.
    private var language: AppLanguage {
        chosenLanguage.flatMap(AppLanguage.init(rawValue:)) ?? AppPreferences.systemLanguage()
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            SettingsSection(L10n.text("采集", "Capture")) {
                shortcut(.openHootInput)
                SettingsDivider()
                shortcut(.openHootTask)
                SettingsDivider()
                row(L10n.text("麦克风", "Microphone"), description: microphoneDescription) {
                    MainMenuPicker(
                        L10n.text("麦克风", "Microphone"), options: microphoneOptions,
                        selection: $microphoneUID
                    ).disabled(captureBusy)
                }
                SettingsDivider()
                let systemAudioTitle = L10n.text("语音输入时录制系统音频", "Include system audio in dictation")
                row(
                    systemAudioTitle,
                    description: L10n.text(
                        "系统音频转出文字时，麦克风标为 You，系统音频标为 Them。",
                        "When system speech is transcribed, label the microphone as You and system audio as Them.")
                ) {
                    Toggle(systemAudioTitle, isOn: $dictationSystemAudio)
                        .labelsHidden().toggleStyle(MainSwitchStyle()).disabled(captureBusy)
                }
                SettingsDivider()
                let liveTextTitle = L10n.text("显示实时文字", "Show live text")
                let liveTextDescription = L10n.text(
                    "即使光标在密码框中，胶囊也会显示实时文字。语音输入时如果录制系统音频，还可能显示其他应用中的语音。",
                    "Drafts appear on screen even when the cursor is in a password field. "
                        + "If you include system audio in dictation, drafts can also show speech from other apps.")
                row(liveTextTitle, description: liveTextDescription) {
                    Toggle(liveTextTitle, isOn: $capsuleLiveText)
                        .labelsHidden().toggleStyle(MainSwitchStyle())
                        .accessibilityHint(liveTextDescription)
                }
                SettingsDivider()
                ProofreadingSetting(
                    enabled: Binding(get: { proofreading == true }, set: { AppPreferences.setProofreading($0) }),
                    ownDraft: Binding(
                        get: { reviewOwnDraft == true }, set: { reviewOwnDraft = $0 ? true : nil }),
                    connected: model.codexConnected,
                    supported: speechModels.supportsAstraReview && !dictationSystemAudio,
                    captureBusy: captureBusy)
            }
            SettingsSection(L10n.text("AI 模型", "AI models")) {
                SettingsLinkRow(
                    SubscriptionSettingsView.title,
                    description: SubscriptionSettingsView.summary(
                        model.currentExecutors,
                        inUse: intentModels.agent ?? model.currentExecutors?.preferred)
                ) { openPage(.subscription) }
                SettingsDivider()
                SettingsLinkRow(TranscriptionModelSettings.title, description: speechModels.dictationSummary) {
                    openPage(.transcription)
                }
                SettingsDivider()
                SettingsLinkRow(L10n.text("意图识别", "Intent detection"), description: intentModels.summary) {
                    openPage(.intentDetection)
                }
                SettingsDivider()
                SettingsLinkRow(
                    L10n.text("任务执行", "Agent tasks"),
                    description: TaskModelSettingsView.summary(model.currentExecutors)
                ) {
                    openPage(.taskExecution)
                }
            }
            // The permission rows themselves, on the card they draw.
            VStack(alignment: .leading, spacing: 12) {
                EnvironmentHeading(title: L10n.text("权限", "Permissions"))
                PermissionsSection(permissions: permissions, surface: "settings")
            }
            SettingsSection(L10n.text("通用", "General")) {
                row(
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
                row(loginTitle, description: launchAtLogin.description) {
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
                DisclosureGroup {
                    buildInformation.padding(.top, 10)
                } label: {
                    Text(L10n.text("构建信息", "Build information"))
                        .font(.system(size: 14, weight: .semibold))
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
                // Only builds made on this Mac open the core's diagnostics page (owner 2026-12-04).
                if DesktopRuntime.localBuild {
                    SettingsDivider()
                    row(
                        L10n.text("调试页面", "Diagnostics page"),
                        description: L10n.text(
                            "在浏览器里打开本机 core 的调试页面，只在本地构建里显示",
                            "Opens the local core's diagnostics page in the browser; local builds only"
                        )
                    ) {
                        Button(
                            L10n.text("打开", "Open"), systemImage: "arrow.up.right.square",
                            action: openDebug
                        ).buttonStyle(MainButtonStyle())
                    }
                }
            }
        }
        .padding(.top, 2)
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
        return row(use.title, description: description.text, warning: description.warns) {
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
            }.font(.system(size: 12.5)).textSelection(.enabled).frame(
                maxWidth: .infinity, alignment: .leading)
        } else {
            Text(L10n.text("构建信息不可用", "Build information unavailable"))
                .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
        }
    }

    /// "Follow system", every connected input, and the chosen one while it is disconnected.
    private var microphoneOptions: [MainMenuPicker<String>.Option] {
        var options: [MainMenuPicker<String>.Option] = [
            .init("", L10n.text("跟随系统", "Follow system"))
        ]
        options += inputDevices.snapshot.devices.map { .init($0.uid, $0.name) }
        if !microphoneUID.isEmpty,
            !inputDevices.snapshot.devices.contains(where: { $0.uid == microphoneUID })
        {
            options.append(
                .init(
                    microphoneUID, L10n.text("所选设备未连接", "Selected device disconnected"),
                    enabled: false))
        }
        return options
    }

    private var microphoneDescription: String {
        if captureBusy { return L10n.text("停止采集后可切换麦克风", "Stop capture to change the microphone") }
        guard let device = try? inputDevices.snapshot.selectedDevice(uid: microphoneUID) else {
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
                .frame(width: 120, alignment: .leading)
            Text(value ?? L10n.text("不可用", "Unavailable"))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row<Control: View>(
        _ title: String, description: String? = nil, warning: Bool = false,
        @ViewBuilder control: () -> Control
    ) -> some View {
        SettingsControlRow(title, description: description, warning: warning, control: control)
    }
}

struct SettingsBreadcrumb: View {
    let title: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(SettingsPage.main.title, action: back).buttonStyle(.plain).foregroundStyle(MainTheme.muted)
            Image(systemName: "chevron.forward").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(MainTheme.muted).accessibilityHidden(true)
            Text(title)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.bottom, 8)
    }
}

struct ProofreadingSetting: View {
    @Binding var enabled: Bool
    @Binding var ownDraft: Bool
    let connected: Bool
    let supported: Bool
    let captureBusy: Bool
    @State private var confirmingScope = false

    private var hint: String {
        if !connected { return L10n.text("连接 ChatGPT（Codex）后可用。", "Connect ChatGPT (Codex) to use proofreading.") }
        if !supported {
            return L10n.text(
                "请使用麦克风和 GPU 加速。支持 Qwen3-ASR 1.7B 或 0.6B（中文、英文或自动）及 Parakeet Unified English 0.6B，均为 Q4_K_M。",
                "Use a microphone and GPU acceleration with Q4_K_M models. Choose Qwen3-ASR 1.7B or 0.6B (Chinese, English or Auto) or Parakeet Unified English 0.6B."
            )
        }
        if enabled && ownDraft {
            return L10n.text(
                "先写入文字，再将疑似有误的录音和转写发给您订阅的 AI。替换前会核对原文。",
                "OpenHoot inserts text first, sends flagged audio and transcripts to your subscribed AI, then checks the original before replacing it."
            )
        }
        return L10n.text(
            "发现疑似错误时，将录音和转写发给您订阅的 AI 校对。",
            "Send the recording and transcript to your subscribed AI service to check for likely errors.")
    }

    private var scope: some View {
        let title = L10n.text("校对范围", "Proofreading scope")
        let verified = L10n.text("仅可回读的输入框", "Only fields OpenHoot can read back")
        let extended = L10n.text("也校对无法回读的输入框", "Also proofread in fields OpenHoot can’t read back")
        return Menu(title) {
            Picker(
                title,
                selection: Binding(
                    get: { ownDraft },
                    set: { expand in
                        if expand { confirmingScope = true } else { ownDraft = false }
                    })
            ) {
                Text(verified).tag(false)
                Text(extended).tag(true).disabled(captureBusy || !supported)
            }
            .pickerStyle(.inline).labelsHidden()
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityIdentifier("dictation.proofreading.scope")
        .accessibilityValue(ownDraft ? extended : verified)
        .alert(
            L10n.text("允许在无法回读的输入框中校对？", "Allow proofreading without reading back the draft?"),
            isPresented: $confirmingScope
        ) {
            Button(L10n.text("取消", "Cancel"), role: .cancel) {}
            Button(L10n.text("允许", "Allow")) {
                guard enabled, connected, supported, !captureBusy else { return }
                ownDraft = true
            }
        } message: {
            Text(
                L10n.text(
                    "写入后如发现疑似错误，OpenHoot 会将本次录音和转写发给您订阅的 AI，不再逐次询问。只有需要替换时才会选中原文，核对一致后再替换。无法回读的输入框可能是密码框，请勿口述密码。",
                    "After insertion, OpenHoot sends flagged recordings and transcripts to your subscribed AI without asking each time. It selects text only when a correction is needed and replaces it only if the original matches. These fields may include password fields. Avoid dictating passwords."
                ))
        }
    }

    var body: some View {
        let title = L10n.text("开启校对", "Enable proofreading")
        SettingsControlRow(title, description: hint) {
            if connected && enabled { scope }
            Toggle(title, isOn: connected ? $enabled : .constant(false))
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .accessibilityHint(hint).accessibilityIdentifier("dictation.proofreading")
                .disabled(!connected || (!enabled && (captureBusy || !supported)))
        }
    }
}

/// One group of settings: its name, then its rows on one card. The heading lines up with the page
/// title and the card's edge, and the card fills the page's column (owner 2026-12-04).
package struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    package init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            EnvironmentHeading(title: title)
            VStack(spacing: 0) { content() }
                .mainCard().clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Between two rows of a card: it starts where their text starts.
package struct SettingsDivider: View {
    package init() {}
    package var body: some View { Divider().padding(.leading, 20) }
}

/// A row that opens its own page: the whole row is the button, marked by a chevron.
package struct SettingsLinkRow: View {
    let title: String
    let description: String
    let action: () -> Void
    @State private var hovering = false

    package init(_ title: String, description: String, action: @escaping () -> Void) {
        self.title = title
        self.description = description
        self.action = action
    }

    package var body: some View {
        Button(action: action) {
            SettingsControlRow(title, description: description) {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MainTheme.muted)
            }
            .background(hovering ? MainTheme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityHint(L10n.text("打开\(title)", "Opens \(title)"))
    }
}
