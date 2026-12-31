import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// One record in full: its text, what polish changed, the words as spoken, its recording and what can
/// be done with it. A part shows only when the record kept it.
struct OpenHootHistoryDetail: View {
    let entry: OpenHootHistory.Entry
    let side: CGFloat
    let narrow: Bool
    let capturing: Bool
    let recordActions: RecordActions
    /// The task to delete with this entry, when it is the entry's only one.
    let task: TaskSnapshot?
    let dictionary: ProofreadingDictionary
    let player: RecordingPlayer
    let recording: URL?
    let openTask: (String) -> Void
    /// Words to mark in the text.
    var highlight = ""
    @State var view = Reading.result
    @State private var shape: DictationRecordings.Shape?
    @AppStorage(AppPreferences.recordingRetentionKey) private var retention = RecordingRetention.week
    @Environment(\.locale) private var locale

    enum Reading: CaseIterable { case result, changes, spoken }

    var body: some View {
        let changes = Self.changes(entry)
        VStack(alignment: .leading, spacing: 0) {
            heading(changes).padding(.trailing, side)
            ScrollView {
                VStack(alignment: .leading, spacing: MainTheme.rowInset) {
                    words(changes)
                    if let meta = Self.meta(entry, changes: changes, retention: retention, locale: locale) {
                        Text(meta).font(.system(size: 13)).monospacedDigit().foregroundStyle(MainTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, MainTheme.controlGap).padding(.trailing, side).padding(.bottom, MainTheme.pageBottom)
                .background { HistoryScrollBar() }
            }
            .scrollBounceBehavior(.basedOnSize)
            .overlay(alignment: .bottom) {
                // Long words fade out before the line instead of being cut by it.
                LinearGradient(
                    colors: [MainTheme.panel.opacity(0), MainTheme.panel], startPoint: .top, endPoint: .bottom
                )
                .frame(height: 32).padding(.trailing, side)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            if let recording, let shape {
                RecordingPlayerBar(
                    player: player, url: recording, shape: shape, enabled: !capturing
                )
                .padding(.trailing, side).padding(.bottom, MainTheme.cardInset)
            }
            actions
        }
        .padding(.leading, MainTheme.sectionGap)
        .task(id: recording) { shape = await Self.loadShape(recording) }
    }

    private static func loadShape(_ url: URL?) async -> DictationRecordings.Shape? {
        guard let url else { return nil }
        return await DictationRecordings.shape(of: url)
    }

    // MARK: Heading

    private func heading(_ changes: TextChanges?) -> some View {
        HStack(spacing: MainTheme.controlGap) {
            if let changes {
                HStack(spacing: MainTheme.cardInset) {
                    ForEach(Reading.allCases, id: \.self) { tab($0, changes) }
                }
            } else {
                Text(OpenHootHistoryView.kind(entry))
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if !narrow, let app = entry.input?.app { Text(InstalledApp(bundleID: app).name + " · ") }
                TaskStartTime(startedAt: entry.at)
                if let seconds = entry.input?.seconds, seconds >= 1 { Text(" · " + RecordingPlayerBar.time(seconds)) }
            }
            .monospacedDigit().lineLimit(1)
        }
        .font(.system(size: 14)).foregroundStyle(MainTheme.muted).frame(height: 44)
    }

    private func tab(_ reading: Reading, _ changes: TextChanges) -> some View {
        let title =
            switch reading {
            case .result: L10n.text("整理后", "Polished")
            case .changes:
                L10n.text("改动", "Changes") + (changes.changes > 0 && !changes.blocks ? " \(changes.changes)" : "")
            case .spoken: L10n.text("原话", "As spoken")
            }
        return MainTab(title: title, selected: view == reading) { view = reading }
    }

    // MARK: Words

    @ViewBuilder private func words(_ changes: TextChanges?) -> some View {
        if let changes, let spoken = entry.input?.spoken, view != .result {
            if view == .spoken {
                text(AttributedString(spoken))
            } else if changes.blocks {
                // Too much changed to read inline.
                VStack(alignment: .leading, spacing: MainTheme.sectionGap) {
                    part(L10n.text("原话", "As spoken"), spoken, MainTheme.muted)
                    part(L10n.text("整理后", "Polished"), entry.said, MainTheme.text)
                }
            } else {
                text(Self.marked(changes))
            }
        } else {
            text(AttributedString(entry.said))
        }
    }

    private func part(_ title: String, _ words: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            text(AttributedString(words)).foregroundStyle(color)
        }
    }

    private func text(_ words: AttributedString) -> some View {
        // Every view of a record keeps one size, set by its longer text.
        let size = min(
            Self.size(entry.said, narrow: narrow), Self.size(entry.input?.spoken ?? "", narrow: narrow))
        return Text(highlighted(words, highlight, size: size)).font(.system(size: size, weight: .medium))
            .tracking(size >= 24 ? -0.5 : 0).lineSpacing(6)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A sentence or two reads large; a long dictation reads as a page. A Han character is about as
    /// wide as two letters.
    static func size(_ text: String, narrow: Bool) -> CGFloat {
        let length = text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) }
        return length <= 160 ? (narrow ? 24 : 28) : length <= 480 ? 20 : 16
    }

    static func marked(_ changes: TextChanges) -> AttributedString {
        var result = AttributedString()
        let segments = changes.segments
        for (index, segment) in segments.enumerated() {
            let next = index + 1 < segments.count ? segments[index + 1] : nil
            // The line stops before a trailing space, and a mark follows its word without one.
            let trailing = segment.text.reversed().prefix(while: \.isWhitespace).count
            var words = AttributedString(String(segment.text.dropLast(trailing)))
            switch segment.kind {
            case .same: break
            case .removed:
                words.foregroundColor = MainTheme.muted
                words.strikethroughStyle = Text.LineStyle(pattern: .solid, color: MainTheme.muted)
            case .inserted: words.underlineStyle = Text.LineStyle(pattern: .solid, color: MainTheme.text)
            }
            result += words
            let mark = next.map { $0.kind != .same && $0.text.first?.isPunctuation == true } ?? false
            if !mark {
                result += AttributedString(String(segment.text.suffix(trailing)))
            }
            // A hair of space tells the words taken out from the ones that replaced them.
            if segment.kind == .removed, next?.kind == .inserted, mark || trailing == 0 {
                result += AttributedString("\u{2009}")
            }
        }
        return result
    }

    // MARK: What the record holds

    private static var compared: (id: String, spoken: String, text: String, changes: TextChanges)?

    /// Nil when nothing but spacing changed, or the record kept no original words.
    static func changes(_ entry: OpenHootHistory.Entry) -> TextChanges? {
        guard let spoken = entry.input?.spoken else { return nil }
        if let compared, compared.id == entry.id, compared.spoken == spoken, compared.text == entry.said {
            return compared.changes.differs ? compared.changes : nil
        }
        let changes = TextChanges(transcript: spoken, text: entry.said)
        compared = (entry.id, spoken, entry.said, changes)
        return changes.differs ? changes : nil
    }

    static func meta(
        _ entry: OpenHootHistory.Entry, changes: TextChanges?, retention: RecordingRetention, locale: Locale
    ) -> String? {
        guard let input = entry.input else { return nil }
        let words = OpenHootInputTally.count(entry.said)
        var parts = [L10n.text("\(words) 字", words == 1 ? "1 word" : "\(words) words")]
        if let changes, !changes.blocks {
            let count = changes.changes
            parts.append(
                count == 0
                    ? L10n.text("只改了标点", "Punctuation only")
                    : L10n.text("\(count) 处改动", count == 1 ? "1 change" : "\(count) changes"))
        }
        if input.recorded == true {
            if let kept = retention.recordings {
                let until = Date(timeIntervalSince1970: input.at / 1000 + kept)
                let day = until.formatted(.dateTime.month(.abbreviated).day().locale(locale))
                parts.append(L10n.text("录音保留到 \(day)", "Recording kept until \(day)"))
            } else {
                parts.append(L10n.text("录音一直保留", "Recording kept until you delete it"))
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: MainTheme.cardInset) {
            CopyTextButton(
                text: view == .spoken ? entry.input?.spoken ?? entry.said : entry.said,
                title: L10n.text("复制", "Copy"), primary: true)
            Group {
                if entry.kind == .task {
                    Button(L10n.text("查看任务", "View task")) { openTask(entry.id) }
                } else {
                    AddToDictionaryButton(dictionary: dictionary)
                }
                Button(L10n.text("报告问题…", "Report a problem…")) { recordActions.dialog = .reportProblem }
                if let delete = Self.deletion(entry, task: task, actions: recordActions) {
                    Button(L10n.text("删除", "Delete"), action: delete)
                }
            }
            .buttonStyle(QuietActionStyle())
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: MainTheme.actionBarHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(MainTheme.line).frame(height: 1).accessibilityHidden(true)
        }
        .padding(.trailing, side)
    }

    /// Asks first. Nil for a task that still runs or shares its words with another task.
    static func deletion(
        _ entry: OpenHootHistory.Entry, task: TaskSnapshot?, actions: RecordActions
    ) -> (() -> Void)? {
        if entry.kind == .input { return { actions.dialog = .deleteDictation(id: entry.id) } }
        guard let task, actions.canDelete(task) else { return nil }
        return { actions.requestDelete(task) }
    }
}

/// The page's secondary actions: words alone, darker under the pointer.
private struct QuietActionStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .medium))
            .foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .frame(height: 34).contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Adds a spelling without leaving the dictation it was misheard in.
private struct AddToDictionaryButton: View {
    let dictionary: ProofreadingDictionary
    @State private var open = false
    @State private var added = false

    var body: some View {
        Button(added ? L10n.text("已加入词典", "Added") : L10n.text("加入词典…", "Add to Dictionary…")) { open = true }
            .copyConfirmation($added)
            .popover(isPresented: $open, arrowEdge: .top) {
                AddToDictionaryForm(dictionary: dictionary) {
                    open = false
                    added = true
                    CopyFeedback.announce(L10n.text("已加入词典", "Added to Dictionary"))
                }
                .environment(\.colorScheme, .light)
            }
    }
}

struct AddToDictionaryForm: View {
    let dictionary: ProofreadingDictionary
    let done: () -> Void
    @State private var term = ""
    @State private var issue: String?
    @FocusState private var writing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L10n.text("正确的写法", "The right spelling"), text: $term)
                .textFieldStyle(.plain).font(.system(size: 15, weight: .medium)).focused($writing)
                .frame(height: 34)
                .overlay(alignment: .bottom) { Rectangle().fill(MainTheme.text).frame(height: 1) }
                .onChange(of: term) { issue = nil }
                .onSubmit(save)
            Text(issue ?? L10n.text("按回车加入词典", "Press Return to add"))
                .font(.system(size: 13)).foregroundStyle(issue == nil ? MainTheme.muted : MainTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MainTheme.rowInset).frame(width: 280)
        .foregroundStyle(MainTheme.text)
        .onAppear { writing = true }
    }

    private func save() {
        do {
            try dictionary.save(.init(term: term, enabled: true))
            done()
        } catch {
            issue = error.message.text(in: AppPreferences.language())
        }
    }
}
