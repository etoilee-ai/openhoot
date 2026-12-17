import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct SkydiveLearningView: View {
    private typealias Record = SkydiveLearnedRecord
    private enum Removal {
        case selected(Set<Record.ID>)
        case all

        var title: String {
            switch self {
            case .all: L10n.text("清空所有应用的学习记录？", "Clear learned records for all apps?")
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
    private var memory: SkydiveLearningPreferences { session.learning }
    private var locked: Bool { session.active || memory.busy }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if memory.failed {
                HStack {
                    Text(L10n.text("无法读取或更新本地学习记录。", "Couldn’t read or update local learning records."))
                        .foregroundStyle(MainTheme.danger)
                    Spacer()
                    Button(L10n.text("重试", "Retry")) { Task { await memory.refresh() } }
                        .buttonStyle(MainButtonStyle()).disabled(locked)
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .accessibilityIdentifier("skydive.learning.error")
            }
            if memory.records.isEmpty {
                if memory.busy || memory.failed {
                    Spacer()
                } else {
                    ContentUnavailableView(
                        L10n.text("暂无学习记录", "No learned records"), systemImage: "lightbulb",
                        description: Text(
                            L10n.text(
                                "开启学习后，已验证的操作和等待时间会显示在这里。",
                                "When learning is on, verified actions and wait times appear here."))
                    )
                    .accessibilityIdentifier("skydive.learning.empty")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        SkydiveLearningRows(session: session, selection: $selection) { removal = .selected([$0]) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task { await memory.refresh() }
        .onChange(of: memory.records.map(\.id)) { _, ids in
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
            if memory.busy {
                ProgressView().controlSize(.small).accessibilityLabel(L10n.text("正在更新", "Updating"))
            } else {
                let count = memory.records.count
                Text(count == 1 ? L10n.text("1 条记录", "1 record") : L10n.text("\(count) 条记录", "\(count) records"))
                    .foregroundStyle(MainTheme.muted)
            }
            Spacer(minLength: 0)
            Button(L10n.text("删除所选 (\(selection.count))…", "Delete selected (\(selection.count))…")) {
                removal = .selected(selection)
            }
            .disabled(selection.isEmpty || memory.failed)
            .accessibilityIdentifier("skydive.learning.remove")
            Button(L10n.text("全部清空…", "Clear all…")) { removal = .all }
                .disabled(memory.records.isEmpty && !memory.failed)
                .accessibilityIdentifier("skydive.learning.clear")
        }
        .disabled(locked)
        .buttonStyle(MainButtonStyle())
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

}

struct SkydiveLearningRows: View {
    let session: SkydivePresentation
    @Binding var selection: Set<SkydiveLearnedRecord.ID>
    let remove: (SkydiveLearnedRecord.ID) -> Void

    var body: some View {
        let apps = Dictionary(grouping: session.learning.records, by: \.surface.app)
        let headers = apps.values.compactMap(\.first).sorted {
            $0.appTitle.localizedStandardCompare($1.appTitle) == .orderedAscending
        }
        ForEach(headers, id: \.surface.app) { header in
            Section {
                ForEach(apps[header.surface.app] ?? []) { record in
                    row(record)
                    Divider()
                }
            } header: {
                Text(verbatim: header.appTitle).fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(MainTheme.side)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .disabled(session.active || session.learning.busy || session.learning.failed)
    }

    private func row(_ record: SkydiveLearnedRecord) -> some View {
        let details = record.details
        let summary = record.summary
        let selected = Binding(
            get: { selection.contains(record.id) },
            set: { if $0 { selection.insert(record.id) } else { selection.remove(record.id) } })
        return HStack(spacing: 12) {
            Toggle(isOn: selected) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: details)
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: summary)
                        .font(.caption).foregroundStyle(MainTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 6).contentShape(Rectangle())
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel(Text(verbatim: details + ". " + summary))
            .accessibilityIdentifier("skydive.learning.select")
            Button {
                remove(record.id)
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
    fileprivate var label: String {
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
