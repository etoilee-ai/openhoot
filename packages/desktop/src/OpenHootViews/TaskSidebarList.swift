import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Show the latest tasks in the sidebar, one title per row. Hide cancelled tasks.
/// Show ten tasks at a time. More adds a page and Collapse folds the list.
/// Once the list has focus, the arrow keys move between tasks.
struct TaskSidebarList: View {
    let model: ActivityOverlayModel
    @Bindable var state: MainWindowState
    /// What the tasks page shows now.
    let focus: TaskFocus?
    @FocusState private var focused: Bool
    /// The first row 更多 added, scrolled into view.
    @State private var added: TaskFocus?

    /// A status symbol sits under the 任务 symbol and the title follows it: a slight indent only
    /// (owner 2026-12-04).
    private static let indent: CGFloat = 16
    private static let symbol: CGFloat = 14
    private static let gap: CGFloat = 6
    private static let titles = indent + symbol + gap
    private static let rowHeight: CGFloat = 28
    private static let spacing: CGFloat = 1

    var body: some View {
        let listed = TaskList.listed(model.allTasks)
        let tasks = Array(listed.prefix(state.taskListShown))
        let rows = tasks.count
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Self.spacing) {
                        ForEach(tasks) { taskRow($0) }
                    }
                }
                .scrollIndicators(.automatic).scrollBounceBehavior(.basedOnSize)
                .frame(height: Self.height(rows: min(rows, TaskList.page)))
                .onChange(of: focus) { _, focus in
                    if let focus { proxy.scrollTo(focus) }
                }
                .onChange(of: added) { _, row in
                    guard let row else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(row, anchor: .top) }
                    added = nil
                }
            }
            if listed.count > tasks.count || state.taskListShown > TaskList.page {
                pager(more: listed.count > tasks.count ? listed[tasks.count] : nil)
            }
        }
        .padding(.vertical, 4)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.upArrow) { move(-1, in: tasks) }
        .onKeyPress(.downArrow) { move(1, in: tasks) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("任务列表", "Task list"))
    }

    /// The list's height: its rows, up to one page; more scroll within it.
    static func height(rows: Int) -> CGFloat {
        guard rows > 0 else { return 0 }
        return CGFloat(rows) * rowHeight + CGFloat(rows - 1) * spacing
    }

    /// 更多 shows the next page from `more`; 收起 folds the list once more than a page shows.
    private func pager(more: TaskSnapshot?) -> some View {
        HStack(spacing: 14) {
            if let more {
                pagerButton(L10n.text("更多", "More"), symbol: "chevron.down") {
                    state.taskListShown += TaskList.page
                    added = .task(more.id)
                }
            }
            if state.taskListShown > TaskList.page {
                pagerButton(L10n.text("收起", "Collapse"), symbol: "chevron.up") {
                    state.foldTasks()
                }
            }
        }
        // Under the titles, past the symbol column.
        .padding(.leading, Self.titles).frame(height: 26)
    }

    private func pagerButton(_ title: String, symbol: String, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 12)).foregroundStyle(MainTheme.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open(_ focus: TaskFocus) {
        if case .task = focus { model.onTaskDetailOpened?("main_window") }
        state.selection = .tasks
        state.taskFocus = focus
        focused = true
    }

    private func move(_ step: Int, in tasks: [TaskSnapshot]) -> KeyPress.Result {
        guard !tasks.isEmpty else { return .ignored }
        var index = 0
        if case .task(let id)? = focus, let current = tasks.firstIndex(where: { $0.id == id }) {
            index = min(max(current + step, 0), tasks.count - 1)
        }
        if focus != .task(tasks[index].id) { model.onTaskDetailOpened?("main_window") }
        state.taskFocus = .task(tasks[index].id)
        return .handled
    }

    private func taskRow(_ task: TaskSnapshot) -> some View {
        let look = TaskStatusLook(task: task)
        // Only what still needs watching or failed carries a symbol.
        let quiet = look.phase == nil && task.status == .done
        return row(
            .task(task.id), title: task.title,
            accessibility: L10n.text("\(task.title)、\(look.word)", "\(task.title), \(look.word)")
        ) {
            if !quiet { TaskStatusIcon(task: task, size: 12) }
        }
        .help(task.title)
    }

    private func row<Icon: View>(
        _ target: TaskFocus, title: String, count: Int? = nil, accessibility: String? = nil,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        let selected = state.selection == .tasks && focus == target
        return Button {
            open(target)
        } label: {
            HStack(spacing: Self.gap) {
                // The slot stays when a row has no symbol, so every title starts in one column.
                Color.clear.frame(width: Self.symbol, height: Self.symbol).overlay { icon() }
                Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(MainTheme.text)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(MainTheme.running)
                }
            }
            .padding(.leading, Self.indent).padding(.trailing, 8).frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(MainNavigationStyle(selected: selected))
        .accessibilityLabel(accessibility ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(target)
    }
}
