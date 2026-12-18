import OpenHootContracts
import OpenHootInterface
import SwiftUI

/// Show what the record actually observed. Keep hashed utterances and internal IDs out of the UI.
struct SkydiveGuideDetails: View {
    let guide: SkydiveGuideRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: guide.details).fontWeight(.medium)
                if let shortcut = guide.control.shortcut {
                    Text(verbatim: shortcut)
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(MainTheme.muted)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(MainTheme.soft, in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer(minLength: 0)
                Text(verbatim: guide.statusTitle).font(.caption.weight(.medium)).foregroundStyle(statusColor)
                    .fixedSize()
            }
            if !guide.steps.isEmpty {
                Text(verbatim: guide.steps.map(\.actionTitle).joined(separator: " → ")).lineSpacing(3)
            }
            if let issue = guide.issue {
                let location = guide.failedStep.map { L10n.text("第 \($0) 步", "Step \($0)") + " · " } ?? ""
                Text(verbatim: location + issue.title).font(.caption).foregroundStyle(MainTheme.running)
            }
            Text(verbatim: guide.summary).font(.caption).foregroundStyle(MainTheme.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var statusColor: Color {
        switch guide.status {
        case .discovered: MainTheme.muted
        case .verified, .practiced: MainTheme.done
        case .review: MainTheme.running
        }
    }
}

extension SkydiveGuideRecord {
    var details: String {
        let area = control.visual == nil ? control.region : L10n.text("视觉识别", "Visual")
        let path = [area, control.label].compactMap { $0 }.joined(separator: " › ")
        guard let semantic, let category = SkydiveControlTag.Category(rawValue: semantic),
            control.label.localizedCaseInsensitiveCompare(category.displayName) != .orderedSame
        else { return path }
        return "\(category.displayName) · \(path)"
    }

    var statusTitle: String {
        switch status {
        case .discovered: L10n.text("已发现", "Discovered")
        case .verified: L10n.text("已验证", "Verified")
        case .practiced: L10n.text("已熟练", "Practiced")
        case .review: L10n.text("待复核", "Needs review")
        }
    }

    var summary: String {
        let source =
            switch kind {
            case .capability: L10n.text("界面观察", "Observed control")
            case .skill: L10n.text("学到的技能", "Learned skill")
            case .demonstration: L10n.text("你的示范", "Your demonstration")
            }
        var parts = [source]
        if let cue = control.visual {
            parts.append(
                L10n.text(
                    "上次位置为 8×8 网格第 \(cue.row + 1) 行、第 \(cue.column + 1) 列",
                    "Last seen in 8×8 grid at row \(cue.row + 1), column \(cue.column + 1)"))
        }
        if !steps.isEmpty && !canBind { parts.append(L10n.text("仅作提示", "Hint only")) }
        if alternativeID != nil { parts.append(L10n.text("已找到替代操作", "Alternative found")) }
        if let role = SkydiveMemory.Role(rawValue: control.role) { parts.append(role.label) }
        if revision.wholeMatch(of: #/[0-9]+(?:\.[0-9]+){0,4}/#) != nil, revision.count <= 18 {
            parts.append(L10n.text("版本 \(revision)", "Version \(revision)"))
        }
        if let effect, let role = SkydiveMemory.Role(rawValue: effect) {
            parts.append(L10n.text("结果为\(role.label)", "Resulting \(role.label)"))
        }
        if uses > 0 { parts.append(L10n.text("使用 \(uses) 次", "Used \(uses)×")) }
        if successes + failures > 0 {
            parts.append(L10n.text("成功 \(successes) 次，失败 \(failures) 次", "\(successes) succeeded, \(failures) failed"))
        }
        parts.append(Date(timeIntervalSince1970: Double(updated)).formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: "  ·  ")
    }

    var accessibilityTitle: String {
        [
            details, control.shortcut, statusTitle, issue?.title, steps.map(\.actionTitle).joined(separator: ", "),
            summary,
        ]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

extension SkydiveControlTag.Category {
    fileprivate var displayName: String {
        switch self {
        case .search: L10n.text("搜索", "Search")
        case .navigation: L10n.text("导航", "Navigation")
        case .settings: L10n.text("设置", "Settings")
        case .help: L10n.text("帮助", "Help")
        case .filter: L10n.text("筛选", "Filter")
        case .sort: L10n.text("排序", "Sort")
        case .edit: L10n.text("编辑", "Edit")
        case .view: L10n.text("查看", "View")
        case .create: L10n.text("新建", "Create")
        case .share: L10n.text("分享", "Share")
        case .export: L10n.text("导出", "Export")
        case .importData: L10n.text("导入", "Import")
        case .select: L10n.text("选择", "Select")
        case .format: L10n.text("格式", "Format")
        case .history: L10n.text("历史", "History")
        case .account: L10n.text("账户", "Account")
        case .tools: L10n.text("工具", "Tools")
        case .zoom: L10n.text("缩放", "Zoom")
        case .undo: L10n.text("撤销", "Undo")
        case .redo: L10n.text("重做", "Redo")
        case .open: L10n.text("打开", "Open")
        case .save: L10n.text("保存", "Save")
        case .close: L10n.text("关闭", "Close")
        case .preferences: L10n.text("偏好设置", "Preferences")
        }
    }
}

extension SkydiveGuideRecord.Issue {
    fileprivate var title: String {
        switch self {
        case .missing: L10n.text("未找到控件", "Control not found")
        case .ambiguous: L10n.text("多个控件符合条件", "Multiple controls matched")
        case .changed: L10n.text("界面已变化", "Interface changed")
        case .timedOut: L10n.text("等待超时", "Timed out")
        case .denied: L10n.text("无法访问", "Access denied")
        case .uncertain: L10n.text("无法确认结果", "Couldn’t verify the result")
        case .corrected: L10n.text("你纠正了操作", "You corrected this action")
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
