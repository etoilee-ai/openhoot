import OpenHootContracts
import OpenHootInterface
import SwiftUI

/// The tasks page's list. Once it has the keyboard, the arrow keys move between tasks.
struct TaskListColumn: View {
    static let width: CGFloat = 348
    /// The rows keep their width beside a scroll bar that is always shown.
    private static let rowWidth: CGFloat = 324

    let tasks: [TaskSnapshot]
    let focus: TaskFocus?
    let now: Date
    let open: (TaskFocus) -> Void
    @FocusState private var focused: Bool
    @ReduceMotion private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(tasks) { task in
                        let target = TaskFocus.task(task.id)
                        TaskListRow(task: task, selected: focus == target, now: now) {
                            focused = true
                            open(target)
                        }
                        .id(target)
                    }
                }
                .frame(width: Self.rowWidth).padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                focused = true
                if let focus { proxy.scrollTo(focus, anchor: .center) }
            }
            .onChange(of: focus) { _, focus in
                guard let focus else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { proxy.scrollTo(focus) }
            }
        }
        .frame(width: Self.width)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("任务列表", "Task list"))
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let target = TaskList.moved(step, from: focus, in: tasks) else { return .ignored }
        if target != focus { open(target) }
        return .handled
    }
}

struct TaskListRow: View {
    let task: TaskSnapshot
    let selected: Bool
    let now: Date
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let look = TaskStatusLook(task: task)
        let time = TaskList.time(task.startedAt, now: now)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title).font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundStyle(MainTheme.text).lineSpacing(3).lineLimit(2)
                    .multilineTextAlignment(.leading).padding(.vertical, 1.5)
                HStack(spacing: 10) {
                    Text(time).foregroundStyle(MainTheme.muted)
                    Spacer(minLength: 0)
                    Text(look.word).fontWeight(.semibold).foregroundStyle(look.tone)
                }
                .font(.system(size: 13)).monospacedDigit().lineLimit(1).frame(height: 18)
            }
            .padding(.leading, selected ? 16 : 0)
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(MainTheme.text).frame(width: 5) }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .opacity(hovering && !selected ? 0.7 : 1)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .padding(.bottom, 1).overlay(alignment: .bottom) { Hairline() }
        .help(task.title)
        .accessibilityLabel(
            L10n.text("\(task.title)，\(time)，\(look.word)", "\(task.title), \(time), \(look.word)")
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
