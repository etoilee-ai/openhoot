import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// What the tasks page and the card under a sentence both show of a task.
extension TaskSnapshot {
    /// The task returned or reported something in words.
    var hasText: Bool { detail?.isEmpty == false || summaryText()?.isEmpty == false }

    /// What Copy result copies: everything the task returned, a line from the core in the person's
    /// language. A wait or a question has no result yet.
    var copyableResult: String? {
        guard !deferred, hasText else { return nil }
        guard summaryProblem != nil else { return resultText }
        return [summaryText(), detail].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n\n")
    }

    /// A replica's rating belongs to the device that ran it; this one cannot save it.
    var ratable: Bool { source == nil && status == .done && revision != nil }

    /// A question that can be read: an older core may send one without its words.
    var asksPerson: Bool { status == .asking && questionText()?.isEmpty == false }

    /// OpenHoot's own question already offers cancelling among its answers.
    @MainActor var cancellable: Bool {
        if status == .running || status == .proposed { return true }
        return deferred && !(ActivityOverlayModel.canReply(self) && TaskWaitText.optionsCancel(self))
    }

    /// Relative links in the result start from the task's folder on this Mac.
    var resultFolder: URL? {
        remote == nil && source == nil ? TaskFolder.workingDirectory(for: self) : nil
    }
}

/// A quiet line about the task rather than from it.
struct TaskNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(MainTheme.muted).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

/// A task's own words, in the size of a page's text. A single line is 22 high, as on every page.
struct TaskText: View {
    static let lead: CGFloat = 2
    let text: String
    var color = MainTheme.text
    var weight = Font.Weight.regular
    init(_ text: String, color: Color = MainTheme.text, weight: Font.Weight = .regular) {
        self.text = text
        self.color = color
        self.weight = weight
    }

    var body: some View {
        Text(text).font(.system(size: 15, weight: weight)).foregroundStyle(color).lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .padding(.vertical, Self.lead)
    }
}

/// Where a task stands and what it returned: how far it is, what it waits for, or its result. Its
/// parts take the spacing of the stack around them.
struct TaskOutcomeView: View {
    let task: TaskSnapshot
    /// The words of the turn, when they stand right above.
    var said: String?

    var body: some View {
        let machine = RemoteText.machine(task)
        if let phase = RemotePhase(task), let line = RemoteText.phaseLine(phase, machine: machine) {
            TaskNote(line)
        } else if task.status != .running, let machine {
            TaskNote(RemoteText.onMachine(machine))
        }
        if task.status != .failed, task.status != .cancelled { late }
        switch task.status {
        case .waiting, .asking:
            wait
            // What the agent reported with its wait or question; not a result yet.
            if let detail = task.detail, !detail.isEmpty { markdown(detail) }
        case .running, .proposed:
            progress
            if task.hasText { returned }
        case .done:
            if task.hasText {
                returned
            } else {
                TaskText(L10n.text("这次没有文字结果。", "This one returned no text."))
            }
        case .failed:
            VStack(alignment: .leading, spacing: 6) {
                TaskText(L10n.text("这次失败了。", "This one failed."), weight: .semibold)
                late
                returned
            }
        case .cancelled:
            TaskText(L10n.text("这次已取消。", "This one was cancelled."))
            late
            returned
        }
        if task.resultMode == .pending { TaskNote(L10n.text("正在整理结果…", "Preparing the result…")) }
        if let error = task.resultErrorText() { TaskNote(error) }
    }

    /// What the other Mac returned after the task had ended here.
    @ViewBuilder private var late: some View {
        if let late = task.remote?.late {
            LateResultView(late: late, cancelled: task.status == .cancelled, font: .system(size: 13))
        }
    }

    /// What was added to the task, how far it is, or what it was asked to do.
    @ViewBuilder private var progress: some View {
        let followUp = task.followUpLine()
        if let followUp { TaskText(followUp) }
        if let progress = task.progressLine(), !progress.isEmpty {
            TaskText(progress, color: followUp == nil ? MainTheme.text : MainTheme.muted)
        } else if !task.hasText, followUp == nil {
            let request = task.dispatchLine()
            // A proposed task only waits for the person; nothing works on it yet.
            let state =
                task.status == .running ? L10n.text("正在处理…", "Working on it…") : TaskStatusLook(task: task).word
            TaskText(request.isEmpty || request == said ? state : request, color: MainTheme.muted)
        }
    }

    /// A line the core wrote stands above the agent's text; the agent's own first line is part of it.
    @ViewBuilder private var returned: some View {
        let summary = task.summaryText().flatMap { $0.isEmpty ? nil : $0 }
        if let detail = task.detail, !detail.isEmpty {
            if task.summaryProblem != nil {
                if let summary { TaskText(summary) }
                markdown(detail)
            } else {
                markdown(task.resultText ?? detail)
            }
        } else if let summary {
            TaskText(summary)
        }
    }

    private func markdown(_ text: String) -> some View {
        MarkdownView(text, native: true, baseDirectory: task.resultFolder).textSelection(.enabled)
            .padding(.vertical, TaskText.lead)
    }

    /// What a waiting task waits for, in the agent's words, and what continues it.
    @ViewBuilder private var wait: some View {
        let note = task.wait?.note ?? (task.status == .waiting ? task.summaryText() : nil)
        let lines = TaskWaitText.wakeLines(of: task)
        if note?.isEmpty == false || !lines.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let note, !note.isEmpty {
                    TaskText(note, color: task.status == .asking ? MainTheme.muted : MainTheme.text)
                }
                ForEach(lines, id: \.self) { line in
                    TaskText(line, color: note?.isEmpty == false ? MainTheme.muted : MainTheme.text)
                }
            }
        }
    }
}

/// The question a task puts, with a button for each answer it offers.
struct TaskQuestionView: View {
    let task: TaskSnapshot
    let model: ActivityOverlayModel
    var small = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TaskText(task.questionText() ?? "", weight: .semibold)
            if let ask = task.ask, !ask.options.isEmpty, ActivityOverlayModel.canReply(task) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { options(ask) }
                    VStack(alignment: .leading, spacing: 8) { options(ask) }
                }
            }
        }
    }

    /// Each button sends the option exactly as the core gave it.
    private func options(_ ask: TaskAskSnapshot) -> some View {
        ForEach(ask.options, id: \.self) { option in
            let title = TaskWaitText.option(option, of: ask)
            Button(title) { model.reply(task, answer: option, kind: .option) }
                .buttonStyle(PageButtonStyle(small: small)).disabled(!model.connected).help(title)
        }
    }
}

/// How the task got there, each part closed until wanted: its tool calls, its log, and what
/// connectors did. `revision` keeps the calls to one turn's.
struct TaskProcessView: View {
    let task: TaskSnapshot
    let details: CaptureDetailStore
    @Bindable var state: MainWindowState
    var revision: Int?

    private var events: [CaptureDetail.Event] { details.detail?.events(for: task.id) ?? [] }

    var body: some View {
        let calls = task.remoteConnectorCalls ?? []
        let receipts = task.actionReceipts ?? []
        VStack(alignment: .leading, spacing: 0) {
            if task.source == nil, task.remote == nil {
                TaskCallHistoryView(task: task, details: details, revision: revision)
            } else if calls.isEmpty, receipts.isEmpty, details.hasEmptyExecutionLog(for: task.id) {
                TaskNote(L10n.text("当前没有可显示的执行过程。", "No execution log is available."))
            }
            if !events.isEmpty { log }
            if details.unavailable {
                TaskNote(L10n.text("执行过程暂不可用，正在重试。", "Execution log unavailable. Retrying."))
                    .padding(.top, 4)
            }
            if !calls.isEmpty {
                TaskStateList(
                    title: L10n.text("连接器调用", "Connector calls"),
                    rows: calls.map {
                        (
                            "\($0.connector) · \($0.tool)",
                            AppText.connectorOutcome($0.state, running: task.status == .running).text
                        )
                    })
            }
            if !receipts.isEmpty {
                TaskStateList(
                    title: L10n.text("操作回执", "Action receipts"),
                    rows: receipts.map {
                        ($0.connector.rawValue, AppText.connectorOutcome($0.state.rawValue, running: false).text)
                    })
            }
        }
    }

    private var log: some View {
        let count = L10n.text("\(events.count) 条执行记录", "Log entries: \(events.count)")
        let elapsed = task.finishedAt.map { Int(max(0, $0 - task.startedAt) / 1000) }
            .map { L10n.text("用时 \($0) 秒", "Elapsed: \($0) s") }
        return TaskDisclosure(
            title: [count, elapsed].compactMap { $0 }.joined(separator: " · "),
            expanded: Binding(
                get: { state.expandedSteps.contains(task.id) },
                set: { open in
                    if open { state.expandedSteps.insert(task.id) } else { state.expandedSteps.remove(task.id) }
                })
        ) {
            VStack(alignment: .leading, spacing: 6) {
                if details.stale {
                    TaskNote(L10n.text("以下为上次收到的执行记录", "Showing the last received execution log"))
                }
                ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(PageText.time(Date(timeIntervalSince1970: event.at / 1000))).monospacedDigit()
                        Text(event.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                }
            }
            .padding(.leading, TaskDisclosureMark.indent).padding(.bottom, 6)
        }
    }
}

/// A closed line that opens what stands under it.
struct TaskDisclosure<Content: View>: View {
    let title: String
    @Binding var expanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 0) {
                    TaskDisclosureMark(expanded: expanded)
                    Text(title).monospacedDigit()
                }
                .frame(height: 28)
            }
            .buttonStyle(PlainWordStyle())
            .accessibilityValue(TaskDisclosureMark.value(expanded))
            if expanded { content() }
        }
    }
}

/// The arrow before a line that opens; what it opens starts under the words.
struct TaskDisclosureMark: View {
    static let indent: CGFloat = 18
    let expanded: Bool
    var small = false
    @ReduceMotion private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: small ? 8 : 10, weight: .semibold))
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: expanded)
            .frame(width: 12).frame(width: Self.indent, alignment: .leading).accessibilityHidden(true)
    }

    static func value(_ expanded: Bool) -> String {
        expanded ? L10n.text("已展开", "Expanded") : L10n.text("已折叠", "Collapsed")
    }
}

/// Names and how each ended, on lines that open together.
private struct TaskStateList: View {
    let title: String
    let rows: [(name: String, state: String)]
    @State private var expanded = false

    var body: some View {
        TaskDisclosure(title: title, expanded: $expanded) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                    Spacer(minLength: 0)
                    Text(row.state)
                }
                .font(.system(size: 13)).foregroundStyle(MainTheme.muted).frame(height: 24)
                .padding(.leading, TaskDisclosureMark.indent)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A turn a later change replaced: its tool calls and, on demand, what it returned.
struct TaskEarlierTurn: View {
    let task: TaskSnapshot
    let revision: Int
    let details: CaptureDetailStore
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(open ? L10n.text("收起这次的结果", "Hide this result") : L10n.text("查看这次的结果 ›", "View this result ›")) {
                open.toggle()
                if open { Task { await details.loadRevision(task: task.id, revision: revision) } }
            }
            .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(MainTheme.accent)
            if open {
                result.padding(.leading, 14)
                    .overlay(alignment: .leading) { Hairline(vertical: true) }
            }
        }
    }

    @ViewBuilder private var result: some View {
        switch details.revisions[CaptureDetailStore.revisionKey(task: task.id, revision: revision)] {
        case .loaded(let result):
            VStack(alignment: .leading, spacing: 8) { returned(result) }
        case .unavailable:
            TaskNote(L10n.text("读不到这次的结果。", "This result is not available."))
        case .loading, nil:
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder private func returned(_ result: TaskRevisionResult) -> some View {
        let text = text(of: result)
        switch result.status {
        case .running:
            switch result.endedBy {
            case .change:
                TaskNote(L10n.text("这次还没完成就被修改了。", "Changed again before this one finished."))
            case .cancel: TaskNote(L10n.text("这次已取消。", "This one was cancelled."))
            case nil: TaskNote(L10n.text("这次没有完成。", "This one did not finish."))
            }
        case .cancelled: TaskNote(L10n.text("这次已取消。", "This one was cancelled."))
        // This turn ended asking to continue later or asking the person.
        case .waiting, .asking, .proposed:
            TaskNote(L10n.text("这次之后转为等待。", "This one ended waiting to continue later."))
            if !text.isEmpty { TaskText(text) }
        case .failed:
            TaskNote(L10n.text("这次失败了。", "This one failed."))
            if !text.isEmpty { TaskText(text) }
        case .done:
            if text.isEmpty {
                TaskNote(L10n.text("这次没有文字结果。", "This one returned no text."))
            } else {
                MarkdownView(text, native: true, baseDirectory: TaskFolder.workingDirectory(for: task))
                    .textSelection(.enabled)
                TaskCopyButton(text: text, title: L10n.text("复制这次的结果", "Copy this result"), small: true)
            }
        }
        if let late = result.late {
            LateResultView(late: late, cancelled: result.status == .cancelled, font: .system(size: 13))
        }
    }

    /// An earlier turn's summary and text join the way the task's own do.
    private func text(of result: TaskRevisionResult) -> String {
        var turn = task
        turn.summary = result.summary
        turn.detail = result.detail
        return turn.resultText ?? ""
    }
}

// MARK: Actions

/// Copies the whole text; the button keeps its width while it says so.
struct TaskCopyButton: View {
    let text: String
    let title: String
    var primary = false
    var small = false
    @State private var copied = false

    var body: some View {
        Button {
            copied = CopyFeedback.copy(text)
        } label: {
            ZStack {
                Text(title).hidden().accessibilityHidden(true)
                Text(copied ? CopyFeedback.confirmation : title)
            }
        }
        .buttonStyle(PageButtonStyle(primary: primary, small: small))
        .accessibilityLabel(copied ? CopyFeedback.confirmation : title)
        .copyConfirmation($copied)
    }
}

/// Opens a page an earlier version of OpenHoot drew for the result.
struct TaskResultPageButton: View {
    let task: TaskSnapshot
    let model: ActivityOverlayModel
    @AppStorage(AppPreferences.resultPagesKey) private var resultPages = AppPreferences.resultPagesDefault

    var body: some View {
        if resultPages, task.source == nil, task.copyableResult != nil, model.canShowResult(task) {
            Button(L10n.text("打开结果页面", "Open result page")) { model.onShowResult?(task) }
                .buttonStyle(PlainWordStyle())
                .help(L10n.text("打开此任务的结果页面", "Open this task’s result page"))
                .accessibilityLabel(L10n.text("打开结果页面：\(task.title)", "Open result page: \(task.title)"))
        }
    }
}

struct TaskCancelButton: View {
    let task: TaskSnapshot
    let model: ActivityOverlayModel

    var body: some View {
        Button(L10n.text("取消任务", "Cancel task"), role: .destructive) { model.cancel(task: task.id) }
            .buttonStyle(PlainWordStyle())
            .disabled(!model.connected || RemotePhase(task) == .cancelling)
    }
}

/// Wakes a waiting task now instead of at its condition.
struct TaskRunNowButton: View {
    let task: TaskSnapshot
    let model: ActivityOverlayModel
    var small = false

    var body: some View {
        if task.status == .waiting, ActivityOverlayModel.canReply(task) {
            Button(TaskWaitText.runNow()) { model.reply(task, answer: nil) }
                .buttonStyle(PageButtonStyle(small: small)).disabled(!model.connected)
        }
    }
}
