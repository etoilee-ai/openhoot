import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct MeetingSharing: View {
    let summaries: MeetingSummaries
    let colors: MeetingNoteColors

    var body: some View {
        if let agent = summaries.agent, !summaries.recording || agent == summaries.automaticAgent {
            let name = AgentSetup.name(agent)
            Text(
                L10n.text(
                    "停止后，\(name) 会用转写和「我的笔记」补全空标题，满 1 分钟还会生成摘要。文字可能发往云端。",
                    "After you stop, \(name) uses the transcript and My thoughts to fill a blank title and summarize meetings of at least 1 minute. It may send this text to the cloud."
                )
            )
            .font(.system(size: 12)).foregroundStyle(colors.muted).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            .accessibilityIdentifier("meeting-sharing")
        }
    }
}

struct MeetingSummary: View {
    @Bindable var session: MeetingSessionModel
    let colors: MeetingNoteColors
    @State private var copied = false
    @State private var searching = false
    @State private var query = ""
    @State private var selection: TextSelection?
    @FocusState private var inSearch: Bool

    var body: some View {
        if session.phase != .ended {
            if let agent = session.summaries.agent, session.summaries.automaticAgent == agent {
                Text(
                    L10n.text(
                        "会议满 1 分钟，停止录音后会自动生成摘要。不满 1 分钟可以手动生成。",
                        "Meetings lasting at least 1 minute get a summary automatically after you stop. For shorter meetings, generate one manually."
                    )
                )
                .foregroundStyle(colors.muted).lineSpacing(4)
                .accessibilityIdentifier("meeting-after-stop")
            } else if session.summaries.agent == nil {
                MeetingSummaryActions.unavailable.foregroundStyle(colors.muted)
                    .accessibilityIdentifier("meeting-summary-unavailable")
            } else {
                Text(L10n.text("录音结束后可以手动生成摘要。", "You can generate a summary after recording stops."))
                    .foregroundStyle(colors.muted)
            }
        } else {
            let pending = session.summaries.pending(session.note.id) != nil
            let actions = MeetingSummaryActions(
                note: session.note, summaries: session.summaries, colors: colors, compact: true
            ) { confirmed in
                session.summaries.generate(session, replaceEdits: confirmed)
            }
            let notice = !session.summary.isEmpty && !pending && !searching ? actions.privacyNotice : nil
            if session.summary.isEmpty {
                actions.padding(.bottom, 14)
            } else {
                readBar(actions, pending: pending)
                if !pending && !searching {
                    if actions.retry {
                        MeetingSummaryActions.retryMessage.foregroundStyle(colors.muted).padding(.top, 6)
                    }
                    if let notice { notice.foregroundStyle(colors.muted).padding(.top, 6) }
                }
            }
            if session.note.summary != nil {
                if pending {
                    ScrollView {
                        Text(session.summary).lineSpacing(10).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, 28)
                } else {
                    TextEditor(text: $session.summary, selection: $selection)
                        .scrollContentBackground(.hidden).lineSpacing(10)
                        .padding(.top, session.summary.isEmpty ? 0 : notice == nil ? 28 : 16)
                        .padding(.bottom, 12)
                        .accessibilityLabel(L10n.text("摘要", "Summary"))
                        .accessibilityIdentifier("meeting-summary-body")
                        .onDisappear {
                            selection = nil
                            closeSearch()
                        }
                }
            }
        }
    }

    private var minutes: Int {
        let text = session.summary
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) {
            _, _, _, _ in words += 1
        }
        return max(1, (words + 199) / 200)
    }

    private func readBar(_ actions: MeetingSummaryActions, pending: Bool) -> some View {
        let find = L10n.text("搜索摘要", "Find in summary")
        let copy = L10n.text("复制摘要", "Copy Summary")
        return HStack(spacing: 4) {
            if searching {
                Image(systemName: "magnifyingglass")
                TextField(find, text: $query)
                    .textFieldStyle(.plain).foregroundStyle(colors.ink).focused($inSearch)
                    .onAppear { inSearch = true }
                    .onChange(of: query) { selectMatch(fromStart: true) }
                    .onSubmit { selectMatch() }.onExitCommand(perform: closeSearch)
                let matches = Self.match(query, in: session.summary) != nil
                if !query.isEmpty && !matches {
                    Text(L10n.text("无匹配", "No matches")).font(.caption)
                }
                Button {
                    selectMatch(backwards: true)
                } label: {
                    Image(systemName: "chevron.up").frame(width: 28, height: 30)
                }
                .disabled(!matches).accessibilityLabel(L10n.text("上一个匹配项", "Previous match"))
                Button {
                    selectMatch()
                } label: {
                    Image(systemName: "chevron.down").frame(width: 28, height: 30)
                }
                .disabled(!matches).accessibilityLabel(L10n.text("下一个匹配项", "Next match"))
                .accessibilityIdentifier("meeting-summary-next")
                Button(action: closeSearch) { Image(systemName: "xmark.circle.fill").frame(width: 28, height: 30) }
                    .accessibilityLabel(L10n.text("关闭搜索", "Close search"))
                    .accessibilityIdentifier("meeting-close-summary-search")
            } else {
                let time = minutes
                Label(L10n.text("约 \(time) 分钟读完", "\(time) MIN READ"), systemImage: "lightbulb")
                    .font(.system(size: 12, weight: .medium)).tracking(0.8)
                    .accessibilityIdentifier("meeting-read-time")
                Spacer(minLength: 0)
                Button {
                    searching = true
                } label: {
                    Image(systemName: "magnifyingglass").frame(width: 30, height: 30)
                }
                .disabled(pending).keyboardShortcut("f").help(find).accessibilityLabel(find)
                .accessibilityIdentifier("meeting-find-summary")
                actions
                Button {
                    copied = CopyFeedback.copy(session.summary)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .copyConfirmation($copied).help(copy).accessibilityLabel(copy)
                .accessibilityIdentifier("meeting-copy-summary")
            }
        }
        .buttonStyle(MeetingHoverStyle(fill: colors.line))
        .foregroundStyle(colors.muted).frame(height: 48)
        .padding(.leading, 14).padding(.trailing, 8)
        .background(colors.soft, in: RoundedRectangle(cornerRadius: 8))
    }

    private func closeSearch() {
        query = ""
        searching = false
    }

    private func selectMatch(fromStart: Bool = false, backwards: Bool = false) {
        var current: Range<String.Index>?
        if !fromStart, case .selection(let range) = selection?.indices { current = range }
        let result = Self.match(query, in: session.summary, from: current, backwards: backwards)
        selection = result.map(TextSelection.init(range:))
    }

    static func match(
        _ query: String, in text: String, from current: Range<String.Index>? = nil,
        backwards: Bool = false
    ) -> Range<String.Index>? {
        guard !query.isEmpty else { return nil }
        let options: String.CompareOptions = backwards ? [.caseInsensitive, .backwards] : .caseInsensitive
        if let current, current.upperBound <= text.endIndex {
            let search = backwards ? text.startIndex..<current.lowerBound : current.upperBound..<text.endIndex
            if let match = text.range(of: query, options: options, range: search) { return match }
        }
        return text.range(of: query, options: options)
    }
}

struct MeetingSummaryActions: View {
    let note: MeetingNote
    let summaries: MeetingSummaries
    let colors: MeetingNoteColors
    let generate: (Bool) -> Void
    private let inBar: Bool
    private let problem: String?
    @State private var confirming = false

    init(
        note: MeetingNote, summaries: MeetingSummaries, colors: MeetingNoteColors,
        compact: Bool = false, generate: @escaping (Bool) -> Void
    ) {
        self.note = note
        self.summaries = summaries
        self.colors = colors
        self.generate = generate
        inBar = compact && note.summary?.isEmpty == false
        problem = summaries.agent == nil || summaries.recording ? nil : note.generationProblem
    }

    static var unavailable: Text {
        Text(
            L10n.text(
                "暂时无法生成摘要。请在「设置 → AI 模型」中连接 AI 订阅，并在「任务执行」中选择已连接的助手。",
                "Summary generation is unavailable. In Settings → AI models, connect an AI subscription and select it under Agent tasks."
            )
        )
    }

    fileprivate var retry: Bool { summaries.failures[note.id] == .summary }
    private var existing: Bool { note.summary?.isEmpty == false }
    private var action: String {
        if retry { return L10n.text("重试", "Retry") }
        return existing ? L10n.text("重新生成", "Regenerate") : L10n.text("生成摘要", "Generate summary")
    }

    fileprivate var privacyNotice: Text? {
        guard let agent = summaries.agent, !summaries.recording, problem == nil else { return nil }
        let name = AgentSetup.name(agent)
        return Text(
            L10n.text(
                "\(name) 可能会将转写和「我的笔记」发往云端。",
                "\(name) may send the transcript and My thoughts to the cloud."
            )
        ).font(.system(size: 12))
    }

    fileprivate static var retryMessage: Text {
        Text(L10n.text("生成未完成，请重试。", "Generation didn’t finish. Try again."))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if summaries.recording {
                message(Text(L10n.text("录音结束后可生成摘要。", "Generate a summary after recording stops.")))
            } else if summaries.pending(note.id) != nil {
                let status =
                    summaries.generatingSummary(note.id)
                    ? L10n.text("正在生成摘要…", "Generating summary…")
                    : L10n.text("正在生成标题…", "Generating title…")
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if !inBar { Text(status) }
                }
                .accessibilityElement(children: .combine).accessibilityLabel(status)
                .accessibilityIdentifier("meeting-summary-progress")
            } else if summaries.agent != nil {
                if let problem {
                    message(Text(problem))
                } else {
                    if !inBar && retry {
                        Self.retryMessage
                    } else if !inBar, summaries.failures[note.id] == .title, note.title.isEmpty {
                        Text(
                            L10n.text(
                                "标题生成失败。生成摘要时会再试一次。",
                                "No title was generated. Generating a summary will retry the title."))
                    }
                    Button {
                        if note.summaryEdited == true { confirming = true } else { generate(false) }
                    } label: {
                        if inBar {
                            Image(systemName: "arrow.clockwise").frame(width: 30, height: 30)
                                .accessibilityLabel(action).help(action)
                        } else {
                            Label(action, systemImage: retry || existing ? "arrow.clockwise" : "sparkle")
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(colors.ink)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(colors.line, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .disabled(summaries.busy)
                    .onChange(of: note) { confirming = false }
                    .onChange(of: summaries.agent) { confirming = false }
                    .accessibilityIdentifier(
                        retry ? "meeting-retry-summary" : existing ? "meeting-regenerate" : "meeting-generate"
                    )
                    .alert(L10n.text("替换编辑过的摘要？", "Replace your edited summary?"), isPresented: $confirming) {
                        Button(L10n.text("取消", "Cancel"), role: .cancel) {}
                        Button(L10n.text("替换", "Replace"), role: .destructive) { generate(true) }
                    } message: {
                        Text(
                            L10n.text(
                                "生成成功后，现有修改将被替换。", "A new summary will replace your edits if generation succeeds."))
                    }
                    if !inBar { privacyNotice }
                }
            } else {
                message(Self.unavailable).accessibilityIdentifier("meeting-summary-unavailable")
            }
        }
        .foregroundStyle(colors.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func message(_ text: Text) -> some View {
        if inBar {
            Image(systemName: "info.circle").frame(width: 30, height: 30)
                .help(text).accessibilityLabel(text)
        } else {
            text
        }
    }
}
