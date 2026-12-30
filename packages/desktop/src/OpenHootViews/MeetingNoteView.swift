import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct MeetingNoteColors {
    let scheme: ColorScheme

    func color(_ light: Int, _ dark: Int) -> Color {
        let rgb = scheme == .light ? light : dark
        return Color(
            red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255)
    }

    var paper: Color { color(0xfbfbfa, 0x202020) }
    var ink: Color { color(0x1b1b1b, 0xf6f4f1) }
    var muted: Color { color(0x716f6b, 0xb9b6b0) }
    var line: Color { color(0xefebe4, 0x403d39) }
    var soft: Color { color(0xf6f4f1, 0x302e2b) }
}

/// Format the transcript only on an explicit copy or share, never on each draft update.
private struct MeetingExport: Transferable {
    let note: MeetingNote

    var text: String {
        [note.title, note.thoughts, note.transcript]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
    }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (value: MeetingExport) in value.text })
    }
}

struct MeetingNoteView: View {
    @Bindable var session: MeetingSessionModel
    let back: () -> Void
    @AppStorage(AppPreferences.languageKey) private var language = AppPreferences.systemLanguage()
    @Environment(\.colorScheme) private var scheme
    @FocusState private var renaming: Bool
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var finding = false
    @State private var copied = false
    @State private var copiedTranscript = false

    private var colors: MeetingNoteColors { MeetingNoteColors(scheme: scheme) }
    private var hasTranscript: Bool { !session.note.turns.isEmpty }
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
            VStack(alignment: .leading, spacing: 0) {
                titleBar
                heading(short: short).padding(.horizontal, inset)
                HStack(spacing: narrow ? 14 : 24) {
                    tab(.thoughts, L10n.text("我的笔记", "My thoughts"))
                    tab(.transcript, L10n.text("转写", "Transcript"))
                    tab(.summary, L10n.text("摘要", "Summary"))
                }
                .font(.system(size: narrow ? 13 : 14, weight: .semibold))
                .frame(height: short ? 34 : 44)
                .padding(.horizontal, inset).padding(.top, short ? 4 : 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .bottom) { colors.line.frame(height: 1) }

                VStack(alignment: .leading, spacing: 0) {
                    if let notice {
                        Text(notice).font(.system(size: 13)).foregroundStyle(colors.color(0x9e4a00, 0xffb570))
                            .textSelection(.enabled).lineLimit(4).help(notice).padding(.bottom, 10)
                    }
                    switch session.tab {
                    case .thoughts: thoughts
                    case .transcript:
                        transcriptTools.frame(height: short ? 38 : 48)
                            .padding(.horizontal, 12)
                            .background(colors.soft, in: RoundedRectangle(cornerRadius: 8))
                        MeetingTranscript(session: session, colors: colors, query: finding ? query : "", short: short)
                    case .summary: summary
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, inset).padding(.top, short ? 10 : 24)
                footer(short: short).padding(.horizontal, inset)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .buttonStyle(.plain).font(.system(size: 14))
        .foregroundStyle(colors.ink).background(colors.paper)
        .environment(\.locale, language.locale).ignoresSafeArea()
    }

    private var titleBar: some View {
        let label = L10n.text("返回会议列表", "Back to Meetings")
        let export = MeetingExport(note: session.note)
        return HStack(spacing: 6) {
            Button(action: back) {
                Image(systemName: "chevron.left").frame(width: 32, height: 32)
                    .background(colors.line, in: RoundedRectangle(cornerRadius: 8))
            }
            .help(label).accessibilityLabel(label).accessibilityIdentifier("meeting-back")
            Spacer(minLength: 0)
            if session.tab != .transcript { findButton }
            Menu {
                Button(L10n.text("重命名", "Rename")) { renaming = true }
                Divider()
                Button(L10n.text("复制我的笔记", "Copy My Thoughts")) { copied = CopyFeedback.copy(session.thoughts) }
                    .disabled(session.thoughts.isEmpty)
                Button(L10n.text("复制摘要", "Copy Summary")) { copied = CopyFeedback.copy(session.note.summary) }
                    .disabled(session.thoughts.isEmpty && !session.note.turns.contains(where: \.isFinal))
            } label: {
                Image(systemName: "ellipsis").frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.text("更多操作", "More actions"))
            HStack(spacing: 0) {
                ShareLink(item: export, preview: SharePreview(Text(session.note.displayTitle))) {
                    Text(L10n.text("分享", "Share")).padding(.horizontal, 12)
                        .frame(height: 32).contentShape(Rectangle())
                }
                colors.paper.frame(width: 2, height: 32)
                Button {
                    copied = CopyFeedback.copy(export.text)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .frame(width: 36, height: 32).contentShape(Rectangle())
                }
                .copyConfirmation($copied)
                .help(L10n.text("复制整篇笔记", "Copy entire note"))
                .accessibilityLabel(L10n.text("复制整篇笔记", "Copy entire note"))
            }
            .background(colors.line, in: RoundedRectangle(cornerRadius: 8))
            .disabled(!hasTranscript && session.thoughts.isEmpty && session.title.isEmpty)
        }
        .font(.system(size: 14, weight: .semibold))
        // Leave the native window controls and the title bar drag area intact.
        .padding(.leading, 84).padding(.trailing, 12).frame(height: 54)
    }

    private func heading(short: Bool) -> some View {
        let day = session.note.startedAt
        let date = day.formatted(.dateTime.year().month().day().locale(language.locale))
        let title = session.phase == .ended ? session.note.displayTitle : L10n.text("新笔记", "New note")
        return VStack(alignment: .leading, spacing: short ? 4 : 11) {
            TextField("", text: $session.title)
                .textFieldStyle(.plain).focused($renaming).onSubmit { renaming = false }
                .background(alignment: .leading) {
                    if session.title.isEmpty {
                        Text(title).lineLimit(1).foregroundStyle(colors.color(0xa09d99, 0xb4b0ac))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .font(.custom("Baskerville", fixedSize: short ? 28 : 35))
                .tracking(-1).frame(height: short ? 36 : 46)
                .accessibilityLabel(L10n.text("笔记标题", "Note title")).accessibilityIdentifier("meeting-title")
            Text(Calendar.current.isDateInToday(day) ? L10n.text("今天", "Today") : date)
                .font(.system(size: 12)).foregroundStyle(colors.ink.opacity(0.8))
                .padding(.horizontal, 9).frame(height: short ? 22 : 26)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(colors.line))
        }
        .padding(.top, short ? 2 : 18)
    }

    private func tab(_ tab: MeetingTab, _ title: String) -> some View {
        let selected = session.tab == tab
        return Button {
            session.tab = tab
        } label: {
            HStack(spacing: 6) {
                if tab == .transcript, session.phase == .recording {
                    MeetingWaveform(session: session)
                        .foregroundStyle(colors.color(0x00b980, 0x54e7ae))
                } else if tab == .summary {
                    Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                }
                Text(title).lineLimit(1)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle())
            .foregroundStyle(colors.ink.opacity(selected ? 1 : 0.76))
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

    private var summary: some View {
        let excerpts = session.note.summary
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("本地摘录", "Selected excerpts")).fontWeight(.semibold)
                if excerpts.isEmpty {
                    Text(L10n.text("有转写或笔记后，这里会显示摘录。", "Excerpts will appear as you speak or take notes."))
                        .foregroundStyle(colors.muted)
                } else {
                    Text(excerpts).lineSpacing(6).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 16)
        }
    }

    private var findButton: some View {
        let label = L10n.text("搜索转写", "Find in transcript")
        return Button {
            session.tab = .transcript
            finding = true
            searchFocused = true
        } label: {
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
            Button(action: session.stop) {
                HStack(spacing: 8) {
                    Image(systemName: "stop.fill").foregroundStyle(colors.color(0xff766c, 0xb32626))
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
                .background(colors.line, in: Capsule())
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
