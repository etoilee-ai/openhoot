import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The recording of the open entry.
struct HistoryRecording: Equatable {
    let entry: String
    /// The day it is deleted.
    let keptUntil: Date?
    let playable: Bool
}

/// The open entry: its text as it was typed, as it was spoken and what changed between them.
struct HistoryDetail: View {
    let entry: OpenHootHistory.Entry
    /// What was searched for.
    let words: String
    let now: Date
    let recording: HistoryRecording?
    let player: RecordingPlayer
    let dictionary: DictationDictionary
    /// ⌘C copies the entry only while the list has the keyboard; elsewhere it copies the selection.
    let copyKey: Bool
    let openTask: (String) -> Void
    let delete: () -> Void
    @State private var changes: DictationChanges?
    @State private var version = HistoryVersion.polished
    @State private var copied = false
    @State private var adding = false

    /// Up to this many characters, comparing takes no noticeable time.
    private static let short = 2_000

    private struct Texts: Equatable {
        let spoken: String?
        let said: String
        var short: Bool { (spoken?.utf8.count ?? 0) + said.utf8.count <= HistoryDetail.short }
        var changes: DictationChanges? { spoken.map { DictationChanges(spoken: $0, text: said) } }
    }

    var body: some View {
        let texts = Texts(spoken: entry.spoken, said: entry.said)
        VStack(alignment: .leading, spacing: 0) {
            heading.frame(height: 28)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HistoryWords(entry: entry, changes: changes, version: version, words: words)
                    Text(note).font(.system(size: 13)).monospacedDigit().foregroundStyle(MainTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.vertical, 24).padding(.trailing, Self.scrollBar)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            // A scroll bar belongs in the page's margin, not on the text.
            .padding(.trailing, -Self.scrollBar)
            if recording?.playable == true {
                HistoryPlayer(player: player).padding(.bottom, 20)
            }
            Hairline()
            actions.frame(height: 70)
        }
        .onChange(of: texts, initial: true) {
            changes = texts.short ? texts.changes : nil
            version = .polished
        }
        .task(id: texts) {
            guard !texts.short else { return }
            let changes = await Task.detached(priority: .userInitiated) { texts.changes }.value
            if !Task.isCancelled { self.changes = changes }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("打开的记录", "Selected entry"))
    }

    private static let scrollBar: CGFloat = 24

    // MARK: Heading

    private var heading: some View {
        HStack(spacing: 16) {
            if let changes, changes.changed {
                WordTabs(
                    L10n.text("版本", "Version"),
                    options: [
                        (.polished, L10n.text("润色后", "Polished")),
                        (.changes, L10n.text("改动", "Changes") + (changes.count > 0 ? " \(changes.count)" : "")),
                        (.spoken, L10n.text("原话", "As spoken")),
                    ], selection: version
                ) { version = $0 }
            }
            // The app gives way first where the window is narrow.
            ViewThatFits(in: .horizontal) {
                Text(place(withApp: true))
                Text(place(withApp: false))
            }
            .font(.system(size: 14)).monospacedDigit().foregroundStyle(MainTheme.muted).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: changes?.changed == true ? .trailing : .leading)
        }
    }

    private func place(withApp: Bool) -> String {
        let when = "\(HistoryDate.name(entry.date, now: now)) \(PageText.time(entry.date))"
        let length = entry.seconds.map { OpenHootHistory.clock(max(1, $0)) }
        return [withApp ? entry.place : nil, when, length].compactMap(\.self).joined(separator: " · ")
    }

    private var note: String {
        var parts = [PageText.words(OpenHootInputTally.count(entry.said))]
        if entry.assistant { parts.append(L10n.text("由语音助手撰写", "Written by Voice Assistant")) }
        if entry.textOnly {
            parts.append(
                L10n.text("这个版本之前保存的，只留下了文字和时间", "Saved before this version, so only the text and time were kept"))
        }
        if let count = changes?.count, count > 0 {
            parts.append(L10n.text("\(count) 处改动", count == 1 ? "1 change" : "\(count) changes"))
        }
        if let recording {
            if !recording.playable {
                parts.append(L10n.text("录音无法播放", "The recording can’t be played"))
            } else if let day = recording.keptUntil.map({ PageText.day($0, now: now) }) {
                parts.append(L10n.text("录音保留到 \(day)", "Recording kept until \(day)"))
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 20) {
            Button(copied ? CopyFeedback.confirmation : L10n.text("复制", "Copy")) {
                copied = CopyFeedback.copy(shown)
            }
            .buttonStyle(PageButtonStyle(primary: true)).copyConfirmation($copied)
            .keyboardShortcut(copyKey ? KeyboardShortcut("c") : nil)
            .help(L10n.text("复制（⌘C）", "Copy (⌘C)"))
            .accessibilityIdentifier("history.copy")
            if entry.kind == .task {
                word(L10n.text("查看任务", "View task")) { openTask(entry.id) }
                    .accessibilityIdentifier("history.task")
            }
            word(L10n.text("加入词典…", "Add to Dictionary…")) { adding = true }
                .help(
                    L10n.text("加一个词，写成它该有的样子，下次就不会错", "Add a word as it should be written, so it’s right next time")
                )
                .popover(isPresented: $adding, arrowEdge: .top) { HistoryAddWord(dictionary: dictionary) }
                .accessibilityIdentifier("history.addWord")
            // A spoken task is deleted on its own page, with its result.
            if entry.kind == .input {
                word(L10n.text("删除", "Delete"), action: delete)
                    .help(L10n.text("删除（⌫）", "Delete (⌫)"))
                    .accessibilityIdentifier("history.delete")
            }
        }
    }

    /// The text of the version on show. The changes stand for the final text.
    private var shown: String { version == .spoken ? entry.spoken ?? entry.said : entry.said }

    private func word(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(height: 34).fixedSize() }.buttonStyle(PlainWordStyle())
    }
}

/// Teaches the dictionary a word that came out wrong, without leaving the entry.
struct HistoryAddWord: View {
    let dictionary: DictationDictionary
    @State private var word = ""
    @State private var heard = ""
    @State private var message: AppText?
    @FocusState private var focus: Field?

    private enum Field {
        case word
        case heard
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("加入词典", "Add to Dictionary")).font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(
                L10n.text(
                    "填一个名字或词该有的写法，以及它被听成了什么。",
                    "Type a name or term as it should be written, and what it was heard as.")
            )
            .foregroundStyle(MainTheme.muted).fixedSize(horizontal: false, vertical: true)
            field(L10n.text("词", "Word"), text: $word, .word)
            field(L10n.text("被听成（选填）", "Heard as (optional)"), text: $heard, .heard)
            if let message { Text(message.text).foregroundStyle(MainTheme.muted) }
        }
        .font(.system(size: 13)).foregroundStyle(MainTheme.text)
        .padding(16).frame(width: 300)
        .background(MainTheme.panel)
        .environment(\.colorScheme, .light)
        .onAppear { focus = .word }
    }

    private func field(_ prompt: String, text: Binding<String>, _ field: Field) -> some View {
        TextField(prompt, text: text, prompt: Text(prompt).foregroundStyle(MainTheme.faint))
            .textFieldStyle(.plain).focused($focus, equals: field)
            .padding(.horizontal, 8).frame(height: 28)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(focus == field ? MainTheme.text : MainTheme.strongLine)
            }
            .onSubmit(add)
            .onChange(of: text.wrappedValue) { _, text in
                if !text.isEmpty { message = nil }
            }
    }

    private func add() {
        focus = .word
        guard let result = Self.add(word, heardAs: heard, to: dictionary) else { return }
        word = ""
        heard = ""
        message = result
        CopyFeedback.announce(result.text)
    }

    /// What to say about it; nil without a word. A word that is already listed still learns a new
    /// way it was heard.
    static func add(_ word: String, heardAs heard: String, to dictionary: DictationDictionary) -> AppText? {
        switch dictionary.add(word, heardAs: heard) {
        case .nothing: return nil
        case .words: return AppText("已加入词典", "Added to Dictionary")
        case .existing(let id):
            let known = dictionary.words.first { $0.id == id }
            if let known, !DictationDictionary.list(heard).isEmpty {
                dictionary.rename(id, to: known.word, heardAs: "\(known.heardText), \(heard)")
                if dictionary.words.first(where: { $0.id == id }) != known {
                    return AppText("词典里已有这个词，已记下新的听法", "Already in your dictionary. Added what it was heard as")
                }
            }
            return AppText("词典里已经有了", "Already in your dictionary")
        }
    }
}
