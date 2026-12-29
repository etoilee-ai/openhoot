import OpenHootClient
import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// A task under the sentence that started or changed it, in the live transcript on Home. It opens
/// in place; the tasks page shows the same parts beside its list.
package struct MainTaskCard: View {
    package let task: TaskSnapshot
    package let model: ActivityOverlayModel
    @Bindable var state: MainWindowState
    package let details: CaptureDetailStore
    package let recordActions: RecordActions
    /// Shown under the sentence that changed the task rather than the one that dispatched it.
    var amended = false
    /// Where this copy of the card sits: the same task can show under several sentences, and each
    /// copy opens on its own.
    var placement: String?
    /// Offers the sentence that dispatched the task, where the card does not stand under it.
    var sourceLink = false

    /// The text starts right of the status symbol.
    private static let textInset: CGFloat = 46

    private var expansionKey: String { placement.map { "\($0):\(task.id)" } ?? task.id }
    private var expanded: Bool { state.expandedTasks.contains(expansionKey) }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if expanded {
                    state.expandedTasks.remove(expansionKey)
                } else {
                    state.expandedTasks.insert(expansionKey)
                    model.onTaskDetailOpened?("main_window")
                }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .accessibilityValue(TaskDisclosureMark.value(expanded))
            .accessibilityHint(L10n.text("展开或收起任务详情", "Expand or collapse task details"))

            // A question waits for the person, so it shows whether or not the card is expanded.
            if task.asksPerson {
                VStack(alignment: .leading, spacing: 10) {
                    TaskQuestionView(task: task, model: model, small: true)
                    if task.ask != nil, ActivityOverlayModel.canReply(task) {
                        TaskReplyField(task: task, model: model, compact: true).id(task.questionReference)
                    }
                }
                .padding(.leading, Self.textInset).padding(.trailing, 14).padding(.bottom, 12)
            }

            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    history
                    TaskOutcomeView(task: task, said: task.quotes(sentenceText: details.sentenceText).last?.text)
                    actions
                    TaskProcessView(task: task, details: details, state: state)
                }
                .padding(.leading, Self.textInset).padding(.trailing, 14).padding(.bottom, 14)
            }
        }
        .background(MainTheme.soft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            if recordActions.canDelete(task) {
                Button(L10n.text("删除任务", "Delete task"), role: .destructive) { recordActions.requestDelete(task) }
            }
        }
    }

    private var header: some View {
        let look = TaskStatusLook(task: task)
        return HStack(spacing: 12) {
            TaskStatusIcon(task: task).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(MainTheme.text)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if amended { tag(L10n.text("修改", "Change")) }
                    if task.changeCount > 0 {
                        tag(
                            L10n.text(
                                "已修改 \(task.changeCount) 次",
                                task.changeCount == 1 ? "Changed once" : "Changed \(task.changeCount) times"))
                    }
                    Text(PageText.time(Date(timeIntervalSince1970: task.startedAt / 1000))).monospacedDigit()
                    // A question shows in full under this line, with its answers.
                    if let summary = task.status == .running
                        ? task.progressLine() : task.status == .asking ? nil : task.summaryText(), !summary.isEmpty
                    {
                        Text(summary)
                    }
                    if task.status == .running || look.phase != nil, let machine = RemoteText.machine(task) {
                        Text(RemoteText.onMachine(machine))
                    }
                }
                .font(.system(size: 13)).foregroundStyle(MainTheme.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(look.word).font(.system(size: 13, weight: .semibold)).foregroundStyle(look.tone)
            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                .foregroundStyle(MainTheme.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 7).frame(height: 19)
            .background(MainTheme.active, in: Capsule())
    }

    /// What can be done with the result, the wait or the running task.
    private var actions: some View {
        HStack(spacing: 14) {
            if let text = task.copyableResult {
                TaskCopyButton(text: text, title: L10n.text("复制结果", "Copy result"), small: true)
            }
            TaskResultPageButton(task: task, model: model)
            if task.ratable {
                TaskFeedbackControl(feedback: task.feedback, enabled: model.connected) { model.rate(task, $0) }
            }
            TaskRunNowButton(task: task, model: model, small: true)
            if task.cancellable { TaskCancelButton(task: task, model: model) }
        }
    }

    /// The words that dispatched the task and each later change, oldest first, with the link to the
    /// dispatching sentence. An earlier change opens what that revision returned, read from the core
    /// on demand.
    @ViewBuilder private var history: some View {
        let quotes = task.quotes(sentenceText: details.sentenceText)
        if quotes.isEmpty {
            sentenceLink
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TaskNote(
                        quotes.count > 1
                            ? L10n.text("修改记录", "Change history") : L10n.text("原话", "Original words"))
                    Spacer(minLength: 0)
                    sentenceLink
                }
                ForEach(quotes) { quote in
                    VStack(alignment: .leading, spacing: 4) {
                        if quotes.count > 1 { TaskNote(quote.amended ? quote.changeLabel : quote.dispatchLabel) }
                        TaskText(L10n.text("「\(quote.text)」", "“\(quote.text)”"))
                        if task.source == nil, let revision = quote.revision, revision != task.revision {
                            TaskEarlierTurn(task: task, revision: revision, details: details)
                        }
                    }
                }
            }
        }
    }

    /// Opens the dispatching sentence in the transcript, beside the words around it.
    @ViewBuilder private var sentenceLink: some View {
        if sourceLink,
            let source = details.detail?.liveSource(
                task.dispatchSentence, capturing: model.capturing || model.core.capture != .off)
        {
            Button(L10n.text("查看原句 →", "View in record →")) { state.reveal(source) }
                .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(MainTheme.accent)
        }
    }
}

struct MainRunningIndicator: View {
    var size: CGFloat = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    package var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            Circle().trim(from: 0.15, to: 0.9).stroke(
                MainTheme.running, style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
            )
            .rotationEffect(
                .degrees(
                    reduceMotion
                        ? 0
                        : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(
                            dividingBy: 1.1) / 1.1
                            * 360)
            )
            .frame(width: size, height: size)
        }.accessibilityHidden(true)
    }
}

/// A task's status as the main window shows it: its word, its symbol and their colour.
@MainActor
struct TaskStatusLook {
    let task: TaskSnapshot
    var phase: RemotePhase? { RemotePhase(task) }

    var word: String {
        if let phase { return phase.word() }
        return switch task.status {
        case .running: L10n.text("进行中", "Running")
        case .done: L10n.text("已完成", "Completed")
        case .failed: L10n.text("失败", "Failed")
        case .cancelled: L10n.text("已取消", "Cancelled")
        case .waiting: ActivityOverlayModel.waitingChip()
        case .asking, .proposed: ActivityOverlayModel.askingChip()
        }
    }
    var symbol: String {
        switch phase {
        case .sending?: return "circle.dashed"
        case .unknown?: return "circle.dashed"
        case .cancelling?: return "xmark.circle"
        case nil: break
        }
        return switch task.status {
        case .running: "circle.dotted"
        case .done: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .cancelled: "xmark.circle"
        case .waiting: "clock"
        case .asking, .proposed: "questionmark.circle"
        }
    }
    var tone: Color {
        switch task.status {
        case .running: MainTheme.running
        // Blue marks what waits for the person, here and in the top bar.
        case .asking, .proposed: MainTheme.accent
        case .done: MainTheme.done
        case .failed: MainTheme.danger
        case .waiting, .cancelled: MainTheme.muted
        }
    }
}

/// The status symbol: the running ring while a task runs here, otherwise the symbol in its colour.
struct TaskStatusIcon: View {
    let task: TaskSnapshot
    var size: CGFloat = 16

    var body: some View {
        let look = TaskStatusLook(task: task)
        if task.status == .running, look.phase == nil {
            MainRunningIndicator(size: size)
        } else if look.phase == .unknown {
            StatusUnknownSymbol(size: size).foregroundStyle(look.tone)
        } else {
            Image(systemName: look.symbol).font(.system(size: size)).foregroundStyle(look.tone)
        }
    }
}
