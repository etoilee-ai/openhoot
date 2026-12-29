import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Tasks for Voice Assistant: a list, and the open one beside it.
struct TasksPage: View {
    let model: ActivityOverlayModel
    @Bindable var state: MainWindowState
    let details: CaptureDetailStore
    let recordActions: RecordActions
    let hotkey: HotkeyMonitor
    /// The day the times are told from.
    @State private var now = Date()

    var body: some View {
        // The task last opened while it is still there, otherwise the one that most needs the person.
        let all = model.allTasks
        let focus = TaskList.focus(state.taskFocus, tasks: all)
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: MainSection.tasks.title) {
                if focus != nil { TaskShortcutHint(gesture: gesture, state: state).padding(.bottom, 4) }
            }
            .padding(.top, PageMetrics.top).padding(.horizontal, MainTheme.pageInset)
            PageRule().padding(.top, PageMetrics.titleGap).padding(.horizontal, MainTheme.pageInset)
            if let focus, let task = all.first(where: { focus == .task($0.id) }) {
                HStack(spacing: 0) {
                    TaskListColumn(tasks: TaskList.listed(all, open: focus), focus: focus, now: now) {
                        model.onTaskDetailOpened?("main_window")
                        state.taskFocus = $0
                    }
                    Hairline(vertical: true)
                    TaskDetail(
                        task: task, model: model, state: state, details: details, recordActions: recordActions,
                        now: now
                    )
                    // Another task starts at the top of its text.
                    .id(task.id)
                }
                .padding(.leading, MainTheme.pageInset)
            } else {
                TasksEmptyView(gesture: gesture, state: state).padding(.top, 24).padding(
                    .horizontal, MainTheme.pageInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: focus) {
            // The page keeps what it opened, and the list shows it.
            if state.taskFocus != focus { state.taskFocus = focus }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)
        ) { _ in now = Date() }
    }

    /// What starts a task from any app; nil while macOS or another app keeps the shortcut from working.
    private var gesture: String? {
        hotkey.problem(for: .openHootTask) == nil ? hotkey.openHootTaskGesture.text : nil
    }
}

/// How to start a task, beside the page's title.
struct TaskShortcutHint: View {
    /// The shortcut in words; nil while it does not work.
    let gesture: String?
    let state: MainWindowState

    var body: some View {
        if let gesture {
            Text(L10n.text("\(gesture)，说出你想做的事。", "\(gesture) and say what you’d like done."))
                .foregroundStyle(MainTheme.muted).lineLimit(1).frame(height: 20)
        } else {
            Button(
                L10n.text("语音助手的快捷键现在用不了，去设置", "The Voice Assistant shortcut isn’t working. Open Settings")
            ) { state.open(.settings) }
            .buttonStyle(PlainWordStyle(color: MainTheme.accent)).frame(height: 20)
        }
    }
}

struct TasksEmptyView: View {
    let gesture: String?
    let state: MainWindowState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TightText(L10n.text("还没有任务", "No tasks yet"), size: 22, tracking: -0.4)
                .accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(MainTheme.muted).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if gesture == nil {
                    Button(L10n.text("打开设置", "Open Settings")) { state.open(.settings) }
                        .buttonStyle(PageButtonStyle(primary: true))
                }
                Button(L10n.text("去首页", "Go to Home")) { state.open(.home) }.buttonStyle(PageButtonStyle())
            }
            .padding(.top, 10)
        }
    }

    private var text: String {
        guard let gesture else {
            return L10n.text(
                "告诉语音助手你想做什么。它的快捷键现在用不了，请先在设置里换一个。",
                "Tell Voice Assistant what you’d like done. Its shortcut isn’t working, so choose another one in Settings first."
            )
        }
        return L10n.text(
            "\(gesture)，说出你想做的事。任务进展和结果会显示在这里。",
            "\(gesture) and say what you’d like done. Task progress and results will appear here.")
    }
}
