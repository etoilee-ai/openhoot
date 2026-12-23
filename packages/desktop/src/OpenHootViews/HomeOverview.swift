import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct HomeOverview: View {
    let hotkey: HotkeyMonitor
    let tally: OpenHootInputTally
    let openHootTasks: Int

    /// The speech model, the permissions and the AI subscription; nil until the permissions were
    /// read once, so nothing shows as missing for a moment at launch.
    let setup: HomeSetup?
    let state: MainWindowState
    let act: (HomeSetup.Action) -> Void

    /// Something left for the person shows the card, which cannot be put away; a check alone only
    /// while it already shows; all done once, after the card showed something left this run.
    private var shownSetup: HomeSetup? {
        guard let setup else { return nil }
        return Self.showsCard(setup, state: state) ? setup : nil
    }

    static func needsPerson(_ setup: HomeSetup) -> Bool { !setup.complete && !setup.onlyChecking }

    static func showsCard(_ setup: HomeSetup, state: MainWindowState) -> Bool {
        needsPerson(setup) || state.setupCardOpen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let setup = shownSetup {
                HomeSetupCard(
                    setup: setup, gesture: hotkey.openHootTaskGesture.text, act: act,
                    dismiss: { state.setupCardOpen = false }
                )
                .padding(.top, 16)
            }
            HomeStats(words: tally.words, openHootTasks: openHootTasks, savedMinutes: tally.savedMinutes)
                .padding(.top, 16).padding(.bottom, 18)
            HStack(alignment: .top, spacing: 12) {
                HomeShortcutCard(
                    hotkey: hotkey, use: .openHootInput,
                    unset: setup?.inputUnset == true || hotkey.problem(for: .openHootInput) != nil)
                HomeShortcutCard(
                    hotkey: hotkey, use: .openHootTask,
                    unset: setup?.taskUnset == true || hotkey.problem(for: .openHootTask) != nil)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: setup.map(Self.needsPerson) == true, initial: true) { _, needs in
            if needs { state.setupCardOpen = true }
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
        HStack(spacing: 0) {
            cell(L10n.text("语音输入", "Dictation"), [(words.formatted(), L10n.text("字", "words"))])
            rule
            cell(
                ShortcutPurpose.openHootTask.title,
                [("\(openHootTasks)", L10n.text("次", openHootTasks == 1 ? "request" : "requests"))])
            rule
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

    private var rule: some View {
        Rectangle().fill(MainTheme.line).frame(width: 1).accessibilityHidden(true)
    }

    private func cell(_ title: String, _ parts: [(String, String)], info: String? = nil)
        -> some View
    {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                if let info {
                    Image(systemName: "info.circle").font(.system(size: 11.5)).help(info)
                        .accessibilityLabel(info)
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                ForEach(parts.indices, id: \.self) { index in
                    Text(parts[index].0).font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(MainTheme.text).monospacedDigit()
                    if !parts[index].1.isEmpty {
                        Text(parts[index].1).font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(MainTheme.muted)
                            .padding(.trailing, index < parts.count - 1 ? 4 : 0)
                    }
                }
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// One use of the shortcut: what it does, and the keys in a well that records a new shortcut when
/// clicked, with "Reset" once it differs from the standard one.
struct HomeShortcutCard: View {
    let hotkey: HotkeyMonitor
    let use: ShortcutPurpose
    /// Setup this use needs is not finished: a hint beside the title, nothing more
    /// (docs/design/desktop/onboarding.md).
    var unset = false
    @State private var hovered = false

    private var recordingHere: Bool { hotkey.recordingPurpose == use }

    private var keys: [String]? { use.keys(hotkey) }
    private var title: String { use.title }
    private var description: (text: String, warns: Bool) {
        use.description(hotkey, recordingHere: recordingHere)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 16, weight: .semibold))
                if unset { SetupHintTag() }
                Spacer(minLength: 0)
                if !hotkey.recording,
                    hotkey.shortcuts[use] != CaptureShortcuts.standard[use]
                        || hotkey.problem(for: use) != nil
                {
                    Button(L10n.text("恢复默认", "Reset"), action: { hotkey.restoreStandard(for: use) })
                        .buttonStyle(.plain).font(.system(size: 12.5))
                        .foregroundStyle(MainTheme.muted)
                }
            }
            .frame(minHeight: 24)
            Text(description.text).font(.system(size: 13)).lineSpacing(3)
                .foregroundStyle(description.warns ? MainTheme.danger : MainTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 14)
            well
        }
        .padding(EdgeInsets(top: 18, leading: 20, bottom: 20, trailing: 20))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .mainCard()
        .disabled(hotkey.hardware.ownsCapture)
    }

    private var well: some View {
        Button {
            if recordingHere {
                hotkey.cancelRecording()
            } else {
                hotkey.beginRecording(for: use)
            }
        } label: {
            HStack(spacing: 8) {
                if recordingHere {
                    Text(L10n.text("请按快捷键…", "Press a shortcut…"))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MainTheme.accent).padding(.leading, 6)
                } else if let keys {
                    ForEach(keys.indices, id: \.self) { index in
                        keyCap(keys[index], word: keys.count > 1 && index == 0)
                    }
                } else {
                    Text(L10n.text("未设置", "Not set")).font(.system(size: 13))
                        .foregroundStyle(MainTheme.muted).padding(.leading, 6)
                }
                Spacer(minLength: 8)
                Text(
                    recordingHere
                        ? L10n.text("再点一下取消", "Click again to cancel")
                        : L10n.text("点击修改", "Click to change")
                )
                .font(.system(size: 12)).foregroundStyle(MainTheme.muted).lineLimit(1)
                .opacity(hovered || recordingHere ? 1 : 0).padding(.trailing, 4)
            }
            .padding(10).frame(minHeight: 60)
            .background(
                recordingHere ? MainTheme.accentSoft : MainTheme.side,
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12).strokeBorder(
                    recordingHere
                        ? MainTheme.accent : MainTheme.strongLine.opacity(hovered ? 1 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).padding(.top, 10)
        .onHover { hovered = $0 }
        .help(CaptureShortcutText.help(for: hotkey.shortcuts[use]))
        .accessibilityLabel(
            L10n.text("\(title)快捷键：", "\(title) shortcut: ")
                + (keys?.joined(separator: " ") ?? L10n.text("未设置", "Not set"))
        )
        .accessibilityHint(L10n.text("点击后按下新的快捷键", "Click, then press a new shortcut"))
    }

    private func keyCap(_ text: String, word: Bool) -> some View {
        Text(text).font(.system(size: 15, weight: word ? .medium : .semibold)).lineLimit(1)
            .fixedSize().padding(.horizontal, 14).frame(height: 38)
            .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MainTheme.strongLine))
            .shadow(color: .black.opacity(0.12), radius: 0, y: 1)
    }
}

/// 「未完成设置」 beside a shortcut card's title: a hint, not an error.
struct SetupHintTag: View {
    var body: some View {
        Label(L10n.text("未完成设置", "Setup unfinished"), systemImage: "info.circle")
            .labelStyle(TagLabel())
            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(MainTheme.running)
            .padding(.horizontal, 7).frame(height: 20)
            .background(MainTheme.running.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .help(
                L10n.text(
                    "在上面的「完成设置」里接着设置", "Finish it in Finish setting up above"))
    }

    private struct TagLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                configuration.icon.font(.system(size: 11, weight: .semibold))
                configuration.title
            }
        }
    }
}
