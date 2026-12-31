import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Practice is isolated from dictation and task execution while the recommended models install.
struct OnboardingView: View {
    @Environment(UsageSharing.self) private var usageSharing: UsageSharing?
    let flow: OnboardingFlow
    let model: ActivityOverlayModel
    let hotkey: HotkeyMonitor
    /// The microphone's level while practice listens; the sphere moves with it.
    let meter: LevelMeter
    let permissions: SystemPermissions
    let speechModels: TranscriptionModels
    /// Where Claude and ChatGPT were left on this Mac, for the subscription chosen first.
    let agents: InstalledAgents
    let send: (AppMessage) -> Void
    /// Select both task roles only after a successful connection.
    let choose: (ExecutorsSnapshot.ID) -> Void
    let finish: (_ subscriptionDeferred: Bool) -> Void
    @State private var showingSharingDetails = false
    @State private var languageSaveFailed = false
    /// Reopening the same agent during the dismissal animation starts a new attempt.
    private struct ConnectionAttempt: Equatable {
        let id = UUID()
        let agent: ExecutorsSnapshot.ID
    }
    @State private var connecting: ConnectionAttempt?
    /// Make even a quick tap visible on the keyboard.
    @State private var keyLit = false
    @State private var validating: Task<Void, Never>?
    private var steps: [String] {
        [
            L10n.text("听写语言", "Language"),
            ShortcutPurpose.openHootInput.title, ShortcutPurpose.openHootTask.title,
            L10n.text("AI 订阅", "AI subscription"),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            page
        }
        .background(MainTheme.panel)
        .disabled(connecting != nil)
        .accessibilityHidden(connecting != nil)
        .overlay {
            if let attempt = connecting {
                AgentConnectDialog(
                    id: attempt.agent, model: model, send: send,
                    close: {
                        guard connecting == attempt else { return }
                        cancelValidation()
                        connecting = nil
                    },
                    later: {
                        guard connecting == attempt else { return }
                        setUpLater()
                    },
                    connected: { ready in
                        guard connecting == attempt else { return }
                        complete(with: ready)
                    }
                )
                .id(attempt.id)
                .id(model.executorSessionID)
            }
        }
        .animation(.easeOut(duration: 0.2), value: connecting)
        .onDisappear {
            connecting = nil
            cancelValidation()
            flow.stopPractice()
            hotkey.cancelRecording()
        }
        .modifier(
            PermissionRefresh(
                permissions: permissions,
                kinds: flow.isLastStep ? PermissionsSection.all : flow.permissionRows.map(\.kind))
        )
        .onChange(of: grants, initial: true) { _, current in
            guard let current else { return }
            flow.reconcile(granted: current)
        }
        .onChange(of: flow.step) {
            cancelValidation()
            if !flow.isLastStep { connecting = nil }
            hotkey.cancelRecording()
            keyLit = false
        }
        .onChange(of: speechModels.onboardingLanguage) { languageSaveFailed = false }
        .onChange(of: subscriptionReady, initial: true) { _, ready in
            if ready { agents.refresh() }
        }
        .onChange(of: agentSessionToCheck, initial: true) { _, session in
            guard let session, session != flow.checkedAgentSessionID else { return }
            flow.checkedAgentSessionID = session
            send(.executorsCheck(nil))
        }
        .onExitCommand {
            if hotkey.recording { hotkey.cancelRecording() } else { flow.stopPractice() }
        }
        .task(id: flow.presses) { await lightKey() }
    }

    private func lightKey() async {
        guard flow.presses > 0 else { return }
        keyLit = true
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        keyLit = false
    }

    /// The window controls occupy the leading 84 points of the title bar.
    private var header: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                HStack(spacing: MainTheme.controlGap) {
                    if flow.step > 1 {
                        Button {
                            flow.back()
                        } label: {
                            Label(L10n.text("返回", "Back"), systemImage: "arrow.left")
                                .foregroundStyle(MainTheme.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("onboarding.back")
                    }
                    Spacer(minLength: 0)
                    OnboardingModelProgress(status: speechModels.badgeStatus)
                    LanguageMenu()
                }
                .padding(.leading, 96).padding(.trailing, 24)
                .frame(height: proxy.size.height)
                .overlay {
                    stepBar(compact: proxy.size.width < 1050)
                }
            }
            .frame(height: 56)
            GeometryReader { proxy in
                MainTheme.line.overlay(alignment: .leading) {
                    MainTheme.text.frame(width: proxy.size.width * CGFloat(flow.step) / CGFloat(steps.count))
                }
            }
            .frame(height: 3).accessibilityHidden(true)
        }
    }

    private func stepBar(compact: Bool) -> some View {
        HStack(spacing: MainTheme.controlGap) {
            if compact {
                Text("\(flow.step) / \(steps.count)").monospacedDigit()
            } else {
                ForEach(steps.indices, id: \.self) { index in
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                            .foregroundStyle(MainTheme.muted.opacity(0.65))
                    }
                    Text(steps[index]).fontWeight(index + 1 == flow.step ? .semibold : .regular)
                        .foregroundStyle(index + 1 == flow.step ? MainTheme.text : MainTheme.muted)
                }
            }
        }
        .font(.system(size: 13))
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(
            L10n.text(
                "第 \(flow.step) 步，共 \(OnboardingFlow.stepCount) 步：\(steps[flow.step - 1])",
                "Step \(flow.step) of \(OnboardingFlow.stepCount): \(steps[flow.step - 1])"))
    }

    /// Both panes extend to the edges. Keep the keyboard and action visible at 800 × 560.
    private var page: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let left = (size.width * 0.53).rounded()
            let margin: CGFloat = size.width < 1000 ? 32 : MainTheme.pageInset
            let demoInset: CGFloat = size.width < 1000 ? 16 : 32
            // Leave room for the two-line subscription title at the minimum window height.
            let extraTop = min(72, max(0, (size.height - 500) / 2))
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0).frame(maxHeight: extraTop)
                    if flow.isLanguageStep {
                        OnboardingLanguagePicker(models: speechModels)
                    } else if flow.practice != nil {
                        practiceWords
                    } else {
                        subscriptionWords
                    }
                    Spacer(minLength: MainTheme.sectionGap)
                    if flow.isLanguageStep, languageSaveFailed {
                        Text(L10n.text("无法保存听写语言，请重试。", "Couldn’t save your dictation language. Try again."))
                            .font(.system(size: 13)).foregroundStyle(MainTheme.danger)
                            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
                    }
                    if permissions.known, !flow.permissionRows.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            PracticePermissionList(flow: flow, permissions: permissions)
                            if flow.practice == .openHootTask, permissions.reopenFailed,
                                permissions.awaitingReopen.contains(.screenRecording)
                            {
                                Text(
                                    L10n.text(
                                        "未能自动重新打开。请退出并重新打开 OpenHoot。",
                                        "OpenHoot couldn’t restart. Quit and reopen it manually.")
                                )
                                .font(.system(size: 13)).foregroundStyle(MainTheme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(.bottom, MainTheme.sectionGap)
                    }
                    sharingChoice
                    primaryButton
                    // Reserve the final step’s secondary action so the primary button stays put.
                    VStack(spacing: 0) { laterButton }
                        .frame(height: 24).padding(.top, MainTheme.controlGap)
                }
                .frame(maxWidth: 480, maxHeight: 740, alignment: .leading)
                .padding(.horizontal, margin)
                .padding(.top, MainTheme.sectionGap).padding(.bottom, 16)
                .frame(width: left, height: size.height)
                let right = CGSize(width: size.width - left, height: size.height)
                Group {
                    if flow.isLanguageStep {
                        OnboardingLanguageSample(
                            language: speechModels.onboardingLanguage ?? speechModels.dictation.language
                        )
                        .padding(.horizontal, 32)
                    } else if let practice = flow.practice {
                        illustration(practice, in: right, inset: demoInset)
                    } else {
                        subscriptionList.frame(maxWidth: 544).padding(.horizontal, demoInset)
                    }
                }
                .frame(width: right.width, height: right.height)
                .background(OnboardingBackdrop())
                .clipped()
                .overlay(alignment: .leading) { MainTheme.line.frame(width: 1) }
            }
        }
    }

    /// A switch that requires a restart does not grant access to this process.
    private var grants: Set<PracticeAsk>? {
        permissions.known ? PracticePermissions.granted(permissions) : nil
    }

    private var subscriptionReady: Bool {
        flow.isLastStep && flow.isSetUp(granted: grants ?? [])
    }

    private var canConnect: Bool {
        subscriptionReady && chosen != nil && model.currentExecutors != nil && validating == nil
    }

    /// Each practice offers just the next action. Continue never doubles as a permission request.
    @ViewBuilder private var primaryButton: some View {
        if flow.isLanguageStep {
            action(L10n.text("下一步", "Next"), id: "onboarding.next") {
                guard flow.isLanguageStep else { return }
                languageSaveFailed = !speechModels.confirmOnboardingLanguage()
                if !languageSaveFailed { flow.next(granted: []) }
            }
        } else if grants == nil || permissions.statuses.values.contains(.asking) {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).frame(height: 44)
                .accessibilityLabel(L10n.text("正在等待授权", "Waiting for permission"))
        } else if let grants, let missing = flow.nextAsk(granted: grants) {
            if permissions.awaitingReopen.contains(missing.kind) {
                action(L10n.text("重新打开以生效", "Reopen to apply"), id: "onboarding.reopen") {
                    permissions.reopen()
                }
            } else {
                let authorize = action(permissionTitle(missing), id: "onboarding.authorize") {
                    PracticePermissions.allow(missing, flow, permissions)
                }
                if missing == .screenRecording, permissions.status(.screenRecording) == .waiting {
                    if let failure = permissions.screenRecordingRepairFailure {
                        Text(PermissionsSection.screenRecordingHelp(for: failure))
                            .font(.system(size: 13)).foregroundStyle(MainTheme.danger)
                            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                    }
                    ScreenRecordingRepairPrompt(permissions: permissions) { title, confirm in
                        authorize
                            .contextMenu { Button(title, action: confirm) }
                            .accessibilityAction(named: Text(title), confirm)
                            .help(
                                L10n.text(
                                    "已开启但仍无法录屏？右键点按以重新申请。",
                                    "Already on but still blocked? Control-click to request access again."))
                    }
                } else {
                    authorize
                }
            }
        } else if let grants, flow.isSetUp(granted: grants) {
            if flow.isLastStep {
                action(L10n.text("开始使用", "Get started"), id: "onboarding.next", perform: connectChosen)
                    .disabled(!canConnect)
            } else {
                action(L10n.text("继续", "Continue"), id: "onboarding.next") {
                    withCurrentPermissions { flow.next(granted: $0) }
                }
            }
        }
    }

    private func action(_ title: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(OnboardingButtonStyle())
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier(id)
    }

    private func permissionTitle(_ permission: PracticeAsk) -> String {
        switch permission {
        case .microphone:
            permissions.status(.microphone) == .notAsked
                ? L10n.text("允许使用麦克风", "Allow microphone")
                : L10n.text("打开麦克风设置", "Open microphone settings")
        case .accessibility: L10n.text("打开辅助功能设置", "Open Accessibility settings")
        case .screenRecording: L10n.text("打开录屏设置", "Open screen recording settings")
        }
    }

    /// 「稍后设置」 opens Home, which carries on with 「完成设置」.
    @ViewBuilder private var laterButton: some View {
        if subscriptionReady {
            Button(L10n.text("稍后设置", "Set up later"), action: setUpLater)
                .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                .frame(maxWidth: .infinity).frame(height: 24).contentShape(Rectangle())
                .accessibilityIdentifier("onboarding.later")
        }
    }

    @ViewBuilder private func illustration(_ practice: OnboardingFlow.Practice, in size: CGSize, inset: CGFloat)
        -> some View
    {
        if practice == .openHootInput {
            ShortcutKeyboard(binding: binding, pressed: keyHighlighted)
        } else if flow.listening {
            let side = min(360, size.width - 32)
            Color.clear.frame(width: side, height: side)
                .particleEcho().particleBackdrop(listening: true, meter: meter)
                .mask(
                    Circle().fill(
                        RadialGradient(
                            colors: [.black, .black, .clear], center: .center, startRadius: 0, endRadius: side / 2))
                )
                .accessibilityHidden(true)
        } else {
            let width = min(size.width - 2 * inset, 544)
            let height = OnboardingDemo.height(.openHootTask, in: CGSize(width: width, height: size.height - 56))
            OnboardingDemo(
                kind: .openHootTask, key: demoKey, doubleTap: binding.isDoubleTap,
                confirmationDelay: hotkey.shortcuts.trigger(for: binding.physical) == .sharedTaskSingle
                    ? ShortcutTiming.doubleTap : 0
            )
            .frame(width: width, height: height)
        }
    }

    private var keyHighlighted: Bool { !hotkey.recording && (flow.shortcutDown || keyLit) }

    /// The shortcut in the demo: the side and the symbol, without the key's
    /// name (「右 ⌥」).
    private var demoKey: String {
        shortcut.replacingOccurrences(
            of: #" (Option|Command|Control|Shift|fn|Fn)$"#, with: "", options: .regularExpression)
    }

    private var purpose: ShortcutPurpose { flow.practice == .openHootTask ? .openHootTask : .openHootInput }
    private var binding: CaptureShortcut { hotkey.shortcuts[purpose] }

    private var practiceWords: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(practiceTitle)
                .font(.system(size: 32, weight: .bold)).foregroundStyle(MainTheme.text)
                .lineLimit(1).minimumScaleFactor(0.8)
            practiceKey.padding(.top, 16)
            if let hint {
                Text(hint)
                    .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .accessibilityIdentifier("onboarding.practiceHint")
            }
            HStack(spacing: 16) {
                Button(hotkey.recording ? L10n.text("取消", "Cancel") : L10n.text("更改快捷键", "Change shortcut")) {
                    flow.stopPractice()
                    hotkey.recording ? hotkey.cancelRecording() : hotkey.beginRecording(for: purpose)
                }
                .accessibilityLabel(
                    hotkey.recording ? L10n.text("取消", "Cancel") : L10n.text("更改快捷键", "Change shortcut"))
                if !hotkey.recording,
                    binding != CaptureShortcuts.standard[purpose] || hotkey.problem(for: purpose) != nil
                {
                    Button(L10n.text("恢复默认", "Reset")) {
                        flow.stopPractice()
                        hotkey.restoreStandard(for: purpose)
                    }
                }
            }
            .buttonStyle(.plain).font(.system(size: 14))
            .foregroundStyle(MainTheme.brandBright).padding(.top, 16)
            if CaptureShortcutText.warns(hotkey, for: purpose) {
                Text(CaptureShortcutText.description(hotkey, for: purpose)).font(
                    .system(size: 12.5)
                )
                .foregroundStyle(MainTheme.danger)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
        }
    }

    /// The inline key is a stable part of the sentence. Only the keyboard illustration reacts.
    @ViewBuilder private var practiceKey: some View {
        if hotkey.recording {
            Text(L10n.text("请按新的快捷键…", "Press your new shortcut…"))
                .font(.system(size: 17, weight: .medium)).frame(height: 30)
        } else {
            let tap = binding.isDoubleTap ? L10n.text("双击", "Double-tap") : L10n.text("按一下", "Tap")
            HStack(spacing: 6) {
                Text(flow.listening ? L10n.text("再按一下", "Tap") : tap)
                Text(shortcut)
                    .fontWeight(.semibold)
                    .foregroundStyle(MainTheme.text)
                    .padding(.horizontal, 6).frame(minWidth: 30, minHeight: 30)
                    .background(MainTheme.accentSoft, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(MainTheme.text, lineWidth: 1))
                if flow.listening {
                    Text(L10n.text("结束。", "again to stop."))
                } else if purpose == .openHootInput {
                    Text(L10n.text("开始说话，再按一下结束。", "to speak. Tap to stop."))
                } else {
                    Text(L10n.text("说出任务，再按一下结束。", "to ask. Tap to stop."))
                }
            }
            .foregroundStyle(MainTheme.muted)
            .font(.system(size: 16)).lineLimit(1).minimumScaleFactor(0.80)
            .accessibilityElement(children: .combine)
        }
    }

    private var shortcut: String { hotkey.title(for: purpose).text }
    private var practiceTitle: String {
        if flow.listening { return L10n.text("正在听", "Listening") }
        return purpose == .openHootInput ? L10n.text("试试语音输入", "Try Dictation") : purpose.title
    }

    /// Permission status and the next action belong to the rows below the shortcut.
    private var hint: String? {
        if hotkey.recording {
            return CaptureShortcutText.description(hotkey, for: purpose)
        }
        guard flow.listening else { return nil }
        switch flow.microphone {
        case .denied: return L10n.text("麦克风未授权。", "Microphone access denied.")
        case .failed(let problem): return problem.text
        case .off, .open: return nil
        }
    }

    /// A ready agent can connect without another dialog. Show its capabilities before the choice.
    private var subscriptionWords: some View {
        let offline = L10n.text("语音输入在你的 Mac 上离线完成，无需订阅。", "Dictation runs offline without a subscription.")
        return VStack(alignment: .leading, spacing: 0) {
            Text(L10n.text("连接你的 AI 订阅", "Connect your AI subscription"))
                .font(.system(size: 32, weight: .bold)).foregroundStyle(MainTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(offline + "\n" + OnboardingText.subscriptionNote)
                .font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 16)
                .accessibilityIdentifier("onboarding.subscriptionNote")
        }
    }

    /// Display and commit the same choice, even when the checkbox was never touched.
    private func shareUsage(_ sharing: UsageSharing) -> Bool {
        flow.sharingChoice ?? sharing.onboardingDefault
    }

    @ViewBuilder private var sharingChoice: some View {
        if subscriptionReady, let usageSharing, usageSharing.available {
            HStack(spacing: 8) {
                Toggle(
                    L10n.text("共享使用情况，帮助改进 OpenHoot", "Share usage to help improve OpenHoot"),
                    isOn: Binding(
                        get: { shareUsage(usageSharing) },
                        set: {
                            flow.sharingChoice = $0
                            usageSharing.rememberOnboardingChoice($0)
                        }
                    )
                )
                .toggleStyle(.checkbox).font(.system(size: 12))
                .accessibilityIdentifier("usage.sharing")
                .accessibilityHint(UsageSharingRow.explanation)
                Button {
                    showingSharingDetails.toggle()
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("共享哪些数据", "What gets shared"))
                .popover(isPresented: $showingSharingDetails) {
                    VStack(alignment: .leading, spacing: MainTheme.controlGap) {
                        Text(UsageSharingRow.explanation).fixedSize(horizontal: false, vertical: true)
                        UsageSharingRow.privacyLink
                    }
                    .frame(width: 292).padding(16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 16)
        }
    }

    private var subscriptionList: some View {
        VStack(alignment: .leading, spacing: 12) {
            EnvironmentHeading(title: L10n.text("AI 订阅", "AI subscription"))
            SubscriptionList(rows: rows, selected: chosen, pick: { flow.picked = $0 })
        }
    }

    private var rows: [AgentSubscription] {
        AgentSubscription.all(model.currentExecutors, traces: agents.found)
    }

    /// The row picked here, else the one found furthest along on this Mac.
    private var chosen: ExecutorsSnapshot.ID? { flow.picked ?? AgentSubscription.preselected(rows) }

    /// Check once per connection, after its first snapshot. Rechecking would cancel a sign-in.
    private var agentSessionToCheck: UUID? {
        guard subscriptionReady, connecting == nil, validating == nil, AgentSetup.needsCheck(model.currentExecutors)
        else { return nil }
        return model.executorSessionID
    }

    /// Use the installed tool's own sign-in flow. Never install or switch an agent on cancellation.
    private func connectChosen() {
        guard canConnect, let id = chosen else { return }
        if let ready = model.readySubscription(id) {
            complete(with: ready)
        } else {
            connecting = ConnectionAttempt(agent: id)
        }
    }

    /// macOS may still be refreshing a revoked grant when the user returns and presses Return.
    private func withCurrentPermissions(_ proceed: @escaping (Set<PracticeAsk>) -> Void) {
        guard validating == nil else { return }
        let step = flow.step
        validating = Task {
            defer { if !Task.isCancelled { validating = nil } }
            guard !Task.isCancelled, flow.step == step else { return }
            let refreshed = await permissions.refreshForValidation()
            guard !Task.isCancelled, flow.step == step else { return }
            guard refreshed, let grants else {
                connecting = nil
                return
            }
            guard flow.isSetUp(granted: grants) else {
                flow.reconcile(granted: grants)
                return
            }
            proceed(grants)
        }
    }

    private func cancelValidation() {
        validating?.cancel()
        validating = nil
    }

    private func setUpLater() {
        // Retire the dialog before waiting for permissions. A late sign-in must not take over.
        connecting = nil
        complete(with: nil)
    }

    private func complete(with ready: ReadySubscription?) {
        guard subscriptionReady else { return }
        let attempt = connecting
        cancelValidation()
        withCurrentPermissions { _ in
            guard connecting == attempt else { return }
            if let ready {
                guard (attempt?.agent ?? chosen) == ready.agent,
                    model.readySubscription(ready.agent) == ready
                else { return }
                choose(ready.agent)
            }
            connecting = nil
            if let usageSharing, usageSharing.available { usageSharing.setEnabled(shareUsage(usageSharing)) }
            finish(ready == nil)
        }
    }
}

/// The primary action stays in the same place as each permission becomes available.
private struct OnboardingButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return configuration.label.font(.system(size: 14, weight: .semibold))
            .frame(height: 44)
            .foregroundStyle(enabled ? Color.white : MainTheme.muted)
            .background(enabled ? MainTheme.primaryButton : MainTheme.active, in: shape)
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A quiet, cool backdrop shared by the setup illustrations.
private struct OnboardingBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.89, green: 0.91, blue: 0.94), Color(red: 0.965, green: 0.97, blue: 0.98),
                    Color(red: 0.9, green: 0.92, blue: 0.95),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            EllipticalGradient(colors: [Color.white, .clear], center: .topTrailing, endRadiusFraction: 0.68)
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                Path { path in
                    path.move(to: CGPoint(x: -0.1 * w, y: 0.68 * h))
                    path.addCurve(
                        to: CGPoint(x: 1.1 * w, y: 0.23 * h),
                        control1: CGPoint(x: 0.44 * w, y: 0.56 * h), control2: CGPoint(x: 0.61 * w, y: 0.66 * h))
                    path.addLine(to: CGPoint(x: 1.1 * w, y: 1.1 * h))
                    path.addLine(to: CGPoint(x: -0.1 * w, y: 1.1 * h))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.76, green: 0.81, blue: 0.89), Color.white.opacity(0.78),
                            Color.white.opacity(0.1),
                        ],
                        startPoint: .leading, endPoint: .bottomTrailing)
                )
                .blur(radius: 24)
            }
        }
        .accessibilityHidden(true)
    }
}
