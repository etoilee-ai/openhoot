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

    /// In a narrow window a shortcut's description stands under its title instead of beside it.
    @State private var narrow = false

    /// The card and its shortcut hints share one visibility decision with the idle stage.
    private var shownSetup: HomeSetup? {
        guard let setup else { return nil }
        return Self.showsCard(setup, state: state) ? setup : nil
    }

    static func needsPerson(_ setup: HomeSetup) -> Bool { !setup.complete && !setup.onlyChecking }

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
                .padding(.top, shownSetup == nil ? 6 : 22).padding(.bottom, 22)
            Rectangle().fill(MainTheme.text).frame(height: 1).accessibilityHidden(true)
            HomeShortcutRow(
                hotkey: hotkey, use: .openHootInput, stacked: narrow,
                unset: shownSetup?.inputUnset == true || hotkey.problem(for: .openHootInput) != nil)
            HomeShortcutRow(
                hotkey: hotkey, use: .openHootTask, stacked: narrow,
                unset: shownSetup?.taskUnset == true || hotkey.problem(for: .openHootTask) != nil,
                needs: setup?.assistantNeeds, act: act)
        }
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 640
        } action: {
            narrow = $0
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
        HStack(alignment: .top, spacing: 24) {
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
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title)
                if let info {
                    Image(systemName: "info.circle").font(.system(size: 11.5)).help(info)
                        .accessibilityLabel(info)
                }
            }
            .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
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

/// One use of the shortcut on a line of its own: what it does, and its keys, which record a new
/// shortcut when clicked, with "Reset" once it differs from the standard one.
struct HomeShortcutRow: View {
    let hotkey: HotkeyMonitor
    let use: ShortcutPurpose
    let stacked: Bool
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
        use.description(hotkey, recordingHere: recordingHere)
    }
    private var resettable: Bool {
        !hotkey.recording
            && (hotkey.shortcuts[use] != CaptureShortcuts.standard[use] || hotkey.problem(for: use) != nil)
    }

    var body: some View {
        HStack(spacing: 12) {
            if stacked {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    note
                }
            } else {
                HStack(spacing: 0) {
                    name.frame(width: 150, alignment: .leading)
                    note
                }
            }
            Spacer(minLength: 0)
            if !stacked && !recordingHere && needs == nil {
                Text(L10n.text("点击修改", "Click to change"))
                    .font(.system(size: 12)).foregroundStyle(MainTheme.muted).lineLimit(1).fixedSize()
                    .opacity(hovered ? 1 : 0).accessibilityHidden(true)
            }
            if resettable && needs == nil {
                Button(L10n.text("恢复默认", "Reset"), action: { hotkey.restoreStandard(for: use) })
                    .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                    .fixedSize()
            }
            if let action = needs?.action, let label = needs?.actionTitle {
                Button(label) { act(action) }
                    .buttonStyle(CapturePillStyle(height: 36, inset: 18)).fixedSize()
                    .accessibilityLabel("\(title) · \(label)")
                    .accessibilityIdentifier("home.setup.subscription")
            } else {
                binding.onDisappear {
                    if recordingHere { hotkey.cancelRecording() }
                }
            }
        }
        .padding(.vertical, 10).frame(minHeight: 68)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MainTheme.line).frame(height: 1).accessibilityHidden(true)
        }
    }

    private var name: some View {
        Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
    }

    @ViewBuilder private var note: some View {
        if let needs {
            Text(needs.status).font(.system(size: 13)).lineSpacing(3)
                .foregroundStyle(needs.mark == .problem ? MainTheme.danger : MainTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        } else if unset && !recordingHere && !description.warns {
            SetupHintTag()
        } else {
            Text(description.text).font(.system(size: 13)).lineSpacing(3)
                .foregroundStyle(description.warns ? MainTheme.danger : MainTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var binding: some View {
        Button {
            if recordingHere {
                hotkey.cancelRecording()
            } else {
                hotkey.beginRecording(for: use)
            }
        } label: {
            HStack(spacing: 8) {
                if recordingHere {
                    cap(L10n.text("请按快捷键…", "Press a shortcut…"))
                } else if let keys {
                    ForEach(keys.indices, id: \.self) { cap(keys[$0]) }
                } else {
                    cap(L10n.text("未设置", "Not set"))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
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

    private func cap(_ text: String) -> some View {
        Text(text).font(.system(size: 14, weight: .medium)).lineLimit(1)
            .foregroundStyle(recordingHere ? MainTheme.accent : keys == nil ? MainTheme.muted : MainTheme.text)
            .padding(.horizontal, 13).frame(height: 36)
            .background(
                recordingHere ? MainTheme.accentSoft : hovered ? MainTheme.side : MainTheme.panel,
                in: RoundedRectangle(cornerRadius: 9)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9).strokeBorder(
                    recordingHere ? MainTheme.accent : MainTheme.strongLine))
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
