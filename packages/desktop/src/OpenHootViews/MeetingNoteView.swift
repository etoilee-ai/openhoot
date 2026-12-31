import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The main window's colors. A note in its own window also follows the system's dark appearance.
struct MeetingNoteColors {
    let scheme: ColorScheme

    private func color(_ light: Color, _ dark: Int) -> Color {
        guard scheme == .dark else { return light }
        return Color(
            red: Double(dark >> 16) / 255, green: Double((dark >> 8) & 255) / 255,
            blue: Double(dark & 255) / 255)
    }

    var paper: Color { color(MainTheme.panel, 0x1d1e20) }
    var ink: Color { color(MainTheme.text, 0xf3f4f6) }
    var muted: Color { color(MainTheme.muted, 0xb2b7c0) }
    var line: Color { color(MainTheme.line, 0x3b3e43) }
    /// Behind icons and small controls.
    var fill: Color { color(MainTheme.hover, 0x3b3e43) }
    /// The selected row and other quiet areas.
    var soft: Color { color(MainTheme.soft, 0x2a2c30) }
    var accent: Color { color(MainTheme.accent, 0xa9bbdf) }
    var accentSoft: Color { color(MainTheme.accentSoft, 0x2a3242) }
    var warning: Color { color(MainTheme.running, 0xffb570) }
    var danger: Color { color(MainTheme.danger, 0xff8a94) }
    /// Red on the black stop button, which turns light in the dark appearance.
    var stop: Color { scheme == .dark ? MainTheme.stop : Color(red: 1, green: 0.46, blue: 0.42) }
}

/// Format the transcript only on an explicit copy or share, never on each draft update.
struct MeetingExport: Transferable {
    let note: MeetingNote

    var text: String {
        [note.title, note.summary ?? "", note.thoughts, note.transcript]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
    }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (value: MeetingExport) in value.text })
    }
}

struct MeetingNoteNavigation {
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let detach: () -> Void
}

struct MeetingNoteView: View {
    @Bindable var session: MeetingSessionModel
    let folders: MeetingFolders
    var navigation: MeetingNoteNavigation? = nil
    let delete: (MeetingNote) -> Void
    let back: () -> Void
    @AppStorage(AppPreferences.languageKey) private var language = AppPreferences.systemLanguage()
    @Environment(\.colorScheme) private var scheme
    @FocusState private var renaming: Bool
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var finding = false
    @State private var copied = false
    @State private var copiedLink = false
    @State private var copiedTranscript = false

    private var colors: MeetingNoteColors { MeetingNoteColors(scheme: scheme) }
    private var hasTranscript: Bool { !session.note.turns.isEmpty }
    private var canExport: Bool {
        hasTranscript || !session.thoughts.isEmpty || !session.title.isEmpty || !session.summary.isEmpty
    }
    private var showFind: Bool { session.tab != .transcript && (session.tab != .summary || session.summary.isEmpty) }
    private var notice: String? {
        if let problem = session.problem { return problem }
        if session.phase == .ended && session.note.interrupted {
            return L10n.text("录音中断，部分转写可能缺失。", "Recording was interrupted. Some words may be missing.")
        }
        return nil
    }

    var body: some View {
        GeometryReader { proxy in
            let short = proxy.size.height < 620
            let narrow = proxy.size.width < 430
            let inset: CGFloat = narrow ? 18 : 32
            let inline = navigation != nil
            VStack(alignment: .leading, spacing: 0) {
                titleBar
                    .padding(.horizontal, inline ? MainTheme.side(in: proxy.size.width) : 0)
                    .padding(.top, inline && !short ? 17 : 0)
                VStack(alignment: .leading, spacing: 0) {
                    heading(short: short).padding(.horizontal, inset)
                    HStack(spacing: narrow ? 14 : 24) {
                        tab(.thoughts, L10n.text("我的笔记", "My thoughts"))
                        tab(.transcript, L10n.text("转写", "Transcript"))
                        tab(.summary, L10n.text("摘要", "Summary"))
                    }
                    .font(.system(size: narrow ? 13 : 14, weight: .semibold))
                    .frame(height: short ? 34 : 44)
                    .padding(.horizontal, inset).padding(.top, short ? 4 : inline ? 18 : 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .bottom) {
                        colors.line.frame(height: 1)
                            .padding(.horizontal, inline ? -max(0, (proxy.size.width - 784) / 2 - 12) : 0)
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        if let notice {
                            Text(notice).font(.system(size: 13)).foregroundStyle(colors.warning)
                                .textSelection(.enabled).lineLimit(4).help(notice).padding(.bottom, 10)
                        }
                        switch session.tab {
                        case .thoughts: thoughts
                        case .transcript:
                            transcriptTools.frame(height: short ? 38 : 48)
                                .padding(.horizontal, 12)
                                .background(colors.soft, in: RoundedRectangle(cornerRadius: 8))
                            MeetingTranscript(
                                session: session, colors: colors, query: finding ? query : "", short: short)
                        case .summary: MeetingSummary(session: session, colors: colors)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, inset).padding(.top, short ? 10 : 24)
                    footer(short: short).padding(.horizontal, inset)
                }
                .frame(maxWidth: inline ? 784 : .infinity)
                .frame(maxWidth: .infinity)
                .padding(.bottom, inline ? 20 : 0)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .buttonStyle(.plain).font(.system(size: 14))
        .foregroundStyle(colors.ink).background(colors.paper)
        .environment(\.locale, language.locale)
        .ignoresSafeArea(edges: navigation == nil ? .all : [])
    }

    private var titleBar: some View {
        let label = L10n.text("返回会议列表", "Back to Meetings")
        let export = MeetingExport(note: session.note)
        return HStack(spacing: 6) {
            Button(action: back) {
                Image(systemName: "chevron.left").frame(width: 32, height: 32)
                    .background(colors.fill, in: RoundedRectangle(cornerRadius: 8))
            }
            .help(label).accessibilityLabel(label).accessibilityIdentifier("meeting-back")
            Spacer(minLength: 0)
            if showFind && session.phase != .ended { findButton }
            Menu {
                Button(L10n.text("重命名", "Rename")) { renaming = true }
                if session.phase == .ended && showFind {
                    Button(L10n.text("搜索转写", "Find in transcript"), action: find)
                        .keyboardShortcut("f").disabled(!hasTranscript)
                }
                Divider()
                Button(L10n.text("复制整篇笔记", "Copy entire note")) { copied = CopyFeedback.copy(export.text) }
                    .disabled(!canExport)
                Button(L10n.text("复制我的笔记", "Copy My Thoughts")) { copied = CopyFeedback.copy(session.thoughts) }
                    .disabled(session.thoughts.isEmpty)
                Button(L10n.text("复制摘要", "Copy Summary")) { copied = CopyFeedback.copy(session.summary) }
                    .disabled(session.summary.isEmpty)
                if session.phase == .ended && session.hasSavedCopy {
                    Divider()
                    Button(role: .destructive) {
                        delete(session.note)
                    } label: {
                        Label(L10n.text("删除", "Delete"), systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 32).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.text("更多操作", "More actions")).accessibilityIdentifier("meeting-more")
            HStack(spacing: 0) {
                ShareLink(item: export, preview: SharePreview(Text(session.note.displayTitle))) {
                    Text(L10n.text("分享", "Share")).padding(.horizontal, 12)
                        .frame(height: 32).contentShape(Rectangle())
                }
                .accessibilityIdentifier("meeting-share")
                .disabled(!canExport)
                colors.paper.frame(width: 2, height: 32)
                if session.phase == .ended && session.hasSavedCopy {
                    let local = L10n.text("复制本机笔记链接（仅限这台 Mac）", "Copy local note link (this Mac only)")
                    Button {
                        copiedLink = CopyFeedback.copy(MeetingLink.url(for: session.note.id).absoluteString)
                    } label: {
                        Image(systemName: copiedLink ? "checkmark" : "link")
                            .frame(width: 36, height: 32).contentShape(Rectangle())
                    }
                    .copyConfirmation($copiedLink).help(local).accessibilityLabel(local)
                    .accessibilityIdentifier("meeting-copy-link")
                } else {
                    Button {
                        copied = CopyFeedback.copy(export.text)
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .frame(width: 36, height: 32).contentShape(Rectangle())
                    }
                    .disabled(!canExport)
                    .help(L10n.text("复制整篇笔记", "Copy entire note"))
                    .accessibilityLabel(L10n.text("复制整篇笔记", "Copy entire note"))
                }
            }
            .copyConfirmation($copied)
            .background(colors.fill, in: RoundedRectangle(cornerRadius: 8))
            if let navigation {
                actionButton(
                    "chevron.left", L10n.text("上一篇笔记", "Previous note"), "meeting-previous", navigation.previous)
                actionButton("chevron.right", L10n.text("下一篇笔记", "Next note"), "meeting-next", navigation.next)
                actionButton(
                    "macwindow.on.rectangle", L10n.text("在独立窗口打开笔记", "Open note in window"),
                    "meeting-detach", navigation.detach)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .buttonStyle(MeetingHoverStyle(fill: colors.ink.opacity(0.07)))
        // Only the detached window needs space for native controls.
        .padding(.leading, navigation == nil ? 84 : 0)
        .padding(.trailing, navigation == nil ? 12 : 0).frame(height: 54)
    }

    private func actionButton(_ icon: String, _ label: String, _ id: String, _ action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            Image(systemName: icon).font(.system(size: icon == "macwindow.on.rectangle" ? 14 : 11, weight: .medium))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .disabled(action == nil).opacity(action == nil ? 0.3 : 1)
        .help(label).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func heading(short: Bool) -> some View {
        let day = session.note.startedAt
        let date = day.formatted(.dateTime.year().month().day().locale(language.locale))
        let title = session.phase == .ended ? session.note.displayTitle : L10n.text("新笔记", "New note")
        return VStack(alignment: .leading, spacing: short ? 4 : 11) {
            TextField("", text: $session.title, axis: .vertical)
                .lineLimit(1...2)
                .textFieldStyle(.plain).focused($renaming).onSubmit { renaming = false }
                .background(alignment: .leading) {
                    if session.title.isEmpty {
                        Text(title).lineLimit(1).foregroundStyle(colors.muted)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .font(.system(size: short ? 24 : 30, weight: .semibold))
                .tracking(-0.7).fixedSize(horizontal: false, vertical: true).frame(minHeight: short ? 36 : 46)
                .help(session.note.displayTitle)
                .accessibilityLabel(L10n.text("笔记标题", "Note title")).accessibilityIdentifier("meeting-title")
            HStack(spacing: 8) {
                Text(Calendar.current.isDateInToday(day) ? L10n.text("今天", "Today") : date)
                    .font(.system(size: 12)).foregroundStyle(colors.muted)
                    .padding(.horizontal, 9).frame(height: short ? 22 : 26)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(colors.line)).fixedSize()
                if session.hasSavedCopy && (session.phase == .ended || session.phase == .recording) {
                    MeetingFolderChip(folders: folders, noteID: session.note.id, compact: false)
                }
            }
        }
        .padding(.top, short ? 2 : navigation == nil ? 18 : 0)
    }

    private func tab(_ tab: MeetingTab, _ title: String) -> some View {
        let selected = session.tab == tab
        return Button {
            session.tab = tab
        } label: {
            HStack(spacing: 6) {
                if tab == .transcript, session.phase == .recording {
                    MeetingWaveform(session: session)
                        .foregroundStyle(colors.accent)
                } else if tab == .summary {
                    if session.summaries.pending(session.note.id) != nil && !selected {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                    }
                }
                Text(title).lineLimit(1)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle())
            .foregroundStyle(selected ? colors.ink : colors.muted)
            .overlay(alignment: .bottom) { if selected { colors.ink.frame(height: 2) } }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("meeting-tab-\(tab)")
    }

    private var thoughts: some View {
        let title = L10n.text("写下你的想法…", "Write down your thoughts…")
        return TextEditor(text: $session.thoughts)
            .scrollContentBackground(.hidden).lineSpacing(5)
            .background(alignment: .topLeading) {
                if session.thoughts.isEmpty { Text(title).foregroundStyle(colors.muted).padding(.leading, 5) }
            }
            .padding(.leading, -5).padding(.bottom, 12).accessibilityLabel(title)
            .accessibilityIdentifier("meeting-thoughts")
    }

    private func find() {
        session.tab = .transcript
        finding = true
        searchFocused = true
    }

    private var findButton: some View {
        let label = L10n.text("搜索转写", "Find in transcript")
        return Button(action: find) {
            Image(systemName: "magnifyingglass").frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .help(label).accessibilityLabel(label)
        .accessibilityIdentifier("meeting-find")
        .keyboardShortcut("f", modifiers: .command).disabled(!hasTranscript)
    }

    private var transcriptTools: some View {
        HStack(spacing: 0) {
            if finding {
                TextField(L10n.text("搜索转写", "Find in transcript"), text: $query)
                    .textFieldStyle(.plain).focused($searchFocused).onAppear { searchFocused = true }
                    .accessibilityIdentifier("meeting-query")
                    .onExitCommand(perform: endSearch)
                Button(action: endSearch) {
                    Image(systemName: "xmark.circle.fill").frame(width: 32, height: 32)
                }
                .accessibilityIdentifier("meeting-close-find")
                .accessibilityLabel(L10n.text("关闭搜索", "Close search"))
            } else {
                Image(systemName: "clock").padding(.trailing, 8)
                if session.phase == .starting {
                    Text(L10n.text("正在开始…", "Starting…"))
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(session.elapsed(at: context.date)).monospacedDigit()
                            .font(.system(size: 12.5, weight: .medium))
                    }
                }
                Spacer(minLength: 0)
            }
            findButton
            Button {
                copiedTranscript = CopyFeedback.copy(session.note.transcript)
            } label: {
                Image(systemName: copiedTranscript ? "checkmark" : "doc.on.doc")
                    .frame(width: 30, height: 32).contentShape(Rectangle())
            }
            .copyConfirmation($copiedTranscript).disabled(!hasTranscript)
            .accessibilityIdentifier("meeting-copy-transcript")
            .help(L10n.text("复制转写", "Copy transcript"))
            .accessibilityLabel(L10n.text("复制转写", "Copy transcript"))
        }
        .foregroundStyle(colors.muted)
    }

    private func endSearch() {
        query = ""
        finding = false
    }

    @ViewBuilder private func footer(short: Bool) -> some View {
        if session.isLive {
            MeetingSharing(summaries: session.summaries, colors: colors)
            Button(action: session.stop) {
                HStack(spacing: 8) {
                    Image(systemName: "stop.fill").foregroundStyle(colors.stop)
                    Text(
                        session.phase == .stopping
                            ? L10n.text("正在停止…", "Stopping…") : L10n.text("停止录音", "Stop recording"))
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(colors.paper)
                .padding(.horizontal, 22).frame(height: short ? 34 : 42)
                .background(colors.ink, in: Capsule()).contentShape(Capsule())
            }
            .disabled(session.phase == .stopping)
            .accessibilityIdentifier("meeting-stop")
            .frame(maxWidth: .infinity)
            .padding(.top, short ? 6 : 12).padding(.bottom, short ? 10 : 20)
        } else if session.phase == .blocked {
            Button(L10n.text("重试", "Try again"), action: session.retry)
                .accessibilityIdentifier("meeting-retry")
                .padding(.horizontal, 20).frame(height: 36)
                .background(colors.fill, in: Capsule())
                .frame(maxWidth: .infinity).padding(.vertical, 12)
        }
    }
}

private struct MeetingWaveform: View {
    let session: MeetingSessionModel
    @ReduceMotion private var reduceMotion

    var body: some View {
        let level = reduceMotion ? 0.25 : session.level
        HStack(spacing: 1.5) {
            Capsule().frame(width: 2, height: 3 + 6 * level)
            Capsule().frame(width: 2, height: 6 + 7 * level)
            Capsule().frame(width: 2, height: 3 + 4 * level)
        }
        .frame(width: 11, height: 14).accessibilityHidden(true)
    }
}

struct MeetingHoverStyle: ButtonStyle {
    let fill: Color
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovered || configuration.isPressed ? fill : .clear, in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovered = $0 }
    }
}
