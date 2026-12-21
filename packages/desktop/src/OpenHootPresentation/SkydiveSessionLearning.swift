import Foundation
import OpenHootContracts
import OpenHootInterface

/// One listening session. A switch between windows can reuse the current session's
/// guides, but neither a previous session nor the history viewer can supply them.
package struct SkydiveSessionLearning {
    private struct Entry {
        let guide: SkydiveGuideRecord
        let size: Int
    }

    private var entries: [String: [Entry]] = [:]
    private var recent: [String] = []

    package mutating func guides(for scope: String) -> [SkydiveGuideRecord] {
        recent.removeAll { $0 == scope }
        recent.append(scope)
        // Keep at most 32 app or website scopes, each fitting one helper reply.
        if recent.count > 32 { entries.removeValue(forKey: recent.removeFirst()) }
        return entries[scope, default: []].map(\.guide)
    }

    /// The helper emits deltas for a single scope. Apply them synchronously so
    /// a late write cannot reach the next session or outlive chat finalization.
    package mutating func receive(_ delta: [SkydiveGuideRecord]) -> [String] {
        guard let first = delta.first, delta.count <= 32, first.scope == recent.last,
            delta.allSatisfy({ $0.scope == first.scope && $0.validated() })
        else { return [] }
        let ids = Set(delta.map(\.id))
        guard ids.count == delta.count else { return [] }
        let encoder = JSONEncoder()
        let changed = delta.compactMap { guide -> Entry? in
            guard let size = try? encoder.encode(guide).count else { return nil }
            return Entry(guide: guide, size: size + 1)
        }
        guard changed.count == delta.count else { return [] }
        var next = changed + (entries[first.scope] ?? []).filter { !ids.contains($0.guide.id) }
        next.sort { $0.guide.rank > $1.guide.rank }
        var budget = 480 * 1024 - 2
        entries[first.scope] = next.prefix(128).filter { item in
            guard item.size <= budget else { return false }
            budget -= item.size
            return true
        }
        return Self.descriptions(delta)
    }

    /// A list of controls is evidence of availability only. Keep it distinct
    /// from a demonstrated route or a successful agent action.
    private static func descriptions(_ delta: [SkydiveGuideRecord]) -> [String] {
        var notes = [String]()
        var controls = ""
        for item in delta where item.status != .review {
            let prefix = item.name + " · "
            if item.kind == .capability {
                let label = item.control.label + (item.control.shortcut.map { " (\($0))" } ?? "")
                if controls.count + label.count > 285 {
                    notes.append(controls)
                    controls = ""
                }
                controls +=
                    controls.isEmpty
                    ? prefix + L10n.text("可用控件 · ", "Controls · ") + label : " · " + label
            } else if !item.steps.isEmpty && (item.status == .verified || item.status == .practiced) {
                let source =
                    item.kind == .demonstration
                    ? L10n.text("用户示范", "Demonstration") : L10n.text("已验证", "Verified")
                let path = item.steps.map(\.actionTitle).joined(separator: " → ")
                let effect = item.effect.flatMap(SkydiveMemory.Role.init(rawValue:)).map { " → " + $0.label } ?? ""
                notes.append(prefix + source + " · " + path + effect)
            }
        }
        if !controls.isEmpty { notes.append(controls) }
        return notes
    }

    /// The helper retains its own timing estimates. Present only corroborated
    /// transitions, never the archive, application fingerprint or input values.
    package static func timings(_ data: Data) -> [String] {
        guard let entries = try? SkydiveMemory.decode(data).timings else { return [] }
        return entries.filter(\.repeated).map { timing in
            let change = timing.transition
            let next = change.next.label
            let duration = timing.ticks * 20
            return change.tool.label(on: change.target) + " → "
                + L10n.text("约 \(duration) 毫秒后\(next)就绪", "\(next) ready after about \(duration) ms")
        }
    }
}

extension SkydiveGuideRecord {
    fileprivate var rank: Int {
        switch status {
        case .practiced: 3
        case .verified: 2
        case .discovered: 1
        case .review: 0
        }
    }
}

extension SkydiveGuideRecord.Step {
    fileprivate var actionTitle: String {
        let label = control.label
        let action =
            switch operation {
            case "click": L10n.text("点击「\(label)」", "Click “\(label)”")
            case "shortcut": L10n.text("按 \(control.shortcut ?? label)", "Press \(control.shortcut ?? label)")
            case "check": L10n.text("勾选「\(label)」", "Check “\(label)”")
            case "type": L10n.text("在「\(label)」输入本次内容", "Enter current input in “\(label)”")
            case "until": L10n.text("等待「\(label)」", "Wait for “\(label)”")
            case "expect": L10n.text("检查「\(label)」", "Verify “\(label)”")
            default: label
            }
        guard let state else { return action }
        let condition =
            switch state {
            case "focused": L10n.text("已聚焦", "focused")
            case "selected": L10n.text("已选中", "selected")
            case "checked": L10n.text("已勾选", "checked")
            case "expanded": L10n.text("已展开", "expanded")
            case "collapsed": L10n.text("已折叠", "collapsed")
            case "empty": L10n.text("为空", "empty")
            default: state
            }
        return "\(action) (\(condition))"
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
