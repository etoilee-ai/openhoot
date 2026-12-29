import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Names, products and terms that dictation should spell the person's way.
struct DictionaryPage: View {
    let records: DictationStores
    @Bindable var state: MainWindowState
    @State private var editor: DictionaryEditor

    init(records: DictationStores, state: MainWindowState) {
        self.records = records
        self.state = state
        _editor = State(initialValue: DictionaryEditor(records.dictionary))
    }

    var body: some View {
        // "Today" moves on while the page stays open.
        TimelineView(.everyMinute) { time in
            DictionaryContent(editor: editor, now: time.date)
        }
        .modifier(DictionaryUses(records: records, visible: state.visible) { editor.uses = $0 })
    }
}

enum DictionaryFocus: Hashable { case word, heardAs, list }

struct DictionaryContent: View {
    @Bindable var editor: DictionaryEditor
    let now: Date
    @FocusState private var focus: DictionaryFocus?
    @FocusState private var searching: Bool

    private var empty: Bool { editor.dictionary.words.isEmpty }

    var body: some View {
        let rows = editor.rows
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(
                title: MainSection.dictionary.title,
                note: L10n.text("人名、产品名和术语，让 OpenHoot 写对。", "Names, products and terms that OpenHoot should get right.")
            ) {
                // Level with the note's line, lower than other pages' controls, and closer to it, so that
                // the note keeps to one line in the smallest window.
                if !empty { controls.padding(.bottom, -7).padding(.leading, -24) }
            }
            .padding(.bottom, 3)
            .help(DictionaryText.promise)
            if editor.addsWords {
                DictionaryAddLine(editor: editor, focus: $focus).padding(.top, 20)
            }
            if empty {
                start.padding(.top, 14)
            } else if rows.isEmpty {
                missing.padding(.top, 32)
            } else {
                DictionaryTable(editor: editor, rows: rows, now: now, focus: $focus).padding(.top, 14)
            }
        }
        .padding(.top, PageMetrics.top).padding(.horizontal, MainTheme.pageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { shortcuts }
        .onAppear { focus = empty ? .word : .list }
        // Deleting the last word leaves only the line for a new one.
        .onChange(of: empty) { _, empty in if empty { focus = .word } }
    }

    private var controls: some View {
        HStack(spacing: 20) {
            PageSearchField(
                prompt: L10n.text("搜索词典", "Search the dictionary"), text: $editor.query, focused: $searching,
                width: 220, left: { focus = .list })
            Button(L10n.text("添加词语", "Add a word")) {
                editor.openAdding()
                focus = .word
            }
            .buttonStyle(PageButtonStyle(primary: true)).fixedSize()
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text("先加你最常说的名字：人、产品、地方。", "Start with the names you say most: people, products, places."))
            Text(DictionaryText.promise)
        }
        .foregroundStyle(MainTheme.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 620, alignment: .leading)
    }

    private var missing: some View {
        VStack(alignment: .leading, spacing: 14) {
            TightText(
                L10n.text("词典里没有“\(editor.search)”", "“\(editor.search)” isn’t in your dictionary"), size: 22,
                tracking: -0.4
            )
            .lineLimit(2)
            Button(L10n.text("添加“\(editor.search)”", "Add “\(editor.search)”")) {
                editor.addSearched()
                focus = .list
            }
            .buttonStyle(PageButtonStyle(primary: true))
        }
    }

    /// While text is edited, ⌘Z belongs to the text.
    private var editing: Bool {
        switch focus {
        case .word: !editor.draft.isEmpty
        case .heardAs: !editor.heardDraft.isEmpty
        case .list, nil: editor.renaming != nil || searching && !editor.query.isEmpty
        }
    }

    /// Shortcuts work wherever the focus is.
    private var shortcuts: some View {
        ZStack {
            Button("") { searching = true }.keyboardShortcut("f", modifiers: .command).disabled(empty)
            Button("") {
                editor.undoRemove()
                focus = .list
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(editor.dictionary.deleted.isEmpty || editing)
        }
        .buttonStyle(.plain).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The line for a new word: how it is written, what is heard instead, and the outcome.
struct DictionaryAddLine: View {
    @Bindable var editor: DictionaryEditor
    let focus: FocusState<DictionaryFocus?>.Binding

    var body: some View {
        HStack(spacing: 24) {
            field(
                L10n.text("添加词语", "Add a word"), prompt: L10n.text("添加词语，或粘贴一列词", "Add a word, or paste a list"),
                text: Binding(get: { editor.draft }, set: { editor.type($0) }), focus: .word
            )
            .modifier(FieldLine(focused: focus.wrappedValue == .word))
            HStack(spacing: 12) {
                field(
                    DictionaryText.heardAs,
                    prompt: editor.needsHeardAs && editor.message == nil
                        ? L10n.text("常听成什么（这个词要填）", "Heard as (needed for this word)")
                        : L10n.text("常听成什么（可不填）", "Heard as (optional)"),
                    text: $editor.heardDraft, focus: .heardAs
                )
                .help(DictionaryText.heardAsHelp)
                if let message = editor.message {
                    Text(DictionaryText.message(message)).font(.system(size: 13)).monospacedDigit()
                        .foregroundStyle(MainTheme.muted).fixedSize()
                }
                Button(L10n.text("添加", "Add"), action: add)
                    .buttonStyle(PageButtonStyle(primary: true, small: true)).fixedSize()
                    .disabled(editor.draft.allSatisfy(\.isWhitespace))
            }
            .modifier(FieldLine(focused: focus.wrappedValue == .heardAs))
        }
        .frame(height: 44)
        .onExitCommand {
            editor.closeAdding()
            focus.wrappedValue = editor.dictionary.words.isEmpty ? .word : .list
        }
        .task(id: editor.message) {
            guard case .added = editor.message else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { editor.clearMessage() }
        }
        .onChange(of: editor.message) { _, message in
            if let message { AccessibilityNotification.Announcement(DictionaryText.message(message)).post() }
        }
    }

    private func field(
        _ label: String, prompt: String, text: Binding<String>, focus: DictionaryFocus
    ) -> some View {
        TextField(label, text: text, prompt: Text(prompt).foregroundStyle(MainTheme.faint))
            .textFieldStyle(.plain).font(.system(size: 16, weight: .medium)).focused(self.focus, equals: focus)
            .onSubmit(add).frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
    }

    /// The next word can follow at once.
    private func add() {
        editor.add()
        focus.wrappedValue = .word
    }
}

/// A line under a field, ink while it is edited.
struct FieldLine: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            Rectangle().fill(focused ? MainTheme.text : MainTheme.strongLine).frame(height: focused ? 2 : 1)
                .accessibilityHidden(true)
        }
    }
}

enum DictionaryText {
    static var heardAs: String { L10n.text("常听成什么", "Heard as") }

    static var heardAsHelp: String {
        L10n.text(
            "OpenHoot 常把它写成什么。可以写几个，用逗号隔开。",
            "What OpenHoot tends to write instead. Separate several with commas.")
    }

    static var countedOnly: String {
        L10n.text(
            "现在只统计这个词出现几次。填上“\(heardAs)”，OpenHoot 才会改正它。",
            "Only counted for now. Fill in “\(heardAs)” to have it corrected.")
    }

    /// The dictionary works on the text; the recogniser is never told about it.
    static var promise: String {
        L10n.text(
            "识别完以后，OpenHoot 在这台 Mac 上按词典改正文字。识别时听到什么不会变，所以把它常听错的写法填在“\(heardAs)”里。",
            "OpenHoot corrects the text on this Mac after it is recognized. The speech model does not learn the words, "
                + "so add what it tends to write under “\(heardAs)”.")
    }

    static func message(_ message: DictionaryEditor.Message) -> String {
        switch message {
        case .added(let count): L10n.text("加了 \(count) 个词", "Added \(count) words")
        case .existing: L10n.text("词典里已经有了", "Already in your dictionary")
        }
    }

    static func title(_ order: DictionaryEditor.Order, ascending: Bool? = nil) -> String {
        switch (order, ascending) {
        case (.word, nil): L10n.text("词语", "Word")
        case (.word, true): L10n.text("词语，A 到 Z", "Word, A to Z")
        case (.word, false): L10n.text("词语，Z 到 A", "Word, Z to A")
        case (.heard, nil): L10n.text("出现", "Heard")
        case (.heard, true): L10n.text("出现，最少在前", "Heard, least first")
        case (.heard, false): L10n.text("出现，最多在前", "Heard, most first")
        case (.added, nil): L10n.text("添加时间", "Added")
        case (.added, true): L10n.text("添加时间，最早在前", "Added, oldest first")
        case (.added, false): L10n.text("添加时间，最新在前", "Added, newest first")
        }
    }

    static func uses(_ count: Int?) -> String {
        guard let count else { return "–" }
        return count > 0 ? PageText.number(count) : L10n.text("还没有", "Not yet")
    }

    static func added(_ word: DictationDictionary.Word, now: Date, calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: word.added / 1000)
        if calendar.isDate(date, inSameDayAs: now) { return L10n.text("今天", "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.text("昨天", "Yesterday")
        }
        return PageText.day(date, now: now, calendar: calendar)
    }
}
