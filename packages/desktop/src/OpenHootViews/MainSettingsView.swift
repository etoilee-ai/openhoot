import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

enum SettingsLayout {
    static let modelMenuWidth: CGFloat = 272
}

struct MainSettingsView<Details: View>: View {
    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @Environment(UsageSharing.self) private var usageSharing: UsageSharing?
    let model: ActivityOverlayModel
    let captureBusy: Bool
    let inputDevices: AudioInputDevices
    let hotkey: HotkeyMonitor
    let speechModels: TranscriptionModels
    let intentModels: IntentModels
    let openDebug: () -> Void
    let permissions: SystemPermissions
    let launchAtLogin: LaunchAtLoginModel
    let recordActions: RecordActions
    @Binding var open: Set<SettingsPage>
    @State private var showBuildInformation = false
    /// What an AI models row unfolds.
    @ViewBuilder let details: (SettingsPage) -> Details
    @AppStorage(AppPreferences.dictationSystemAudioKey) private var dictationSystemAudio = false
    @AppStorage(AppPreferences.recordingRetentionKey) private var retention = RecordingRetention.week
    @AppStorage(AppPreferences.microphoneKey) private var microphoneUID = ""
    @AppStorage(AppPreferences.capsuleLiveTextKey) private var capsuleLiveText = false
    @AppStorage(AppPreferences.astraDictationReviewKey) private var proofreading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                    enabled: Binding(get: { proofreading }, set: { AppPreferences.setProofreading($0) }),
                    connected: model.codexConnected,
                    supported: speechModels.supportsAstraReview && !dictationSystemAudio,
                    captureBusy: captureBusy)
                SettingsDivider()
                MeetingDetectionSetting().id(SettingsPage.meetingReminders)
            }
            .id(SettingsPage.main)
            SettingsSection(L10n.text("AI 模型", "AI models")) {
                unfolding(
                    .subscription, SubscriptionSettingsView.title,
                    description: SubscriptionSettingsView.summary(
                        model.currentExecutors,
                        inUse: intentModels.agent ?? model.currentExecutors?.preferred))
                SettingsDivider()
                unfolding(
                    .transcription, TranscriptionModelSettings.title, description: speechModels.dictationSummary)
                SettingsDivider()
                unfolding(.intentDetection, IntentModelSettingsView.title, description: intentModels.summary)
                SettingsDivider()
                unfolding(
                    .taskExecution, TaskModelSettingsView.title,
                    description: TaskModelSettingsView.summary(model.currentExecutors))
            }
            SettingsSection(L10n.text("语音记录", "History")) {
                let title = L10n.text("录音保留时长", "Keep recordings")
                let description =
                    retention == .week
                    ? L10n.text("录音 7 天后自动删除，文字保留 30 天。", "Recordings are deleted after 7 days, text after 30.")
                    : L10n.text(
                        "录音和文字一直留在这台 Mac，直到你删除。每小时录音约 15 MB。",
                        "Recordings and text stay on this Mac until you delete them. An hour of audio takes about 15 MB."
                    )
                row(title, description: description) {
                    MainSegmentedControl(
                        options: [
                            (.week, L10n.text("7 天", "7 days")), (.forever, L10n.text("一直保留", "Forever")),
                        ], selection: retention
                    ) { recordActions.chooseRetention?($0) }
                    .accessibilityElement(children: .contain).accessibilityLabel(title)
                }
            }
            SettingsSection(L10n.text("权限", "Permissions")) {
                PermissionsSection(permissions: permissions, surface: "settings")
            }
            AppIconSettings()
            SettingsSection(L10n.text("通用", "General")) {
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
                    AppUpdateRow(updates: updates).id(SettingsPage.updates)
                    SettingsDivider()
                }
                SettingsDisclosureRow(L10n.text("构建信息", "Build information"), open: $showBuildInformation) {
                    buildInformation
                }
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
        // macOS keeps the login item: it may have changed in System Settings.
        .onAppear(perform: launchAtLogin.refresh)
        // Inline model controls share the window with the shortcut recorder.
        .onChange(of: open) {
            if hotkey.recording { hotkey.cancelRecording() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    private func unfolding(_ page: SettingsPage, _ title: String, description: String) -> some View {
        SettingsDisclosureRow(
            title, description: description,
            open: Binding(
                get: { open.contains(page) },
                set: { if $0 { open.insert(page) } else { open.remove(page) } })
        ) {
            details(page).simultaneousGesture(
                TapGesture().onEnded {
                    if hotkey.recording { hotkey.cancelRecording() }
                })
        }
        .id(page)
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
        HStack(alignment: .firstTextBaseline, spacing: MainTheme.controlGap) {
            Text(L10n.text(chinese, english)).foregroundStyle(MainTheme.muted)
                .frame(width: 152, alignment: .leading)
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

struct MeetingDetectionSetting: View {
    @AppStorage(AppPreferences.detectCallsKey) private var enabled = true

    var body: some View {
        let title = L10n.text("自动检测通话", "Automatically detect any call")
        let hint = L10n.text(
            "会议应用或浏览器使用麦克风时提醒我。只有选择“开始会议”才会录音。",
            "Show a reminder when a calling app or browser uses the microphone. Choose Start Meeting to record.")
        SettingsControlRow(title, description: hint) {
            Toggle(title, isOn: $enabled)
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .accessibilityHint(hint).accessibilityIdentifier("meeting-detection")
        }
    }
}

struct ProofreadingSetting: View {
    @Binding var enabled: Bool
    let connected: Bool
    let supported: Bool
    let captureBusy: Bool

    private var accessibilityHint: String {
        if !connected { return L10n.text("连接 AI 订阅后生效", "Available after connecting a subscription") }
        if !supported { return L10n.text("当前输入方式不支持校对", "Proofreading is unavailable for this input") }
        return ""
    }

    var body: some View {
        let title = L10n.text("开启校对", "Enable proofreading")
        let description = L10n.text(
            "帮你纠正人名、产品名等专有名词，可能消耗 AI 订阅额度。",
            "Corrects names of people, products and other proper nouns. May use your AI subscription quota.")
        SettingsControlRow(title, description: description) {
            Toggle(title, isOn: $enabled)
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .accessibilityHint(accessibilityHint).accessibilityIdentifier("dictation.proofreading")
                .disabled(!enabled && captureBusy)
        }
    }
}

/// One group of settings under a black line: its name on the left, its rows on the right with only a
/// line between them.
package struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var titleWidth: CGFloat = 208

    package init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    package var body: some View {
        VStack(spacing: 0) {
            MainPageRule()
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(title).font(.system(size: 22, weight: .semibold)).tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
                    .frame(width: titleWidth, alignment: .leading)
                // No line under the last row: the next section starts with its own.
                VStack(spacing: 0) { content() }
                    .environment(\.settingsPlain, true)
            }
            // The same room above the first row and below the last keeps the group centered between the lines.
            .padding(.vertical, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            min(224, max(168, (proxy.size.width * 0.22).rounded()))
        } action: {
            titleWidth = $0
        }
    }
}

/// Between two rows: it starts where their text starts.
package struct SettingsDivider: View {
    @Environment(\.settingsPlain) private var plain
    package init() {}
    package var body: some View {
        Rectangle().fill(MainTheme.line).frame(height: 1).padding(.horizontal, plain ? 0 : MainTheme.cardInset)
            .accessibilityHidden(true)
    }
}

/// A row that unfolds its settings under it: the whole row is the button, and its chevron turns down.
struct SettingsDisclosureRow<Content: View>: View {
    let title: String
    let description: String?
    @Binding var open: Bool
    @ViewBuilder let content: () -> Content
    @State private var hovering = false
    @ReduceMotion private var reduceMotion

    init(
        _ title: String, description: String? = nil, open: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.description = description
        _open = open
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { open.toggle() }
            } label: {
                SettingsControlRow(title, description: description) {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12, height: 12)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityValue(open ? L10n.text("已展开", "Expanded") : L10n.text("已收起", "Collapsed"))
            if open {
                // Its cards keep their own margins and bordered menus.
                content().environment(\.settingsPlain, false)
                    .padding(.bottom, MainTheme.cardInset)
                    .transition(.opacity)
            }
        }
        .clipped()
    }
}
