import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

private enum HistoryMode { case chat, analysis, learning }

struct SkydiveChatHistoryRow: View {
    let history: SkydiveChatHistory
    let open: () -> Void

    var body: some View {
        SettingsLinkRow(ExperimentPage.skydiveHistory.title, description: description, action: open)
            .accessibilityIdentifier("skydive.history.open")
    }

    private var description: String {
        if let error = history.error { return error }
        return history.savingEnabled
            ? L10n.text(
                "查看本机保存的对话、策略和执行时间线。",
                "Review saved chats, strategy updates and execution timelines on this Mac.")
            : L10n.text("已关闭保存。仍可查看本机已有的对话。", "Saving is off. You can still browse chats saved on this Mac.")
    }
}

struct SkydiveChatHistoryView: View {
    private typealias Filter = SkydiveChatHistory.Cases.Filter
    let history: SkydiveChatHistory
    @State private var query = ""
    @State private var filter = Filter.all
    @State private var selection: UUID?
    @State private var mode = HistoryMode.chat

    var body: some View {
        let matches = history.matching(query, filter: filter)
        let selected = matches.first { $0.id == selection } ?? matches.first
        VStack(spacing: 0) {
            if let error = history.error {
                HStack {
                    Text(verbatim: error).lineLimit(2).help(error)
                        .font(.callout).foregroundStyle(MainTheme.danger)
                    Spacer()
                    Button(L10n.text("重试", "Retry")) { history.refresh() }
                        .buttonStyle(MainButtonStyle()).disabled(history.loading)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                Divider()
            }
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        searchField
                        casePicker
                        List(matches, selection: Binding(get: { selected?.id }, set: { selection = $0 })) { record in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: title(record)).lineLimit(2).fontWeight(.medium)
                                Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 5).tag(record.id)
                        }
                        .listStyle(.sidebar).scrollContentBackground(.hidden)
                        .accessibilityLabel(L10n.text("监听记录", "Listening sessions"))
                    }
                    .frame(width: min(260, max(180, proxy.size.width * 0.32))).background(MainTheme.side)
                    Divider()
                    if let selected {
                        SavedConversation(history: history, record: selected, mode: $mode).id(selected.id)
                    } else {
                        empty
                    }
                }
            }
            Divider()
            let save = L10n.text("保存新对话", "Save new chats")
            SettingsControlRow(
                save,
                description: L10n.text(
                    "对话、策略和工具参数预览仅保存在本机，可能包含私人文字。不保存音频或截图。关闭后保留已有记录。",
                    "Chats, strategy updates and argument previews stay on this Mac and may contain private text. No audio or screenshots are saved. Turning this off keeps existing chats."
                )
            ) {
                Toggle(
                    save,
                    isOn: Binding(get: { history.savingEnabled }, set: { value in history.setSavingEnabled(value) })
                )
                .labelsHidden().toggleStyle(MainSwitchStyle())
                .accessibilityIdentifier("skydive.history.save")
            }
        }
        .background(MainTheme.panel).foregroundStyle(MainTheme.text)
        .onAppear { history.refresh() }
    }

    private var casePicker: some View {
        let issues = history.cases
        let tools = issues.steps.keys.sorted {
            let a = issues.steps[$0]?.count ?? 0
            let b = issues.steps[$1]?.count ?? 0
            return a == b ? $0 < $1 : a > b
        }
        return Picker(L10n.text("筛选对话", "Filter chats"), selection: $filter) {
            Text(L10n.text("全部对话", "All chats")).tag(Filter.all)
            let count = issues.incomplete.count
            Text(L10n.text("有未完成任务 (\(count))", "Incomplete tasks (\(count))")).tag(Filter.incomplete)
            if !tools.isEmpty {
                Section(L10n.text("含异常步骤的对话", "Chats with step issues")) {
                    ForEach(tools, id: \.self) { tool in
                        Text(verbatim: "\(tool) (\(issues.steps[tool]?.count ?? 0))").tag(Filter.step(tool))
                    }
                }
            }
        }
        .pickerStyle(.menu).labelsHidden().padding(.horizontal, 12).padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("筛选对话", "Filter chats"))
        .accessibilityIdentifier("skydive.history.filter")
        .onChange(of: tools) { _, names in
            if case .step(let name) = filter, !names.contains(name) { filter = .all }
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            if history.loading {
                ProgressView().controlSize(.small).accessibilityLabel(L10n.text("正在载入对话", "Loading chats"))
            } else {
                Image(systemName: "magnifyingglass").foregroundStyle(MainTheme.muted).accessibilityHidden(true)
            }
            TextField(L10n.text("搜索对话或工具", "Search chats or tools"), text: $query)
                .textFieldStyle(.plain).accessibilityIdentifier("skydive.history.search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("清除搜索", "Clear search"))
            }
        }
        .padding(8).background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MainTheme.line))
        .padding(12)
    }

    private func title(_ record: SkydiveChatRecord) -> String {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty, let match = record.entries.first(where: { $0.text.localizedStandardContains(term) }) {
            return match.text
        }
        return record.entries.first { $0.kind == "user" }?.text ?? record.entries.first?.text ?? record.model
    }

    @ViewBuilder private var empty: some View {
        if !history.loading {
            if history.error != nil && history.records.isEmpty {
                ContentUnavailableView(
                    L10n.text("无法读取对话历史", "Couldn’t load chat history"), systemImage: "exclamationmark.triangle")
            } else if history.records.isEmpty {
                ContentUnavailableView(
                    L10n.text("暂无已保存的对话", "No saved chats"), systemImage: "bubble.left.and.bubble.right"
                )
                .accessibilityIdentifier("skydive.history.empty")
            } else {
                ContentUnavailableView(L10n.text("未找到相关对话", "No matching chats"), systemImage: "magnifyingglass")
            }
        } else {
            Spacer()
        }
    }
}

private struct SavedConversation: View {
    let history: SkydiveChatHistory
    let record: SkydiveChatRecord
    @Binding var mode: HistoryMode
    @State private var confirmingDeletion = false

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    metadata.fixedSize()
                    Spacer(minLength: 0)
                    controls
                }
                VStack(alignment: .leading, spacing: 8) {
                    metadata
                    controls
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            switch mode {
            case .learning: SessionFindings(record: record)
            case .analysis:
                SkydiveAnalysisView(record: record)
            case .chat:
                ScrollView {
                    SkydiveConversationRows(entries: history.entries(for: record))
                        .padding(.horizontal, 10).font(.system(size: 14))
                }
                .accessibilityLabel(L10n.text("已保存的对话", "Saved chat"))
            }
        }
        .alert(L10n.text("删除这次对话？", "Delete this chat?"), isPresented: $confirmingDeletion) {
            Button(L10n.text("取消", "Cancel"), role: .cancel) {}
            Button(L10n.text("删除", "Delete"), role: .destructive) { history.delete(record.id) }
        } message: {
            Text(
                L10n.text(
                    "本机保存的这次对话和工具步骤将永久删除。", "This chat and its tool steps will be permanently deleted from this Mac."))
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.startedAt.formatted(date: .abbreviated, time: .standard))
                .fontWeight(.semibold).monospacedDigit()
            Text(verbatim: modelTitle).font(.caption).foregroundStyle(MainTheme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 16) {
            MainSegmentedControl(
                options: [
                    (HistoryMode.chat, L10n.text("对话", "Chat")), (.analysis, L10n.text("执行分析", "Analysis")),
                    (.learning, L10n.text("本次学习", "Learned")),
                ],
                selection: mode, select: { mode = $0 }
            )
            .accessibilityIdentifier("skydive.history.mode")
            Button {
                confirmingDeletion = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain).foregroundStyle(MainTheme.muted)
            .help(L10n.text("删除这次对话", "Delete this chat"))
            .accessibilityLabel(L10n.text("删除这次对话", "Delete this chat"))
            .accessibilityIdentifier("skydive.history.delete")
        }
    }

    private var modelTitle: String {
        let model = SkydiveCodexSelection(model: record.model).title
        let effort = SkydiveReasoningEffort(rawValue: record.effort)?.title.text ?? record.effort
        return [record.provider?.rawValue, model, effort, record.fast ? "Fast" : nil].compactMap { $0 }.joined(
            separator: " · ")
    }
}

private struct SessionFindings: View {
    let record: SkydiveChatRecord

    var body: some View {
        let rows = record.entries.filter { $0.kind == "learning" }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Label(
                    L10n.text(
                        "这些发现仅供本次监听使用。新会话不会读取历史。",
                        "These findings were available during this session only. New sessions do not read history."),
                    systemImage: "book.closed"
                )
                .font(.callout).foregroundStyle(MainTheme.muted).padding(.bottom, 18)
                if rows.isEmpty {
                    Text(L10n.text("这次监听没有记录学习内容。", "No findings recorded for this session."))
                        .foregroundStyle(MainTheme.muted)
                }
                ForEach(rows) { row in
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(verbatim: row.status ?? "").foregroundStyle(MainTheme.accent)
                            Spacer()
                            if let ms = row.startOffsetMS {
                                Text(verbatim: SkydiveTimeline.time(ms)).foregroundStyle(MainTheme.muted)
                                    .monospacedDigit()
                            }
                        }.font(.caption.weight(.medium))
                        Text(verbatim: row.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.padding(.vertical, 14)
                }
            }.padding(20).frame(maxWidth: 880, alignment: .leading)
        }.frame(maxWidth: .infinity)
    }
}
