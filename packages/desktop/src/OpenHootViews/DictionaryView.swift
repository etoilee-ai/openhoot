import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct DictionaryView: View {
    @Bindable var model: DictionaryModel
    let visible: Bool
    var history: OpenHootInputHistory? = nil
    private var usage: DictionaryUsage { model.usage }
    @State private var loadedUsage = false
    @FocusState private var writing: Bool

    var body: some View {
        let snapshot = DictionaryUsage.Snapshot(entries: model.dictionary.entries, history: history?.items ?? [])
        // Avoid flashing all entries as unused before the first background count arrives.
        let loading = !loadedUsage && !snapshot.history.isEmpty && !snapshot.entries.isEmpty
        let rows = loading ? [] : model.rows(counts: usage.counts)
        let highest = rows.lazy.map { usage.counts[$0.id, default: 0] }.max() ?? 0
        VStack(spacing: 0) {
            if model.composing {
                editor
            } else {
                toolbar.disabled(model.dictionary.loadError != nil)
            }
            if let failure = model.dictionary.loadError {
                HStack {
                    Text(failure.message.text).foregroundStyle(MainTheme.danger)
                    Button(L10n.text("重新载入", "Reload"), action: model.reload).buttonStyle(MainButtonStyle())
                }.padding(.top, 8)
            } else if let issue = model.issue {
                Text(issue.text).foregroundStyle(MainTheme.danger).padding(.top, 8)
                    .accessibilityIdentifier("dictionary.error")
            }
            GeometryReader { geometry in
                let word = geometry.size.width * 0.39
                let date: CGFloat = geometry.size.width < 690 ? 94 : 140
                VStack(spacing: 0) {
                    headings(word: word)
                    MainPageRule()
                    let items = ForEach(rows) { entry in
                        DictionaryRow(
                            entry: entry, count: usage.counts[entry.id, default: 0],
                            maximum: highest, word: word, date: date, model: model
                        ).id(entry.id.uuidString)
                    }
                    if loading {
                        Spacer()
                    } else if rows.isEmpty {
                        empty
                    } else if CGFloat(rows.count) * DictionaryRow.height + 33 <= geometry.size.height {
                        items
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 0) { items }
                            }
                            .accessibilityElement(children: .contain)
                            .onChange(of: model.landed, initial: true) { _, key in
                                if let key { proxy.scrollTo(key) }
                            }
                            .onChange(of: rows.first?.id) { _, id in
                                if model.landed == nil, let id { proxy.scrollTo(id.uuidString, anchor: .top) }
                            }
                        }
                        .id(model.order)
                    }
                }
            }
            .padding(.top, MainTheme.rowInset)
            .overlay(alignment: .bottom) {
                if let entry = model.removed {
                    HStack(spacing: 12) {
                        Text(DictionaryText.removed(entry.term)).lineLimit(1).truncationMode(.middle)
                        Button(DictionaryText.undo, action: model.undo)
                            .buttonStyle(.plain).foregroundStyle(MainTheme.accent)
                            .accessibilityIdentifier("dictionary.undo")
                    }
                    .font(.system(size: 13)).padding(.horizontal, 14).frame(height: 36)
                    .mainCard().shadow(color: MainTheme.text.opacity(0.07), radius: 5, y: 2)
                    .padding(.bottom, 8)
                }
            }
        }
        .padding(.top, 8).padding(.bottom, MainTheme.pageBottom)
        .foregroundStyle(MainTheme.text)
        .background(MainTheme.panel)
        .task(id: snapshot) {
            await usage.refresh(snapshot)
            if !Task.isCancelled { loadedUsage = true }
        }
        .task(id: model.removed?.id) {
            guard model.removed != nil else { return }
            do { try await Task.sleep(for: DictionaryModel.undoLifetime) } catch { return }
            model.dismissUndo()
        }
        .onDisappear {
            model.dismissUndo()
            model.clear()
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MainTheme.rowInset) {
                subtitle.fixedSize()
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: MainTheme.controlGap) {
                subtitle
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var subtitle: some View {
        Text(L10n.text("让 OpenHoot 记住人名、产品名和专业术语。", "Names, products and terms for OpenHoot to get right."))
            .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
    }

    private var actions: some View {
        HStack(spacing: MainTheme.rowInset) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField(DictionaryText.search, text: $model.query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(DictionaryText.search)
                    .accessibilityIdentifier("dictionary.search")
                    .onExitCommand { model.query = "" }
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain).accessibilityLabel(DictionaryText.clear)
                }
            }
            .font(.system(size: 14)).foregroundStyle(MainTheme.muted)
            .frame(minWidth: 172, idealWidth: 220, maxWidth: 220).frame(height: 34)
            .overlay(alignment: .bottom) { Rectangle().fill(MainTheme.strongLine).frame(height: 1) }
            Button(DictionaryText.add, action: model.add)
                .buttonStyle(MainButtonStyle(primary: true, large: true))
                .accessibilityIdentifier("dictionary.add")
        }
    }

    private var editor: some View {
        HStack(spacing: 12) {
            TextField(DictionaryText.placeholder, text: Binding(get: { model.draft }, set: { model.type($0) }))
                .textFieldStyle(.plain).font(.system(size: 15, weight: .medium))
                .frame(minWidth: 120).frame(height: 34)
                .overlay(alignment: .bottom) { MainPageRule() }
                .accessibilityIdentifier("dictionary.term")
                .focused($writing)
                .onAppear { writing = true }
                .onChange(of: model.editing?.id) { writing = true }
                .onSubmit(model.submit)
                .onExitCommand(perform: model.clear)
            if let editing = model.editing {
                Toggle(L10n.text("启用", "Enabled"), isOn: $model.draftEnabled)
                    .toggleStyle(.switch).controlSize(.small)
                Button {
                    model.remove(editing.id.uuidString)
                } label: {
                    Image(systemName: "trash").foregroundStyle(MainTheme.danger)
                }.buttonStyle(.plain).help(DictionaryText.remove).accessibilityLabel(DictionaryText.remove)
            }
            Button(L10n.text("取消", "Cancel"), action: model.clear).buttonStyle(MainButtonStyle())
            Button(DictionaryText.save, action: model.submit)
                .buttonStyle(MainButtonStyle(primary: true)).disabled(!model.canAdd)
                .accessibilityIdentifier("dictionary.save")
        }
    }

    private func headings(word: CGFloat) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: MainTheme.controlGap) {
                sourceButton(nil, DictionaryText.all)
                sourceButton(.manual, DictionaryText.manual)
                sourceButton(.automatic, DictionaryText.automatic)
            }.frame(width: word, alignment: .leading)
            sortButton(.heard, DictionaryText.heard)
                .help(L10n.text("近 30 天包含该词的听写记录数", "Dictations containing the word in the last 30 days"))
            Spacer(minLength: 0)
            sortButton(.added, DictionaryText.added)
        }
        .font(.system(size: 13, weight: .medium)).lineLimit(1).frame(height: 32)
        .buttonStyle(.plain)
    }

    private func sourceButton(_ source: DictionaryModel.Source?, _ title: String) -> some View {
        Button(title) { model.selectSource(source) }
            .font(.system(size: 12, weight: model.filter == source ? .semibold : .regular))
            .foregroundStyle(model.filter == source ? MainTheme.text : MainTheme.muted)
            .accessibilityAddTraits(model.filter == source ? .isSelected : [])
    }

    private func sortButton(_ column: DictionaryModel.Column, _ title: String) -> some View {
        let active = model.order.column == column
        return Button {
            model.sort(by: column)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if active {
                    Image(systemName: model.order.descending ? "arrow.down" : "arrow.up").font(.caption)
                }
            }
        }
        .fontWeight(active ? .semibold : .medium)
        .foregroundStyle(active ? MainTheme.text : MainTheme.muted)
    }

    @ViewBuilder private var empty: some View {
        if model.dictionary.loadError == nil {
            let filtered = !model.query.isEmpty || model.filter != nil
            MainEmptyState(
                title: filtered ? L10n.text("没有符合条件的词条", "No matching words") : L10n.text("还没有词条", "No words yet"),
                symbol: filtered ? "magnifyingglass" : "text.book.closed",
                text: filtered
                    ? L10n.text("换个关键词或清除筛选。", "Try another search or clear the filters.") : DictionaryText.addHint
            ) {
                if filtered {
                    Button(L10n.text("显示全部词条", "Show all words")) {
                        model.query = ""
                        model.selectSource(nil)
                    }.buttonStyle(MainButtonStyle())
                }
            }
        }
    }
}

private struct DictionaryRow: View {
    static let height: CGFloat = 40
    let entry: DictionaryModel.Entry
    let count: Int
    let maximum: Int
    let word: CGFloat
    let date: CGFloat
    let model: DictionaryModel
    @Environment(\.locale) private var locale
    @State private var hovered = false

    var body: some View {
        let key = entry.id.uuidString
        let added = entry.addedAt?.formatted(.dateTime.month(.abbreviated).day().locale(locale)) ?? "—"
        Button {
            model.edit(key)
        } label: {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(entry.term).font(.system(size: 16, weight: .medium))
                        .truncationMode(.middle).help(entry.term)
                    if entry.source == .automatic {
                        Image(systemName: "sparkles").help(DictionaryText.origin(.automatic))
                    }
                    if !entry.enabled {
                        Image(systemName: "pause.circle").help(DictionaryText.paused)
                    }
                }
                .foregroundStyle(entry.enabled ? MainTheme.text : MainTheme.muted)
                .padding(.trailing, 16).frame(width: word, alignment: .leading)
                GeometryReader { box in
                    let fraction = CGFloat(count) / CGFloat(max(1, maximum))
                    Capsule().fill(count > 0 ? MainTheme.text : MainTheme.strongLine)
                        .frame(width: max(8, box.size.width * fraction), height: 8)
                }.frame(height: 8)
                Text(count == 0 ? DictionaryText.notYet : String(count))
                    .foregroundStyle(count > 0 ? MainTheme.text : MainTheme.muted)
                    .frame(width: 88, alignment: .trailing)
                Text(added).foregroundStyle(MainTheme.muted).frame(width: date, alignment: .trailing)
            }
            .font(.system(size: 14)).lineLimit(1).frame(height: Self.height - 1)
            .background(
                model.landed == key || model.editing?.id == entry.id
                    ? MainTheme.active : hovered ? MainTheme.soft : .clear
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityIdentifier("dictionary.entry.\(key)")
        .accessibilityLabel(entry.term)
        .accessibilityValue(
            [
                DictionaryText.origin(entry.source), entry.enabled ? "" : DictionaryText.paused,
                DictionaryText.heard + " \(count)", added,
            ].filter { !$0.isEmpty }.joined(separator: ", ")
        )
        .accessibilityAction(named: Text(DictionaryText.removeLabel(entry.term))) { model.remove(key) }
        .contextMenu {
            Button(L10n.text("编辑", "Edit")) { model.edit(key) }
            Button(DictionaryText.remove, role: .destructive) { model.remove(key) }
        }
        Rectangle().fill(MainTheme.line).frame(height: 1).accessibilityHidden(true)
    }
}

enum DictionaryText {
    static var addHint: String { L10n.text("点击「添加词条」开始。", "Select Add a word to get started.") }
    static var all: String { L10n.text("全部", "All") }
    static var manual: String { L10n.text("手动", "Manual") }
    static var automatic: String { L10n.text("自动", "Auto") }
    static func origin(_ source: DictionaryModel.Source) -> String {
        source == .automatic ? L10n.text("自动添加", "Added automatically") : L10n.text("手动添加", "Added manually")
    }
    static var placeholder: String { L10n.text("输入词条", "Enter a word") }
    static var add: String { L10n.text("添加词条", "Add a word") }
    static var save: String { L10n.text("保存", "Save") }
    static var clear: String { L10n.text("清空输入", "Clear") }
    static var search: String { L10n.text("搜索词典", "Search the dictionary") }
    static var heard: String { L10n.text("使用次数 · 近 30 天", "Heard in 30 days") }
    static var added: String { L10n.text("添加日期", "Added") }
    static var notYet: String { L10n.text("尚未使用", "Not yet") }
    static var paused: String { L10n.text("已停用", "Disabled") }
    static var undo: String { L10n.text("撤销", "Undo") }
    static var remove: String { L10n.text("移除", "Remove") }
    static func removeLabel(_ term: String) -> String { L10n.text("移除 \(term)", "Remove \(term)") }
    static func removed(_ term: String) -> String { L10n.text("已移除「\(term)」", "Removed “\(term)”") }
}
