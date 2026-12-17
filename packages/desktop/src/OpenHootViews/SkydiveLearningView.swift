import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

enum SkydiveLearningFilter: CaseIterable {
    case all, skills, demonstrations, controls, review

    var title: String {
        switch self {
        case .all: L10n.text("全部", "All records")
        case .skills: L10n.text("技能", "Skills")
        case .demonstrations: L10n.text("你的示范", "Demonstrations")
        case .controls: L10n.text("控件", "Controls")
        case .review: L10n.text("待复核", "Needs review")
        }
    }

    func includes(_ record: SkydiveGuideRecord) -> Bool {
        switch self {
        case .all: true
        case .skills: record.kind == .skill
        case .demonstrations: record.kind == .demonstration
        case .controls: record.kind == .capability
        case .review: record.status == .review
        }
    }
}

struct SkydiveLearningView: View {
    private typealias Record = SkydiveLearnedRecord
    private struct Request: Equatable {
        let query: String
        let archiveRevision: Int
        let guideRevision: Int
    }
    private enum Removal {
        case selected(Set<Record.ID>)
        case all

        var title: String {
            switch self {
            case .all: L10n.text("清空所有应用和网站的学习记录？", "Clear records for all apps and sites?")
            case .selected(let ids):
                ids.count == 1
                    ? L10n.text("删除这条学习记录？", "Delete this learned record?")
                    : L10n.text("删除所选的 \(ids.count) 条学习记录？", "Delete \(ids.count) learned records?")
            }
        }
    }

    let session: SkydivePresentation
    @State private var selection = Set<Record.ID>()
    @State private var removal: Removal?
    @State private var query = ""
    @State private var displayed: Request?
    @State private var filter = SkydiveLearningFilter.all
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filtered: Bool { !term.isEmpty || filter != .all }
    private var memory: SkydiveLearningPreferences { session.learning }
    private var request: Request {
        Request(query: term, archiveRevision: memory.archiveRevision, guideRevision: memory.guideRevision)
    }
    private var refreshing: Bool { memory.busy || displayed != request }
    private var locked: Bool { session.active || refreshing }
    private var visibleIDs: [Record.ID] {
        let older = filter == .all ? memory.records.filter { $0.matches(term) }.map(\.id) : []
        return older + memory.guideRecords.filter(filter.includes).map { .guide($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if memory.failed {
                HStack {
                    Text(L10n.text("无法读取或更新本地学习记录。", "Couldn’t read or update local learning records."))
                        .foregroundStyle(MainTheme.danger)
                    Spacer()
                    Button(L10n.text("重试", "Retry")) { Task { await memory.refresh(query: term) } }
                        .buttonStyle(MainButtonStyle()).disabled(locked)
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .accessibilityIdentifier("skydive.learning.error")
            }
            if visibleIDs.isEmpty {
                if refreshing || memory.failed {
                    Spacer()
                } else if filtered {
                    ContentUnavailableView(
                        L10n.text("没有匹配的学习记录", "No matching records"), systemImage: "magnifyingglass")
                } else {
                    ContentUnavailableView(
                        L10n.text("暂无学习记录", "No learned records"), systemImage: "lightbulb",
                        description: Text(
                            L10n.text(
                                "开启学习并开始聆听后，这里会显示可识别的控件、操作示范和技能。",
                                "While listening with learning on, Skydive remembers supported controls, demonstrations and skills."
                            )
                        )
                    )
                    .accessibilityIdentifier("skydive.learning.empty")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        SkydiveLearningRows(session: session, selection: $selection, query: term, filter: filter) {
                            removal = .selected([$0])
                        }
                    }
                    .disabled(locked)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: request) { [request] in
            if displayed != nil || !request.query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            if displayed?.archiveRevision != request.archiveRevision {
                await memory.refresh(query: request.query)
            } else {
                await memory.searchGuides(request.query)
            }
            if !Task.isCancelled { displayed = request }
        }
        .onChange(of: term) { selection.removeAll() }
        .onChange(of: filter) { selection.removeAll() }
        .onChange(of: visibleIDs) { _, ids in
            selection.formIntersection(ids)
            removal = nil
        }
        .alert(
            removal?.title ?? "", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            presenting: removal
        ) { target in
            Button(L10n.text("取消", "Cancel"), role: .cancel) {}
            Button(L10n.text("删除", "Delete"), role: .destructive) {
                guard !locked else { return }
                switch target {
                case .all: memory.clear()
                case .selected(let ids):
                    if !memory.failed { memory.remove(ids) }
                }
            }
        } message: { _ in
            Text(L10n.text("删除后无法恢复。对话历史不受影响。", "This can’t be undone. Chat history stays on this Mac."))
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                if refreshing {
                    ProgressView().controlSize(.small).accessibilityLabel(L10n.text("正在更新", "Updating"))
                } else {
                    Image(systemName: "magnifyingglass").foregroundStyle(MainTheme.muted).accessibilityHidden(true)
                }
                TextField(L10n.text("搜索应用、网站或操作", "Search apps, sites or actions"), text: $query)
                    .textFieldStyle(.plain).accessibilityIdentifier("skydive.learning.search")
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
            .disabled(session.active)
            let count = visibleIDs.count
            Picker(L10n.text("筛选记录", "Filter records"), selection: $filter) {
                ForEach(SkydiveLearningFilter.allCases, id: \.self) { option in
                    Text(option.title + (filter == option ? " (\(count))" : "")).tag(option)
                }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
            .accessibilityIdentifier("skydive.learning.filter")
            Button(L10n.text("删除所选 (\(selection.count))…", "Delete selected (\(selection.count))…")) {
                removal = .selected(selection)
            }
            .disabled(locked || selection.isEmpty || memory.failed)
            .accessibilityIdentifier("skydive.learning.remove")
            Button(L10n.text("全部清空…", "Clear all…")) { removal = .all }
                .disabled(locked || filtered || (count == 0 && !memory.failed))
                .accessibilityIdentifier("skydive.learning.clear")
        }
        .buttonStyle(MainButtonStyle())
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

}

struct SkydiveLearningRows: View {
    let session: SkydivePresentation
    @Binding var selection: Set<SkydiveLearnedRecord.ID>
    var query = ""
    var filter = SkydiveLearningFilter.all
    let remove: (SkydiveLearnedRecord.ID) -> Void

    var body: some View {
        let guides = Dictionary(grouping: session.learning.guideRecords.filter(filter.includes), by: \.scope)
        let scopes = guides.values.compactMap(\.first).sorted {
            $0.name == $1.name ? $0.scope < $1.scope : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let sameName = Dictionary(grouping: scopes, by: \.name)
        ForEach(scopes, id: \.scope) { scope in
            Section {
                ForEach(guides[scope.scope] ?? []) { guide in
                    row(.guide(guide.id), label: guide.accessibilityTitle) {
                        SkydiveGuideDetails(guide: guide)
                    }
                    Divider()
                }
            } header: {
                let repeated = (sameName[scope.name]?.count ?? 0) > 1
                sectionTitle(repeated ? "\(scope.name) · #\(scope.scope.prefix(6))" : scope.name)
            }
        }
        .disabled(session.active || session.learning.busy || session.learning.failed)
        let apps = Dictionary(
            grouping: session.learning.records.filter { filter == .all && $0.matches(query) }, by: \.surface.app)
        let headers = apps.values.compactMap(\.first).sorted {
            $0.appTitle.localizedStandardCompare($1.appTitle) == .orderedAscending
        }
        ForEach(headers, id: \.surface.app) { header in
            Section {
                ForEach(apps[header.surface.app] ?? []) { record in
                    row(record.id, label: record.details + ". " + record.summary) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: record.details)
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: record.summary)
                                .font(.caption).foregroundStyle(MainTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Divider()
                }
            } header: {
                sectionTitle(header.appTitle)
            }
        }
        .disabled(session.active || session.learning.busy || session.learning.failed)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(verbatim: title).fontWeight(.semibold)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 9)
            .background(MainTheme.side)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ id: SkydiveLearnedRecord.ID, label: String, @ViewBuilder content: () -> some View) -> some View {
        let selected = Binding(
            get: { selection.contains(id) },
            set: { if $0 { selection.insert(id) } else { selection.remove(id) } })
        return HStack(spacing: 12) {
            Toggle(isOn: selected) {
                content().frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 6).contentShape(Rectangle())
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier("skydive.learning.select")
            Button {
                remove(id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain).foregroundStyle(MainTheme.muted)
            .help(L10n.text("删除这条记录", "Delete this record"))
            .accessibilityLabel(L10n.text("删除这条记录", "Delete this record"))
            .accessibilityIdentifier("skydive.learning.delete")
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(selected.wrappedValue ? MainTheme.accentSoft : .clear)
    }
}

extension SkydiveLearnedRecord {
    fileprivate func matches(_ query: String) -> Bool {
        query.isEmpty || appTitle.localizedStandardContains(query) || details.localizedStandardContains(query)
            || summary.localizedStandardContains(query)
    }
    fileprivate var appTitle: String {
        let code = String(surface.app, radix: 16, uppercase: true).suffix(6)
        return app ?? L10n.text("应用 #\(code)", "App #\(code)")
    }

    fileprivate var summary: String {
        let build = String(surface.build, radix: 16, uppercase: true).suffix(6)
        let versionTitle =
            version.map { L10n.text("版本 \($0)", "Version \($0)") } ?? L10n.text("构建 #\(build)", "Build #\(build)")
        let date = Date(timeIntervalSince1970: TimeInterval(day) * 86_400)
            .formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt))
        var parts = [versionTitle, L10n.text("初始焦点为\(surface.focus.label)", "Initial focus on \(surface.focus.label)")]
        if let support { parts.append(L10n.text("评分 \(support)/8", "Score \(support)/8")) }
        if let timing {
            parts.append(timing.repeated ? L10n.text("多次观测", "Multiple samples") : L10n.text("单次观测", "One sample"))
        }
        parts.append("\(date) UTC")
        return parts.joined(separator: "  ·  ")
    }

    fileprivate var details: String {
        if let timing {
            let change = timing.transition
            let next = change.next.label
            let duration = timing.ticks * 20
            return change.tool.label(on: change.target) + " → "
                + L10n.text("约 \(duration) 毫秒后\(next)就绪", "\(next) ready after about \(duration) ms")
        }
        return steps.enumerated().map { index, step in
            let number = steps.count > 1 ? "\(index + 1). " : ""
            let role = step.effect.label
            let effect =
                switch step.evidence {
                case .focused: L10n.text("焦点移到\(role)", "Focus moved to \(role)")
                case .appeared: L10n.text("出现\(role)", "\(role) appeared")
                case .inputObserved: L10n.text("在\(role)中观察到输入", "Input observed in \(role)")
                }
            return number + step.tool.label(on: step.target) + " → " + effect
        }.joined(separator: "\n")
    }
}

extension SkydiveMemory.Tool {
    fileprivate func label(on role: SkydiveMemory.Role) -> String {
        let target = role.label
        switch self {
        case .click: return L10n.text("点击\(target)", "Click \(target)")
        case .check: return L10n.text("勾选\(target)", "Check \(target)")
        case .doubleClick: return L10n.text("双击\(target)", "Double-click \(target)")
        case .mouseClick: return L10n.text("用鼠标点击\(target)", "Mouse click on \(target)")
        case .press: return L10n.text("在\(target)上按键", "Press key on \(target)")
        case .focus: return L10n.text("聚焦\(target)", "Focus \(target)")
        case .hotkey: return L10n.text("在\(target)上使用快捷键", "Use shortcut on \(target)")
        case .key: return L10n.text("向\(target)发送按键", "Send key to \(target)")
        case .type: return L10n.text("在\(target)中输入", "Type in \(target)")
        case .scrollTo: return L10n.text("滚动至\(target)", "Scroll to \(target)")
        case .setValue: return L10n.text("设置\(target)的值", "Set value of \(target)")
        }
    }
}

extension SkydiveMemory.Role {
    var label: String {
        switch self {
        case .application: L10n.text("应用", "app")
        case .window: L10n.text("窗口", "window")
        case .dialog: L10n.text("对话框", "dialog")
        case .sheet: L10n.text("弹出面板", "sheet")
        case .group: L10n.text("分组", "group")
        case .toolbar: L10n.text("工具栏", "toolbar")
        case .splitgroup: L10n.text("拆分面板", "split view")
        case .region: L10n.text("区域", "region")
        case .navigation: L10n.text("导航栏", "navigation")
        case .button: L10n.text("按钮", "button")
        case .link: L10n.text("链接", "link")
        case .checkbox: L10n.text("复选框", "checkbox")
        case .radio, .radiobutton: L10n.text("单选按钮", "radio button")
        case .slider: L10n.text("滑块", "slider")
        case .switcher: L10n.text("开关", "switch")
        case .menubutton: L10n.text("菜单按钮", "menu button")
        case .menu: L10n.text("菜单", "menu")
        case .menuitem: L10n.text("菜单项", "menu item")
        case .tab: L10n.text("标签页", "tab")
        case .tabgroup: L10n.text("标签页组", "tab group")
        case .image: L10n.text("图片", "image")
        case .webarea: L10n.text("网页", "web area")
        case .canvas: L10n.text("画布", "canvas")
        case .scrollarea: L10n.text("滚动区域", "scroll area")
        case .list: L10n.text("列表", "list")
        case .outline: L10n.text("大纲", "outline")
        case .row: L10n.text("行", "row")
        case .cell: L10n.text("单元格", "cell")
        case .table: L10n.text("表格", "table")
        case .text: L10n.text("文本", "text")
        case .statictext: L10n.text("静态文本", "static text")
        case .heading: L10n.text("标题", "heading")
        case .textarea: L10n.text("文本区域", "text area")
        case .textfield: L10n.text("文本框", "text field")
        case .searchfield: L10n.text("搜索框", "search field")
        case .combobox: L10n.text("组合框", "combo box")
        case .editor: L10n.text("编辑器", "editor")
        }
    }
}
