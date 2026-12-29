import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The words with how often they turn up in History. ↑ ↓ choose a row, Return renames it and ⌫
/// deletes it, which ⌘Z takes back.
struct DictionaryTable: View {
    @Bindable var editor: DictionaryEditor
    let rows: [DictionaryEditor.Row]
    let now: Date
    let focus: FocusState<DictionaryFocus?>.Binding

    var body: some View {
        VStack(spacing: 0) {
            DictionaryColumns {
                DictionaryColumnTitle(order: .word, editor: editor)
            } bar: {
                DictionaryColumnTitle(order: .heard, editor: editor).help(
                    L10n.text(
                        "这台 Mac 最近 30 天的语音记录里，有多少条包含这个词",
                        "Dictations in the last 30 days of history on this Mac that contain the word"))
            } count: {
                EmptyView()
            } date: {
                DictionaryColumnTitle(order: .added, editor: editor)
            }
            .frame(height: 30)
            PageRule()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            DictionaryRow(row: row, editor: editor, now: now) { focus.wrappedValue = .list }
                        }
                    }
                    // The chosen row's fill reaches past the columns, and the scroll bar stays at the window's edge.
                    .padding(.horizontal, MainTheme.pageInset).padding(.bottom, PageMetrics.top)
                }
                .scrollBounceBehavior(.basedOnSize)
                .padding(.horizontal, -MainTheme.pageInset)
                .onChange(of: editor.selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .focusable().focusEffectDisabled().focused(focus, equals: .list)
            .onKeyPress(.upArrow) { act { editor.move(-1) } }
            .onKeyPress(.downArrow) { act { editor.move(1) } }
            .onKeyPress(.return) { act { editor.chosen.map(editor.rename) } }
            // The ⌫ key sends U+007F, which `.delete` does not match.
            .onKeyPress(keys: [.delete, KeyEquivalent("\u{7F}")], phases: .down) { _ in
                act { editor.chosen.map(editor.remove) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("词语", "Words"))
        }
    }

    /// While a row is renamed the keys belong to its fields.
    private func act(_ action: () -> Void?) -> KeyPress.Result {
        guard editor.renaming == nil, action() != nil else { return .ignored }
        return .handled
    }
}

/// The word and the bar share the free width.
private struct DictionaryColumns<Word: View, Bar: View, Count: View, Added: View>: View {
    @ViewBuilder let word: () -> Word
    @ViewBuilder let bar: () -> Bar
    @ViewBuilder let count: () -> Count
    @ViewBuilder let date: () -> Added

    var body: some View {
        HStack(spacing: 24) {
            HStack(spacing: 0) { word() }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) { bar() }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) { count() }.frame(width: 64, alignment: .trailing)
            HStack(spacing: 0) { date() }.frame(width: 124, alignment: .trailing)
        }
    }
}

/// The sorted column says how in words.
private struct DictionaryColumnTitle: View {
    let order: DictionaryEditor.Order
    let editor: DictionaryEditor
    @State private var hovering = false

    var body: some View {
        let sorted = editor.order == order
        Button {
            editor.sort(by: order)
        } label: {
            Text(DictionaryText.title(order, ascending: sorted ? editor.ascending : nil))
                .font(.system(size: 13, weight: sorted ? .semibold : .medium))
                .foregroundStyle(sorted || hovering ? MainTheme.text : MainTheme.muted)
                .lineLimit(1).fixedSize().frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(sorted ? .isSelected : [])
        .accessibilityHint(L10n.text("按这一栏排序", "Sorts by this column"))
    }
}

private struct DictionaryRow: View {
    let row: DictionaryEditor.Row
    let editor: DictionaryEditor
    let now: Date
    let focusList: () -> Void

    private var chosen: Bool { editor.selection == row.id }

    var body: some View {
        if editor.renaming == row.id {
            content.accessibilityElement(children: .contain)
        } else {
            content.contentShape(Rectangle())
                .onTapGesture {
                    editor.choose(row.id)
                    focusList()
                }
                .simultaneousGesture(TapGesture(count: 2).onEnded { editor.rename(row.id) })
                .contextMenu {
                    Button(L10n.text("改名", "Rename")) { editor.rename(row.id) }
                    Button(L10n.text("删除", "Delete")) { remove() }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.word.word).accessibilityValue(spoken)
                .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { editor.choose(row.id) }
                .accessibilityAction(named: L10n.text("改名", "Rename")) { editor.rename(row.id) }
                .accessibilityAction(named: L10n.text("删除", "Delete")) { remove() }
        }
    }

    private var content: some View {
        DictionaryColumns {
            if editor.renaming == row.id {
                DictionaryRenameFields(editor: editor, done: focusList)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(spelled).font(.system(size: 16, weight: .medium)).lineLimit(1).layoutPriority(1)
                    if !row.word.heardAs.isEmpty {
                        Text(row.word.heardText).font(.system(size: 13)).foregroundStyle(MainTheme.muted).lineLimit(1)
                    }
                }
                .help(row.word.corrects ? row.word.heardText : DictionaryText.countedOnly)
            }
        } bar: {
            ShareBar(share: row.share)
        } count: {
            Text(DictionaryText.uses(row.uses)).monospacedDigit().lineLimit(1)
                .foregroundStyle((row.uses ?? 0) > 0 ? MainTheme.text : MainTheme.muted)
        } date: {
            Text(DictionaryText.added(row.word, now: now)).monospacedDigit().lineLimit(1)
                .foregroundStyle(MainTheme.muted)
        }
        .frame(height: 38)
        .overlay(alignment: .bottom) { Hairline() }
        .background {
            if chosen { RoundedRectangle(cornerRadius: 8).fill(MainTheme.soft).padding(.horizontal, -12) }
        }
    }

    private func remove() {
        editor.remove(row.id)
        focusList()
    }

    /// What the search found is heavier.
    private var spelled: AttributedString {
        var text = AttributedString(row.word.word)
        for range in DictionaryEditor.matches(editor.search, in: row.word.word) {
            if let range = Range(range, in: text) { text[range].font = .system(size: 16, weight: .heavy) }
        }
        return text
    }

    private var spoken: String {
        let uses =
            switch row.uses {
            case nil: String?.none
            case 0?: L10n.text("还没有出现过", "not heard yet")
            case let count?: L10n.text("出现在 \(PageText.dictations(count))里", "in \(PageText.dictations(count))")
            }
        let heard =
            row.word.heardAs.isEmpty
            ? nil : L10n.text("常听成 \(row.word.heardText)", "heard as \(row.word.heardText)")
        let added = DictionaryText.added(row.word, now: now)
        return [heard, uses, L10n.text("\(added)添加", "added \(added)")].compactMap(\.self)
            .joined(separator: L10n.text("，", ", "))
    }
}

/// Both parts of a word, edited in its row. Return or leaving them saves, also for another page; Esc
/// does not.
private struct DictionaryRenameFields: View {
    private enum Field { case word, heardAs }
    @Bindable var editor: DictionaryEditor
    let done: () -> Void
    @FocusState private var field: Field?

    var body: some View {
        HStack(spacing: 12) {
            edit(L10n.text("词语", "Word"), text: $editor.name, field: .word)
            edit(DictionaryText.heardAs, text: $editor.heardName, field: .heardAs).help(DictionaryText.heardAsHelp)
        }
        .onAppear { field = .word }
        .onChange(of: field) { _, now in
            guard now == nil else { return }
            // Moving from one field to the other can pass through neither.
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                if field == nil { editor.saveName() }
            }
        }
        .onExitCommand {
            editor.cancelName()
            done()
        }
        // Nothing is left to save after Return, Esc or a deletion.
        .onDisappear { editor.saveName() }
    }

    private func edit(_ label: String, text: Binding<String>, field: Field) -> some View {
        TextField(label, text: text, prompt: Text(label).foregroundStyle(MainTheme.faint))
            .textFieldStyle(.plain).font(.system(size: 16, weight: .medium)).focused($field, equals: field)
            .onSubmit {
                editor.saveName()
                done()
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 28, maxHeight: 28)
            .modifier(FieldLine(focused: self.field == field))
    }
}
