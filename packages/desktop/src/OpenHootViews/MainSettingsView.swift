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
    @AppStorage(AppPreferences.reviewDictationKey) private var reviewDictation = false
    @AppStorage(AppPreferences.astraDictationReviewKey) private var astraReview = false
    @AppStorage(AppPreferences.autoReplaceAstraKey) private var autoReplaceAstra = true
    @State private var confirmingAstra = false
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
                reviewControls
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

    @ViewBuilder private var reviewControls: some View {
        let astraTitle = L10n.text("使用 Astra 云端纠错", "Review with Astra in the cloud")
        let disclosure = L10n.text(
            "录音时通过本机 Codex 预先连接，不传内容。若整段出错风险较高，或中英混说时英文词识别不稳，写入并核对原文后会将整段录音和原始转写发送给 OpenAI，可能消耗订阅额度。",
            "Codex prepares an empty session while you speak. For high error risk or an uncertain English term in mixed Chinese and English, OpenHoot verifies the inserted draft before sending the full recording and raw transcript to OpenAI. This can use subscription credits."
        )
        let capable = speechModels.supportsAstraReview && !dictationSystemAudio
        let active = capable && astraReview
        let last =
            model.lastDictationReview.map {
                "\n" + L10n.text("上次校对 · ", "Last review · ") + $0.description.text
            } ?? ""
        let limit = AstraDictationReview.maximumSeconds
        let requirement = L10n.text(
            "仅限 \(limit) 秒内的麦克风录音。需开启 GPU 加速，并使用 Qwen3-ASR 0.6B 的中文或自动语言模式。",
            "Microphone only, up to \(limit) seconds. Requires GPU acceleration and Qwen3-ASR 0.6B with Chinese or automatic language detection."
        )
        let automaticTitle = L10n.text("自动替换", "Apply Astra corrections automatically")
        let automaticHint = L10n.text(
            "先框出原词，稍停后自动替换，5 秒内可撤销。继续输入会取消待替换的修改。关闭后逐次确认。",
            "Preview words briefly, then replace them with five seconds to undo. Typing cancels a pending change. Turn off to review each batch."
        )
        let details = disclosure + "\n" + requirement
        row(astraTitle, description: details) {
            Toggle(
                astraTitle,
                isOn: Binding(
                    get: { astraReview },
                    set: { enabled in
                        if enabled { confirmingAstra = true } else { astraReview = false }
                    })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle())
            .accessibilityHint(details).accessibilityIdentifier("dictation.astraReview")
            .disabled(!astraReview && (captureBusy || !capable))
            .alert(
                L10n.text("允许发送录音给 OpenAI？", "Allow recordings to be sent to OpenAI?"),
                isPresented: $confirmingAstra
            ) {
                Button(L10n.text("取消", "Cancel"), role: .cancel) {}
                Button(L10n.text("允许并开启", "Allow and turn on")) {
                    guard !captureBusy, capable else { return }
                    astraReview = true
                }
            } message: {
                Text(disclosure + "\n\n" + requirement + (autoReplaceAstra ? "\n\n" + automaticHint : ""))
            }
        }
        if astraReview {
            SettingsDivider()
            row(automaticTitle, description: automaticHint) {
                Toggle(automaticTitle, isOn: $autoReplaceAstra)
                    .labelsHidden().toggleStyle(MainSwitchStyle())
                    .accessibilityHint(automaticHint).accessibilityIdentifier("dictation.autoReplaceAstra")
            }
        }
        if let latest = model.astraDiagnostics.first {
            AstraReviewHistory(model: model, latest: latest)
        }
        SettingsDivider()
        let title = L10n.text("确认用词修改", "Review word changes")
        let polishOff = speechModels.dictation.polish == .off
        let hint: String = {
            if active {
                return L10n.text("Astra 已接管校对，本地润色暂停。", "Astra handles review while local polish is paused.")
            }
            if polishOff {
                return L10n.text(
                    "请先在「语音输入」设置中启用本地润色模型。", "Choose a local polish model in Dictation settings first.")
            }
            return L10n.text(
                "先写入原文，本地润色模型有合适的换词建议时再确认。",
                "Insert first, then review eligible word changes from the local polish model.")
        }()
        let localDetails = hint + (reviewDictation && !active && !polishOff ? last : "")
        row(title, description: localDetails) {
            Toggle(title, isOn: $reviewDictation)
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .accessibilityHint(localDetails).accessibilityIdentifier("dictation.reviewWords")
                .disabled(captureBusy || active || (polishOff && !reviewDictation))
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

/// Only the newest result is visible until the user asks for more detail.
struct AstraReviewHistory: View {
    let model: ActivityOverlayModel
    let latest: DictationReviewDiagnostic
    @State var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    let threshold = DictationRisk.reviewThreshold.formatted(.number.precision(.fractionLength(4)))
                    Text(
                        L10n.text(
                            "整段风险阈值约为 \(threshold)，低于阈值时仍可能补查英文词。仅保留本次运行的最近 20 条，不含原文和录音。",
                            "Clip threshold ≈ \(threshold). Uncertain English terms can trigger a check below it. Last 20 this session. No text or audio."
                        )
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L10n.text("清空", "Clear")) { model.clearDiagnostics() }
                        .buttonStyle(.link)
                }
                ForEach(model.astraDiagnostics.dropFirst()) { entry in
                    Divider()
                    summary(entry)
                }
            }
            .foregroundStyle(MainTheme.muted)
            .padding(.top, 8)
        } label: {
            summary(latest, latest: true)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 20).padding(.bottom, 14)
        .accessibilityIdentifier("dictation.astraDiagnostics")
    }

    private func summary(_ entry: DictationReviewDiagnostic, latest: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if latest { Text(L10n.text("最近校对", "Last review")).fontWeight(.medium) }
                Text(entry.date, format: .dateTime.hour().minute().second()).foregroundStyle(MainTheme.muted)
                Text(entry.status.description.text)
            }
            Text(Self.details(entry)).foregroundStyle(MainTheme.muted)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    static func details(_ entry: DictationReviewDiagnostic) -> String {
        var fields = [String]()
        if let score = entry.score {
            let value = score.formatted(.number.precision(.fractionLength(4)))
            fields.append(L10n.text("整段风险 \(value)", "Clip risk \(value)"))
            if entry.englishTerm {
                fields.append(L10n.text("英文词补查", "English term check"))
            } else if score >= DictationRisk.reviewThreshold {
                fields.append(L10n.text("达到阈值", "Threshold met"))
            }
        }
        if entry.submitted {
            fields.append(L10n.text("已提交给 Codex", "Submitted to Codex"))
        } else if entry.status != .checking {
            fields.append(L10n.text("未提交", "Not submitted"))
        }
        if let count = entry.returned {
            fields.append(L10n.text("返回 \(count) 条", "\(count) returned"))
            fields.append(L10n.text("展示 \(entry.shown) 条", "\(entry.shown) shown"))
        }
        if let count = entry.highlighted {
            fields.append(
                count == 0
                    ? L10n.text("仅在替换条标记", "Marked in strip only")
                    : L10n.text("原文高亮 \(count) 处", "\(count) highlighted in editor"))
        }
        if entry.applied > 0 {
            fields.append(L10n.text("已替换 \(entry.applied) 处", "\(entry.applied) applied"))
        }
        return fields.joined(separator: " · ")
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
