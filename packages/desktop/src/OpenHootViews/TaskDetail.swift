import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The open task beside the list: what was said and what came of it, one turn per change (owner
/// 2026-12-03). Its status stays above the scrolling text, the answer field and the actions below.
struct TaskDetail: View {
    let task: TaskSnapshot
    let model: ActivityOverlayModel
    @Bindable var state: MainWindowState
    let details: CaptureDetailStore
    let recordActions: RecordActions
    let now: Date

    /// From the line beside the list to the text.
    private static let inset: CGFloat = 40
    private static let question = "question"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head.padding(.leading, Self.inset).padding(.trailing, MainTheme.pageInset)
            text
            foot.padding(.leading, Self.inset).padding(.trailing, MainTheme.pageInset)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("打开的任务", "Open task"))
    }

    private var head: some View {
        let look = TaskStatusLook(task: task)
        return HStack(spacing: 8) {
            Circle().fill(look.tone).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(look.word).fontWeight(.semibold).foregroundStyle(look.tone)
            if task.status == .running || look.phase != nil, let machine = RemoteText.machine(task) {
                Text(RemoteText.onMachine(machine)).foregroundStyle(MainTheme.muted)
            }
            Spacer(minLength: 12)
            Text(TaskList.time(task.startedAt, now: now)).monospacedDigit().foregroundStyle(MainTheme.muted)
        }
        .font(.system(size: 14)).lineLimit(1).frame(height: 20)
        .padding(.top, 20).padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }

    /// The text keeps its width beside a scroll bar that is always shown.
    private var text: some View {
        GeometryReader { space in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        title
                        turns
                    }
                    .frame(width: max(0, space.size.width - Self.inset - MainTheme.pageInset), alignment: .leading)
                    .padding(.leading, Self.inset).padding(.top, 14).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                // A new question comes into sight below what the agent reported with it.
                .task(id: task.questionReference) {
                    guard task.asksPerson else { return }
                    try? await Task.sleep(for: .milliseconds(50))
                    if !Task.isCancelled { proxy.scrollTo(Self.question) }
                }
            }
        }
    }

    private var title: some View {
        let large = Self.titleIsLarge(task.title)
        return TightText(task.title, size: large ? 28 : 20, weight: .medium, tracking: large ? -0.5 : 0)
            .lineSpacing(large ? 4.5 : 6).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled).accessibilityAddTraits(.isHeader)
            // Half the line spacing also above and below, so one line takes as much room as each of several.
            .padding(.vertical, large ? 2 : 3)
    }

    /// A long title takes a smaller size; a Chinese character is as wide as two letters.
    static func titleIsLarge(_ title: String) -> Bool {
        title.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) } <= 80
    }

    @ViewBuilder private var turns: some View {
        let quotes = task.quotes(sentenceText: details.sentenceText)
        if quotes.isEmpty, let source = revealable {
            sourceLink(source).padding(.top, 20)
        }
        ForEach(quotes) { quote in
            said(quote).padding(.top, 20)
            if quote.id != quotes.last?.id {
                if task.source == nil, let revision = quote.revision, revision != task.revision {
                    VStack(alignment: .leading, spacing: 8) {
                        if task.remote == nil {
                            TaskCallHistoryView(task: task, details: details, revision: revision)
                        }
                        TaskEarlierTurn(task: task, revision: revision, details: details)
                    }
                    .padding(.top, 10)
                }
                Hairline().padding(.top, 20)
            }
        }
        Hairline().padding(.top, 20)
        VStack(alignment: .leading, spacing: 12) {
            TaskOutcomeView(task: task, said: quotes.last?.text)
            if task.asksPerson { TaskQuestionView(task: task, model: model).id(Self.question) }
            TaskRunNowButton(task: task, model: model)
        }
        .padding(.top, 18)
        TaskProcessView(
            task: task, details: details, state: state,
            revision: quotes.count > 1 ? quotes.last?.revision : nil
        )
        .padding(.top, 18)
    }

    /// One turn's words, under what they were: the request, or a later change.
    private func said(_ quote: TaskQuote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(quote.amended ? quote.changeLabel : L10n.text("原话", "Original words"))
                    .font(.system(size: 13)).foregroundStyle(MainTheme.muted).monospacedDigit()
                Spacer(minLength: 0)
                if !quote.amended, let source = revealable { sourceLink(source) }
            }
            .frame(height: 18)
            TaskText(L10n.text("「\(quote.text)」", "“\(quote.text)”"))
        }
    }

    /// Opens the sentence that started the task in the transcript on Home, while that is live.
    private func sourceLink(_ source: SentenceRef) -> some View {
        Button(L10n.text("查看原句", "View in record")) { state.reveal(source) }
            .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(MainTheme.accent)
    }

    private var revealable: SentenceRef? {
        details.detail?.liveSource(task.dispatchSentence, capturing: model.capturing || model.core.capture != .off)
    }

    // MARK: Below the text

    /// The task waits for an answer this Mac can give.
    private var answerable: Bool {
        task.asksPerson && task.ask != nil && ActivityOverlayModel.canReply(task)
    }
    private var hasActions: Bool {
        task.copyableResult != nil || task.ratable || task.cancellable || recordActions.canDelete(task)
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: 0) {
            if answerable {
                TaskReplyField(task: task, model: model).id(task.questionReference)
                    .padding(.top, 12).padding(.bottom, hasActions ? 20 : 24)
            }
            if hasActions {
                Hairline()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) {
                        words(result)
                        words(rating)
                        Spacer(minLength: 0)
                        words(delete)
                    }
                    .frame(height: 70)
                    // A narrow window takes the rating to a line of its own.
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 20) {
                            words(result)
                            Spacer(minLength: 0)
                            words(delete)
                        }
                        rating
                    }
                    .padding(.vertical, 16)
                }
            }
        }
    }

    /// Beside a spacer a row offers its words an equal share of the width, which would cut them short.
    private func words(_ actions: some View) -> some View { Group { actions }.fixedSize() }

    @ViewBuilder private var result: some View {
        if let text = task.copyableResult {
            TaskCopyButton(text: text, title: L10n.text("复制结果", "Copy result"), primary: task.status == .done)
        }
        TaskResultPageButton(task: task, model: model)
        if task.cancellable { TaskCancelButton(task: task, model: model) }
    }

    @ViewBuilder private var rating: some View {
        if task.ratable {
            TaskFeedbackControl(feedback: task.feedback, enabled: model.connected) { model.rate(task, $0) }
        }
    }

    @ViewBuilder private var delete: some View {
        if recordActions.canDelete(task) {
            Button(L10n.text("删除任务", "Delete task"), role: .destructive) { recordActions.requestDelete(task) }
                .buttonStyle(PlainWordStyle())
        }
    }
}

extension TaskQuote {
    /// A later change and when it was made.
    var changeLabel: String { timed(L10n.text("修改", "Change")) }
    var dispatchLabel: String { timed(L10n.text("派发", "Dispatch")) }

    private func timed(_ label: String) -> String {
        guard let at else { return label }
        return "\(label) · \(PageText.time(Date(timeIntervalSince1970: at / 1000)))"
    }
}

extension CaptureDetailStore {
    /// A sentence of the current capture, for a task saved without its own words.
    func sentenceText(_ sentence: SentenceRef) -> String? {
        guard let detail, detail.captureID == sentence.meetingID else { return nil }
        return detail.sentences.first { $0.n == sentence.n }?.text
    }
}
