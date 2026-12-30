import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct HomeOverview: View {
    let hotkey: HotkeyMonitor
    let tally: OpenHootInputTally
    let openHootTasks: Int

    /// The speech model, the permissions and the optional AI subscription; nil until the permissions were
    /// read once, so nothing shows as missing for a moment at launch.
    let setup: HomeSetup?
    let state: MainWindowState
    let act: (HomeSetup.Action) -> Void
    let polish: PolishPriorityPicker

    /// A short window lowers the cards, so both stay in view.
    var tight = false

    /// The card and its shortcut hints share one visibility decision with the idle stage.
    private var shownSetup: HomeSetup? {
        guard let setup else { return nil }
        return Self.showsCard(setup, state: state) ? setup : nil
    }

    static func needsPerson(_ setup: HomeSetup) -> Bool { !setup.complete && !setup.onlyChecking }

    static func showsStart(_ setup: HomeSetup?) -> Bool {
        guard let setup else { return false }
        return setup.subscription.done && !needsPerson(setup)
    }

    static func showsCard(_ setup: HomeSetup, state: MainWindowState) -> Bool {
        needsPerson(setup) || state.setupCompletionPending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let setup = shownSetup {
                HomeSetupCard(
                    setup: setup, gesture: hotkey.openHootTaskGesture.text, act: act,
                    dismiss: state.dismissSetupCompletion
                )
            }
            HomeStats(words: tally.words, openHootTasks: openHootTasks, savedMinutes: tally.savedMinutes)
                .padding(.top, shownSetup == nil ? MainTheme.rowInset : MainTheme.pageBottom)
                .padding(.bottom, tight ? MainTheme.rowInset : MainTheme.sectionGap)
            HStack(alignment: .top, spacing: MainTheme.rowInset) {
                HomeShortcutCard(
                    hotkey: hotkey, use: .openHootInput, tight: tight, polish: polish,
                    unset: shownSetup?.inputUnset == true || hotkey.problem(for: .openHootInput) != nil)
                HomeShortcutCard(
                    hotkey: hotkey, use: .openHootTask, tight: tight,
                    unset: shownSetup?.taskUnset == true || hotkey.problem(for: .openHootTask) != nil,
                    needs: setup?.assistantNeeds, act: act)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: setup.map(Self.needsPerson) == true, initial: true) { _, needs in
            if needs { state.noteSetupRequirement() }
        }
        .onDisappear(perform: hotkey.cancelRecording)
    }
}

/// Dictated words and estimated time saved on this Mac.
struct HomeStats: View {
    let words: Int
    let openHootTasks: Int
    let savedMinutes: Int

    var body: some View {
        HStack(alignment: .top, spacing: MainTheme.rowInset) {
            cell(L10n.text("语音输入", "Dictation"), [(words.formatted(), L10n.text("字", "words"))])
            cell(
                ShortcutPurpose.openHootTask.title,
                [("\(openHootTasks)", L10n.text("次", openHootTasks == 1 ? "request" : "requests"))])
            cell(L10n.text("节省时间", "Time saved"), Self.saved(savedMinutes), info: Self.savedNote)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("使用统计", "Usage"))
    }

    static var savedNote: String {
        L10n.text(
            "按打字每分钟 \(Int(OpenHootInputTally.typingPerMinute)) 字估算，已减去说话的时间",
            "Estimated against typing \(Int(OpenHootInputTally.typingPerMinute)) words a minute, "
                + "less the time spent speaking")
    }

    /// Minutes, or hours and minutes from an hour on, each a number and its unit.
    static func saved(_ minutes: Int) -> [(String, String)] {
        guard minutes >= 60 else { return [("\(minutes)", L10n.text("分钟", "min"))] }
        let hours = [("\(minutes / 60)", L10n.text("小时", "h"))]
        return minutes % 60 == 0 ? hours : hours + [("\(minutes % 60)", L10n.text("分", "min"))]
    }

    private func cell(_ title: String, _ parts: [(String, String)], info: String? = nil)
        -> some View
    {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                if let info {
                    Image(systemName: "info.circle").font(.system(size: 11.5)).help(info)
                        .accessibilityLabel(info)
                }
            }
            .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                ForEach(parts.indices, id: \.self) { index in
                    Text(parts[index].0).font(.system(size: 26, weight: .semibold)).tracking(-0.6)
                        .foregroundStyle(MainTheme.text).monospacedDigit()
                    if !parts[index].1.isEmpty {
                        Text(parts[index].1).font(.system(size: 13))
                            .foregroundStyle(MainTheme.muted)
                            .padding(.trailing, index < parts.count - 1 ? 4 : 0)
                    }
                }
            }
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One use of the shortcut on a card of its own: what it does, and its keys in a grey well, which
/// records a new shortcut when clicked, with "Reset" once it differs from the standard one.
struct HomeShortcutCard: View {
    let hotkey: HotkeyMonitor
    let use: ShortcutPurpose
    let tight: Bool
    var polish: PolishPriorityPicker?
    /// Setup this use needs is not finished: a hint in place of the description, nothing more
    /// (docs/design/desktop/onboarding.md).
    var unset = false
    /// The AI subscription this use waits for: its status and button stand in place of the
    /// description and the keys, which would do nothing yet.
    var needs: HomeSetup.Item?
    var act: (HomeSetup.Action) -> Void = { _ in }
    @State private var hovered = false

    private var recordingHere: Bool { hotkey.recordingPurpose == use }

    private var keys: [String]? { use.keys(hotkey) }
    private var title: String { use.title }
    private var description: (text: String, warns: Bool) {
        use.description(hotkey, recordingHere: recordingHere, compact: true)
    }
    private var resettable: Bool {
        !hotkey.recording
            && (hotkey.shortcuts[use] != CaptureShortcuts.standard[use] || hotkey.problem(for: use) != nil)
    }
    private var wellInset: CGFloat { tight ? 8 : MainTheme.controlGap }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if let polish {
                    polish.disabled(hotkey.recording)
                } else if resettable && needs == nil {
                    reset
                }
            }
            .frame(height: 32)
            note.frame(minHeight: 20).padding(.top, 4)
            // Wells stay level when one card's note runs longer.
            Spacer(minLength: tight ? MainTheme.controlGap : MainTheme.rowInset)
            well
        }
        .padding(.top, tight ? MainTheme.controlGap : MainTheme.rowInset)
        .padding([.horizontal, .bottom], tight ? MainTheme.rowInset : MainTheme.cardInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .mainCard()
    }

    private var reset: some View {
        Button(L10n.text("恢复默认", "Reset"), action: { hotkey.restoreStandard(for: use) })
            .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            .fixedSize()
            .accessibilityLabel(L10n.text("\(title)，恢复默认", "Reset \(title)"))
    }

    @ViewBuilder private var note: some View {
        if let needs {
            words(needs.status, warns: needs.mark == .problem)
        } else if unset && !recordingHere && !description.warns {
            SetupHintTag()
        } else {
            words(description.text, warns: description.warns)
        }
    }

    private func words(_ text: String, warns: Bool) -> some View {
        Text(text).font(.system(size: 13)).lineSpacing(3)
            .foregroundStyle(warns ? MainTheme.danger : MainTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var well: some View {
        if let action = needs?.action, let label = needs?.actionTitle {
            ground(MainTheme.stage) {
                Button(label) { act(action) }
                    .buttonStyle(CapturePillStyle(height: ShortcutCap.height)).fixedSize()
                    .accessibilityLabel("\(title) · \(label)")
                    .accessibilityIdentifier("home.setup.subscription")
            }
        } else {
            HStack(spacing: 0) {
                binding
                if polish != nil && resettable {
                    reset.padding(.trailing, 14)
                }
            }
            .background(MainTheme.stage, in: RoundedRectangle(cornerRadius: 12))
            .onDisappear {
                if recordingHere { hotkey.cancelRecording() }
            }
        }
    }

    private func ground<Content: View>(
        _ color: Color, showHint: Bool = false, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            content()
            Spacer(minLength: 0)
            if showHint {
                ViewThatFits(in: .horizontal) {
                    Text(L10n.text("点击修改", "Click to change"))
                        .font(.system(size: 12)).foregroundStyle(MainTheme.muted).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, wellInset)
        .frame(height: ShortcutCap.height + 2 * wellInset)
        .background(color, in: RoundedRectangle(cornerRadius: 12))
    }

    private var binding: some View {
        Button {
            if recordingHere {
                hotkey.cancelRecording()
            } else {
                hotkey.beginRecording(for: use)
            }
        } label: {
            ground(recordingHere ? MainTheme.accentSoft : MainTheme.stage, showHint: hovered && !recordingHere) {
                if recordingHere {
                    ShortcutCap(text: L10n.text("请按快捷键…", "Press a shortcut…"), look: .recording)
                } else if let keys {
                    ForEach(keys.indices, id: \.self) { ShortcutCap(text: keys[$0]) }
                } else {
                    ShortcutCap(text: L10n.text("未设置", "Not set"), look: .empty)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(
            recordingHere
                ? L10n.text("再点一下取消", "Click again to cancel")
                : CaptureShortcutText.help(for: hotkey.shortcuts[use])
        )
        .accessibilityLabel(
            L10n.text("\(title)快捷键：", "\(title) shortcut: ")
                + (keys?.joined(separator: " ") ?? L10n.text("未设置", "Not set"))
        )
        .accessibilityHint(L10n.text("点击后按下新的快捷键", "Click, then press a new shortcut"))
    }
}

/// One key of a shortcut, drawn as a keycap.
struct ShortcutCap: View {
    enum Look { case key, recording, empty }
    let text: String
    var look = Look.key

    static let height: CGFloat = 38

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        let edge = look == .recording ? MainTheme.accent : MainTheme.strongLine
        Text(text).font(.system(size: 15, weight: .semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(
                look == .recording ? MainTheme.accent : look == .empty ? MainTheme.muted : MainTheme.text
            )
            .padding(.horizontal, 13).frame(minWidth: 46).frame(height: Self.height)
            .background(MainTheme.panel, in: shape)
            .overlay(shape.strokeBorder(edge))
    }
}

/// 「未完成设置」 in a shortcut's line: a hint, not an error.
struct SetupHintTag: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle").accessibilityHidden(true)
            Text(L10n.text("未完成设置", "Setup unfinished"))
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(MainTheme.running)
        .help(
            L10n.text(
                "在上面的「完成设置」里接着设置", "Finish it in Finish setting up above")
        )
        .accessibilityElement(children: .combine)
    }
}
