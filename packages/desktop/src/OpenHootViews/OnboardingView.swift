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
    let finish: () -> Void
    @State private var showingSharingDetails = false
    /// The connect dialog is open for this agent.
    @State private var connecting: ExecutorsSnapshot.ID?
    /// The key on screen lights up with each press of the shortcut; the dots count a double tap.
    @State private var keyLit = false
    @State private var taps = 0
    /// Keep the practice demos and the final action stable as the selected subscription changes.
    private static let contentHeight: CGFloat = 490
    /// The top of the 22-point step badges, and the inset of everything pinned to an edge.
    static let stepRowTop: CGFloat = 42
    static let edge: CGFloat = 24

    private var steps: [String] {
        [
            ShortcutPurpose.openHootInput.title, ShortcutPurpose.openHootTask.title,
            L10n.text("连接你的 AI 订阅", "Connect your AI subscription"),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            // One row, one centre line: back at the leading edge once there is somewhere to go
            // back to, the steps in the middle, the download and the language at the trailing edge.
            stepBar.frame(maxWidth: .infinity).frame(height: LanguageMenu.height)
                .overlay(alignment: .leading) {
                    if flow.step > 1 { backButton.padding(.leading, Self.edge) }
                }
                .overlay(alignment: .trailing) {
                    HStack(spacing: 10) {
                        OnboardingModelBadge(models: speechModels)
                        LanguageMenu()
                    }
                    .padding(.trailing, Self.edge)
                }
                .padding(.top, Self.stepRowTop - 4).padding(.bottom, 4)
            page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // The whole page is the echo's; it gathers into the sphere while a practice is listening.
        .particleBackdrop(listening: flow.practice != nil && flow.listening, meter: meter)
        .disabled(connecting != nil)
        .accessibilityHidden(connecting != nil)
        .overlay {
            if let connecting {
                AgentConnectDialog(
                    id: connecting,
                    executor: model.executors?.executors.first { $0.id == connecting }, send: send,
                    close: { self.connecting = nil }, later: complete,
                    connected: {
                        choose(connecting)
                        complete()
                    }
                )
                .id(connecting)
            }
        }
        .animation(.easeOut(duration: 0.2), value: connecting)
        .onDisappear {
            flow.stopPractice()
            hotkey.cancelRecording()
        }
        .onChange(of: flow.step, initial: true) { old, new in
            if old != new { hotkey.cancelRecording() }
            if flow.isLastStep { agents.refresh() }
        }
        .onChange(of: flow.asking.map { PracticePermissions.isOn($0, permissions) } == true) { _, granted in
            if granted { PracticePermissions.advance(flow, permissions) }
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

    /// The press the flow last counted, shown for a moment: the key, and the dots of a double tap.
    private func lightKey() async {
        guard flow.presses > 0 else { return }
        keyLit = true
        taps = flow.secondTap ? 2 : 1
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        keyLit = false
        do { try await Task.sleep(for: .milliseconds(270)) } catch { return }
        taps = 0
    }

    private var backButton: some View {
        Button {
            flow.back()
        } label: {
            Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MainTheme.text)
                .frame(width: LanguageMenu.height, height: LanguageMenu.height)
                .background(MainTheme.side.opacity(0.7), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(L10n.text("上一步", "Back"))
        .accessibilityIdentifier("onboarding.back")
    }

    /// Where you are, as short lines: one per step, lit up to the current one.
    private var stepBar: some View {
        HStack(spacing: 6) {
            ForEach(1...OnboardingFlow.stepCount, id: \.self) { number in
                Capsule().fill(number <= flow.step ? MainTheme.text : MainTheme.strongLine)
                    .frame(width: 36, height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(
            L10n.text(
                "第 \(flow.step) 步，共 \(OnboardingFlow.stepCount) 步：\(steps[flow.step - 1])",
                "Step \(flow.step) of \(OnboardingFlow.stepCount): \(steps[flow.step - 1])"))
    }

    /// The left column: the note, a practice step's permissions and the action share its width
    /// (owner 2026-12-07).
    private static let wordsWidth: CGFloat = 320
    /// The words' column and the gap after it: the demo beside it is opaque.
    private static let titleWidth: CGFloat = wordsWidth + 48
    /// The lists take what the window leaves, between these.
    private static let listsWidth: ClosedRange<CGFloat> = 440...544

    private var page: some View {
        GeometryReader { proxy in
            if proxy.size.width >= Self.columnsWidth, proxy.size.height >= 510 {
                columns(size: proxy.size)
            } else {
                stacked
            }
        }
    }

    /// The narrowest window that still holds both columns.
    private static let columnsWidth = 2 * 56 + wordsWidth + 48 + listsWidth.lowerBound

    /// Scale the practice demos down in shorter windows and align the button with the demo.
    private func columns(size: CGSize) -> some View {
        let room = max(0, size.height - 31 - 28)
        let block = min(Self.contentHeight, room)
        let inset = ((room - block) / 2).rounded(.down)
        let demoWidth = min(Self.listsWidth.upperBound, size.width - 2 * 56 - Self.wordsWidth - 48)
        let wordsHeight =
            flow.practice.map {
                OnboardingDemo.height(
                    $0 == .openHootTask ? .openHootTask : .openHootInput,
                    in: CGSize(width: demoWidth, height: block))
            } ?? block
        return HStack(alignment: .top, spacing: 48) {
            VStack(alignment: .leading, spacing: 0) {
                words(wide: true)
                Spacer(minLength: 28)
                practicePermissions(wide: true)
                sharingChoice
                primaryButton
                laterButton
            }
            .frame(width: Self.wordsWidth, alignment: .leading)
            .frame(height: wordsHeight, alignment: .top)
            Group {
                if let practice = flow.practice {
                    demo(practice, size: 360)
                        .frame(maxWidth: .infinity)
                } else {
                    subscriptionList
                }
            }
            .frame(maxWidth: Self.listsWidth.upperBound, alignment: .leading)
            .frame(height: block, alignment: .top)
        }
        .padding(.horizontal, 56).padding(.top, 31 + inset).padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    /// The action stays reachable even at the window's minimum size.
    private var stacked: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    words(wide: false)
                    if let practice = flow.practice {
                        practicePermissions(wide: false)
                        demo(practice, size: 260).frame(maxWidth: .infinity)
                    } else {
                        subscriptionList
                    }
                }
                .frame(maxWidth: Self.listsWidth.upperBound, alignment: .leading)
                .padding(.horizontal, 32).padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .id(flow.step)
            VStack(spacing: 0) {
                sharingChoice
                primaryButton
                laterButton
            }
            .padding(.top, 12).padding(.bottom, 18)
        }
    }

    @ViewBuilder private func words(wide: Bool) -> some View {
        switch OnboardingFlow.Step(rawValue: flow.step) {
        case .openHootInput, .openHootTask:
            practiceWords(wide: wide)
        case .setup, nil:
            subscriptionWords(wide: wide)
        }
    }

    /// Only the agent selection and helper connection gate the final step.
    private var canConnect: Bool { chosen != nil && model.connected && model.executorSessionID != nil }

    private var primaryButton: some View {
        Button {
            if flow.isLastStep { connectChosen() } else { flow.next() }
        } label: {
            Text(primaryTitle).frame(width: Self.wordsWidth)
        }
        .buttonStyle(OnboardingButtonStyle(quiet: !stepSetUp))
        .disabled(flow.isLastStep && !canConnect)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("onboarding.next")
    }

    private var primaryTitle: String {
        if flow.isLastStep { return L10n.text("开始使用", "Get started") }
        return stepSetUp ? L10n.text("继续", "Continue") : L10n.text("跳过", "Skip")
    }

    /// A practice step that was tried or has every permission it needs on.
    private var stepSetUp: Bool {
        flow.isLastStep || flow.isSetUp(granted: permissions.known ? PracticePermissions.granted(permissions) : [])
    }

    /// 「稍后设置」 opens Home, which carries on with 「完成设置」.
    @ViewBuilder private var laterButton: some View {
        if flow.isLastStep {
            Button(L10n.text("稍后设置", "Set up later"), action: complete)
                .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                .frame(width: Self.wordsWidth, height: 24).contentShape(Rectangle())
                .padding(.top, 10)
                .accessibilityIdentifier("onboarding.later")
        }
    }

    /// The sphere moves with the voice while practice listens; the shortcut is the only control.
    private func practiceEcho(size: CGFloat) -> some View {
        Color.clear.frame(width: size, height: size).particleEcho().accessibilityHidden(true)
    }

    /// A practice step's right column: the sphere while practice listens, the step's looping
    /// demo otherwise (docs/design/desktop/onboarding.md).
    private func demo(_ practice: OnboardingFlow.Practice, size: CGFloat) -> some View {
        ZStack {
            if flow.listening {
                practiceEcho(size: size).transition(.opacity)
            } else {
                OnboardingDemo(
                    kind: practice == .openHootTask ? .openHootTask : .openHootInput, key: demoKey,
                    doubleTap: binding.isDoubleTap,
                    confirmationDelay: practice == .openHootTask
                        && hotkey.shortcuts.trigger(for: binding.physical) == .sharedTaskSingle
                        ? ShortcutTiming.doubleTap : 0
                )
                .id(practice)
                .frame(minHeight: size)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: flow.listening)
    }

    /// The shortcut as the demo's key chip shows it: the side and the symbol, without the key's
    /// name (「右 ⌥」).
    private var demoKey: String {
        shortcut.replacingOccurrences(
            of: #" (Option|Command|Control|Shift|fn|Fn)$"#, with: "", options: .regularExpression)
    }

    private var purpose: ShortcutPurpose { flow.practice == .openHootTask ? .openHootTask : .openHootInput }
    private var binding: CaptureShortcut { hotkey.shortcuts[purpose] }
    private var practiceAvailable: Bool { hotkey.problem(for: purpose) == nil }

    /// A practice step's words. Its states (ready, listening, choosing a shortcut) are one task, so
    /// the title stays on one line and the note keeps three, and nothing below them moves. In two
    /// columns the title may run into the gap before the demo, smaller if it has to; the note
    /// stays clear of it.
    private func practiceWords(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(practiceTitle)
                .font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(wide ? 0.8 : 0.6)
                .frame(width: wide ? Self.titleWidth : nil, alignment: .leading)
            // Two lines' room whatever the note says, line spacing included, which
            // `reservesSpace` leaves out for a shorter note.
            ZStack(alignment: .topLeading) {
                Text(verbatim: "\n").hidden().accessibilityHidden(true)
                Text(hint).lineLimit(3)
                    .frame(width: wide ? Self.wordsWidth : nil, alignment: .leading)
            }
            .font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineSpacing(5)
            .padding(.top, 10)
            .accessibilityAddTraits(.updatesFrequently)
            // The key shows in every state: a press while a permission is off asks for it.
            HStack(spacing: 14) {
                practiceKey
                // A double tap shows as two dots filling in.
                if binding.isDoubleTap,
                    !hotkey.recording
                {
                    HStack(spacing: 6) {
                        ForEach(0..<2, id: \.self) { index in
                            Circle().fill(index < taps ? MainTheme.brandBright : .clear)
                                .overlay(
                                    Circle().strokeBorder(
                                        index < taps
                                            ? MainTheme.brandBright : MainTheme.strongLine,
                                        lineWidth: 1.5)
                                )
                                .frame(width: 8, height: 8)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .padding(.top, 16)
            // The same recorder as Settings: a modifier tap, or any key with or without modifiers.
            HStack(spacing: 16) {
                Button(
                    hotkey.recording
                        ? L10n.text("取消", "Cancel") : L10n.text("换一个快捷键", "Use another shortcut")
                ) {
                    flow.stopPractice()
                    hotkey.recording
                        ? hotkey.cancelRecording() : hotkey.beginRecording(for: purpose)
                }
                if !hotkey.recording,
                    binding != CaptureShortcuts.standard[purpose]
                        || hotkey.problem(for: purpose) != nil
                {
                    Button(L10n.text("恢复默认", "Reset")) {
                        flow.stopPractice()
                        hotkey.restoreStandard(for: purpose)
                    }
                }
            }
            .buttonStyle(.plain).font(.system(size: 12.5)).underline()
            .foregroundStyle(MainTheme.muted).padding(.top, 14)
            if CaptureShortcutText.warns(hotkey, for: purpose) {
                Text(CaptureShortcutText.description(hotkey, for: purpose)).font(
                    .system(size: 12.5)
                )
                .foregroundStyle(MainTheme.danger)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
        }
    }

    /// A practice step's permissions, just above its action (owner 2026-12-07): listed whether
    /// they are on or not, checked once on.
    @ViewBuilder private func practicePermissions(wide: Bool) -> some View {
        if permissions.known, !flow.permissionRows.isEmpty {
            PracticePermissionList(flow: flow, permissions: permissions)
                .frame(width: wide ? Self.wordsWidth : nil).padding(.bottom, 20)
        }
    }

    /// The shortcut as a key: lit as it is pressed, outlined white while voice input listens and
    /// violet while a voice task does, as the capsule at the bottom of the screen is coloured.
    private var practiceKey: some View {
        let label = hotkey.recording ? L10n.text("请按快捷键…", "Press a shortcut…") : shortcut
        let gesture: String? =
            hotkey.recording
            ? nil : (binding.isDoubleTap ? L10n.text("双击", "Double-tap") : L10n.text("按一下", "Tap"))
        let edge: Color =
            hotkey.recording || keyLit
            ? MainTheme.accent
            : flow.listening
                ? (flow.practice == .openHootTask ? Self.taskEdge : .white.opacity(0.7))
                : MainTheme.strongLine
        return HStack(spacing: 10) {
            if let gesture {
                Text(gesture).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MainTheme.muted)
            }
            Text(label)
                .font(
                    .system(
                        size: hotkey.recording ? 15 : 18, weight: .semibold, design: .monospaced)
                )
                .foregroundStyle(hotkey.recording ? MainTheme.accent : MainTheme.text)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .padding(.horizontal, 18).frame(height: 56)
        .background(
            keyLit ? MainTheme.accentSoft : MainTheme.side.opacity(0.7),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(edge))
        .animation(.easeOut(duration: 0.15), value: keyLit)
        .accessibilityElement(children: .combine)
    }

    private static let taskEdge = Color(red: 169 / 255, green: 139 / 255, blue: 1)

    private var shortcut: String { hotkey.title(for: purpose).text }
    private var gesture: String { hotkey.openHootTaskGesture.text }
    /// How a voice task ends: one more press, as voice input does (owner 2026-12-06,
    /// `ShortcutGesture`).
    private var again: (chinese: String, english: String) {
        if case .modifierTap = binding.physical { ("再按一下", "tap") } else { ("再按一下", "press") }
    }

    private var practiceTitle: String {
        if flow.listening { return L10n.text("正在听", "Listening") }
        // Each step is named after what it practices (owner 2026-12-07).
        return flow.practice == .openHootInput
            ? ShortcutPurpose.openHootInput.title : ShortcutPurpose.openHootTask.title
    }

    /// This step asked for a permission it lists, and all of them are on now.
    private var justAllowed: Bool {
        guard permissions.known, !flow.askedOnStep.isEmpty else { return false }
        return flow.permissionRows.allSatisfy { PracticePermissions.isOn($0, permissions) }
    }

    /// Give the next instruction for the current practice state.
    private var hint: String {
        if hotkey.recording {
            return CaptureShortcutText.description(hotkey, for: purpose)
        }
        let openHootInput = flow.practice == .openHootInput
        if let instruction = PracticePermissions.instruction(flow, permissions) {
            return instruction
        }
        if openHootInput, !flow.listening, permissions.known,
            flow.permissionRows.contains(where: { !PracticePermissions.isOn($0, permissions) })
        {
            return L10n.text("先打开下面的权限，就能在任何输入框里说话。", "Turn these on to talk into any text field.")
        }
        if !practiceAvailable, let problem = hotkey.problem(for: purpose) { return problem.text }
        // Either ends with one more press.
        let end = openHootInput ? (chinese: "再按一下", english: "tap") : again
        if flow.listening {
            switch flow.microphone {
            case .denied:
                return L10n.text(
                    "没有麦克风权限，听不到你。\(end.chinese) \(shortcut) 结束。",
                    "OpenHoot can't hear you without the microphone. \(end.english.capitalized) "
                        + "\(shortcut) again to finish.")
            case .failed(let problem):
                return problem.text
            case .off, .open:
                return openHootInput
                    ? L10n.text(
                        "练习不会保存或输入文字。再按一下 \(shortcut) 结束。",
                        "Practice won’t save or insert text. Tap \(shortcut) again to finish.")
                    : L10n.text(
                        "练习不会执行任务。说完\(end.chinese) \(shortcut)。",
                        "Practice won’t run a task. \(end.english.capitalized) \(shortcut) again to finish.")
            }
        }
        if openHootInput {
            if flow.practiced {
                return flow.heardVoice
                    ? L10n.text(
                        "麦克风没问题，在任何输入框里都能这样说。",
                        "Your microphone works. Talk like this in any text field.")
                    : L10n.text(
                        "就是这样，在任何输入框里都能这样说。", "That's it. Talk like this in any text field.")
            }
            if justAllowed {
                let gesture = hotkey.gestureTitle(for: purpose)
                return L10n.text("都好了，\(gesture.chinese) 试试。", "All set. \(gesture.english) to try it.")
            }
            if binding.isDoubleTap {
                return L10n.text(
                    "双击 \(shortcut) 开始说话，再按一下结束。",
                    "Double-tap \(shortcut) to speak, then tap again to finish.")
            }
            return L10n.text(
                "按一下 \(shortcut) 开始说话，再按一下结束。",
                "Tap \(shortcut) to start talking and again to stop.")
        }
        if flow.practiced {
            return flow.heardVoice
                ? L10n.text(
                    "麦克风没问题。想让 OpenHoot 做事，就\(gesture)。",
                    "Your microphone works. \(gesture) whenever you want OpenHoot to do something.")
                : L10n.text(
                    "就是这样，想让 OpenHoot 做事就\(gesture)。",
                    "That's it. \(gesture) whenever you want OpenHoot to do something.")
        }
        if justAllowed {
            return L10n.text("都好了，\(gesture)试试。", "All set. \(gesture) to try it.")
        }
        return L10n.text("\(gesture)，说一件要做的事。", "\(gesture) and say what to do.")
    }

    /// A ready agent can connect without another dialog. Show its capabilities before the choice.
    private func subscriptionWords(wide: Bool) -> some View {
        let offline = L10n.text("语音输入在你的 Mac 上离线完成，无需订阅。", "Dictation runs offline without a subscription.")
        return VStack(alignment: .leading, spacing: 0) {
            // Leave room for both subscription choices above the actions in compact windows.
            if wide {
                Color.clear.frame(width: 80, height: 80).particleEcho(mark: true).padding(.bottom, 14)
            }
            Text(L10n.text("连接你的 AI 订阅", "Connect your AI subscription"))
                .font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text(offline + "\n" + OnboardingText.subscriptionNote)
                .font(.system(size: 14)).foregroundStyle(MainTheme.muted).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 14)
                .accessibilityIdentifier("onboarding.subscriptionNote")
        }
    }

    /// Opt-in takes effect only when the person finishes or defers setup.
    @ViewBuilder private var sharingChoice: some View {
        if flow.isLastStep, let usageSharing, usageSharing.available {
            HStack(spacing: 6) {
                Toggle(
                    L10n.text("共享使用情况，帮助改进 OpenHoot", "Share usage to help improve OpenHoot"),
                    isOn: Binding(
                        get: { flow.sharingChoice ?? usageSharing.enabled },
                        set: { flow.sharingChoice = $0 }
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
                    VStack(alignment: .leading, spacing: 10) {
                        Text(UsageSharingRow.explanation).fixedSize(horizontal: false, vertical: true)
                        UsageSharingRow.privacyLink
                    }
                    .frame(width: 292).padding(16)
                }
            }
            .frame(width: Self.wordsWidth, alignment: .leading).padding(.bottom, 14)
        }
    }

    private var subscriptionList: some View {
        VStack(alignment: .leading, spacing: 12) {
            EnvironmentHeading(title: L10n.text("AI 订阅", "AI subscription"))
                .padding(.horizontal, 20)
            SubscriptionList(rows: rows, selected: chosen, pick: { flow.picked = $0 })
        }
    }

    private var rows: [AgentSubscription] {
        AgentSubscription.all(model.executors, traces: agents.found)
    }

    /// The row picked here, else the one found furthest along on this Mac.
    private var chosen: ExecutorsSnapshot.ID? { flow.picked ?? AgentSubscription.preselected(rows) }

    /// Check once per connection, after its first snapshot. Rechecking would cancel a sign-in.
    private var agentSessionToCheck: UUID? {
        guard flow.isLastStep, model.connected, connecting == nil, AgentSetup.needsCheck(model.executors)
        else { return nil }
        return model.executorSessionID
    }

    /// Use the installed tool's own sign-in flow. Never install or switch an agent on cancellation.
    private func connectChosen() {
        guard canConnect, let id = chosen else { return }
        if model.executors?.executors.first(where: { $0.id == id })?.state == .ready {
            choose(id)
            complete()
        } else {
            connecting = id
        }
    }

    /// Onboarding ends: connected, or 「稍后设置」.
    private func complete() {
        connecting = nil
        if let choice = flow.sharingChoice { usageSharing?.setEnabled(choice) }
        finish()
    }
}

/// Onboarding's one action per step: a full-width, 44-point button; outlined while it only skips.
private struct OnboardingButtonStyle: ButtonStyle {
    var quiet = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return configuration.label.font(.system(size: 14, weight: .semibold))
            .frame(height: 44)
            .foregroundStyle(quiet ? MainTheme.text : MainTheme.side)
            .background(quiet ? Color.clear : MainTheme.text, in: shape)
            .overlay { if quiet { shape.strokeBorder(MainTheme.strongLine) } }
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.32)
    }
}
