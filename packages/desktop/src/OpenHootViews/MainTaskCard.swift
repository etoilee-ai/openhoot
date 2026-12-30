import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

package struct MainTaskCard: View {
    package let task: TaskSnapshot
    package let model: ActivityOverlayModel
    @Bindable var state: MainWindowState
    package let details: CaptureDetailStore
    package let embedded: Bool
    package let recordActions: RecordActions
    /// Shown under the sentence that changed the task rather than the one that dispatched it.
    var amended = false
    /// Where this copy of the card sits: the same task can show under several sentences and in a
    /// record's task list, and each copy opens on its own. Nil is the tasks page.
    var placement: String? = nil
    /// Offers the sentence that dispatched the task; nil shows it everywhere but under a sentence.
    var sourceLink: Bool? = nil
    /// The whole tasks page for this one task (owner 2026-12-03): what was said and what came back,
    /// one turn per change, instead of a card that opens.
    var page = false
    /// Earlier revisions whose results are open in the change history.
    @State private var openRevisions: Set<Int> = []
    @AppStorage(AppPreferences.resultPagesKey)
    private var resultPages = AppPreferences.resultPagesDefault

    private var expansionKey: String { placement.map { "\($0):\(task.id)" } ?? task.id }
    private var expanded: Bool { state.expandedTasks.contains(expansionKey) }
    private var stepsExpanded: Bool { state.expandedSteps.contains(task.id) }
    private var events: [CaptureDetail.Event] { details.detail?.events(for: task.id) ?? [] }
    private var phase: RemotePhase? { RemotePhase(task) }
    /// Another device's task held as a replica: read-only except Cancel task.
    private var replica: Bool { task.source != nil }
    private var machine: String? { RemoteText.machine(task) }
    private var look: TaskStatusLook { TaskStatusLook(task: task) }
    private var status: String { look.word }
    private var tone: Color { look.tone }

    package var body: some View {
        if page { pageLayout } else { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if expanded {
                    state.expandedTasks.remove(expansionKey)
                } else {
                    state.expandedTasks.insert(expansionKey)
                    model.onTaskDetailOpened?("main_window")
                }
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    TaskStatusIcon(task: task).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(
                            MainTheme.text
                        ).lineLimit(1).multilineTextAlignment(.leading)
                        HStack(spacing: 8) {
                            if amended {
                                Text(L10n.text("修改", "Change"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 7).frame(height: 19)
                                    .background(MainTheme.accentSoft, in: Capsule())
                                    .foregroundStyle(MainTheme.accent)
                            }
                            if task.changeCount > 0 {
                                Text(
                                    L10n.text(
                                        "已修改 \(task.changeCount) 次",
                                        task.changeCount == 1
                                            ? "Changed once" : "Changed \(task.changeCount) times")
                                )
                                .font(.system(size: 11.5, weight: .semibold))
                                .padding(.horizontal, 7).frame(height: 19)
                                .background(
                                    MainTheme.soft, in: Capsule())
                            }
                            Text(Date(timeIntervalSince1970: task.startedAt / 1000), style: .time)
                            // A question shows in full under this line, with its answers.
                            if let summary = task.status == .running
                                ? task.progressLine()
                                : task.status == .asking ? nil : task.summaryText(),
                                !summary.isEmpty
                            {
                                Text(summary).lineLimit(1)
                            }
                            if task.status == .running || phase != nil, let machine {
                                Text(RemoteText.onMachine(machine)).lineLimit(1)
                            }
                        }.font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(status).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(tone)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                        .foregroundStyle(.tertiary)
                }.padding(.horizontal, embedded ? 0 : 18).padding(.vertical, embedded ? 14 : 15)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityValue(
                    expanded ? L10n.text("已展开", "Expanded") : L10n.text("已折叠", "Collapsed")
                )
                .accessibilityHint(L10n.text("展开或收起任务详情", "Expand or collapse task details"))

            // A question waits for the person, so it shows whether or not the card is expanded.
            if asks {
                question
                    .padding(.leading, embedded ? 32 : 50).padding(.trailing, embedded ? 0 : 18)
                    .padding(.bottom, embedded ? 12 : 16)
            }

            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    history
                    outcome(revision: nil)
                }.padding(.leading, embedded ? 32 : 50).padding(.trailing, embedded ? 0 : 18)
                    .padding(
                        .bottom, embedded ? 14 : 18)
            }
        }
        .background(embedded ? .clear : MainTheme.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            // In the transcript a task is a line of the page, between two rules it shares.
            if embedded {
                VStack {
                    Rectangle().fill(MainTheme.line).frame(height: 1)
                    Spacer(minLength: 0)
                    Rectangle().fill(MainTheme.line).frame(height: 1)
                }
                .padding(.bottom, -1).allowsHitTesting(false).accessibilityHidden(true)
            } else {
                RoundedRectangle(cornerRadius: 14).strokeBorder(MainTheme.line)
            }
        }
        .contextMenu {
            if recordActions.canDelete(task) {
                Button(L10n.text("删除任务", "Delete task"), role: .destructive) { recordActions.requestDelete(task) }
            }
        }
    }

    private var asks: Bool { Self.asks(task) }

    static func asks(_ task: TaskSnapshot) -> Bool {
        task.status == .asking && task.questionText()?.isEmpty == false
    }

    /// The question and its answers.
    private var question: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(task.questionText() ?? "").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MainTheme.text).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let ask = task.ask, ActivityOverlayModel.canReply(task) {
                if !ask.options.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { options(ask) }
                        VStack(alignment: .leading, spacing: 8) { options(ask) }
                    }
                }
                // The tasks page keeps its field under the scrolling conversation.
                if !page {
                    TaskReplyField(task: task, model: model, compact: true)
                        .id(task.questionReference)
                }
            }
        }
    }

    /// Where the task ran, how, and what it returned, with what can be done next. `calls` keeps the
    /// tool calls to one revision's.
    @ViewBuilder private func outcome(revision: Int?) -> some View {
        if let phase, let line = RemoteText.phaseLine(phase, machine: machine) {
            Text(line).font(.caption).foregroundStyle(MainTheme.muted)
        } else if task.status != .running, let machine {
            Text(RemoteText.onMachine(machine)).font(.caption).foregroundStyle(MainTheme.muted)
        }
        if let late = task.remote?.late {
            LateResultView(late: late, cancelled: task.status == .cancelled)
        }
        if !events.isEmpty { execution }
        if details.unavailable {
            Text(L10n.text("执行过程暂不可用，正在重试。", "Execution log unavailable. Retrying."))
                .font(.caption).foregroundStyle(.tertiary)
        }
        if let calls = task.remoteConnectorCalls, !calls.isEmpty {
            DisclosureGroup(L10n.text("连接器调用", "Connector calls")) {
                ForEach(calls) { call in
                    LabeledContent(
                        "\(call.connector) · \(call.tool)",
                        value: AppText.connectorOutcome(
                            call.state, running: task.status == .running
                        ).text)
                }
            }
        }
        if let receipts = task.actionReceipts, !receipts.isEmpty {
            DisclosureGroup(L10n.text("操作回执", "Action receipts")) {
                ForEach(receipts) { receipt in
                    LabeledContent(
                        receipt.connector.rawValue,
                        value: AppText.connectorOutcome(receipt.state.rawValue, running: false).text
                    )
                }
            }
        }
        if !replica, task.remote == nil {
            TaskCallHistoryView(task: task, details: details, revision: revision)
        } else if (task.remoteConnectorCalls ?? []).isEmpty && (task.actionReceipts ?? []).isEmpty,
            details.hasEmptyExecutionLog(for: task.id)
        {
            Text(L10n.text("当前没有可显示的执行过程。", "No execution log is available."))
                .font(.caption).foregroundStyle(.tertiary)
        }
        if task.resultMode == .pending {
            Text(L10n.text("正在整理结果…", "Preparing the result…"))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let error = task.resultErrorText() {
            Text(error).font(.caption).foregroundStyle(.secondary)
        }
        if task.deferred {
            waitDetails
            // What the agent reported with its wait or question; not a result yet.
            if let detail = task.detail, !detail.isEmpty {
                MarkdownView(
                    detail, native: true,
                    baseDirectory: task.remote == nil && !replica
                        ? TaskFolder.workingDirectory(for: task) : nil
                )
                .textSelection(.enabled)
            }
        } else if let result = task.detail, !result.isEmpty {
            if task.summaryProblem?.code == "task.external_may_be_active", let warning = task.summaryText() {
                Text(warning).textSelection(.enabled)
            }
            MarkdownView(
                result, native: true,
                baseDirectory: task.remote == nil && !replica
                    ? TaskFolder.workingDirectory(for: task) : nil
            )
            .textSelection(.enabled)
            // The whole returned text: the summary line above is part of it.
            resultActions(text: task.resultText ?? result)
        } else if let summary = task.summaryText(), !summary.isEmpty {
            Text(summary).textSelection(.enabled)
            resultActions(text: task.resultText ?? summary)
        } else {
            Text(
                task.status == .running
                    ? (task.progressLine() ?? task.dispatchLine()) : status
            )
            .foregroundStyle(.secondary).textSelection(.enabled)
            if rates { resultActions(text: nil) }
        }
        // A task heard for confirmation (`proposed`) only cancels on the Mac.
        if task.status == .running || task.status == .proposed {
            if let followUp = task.followUpLine() {
                Text(followUp)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            // The tasks page cancels from its title row.
            if !page { cancelButton.buttonStyle(MainButtonStyle()) }
        } else if task.deferred {
            deferredActions
        }
    }

    // MARK: The tasks page

    private var pageLayout: some View {
        VStack(alignment: .leading, spacing: MainTheme.sectionGap) {
            pageHeader
            let quotes = task.quotes(sentenceText: sentenceText)
            if quotes.isEmpty {
                latestReply(revision: nil)
            } else {
                ForEach(quotes) { quote in
                    VStack(alignment: .leading, spacing: MainTheme.rowInset) {
                        said(quote.text)
                        if quote.id == quotes.last?.id {
                            latestReply(revision: quotes.count > 1 ? quote.revision : nil)
                        } else {
                            earlierReply(quote)
                        }
                    }
                }
            }
        }
        .padding(.top, MainTheme.rowInset)
    }

    private var pageHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title).font(.system(size: 20, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack(spacing: 10) {
                    Text(status).fontWeight(.semibold).foregroundStyle(tone)
                    TaskStartTime(startedAt: task.startedAt)
                    if task.status == .running || phase != nil, let machine {
                        Text(RemoteText.onMachine(machine)).lineLimit(1)
                    }
                }.font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                if cancellable {
                    cancelButton.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                }
                pageMenu
            }
            // Their words and dots, not their hit areas, end at the column's edge, level with the title.
            .padding(.trailing, hasPageMenu ? -8 : -10).padding(.top, -3)
        }
    }

    /// OpenHoot's own question already offers cancelling among its answers.
    private var cancellable: Bool {
        if task.status == .running || task.status == .proposed { return true }
        return task.deferred && !(ActivityOverlayModel.canReply(task) && TaskWaitText.optionsCancel(task))
    }

    private var cancelButton: some View {
        Button(role: .destructive) {
            model.cancel(task: task.id)
        } label: {
            Text(L10n.text("取消任务", "Cancel task")).padding(.horizontal, page ? 10 : 0)
                .frame(minHeight: page ? 30 : nil).contentShape(Rectangle())
        }
        .disabled(!model.connected || phase == .cancelling)
    }

    private var hasPageMenu: Bool { revealable != nil || recordActions.canDelete(task) }

    /// The original sentence and deleting the task, out of the way until wanted.
    @ViewBuilder private var pageMenu: some View {
        let source = revealable
        let deletes = recordActions.canDelete(task)
        if hasPageMenu {
            Menu {
                if let source {
                    Button(L10n.text("查看原句", "View in record")) {
                        state.reveal(source)
                    }
                }
                if deletes {
                    Button(L10n.text("删除任务", "Delete task"), role: .destructive) {
                        recordActions.requestDelete(task)
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MainTheme.muted).frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.text("更多", "More"))
        }
    }

    /// What the person said, on the right as in a conversation.
    private func said(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(
                MainTheme.soft,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 4,
                    topTrailingRadius: 16)
            )
            .frame(maxWidth: 520, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// The turn under way or last finished: everything the card shows when opened, the question
    /// after what the agent reported.
    private func latestReply(revision: Int?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            outcome(revision: revision)
            if asks { question }
        }
    }

    /// A turn a later change replaced: its tool calls and, on demand, what it returned.
    @ViewBuilder private func earlierReply(_ quote: TaskQuote) -> some View {
        if !replica, let revision = quote.revision, revision != task.revision {
            VStack(alignment: .leading, spacing: 10) {
                if task.remote == nil {
                    TaskCallHistoryView(task: task, details: details, revision: revision)
                }
                Button(
                    openRevisions.contains(revision)
                        ? L10n.text("收起这次的结果", "Hide this result")
                        : L10n.text("查看这次的结果 ›", "View this result ›")
                ) {
                    if openRevisions.remove(revision) == nil {
                        openRevisions.insert(revision)
                        Task { await details.loadRevision(task: task.id, revision: revision) }
                    }
                }
                .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(MainTheme.accent)
                if openRevisions.contains(revision) { revisionResult(revision) }
            }
        }
    }

    /// Each button sends the option exactly as the core gave it.
    private func options(_ ask: TaskAskSnapshot) -> some View {
        ForEach(ask.options, id: \.self) { option in
            Button(TaskWaitText.option(option, of: ask)) { model.reply(task, answer: option, kind: .option) }
                .buttonStyle(MainButtonStyle()).disabled(!model.connected)
        }
    }

    /// What a waiting task waits for, in the agent's words, and what continues it.
    @ViewBuilder private var waitDetails: some View {
        let note = task.wait?.note ?? (task.status == .waiting ? task.summaryText() : nil)
        let lines = TaskWaitText.wakeLines(of: task)
        if note?.isEmpty == false || !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let note, !note.isEmpty {
                    Text(note).foregroundStyle(
                        task.status == .asking ? MainTheme.muted : MainTheme.text
                    )
                    .textSelection(.enabled)
                }
                ForEach(lines, id: \.self) { line in
                    Text(line).font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                }
            }
        }
    }

    /// "Run now" for a waiting task and Cancel for either. A replica only cancels. OpenHoot's own
    /// question already offers cancelling among its answers.
    @ViewBuilder private var deferredActions: some View {
        let replies = ActivityOverlayModel.canReply(task)
        let cancels = cancellable && !page
        if (replies && task.status == .waiting) || cancels {
            HStack(spacing: 10) {
                if replies, task.status == .waiting {
                    Button(TaskWaitText.runNow()) { model.reply(task, answer: nil) }
                        .buttonStyle(MainButtonStyle()).disabled(!model.connected)
                }
                if cancels { cancelButton.buttonStyle(MainButtonStyle()) }
            }
        }
    }

    /// Opens the dispatching sentence in its record, beside the original words.
    @ViewBuilder private var sentenceLink: some View {
        if sourceLink ?? !embedded, let source = revealable {
            Button(L10n.text("查看原句 →", "View in record →")) {
                state.reveal(source)
            }
            .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(MainTheme.accent)
        }
    }

    /// The words that dispatched the task and each later change, oldest first, at the top of the
    /// expanded card, with the link to the dispatching sentence. An earlier change opens what that
    /// revision returned, read from the core on demand.
    @ViewBuilder private var history: some View {
        let quotes = task.quotes(sentenceText: sentenceText)
        if quotes.isEmpty {
            sentenceLink
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(
                        quotes.count > 1
                            ? L10n.text("修改记录", "Change history")
                            : L10n.text("原话", "Original words")
                    )
                    .font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                    sentenceLink
                }
                ForEach(quotes) { quote in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(quoteLabel(quote)).font(.caption2).foregroundStyle(.tertiary)
                            Spacer()
                            if !replica, let revision = quote.revision, revision != task.revision {
                                Button(
                                    openRevisions.contains(revision)
                                        ? L10n.text("收起这次的结果", "Hide this result")
                                        : L10n.text("查看这次的结果 ›", "View this result ›")
                                ) {
                                    if openRevisions.remove(revision) == nil {
                                        openRevisions.insert(revision)
                                        Task {
                                            await details.loadRevision(
                                                task: task.id, revision: revision)
                                        }
                                    }
                                }
                                .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(MainTheme.accent)
                            }
                        }
                        Text(quote.text).font(.system(size: 13.5)).lineSpacing(6)
                            .textSelection(.enabled)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                MainTheme.soft,
                                in: RoundedRectangle(cornerRadius: 12))
                        if let revision = quote.revision, openRevisions.contains(revision) {
                            revisionResult(revision)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func revisionResult(_ revision: Int) -> some View {
        switch details.revisions[CaptureDetailStore.revisionKey(task: task.id, revision: revision)]
        {
        case .loaded(let result):
            let text = (result.detail?.isEmpty == false ? result.detail : result.summary) ?? ""
            VStack(alignment: .leading, spacing: 8) {
                switch result.status {
                case .running:
                    switch result.endedBy {
                    case .change:
                        Text(
                            L10n.text(
                                "这次还没完成就被修改了。", "Changed again before this one finished."))
                    case .cancel:
                        Text(L10n.text("这次已取消。", "This one was cancelled."))
                    case nil:
                        Text(L10n.text("这次没有完成。", "This one did not finish."))
                    }
                case .cancelled:
                    Text(L10n.text("这次已取消。", "This one was cancelled."))
                // This turn ended asking to continue later or asking the person.
                case .waiting, .asking, .proposed:
                    Text(L10n.text("这次之后转为等待。", "This one ended waiting to continue later."))
                    if !text.isEmpty { Text(text).textSelection(.enabled) }
                case .failed:
                    Text(L10n.text("这次失败了。", "This one failed."))
                    if !text.isEmpty { Text(text).textSelection(.enabled) }
                case .done:
                    if text.isEmpty {
                        Text(L10n.text("这次没有文字结果。", "This one returned no text."))
                    } else {
                        MarkdownView(
                            text, native: true,
                            baseDirectory: TaskFolder.workingDirectory(for: task)
                        )
                        .textSelection(.enabled)
                        CopyTextButton(
                            text: text, title: L10n.text("复制这次的结果", "Copy this result"),
                            iconOnly: true
                        )
                        .fixedSize()
                    }
                }
                if let late = result.late {
                    LateResultView(late: late, cancelled: result.status == .cancelled)
                }
            }
            .font(.system(size: 13)).foregroundStyle(.secondary)
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Rectangle().fill(MainTheme.line).frame(width: 2)
            }
        case .unavailable:
            Text(L10n.text("读不到这次的结果。", "This result is not available."))
                .font(.caption).foregroundStyle(.secondary)
        case .loading, nil:
            ProgressView().controlSize(.small)
        }
    }

    private var revealable: SentenceRef? {
        details.detail?.liveSource(task.dispatchSentence, capturing: model.capturing || model.core.capture != .off)
    }

    private func sentenceText(_ sentence: SentenceRef) -> String? {
        guard let detail = details.detail, detail.captureID == sentence.meetingID else {
            return nil
        }
        return detail.sentences.first { $0.n == sentence.n }?.text
    }

    private func quoteLabel(_ quote: TaskQuote) -> String {
        let action = quote.amended ? L10n.text("修改", "Change") : L10n.text("派发", "Dispatch")
        guard let at = quote.at else { return action }
        let time = Date(timeIntervalSince1970: at / 1000).formatted(
            date: .omitted, time: .shortened)
        return "\(action) · \(time)"
    }

    /// A replica's rating belongs to the device that ran it; this one cannot save it.
    private var rates: Bool { !replica && task.status == .done && task.revision != nil }

    /// Copy, the result page and the rating, as icons whose words are their tooltips.
    private func resultActions(text: String?) -> some View {
        HStack(spacing: 8) {
            if let text {
                CopyTextButton(text: text, title: L10n.text("复制结果", "Copy result"), iconOnly: true)
                    .fixedSize()
            }
            if text != nil, resultPages, !replica, model.canShowResult(task) {
                Button {
                    model.onShowResult?(task)
                } label: {
                    Label(L10n.text("打开结果页面", "Open result page"), systemImage: "macwindow")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(MainButtonStyle())
                .fixedSize()
                .help(L10n.text("打开此任务的结果页面", "Open this task’s result page"))
                .accessibilityLabel(
                    L10n.text("打开结果页面：\(task.title)", "Open result page: \(task.title)"))
            }
            if rates {
                TaskFeedbackControl(feedback: task.feedback, enabled: model.connected) {
                    model.rate(task, $0)
                }
            }
        }
    }

    private var execution: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                if stepsExpanded {
                    state.expandedSteps.remove(task.id)
                } else {
                    state.expandedSteps.insert(task.id)
                }
            } label: {
                HStack {
                    Image(systemName: stepsExpanded ? "chevron.down" : "chevron.right")
                    Text(L10n.text("\(events.count) 条执行记录", "Log entries: \(events.count)"))
                    if let end = task.finishedAt {
                        Text(
                            L10n.text(
                                "用时 \(Int(max(0, end - task.startedAt) / 1000)) 秒",
                                "Elapsed: \(Int(max(0, end - task.startedAt) / 1000)) s"))
                    }
                }.font(.system(size: 12.5, weight: .semibold)).foregroundStyle(
                    task.status == .running ? MainTheme.running : MainTheme.muted)
            }.buttonStyle(.plain).accessibilityValue(
                stepsExpanded ? L10n.text("已展开", "Expanded") : L10n.text("已折叠", "Collapsed"))
            if stepsExpanded {
                if details.stale {
                    Text(L10n.text("以下为上次收到的执行记录", "Showing the last received execution log")).font(
                        .caption
                    )
                    .foregroundStyle(.tertiary)
                }
                ForEach(Array(events.enumerated()), id: \.offset) { index, event in
                    HStack(alignment: .top, spacing: 10) {
                        Image(
                            systemName: index == events.count - 1 && task.status == .running
                                ? "circle.dotted" : "checkmark.circle"
                        )
                        .font(.system(size: 12)).foregroundStyle(MainTheme.muted).frame(width: 14)
                        Text(Date(timeIntervalSince1970: event.at / 1000), style: .time)
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(
                                MainTheme.muted
                            ).frame(
                                width: 64)
                        Text(event.text).font(.system(size: 13.5)).foregroundStyle(MainTheme.muted)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.bottom, 10)
                    .background(alignment: .topLeading) {
                        if index < events.count - 1 {
                            Rectangle().fill(MainTheme.strongLine).frame(width: 1).padding(.top, 16)
                                .padding(
                                    .leading, 6)
                        }
                    }
                }
            }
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
        case .asking, .proposed: MainTheme.accent
        case .failed: MainTheme.danger
        default: MainTheme.muted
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

/// When a task started: today and yesterday by name, other days by date.
struct TaskStartTime: View {
    let startedAt: Double

    var body: some View {
        let date = Date(timeIntervalSince1970: startedAt / 1000)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            Text(L10n.text("今天", "Today")) + Text(" ") + Text(date, style: .time)
        } else if calendar.isDateInYesterday(date) {
            Text(L10n.text("昨天", "Yesterday")) + Text(" ") + Text(date, style: .time)
        } else {
            Text(date, format: .dateTime.month().day().hour().minute())
        }
    }
}
