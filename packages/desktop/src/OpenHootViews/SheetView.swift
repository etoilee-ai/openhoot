import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

/// A voice conversation shows the latest reply in place. Other tasks keep their tabs. Each tab
/// carries the title and its dot the status; no title or status line repeats them, so the result,
/// progress or question comes first (owner 2026-12-06). A running task keeps no result area, and
/// the sheet is as tall as what it shows, up to `NotchGeometry.sheet` (owner 2026-12-02).
package struct SheetView: View {
    package let model: ActivityOverlayModel
    @AppStorage(AppPreferences.resultPagesKey)
    private var resultPages = AppPreferences.resultPagesDefault
    @State private var tabsCutAtLeadingEdge = false

    package var body: some View {
        let visible = model.showsDetail
        VStack(alignment: .leading, spacing: 0) {
            if let voice = model.voiceDetail {
                voiceReply(voice)
            } else {
                taskSheet
            }
        }
        .padding(EdgeInsets(top: 6, leading: 20, bottom: 16, trailing: 20))
        .background {
            // The content is part of what is measured, so other content measures again even when
            // its height equals the last one's.
            let content = model.sheetContent
            Color.clear
                .onGeometryChange(for: SheetMeasure.self) {
                    SheetMeasure(content: content, height: $0.size.height)
                } action: { measure in
                    model.sheetMeasured(measure.height, for: measure.content)
                }
        }
        .frame(
            minHeight: model.voiceDetail == nil ? NotchGeometry.sheet : nil,
            maxHeight: NotchGeometry.sheet, alignment: .top
        )
        .modifier(Reveal(visible: visible, delay: 0.14))
    }

    /// A voice turn only shows its reply. Keep the task controls on the regular task sheet.
    private func voiceReply(_ task: TaskSnapshot) -> some View {
        ViewThatFits(in: .vertical) {
            voiceText(task).fixedSize(horizontal: false, vertical: true)
            ScrollView(.vertical, showsIndicators: false) { voiceText(task) }
                .mask(EdgeFade(edges: .vertical, length: 12))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(TaskResultID(task))
        .padding(.top, 4)
    }

    @ViewBuilder
    private func voiceText(_ task: TaskSnapshot) -> some View {
        if task.status == .running {
            Text(verbatim: model.voiceProgress(task) ?? L10n.text("进行中", "Working"))
                .font(.system(size: 13)).foregroundStyle(Palette.text)
        } else if task.status == .done, let answer = task.resultText {
            MarkdownView(answer, baseDirectory: TaskFolder.workingDirectory(for: task))
        } else {
            result(task)
        }
    }

    @ViewBuilder
    private var taskSheet: some View {
        HStack(spacing: 8) {
            tabs
            CollapseButton { model.closeDetail() }
        }
        if let task = model.detailTask, let answered = model.answeredQuestion,
            answered.question.taskID == task.id
        {
            answeredQuestion(answered)
        } else if let task = model.detailTask, task.status == .asking, let ask = task.ask,
            ActivityOverlayModel.canReply(task)
        {
            question(task, ask)
        } else if let task = model.detailTask {
            if task.status == .running {
                // The latest progress, nothing waiting for a result.
                result(task)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 12)
            } else {
                // A short result keeps the island short; a long one scrolls in the tallest
                // sheet.
                ViewThatFits(in: .vertical) {
                    resultBody(task)
                    ScrollView(.vertical, showsIndicators: false) { resultBody(task) }
                        .mask(EdgeFade(edges: .vertical, length: 12))
                }
                .id(task.id)
            }
            actions(task)
        }
    }

    @ViewBuilder
    private var tabs: some View {
        if model.islandTasks.count == 1, let only = model.islandTasks.first {
            // The only task's title may use the row up to the collapse button.
            tab(only, alone: true).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            scrollingTabs
        }
    }

    private var scrollingTabs: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.islandTasks) { task in tab(task).id(task.id) }
                }
                .padding(.trailing, 12)
            }
            // The first tab at rest keeps a crisp edge; only tabs scrolled under the edge fade into it.
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentOffset.x > 1
            } action: { _, cut in
                tabsCutAtLeadingEdge = cut
            }
            .mask(EdgeFade(edges: tabsCutAtLeadingEdge ? .horizontal : .trailing, length: 12))
            .animation(.easeOut(duration: 0.12), value: tabsCutAtLeadingEdge)
            // With more tabs than fit, the selected one must not start out of sight.
            .onChange(of: model.detailTask?.id, initial: true) { _, selected in
                if let selected { scroller.scrollTo(selected, anchor: .center) }
            }
            .onChange(of: model.showsDetail) { _, nowVisible in
                if nowVisible, let selected = model.detailTask?.id {
                    scroller.scrollTo(selected, anchor: .center)
                }
            }
            // A task that arrives while another tab is being read still comes into sight at the bar's end.
            .onChange(of: model.islandTasks.map(\.id)) { old, new in
                if let newest = new.last, !old.contains(newest), newest != model.detailTask?.id {
                    scroller.scrollTo(newest, anchor: .trailing)
                }
            }
        }
        .frame(height: 24)
    }

    /// One task's tab: its title and a dot for its status. With no status line under the tabs,
    /// the status is also read out as the tab's value, so it never rests on colour alone.
    private func tab(_ task: TaskSnapshot, alone: Bool = false) -> some View {
        let selected = task.id == model.detailTask?.id
        return Button {
            model.select(task: task.id)
        } label: {
            HStack(spacing: 6) {
                StatusDot(
                    tone: task.status == .failed
                        ? task.islandFailureTone(voiceTaskID: model.core.voiceSession?.taskID)
                        : Palette.tone(task.status))
                Text(task.title).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: alone ? nil : 132)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(selected ? Palette.text : Palette.muted)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.white.opacity(selected ? 0.16 : 0.07), in: Capsule())
            .fixedSize(horizontal: !alone, vertical: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(TaskStatusLook(task: task).word)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Where another device's task stands, now that no status line names the machine or the phase
    /// (owner 2026-12-06): the remote phase, or the machine while the task still goes on there.
    private func remoteLine(_ task: TaskSnapshot) -> String? {
        let machine = RemoteText.machine(task)
        if let phase = RemotePhase(task) {
            return RemoteText.phaseLine(phase, machine: machine) ?? phase.word()
        }
        guard let machine, task.status == .running || task.deferred else { return nil }
        return RemoteText.onMachine(machine)
    }

    private func resultBody(_ task: TaskSnapshot) -> some View {
        result(task)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
    }

    @ViewBuilder
    private func result(_ task: TaskSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let remote = remoteLine(task)
            if let remote {
                Text(remote).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            if let late = task.remote?.late {
                LateResultView(late: late, cancelled: task.status == .cancelled, font: .system(size: 12))
            }
            switch task.status {
            case .waiting, .asking, .proposed:
                deferred(task)
            case .running:
                let followUp = task.followUpLine()
                let dispatch =
                    task.hasFollowUp && task.dispatchProblem == nil ? task.dispatchLine() : nil
                let progress = (task.progressLine() ?? dispatch).flatMap { $0.isEmpty ? nil : $0 }
                if let followUp {
                    Text(followUp)
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                if let progress {
                    Text(progress).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                if remote == nil, followUp == nil, progress == nil {
                    // No status line above says the task is under way (owner 2026-12-06).
                    Text(L10n.text("进行中", "Running"))
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
            case .done, .failed:
                let warning = Palette.color(task.islandFailureTone(voiceTaskID: model.core.voiceSession?.taskID))
                if task.status == .failed, let summary = task.summaryText(), !summary.isEmpty {
                    Text(summary).font(.system(size: 13)).foregroundStyle(warning)
                }
                if let error = task.resultErrorText() {
                    Text(error).font(.system(size: 12)).foregroundStyle(warning)
                }
                // The executor's whole answer is the text result, whichever presentation is chosen.
                if task.resultMode == .pending {
                    Text(L10n.text("正在整理结果", "Preparing the result"))
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                if let detail = task.islandResultDetail {
                    MarkdownView(detail, baseDirectory: TaskFolder.workingDirectory(for: task))
                } else if task.status == .done, let summary = task.summary {
                    Text(summary).font(.system(size: 13)).foregroundStyle(Palette.text)
                }
            case .cancelled:
                Text(L10n.text("这个任务已经取消。", "This task has been cancelled.")).font(
                    .system(size: 12)
                )
                .foregroundStyle(Palette.muted)
            }
        }
    }

    /// A task that continues later or asks: the question with its answers first, then what it waits
    /// for and what wakes it, then what the agent reported with it.
    @ViewBuilder
    private func deferred(_ task: TaskSnapshot) -> some View {
        if let question = task.questionText(), !question.isEmpty {
            Text(question).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
        }
        let note = task.wait?.note ?? (task.status == .waiting ? task.summaryText() : nil)
        if let note, !note.isEmpty {
            Text(note).font(.system(size: 13))
                .foregroundStyle(task.status == .asking ? Palette.muted : Palette.text)
        }
        ForEach(TaskWaitText.wakeLines(of: task), id: \.self) { line in
            Text(line).font(.system(size: 12)).foregroundStyle(Palette.muted)
        }
        if let detail = task.detail, !detail.isEmpty {
            MarkdownView(detail, baseDirectory: TaskFolder.workingDirectory(for: task))
        }
    }

    static func spokenAnswerHint(_ ask: TaskAskSnapshot) -> String {
        ask.options.isEmpty
            ? L10n.text("直接说出你的回答，或在任务页输入", "Say your answer, or type it in Tasks")
            : L10n.text("说一个选项，或直接说你的回答", "Say an option, or your own answer")
    }

    /// A question this Mac answers, as a card waiting for the person's reply (owner 2026-12-04):
    /// the question right under the tabs (owner 2026-12-06), its answers at the right, and the strip
    /// that listens for a spoken answer.
    private func question(_ task: TaskSnapshot, _ ask: TaskAskSnapshot) -> some View {
        let listening = model.questionCard?.taskID == task.id ? model.questionListening : .off
        // OpenHoot's own question already offers cancelling as one of its answers.
        let cancels = !TaskWaitText.optionsCancel(task)
        return VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                questionBody(task)
                ScrollView(.vertical, showsIndicators: false) { questionBody(task) }
                    .mask(EdgeFade(edges: .vertical, length: 12))
            }
            .id(task.id)
            Self.answers(
                ask.options.map { TaskWaitText.option($0, of: ask) },
                cancel: cancels ? { model.cancel(task: task.id) } : nil
            ) { model.reply(task, answer: ask.options[$0], kind: .option) }
            .modifier(SettlingActions(ready: model.detailActionsReady))
            ReplyStrip(
                state: listening, hint: Self.spokenAnswerHint(ask),
                idle: L10n.text("语音回复暂不可用，可在任务页输入回答", "Voice reply unavailable. Type your answer in Tasks."),
                again: model.listenAgain
            )
            .padding(.top, 12)
        }
    }

    /// The question just answered here: what was chosen or heard, until the island closes.
    private func answeredQuestion(_ answered: ActivityOverlayModel.AnsweredQuestion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: answered.text).font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.text).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
            Self.answers(answered.options, chosen: answered.choice) { _ in }
                .disabled(true)
            ReplyStrip(
                state: .off, hint: "",
                answered: ReplyAnswer(
                    heard: answered.heard, choice: answered.choice.map { answered.options[$0] }),
                again: {}
            )
            .padding(.top, 12)
        }
    }

    private func questionBody(_ task: TaskSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) { deferred(task) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
    }

    /// A reply card's answers at the right; "Cancel task", when offered, at the left.
    static func answers(
        _ labels: [String], chosen: Int? = nil, cancel: (() -> Void)? = nil,
        choose: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            if let cancel {
                Button(L10n.text("取消任务", "Cancel task"), action: cancel)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5)).foregroundStyle(Palette.muted)
                    .underline(pattern: .dot)
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { answerButtons(labels, chosen: chosen, choose: choose) }
                VStack(alignment: .trailing, spacing: 6) {
                    answerButtons(labels, chosen: chosen, choose: choose)
                }
            }
        }
        .padding(.top, labels.isEmpty && cancel == nil ? 0 : 11)
    }

    private static func answerButtons(
        _ labels: [String], chosen: Int?, choose: @escaping (Int) -> Void
    ) -> some View {
        ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
            Button(label) { choose(index) }
                .buttonStyle(ReplyAnswerStyle(chosen: chosen.map { $0 == index }))
        }
    }

    @ViewBuilder
    private func actions(_ task: TaskSnapshot) -> some View {
        // A finished task's returned text: the island never becomes key, so it cannot be selected here.
        let returned = task.status == .done || task.status == .failed ? task.resultText : nil
        let rates = task.source == nil && task.status == .done && task.revision != nil
        let showsPage = resultPages && model.canShowResult(task)
        let runsNow = task.status == .waiting && ActivityOverlayModel.canReply(task)
        // OpenHoot's own question already offers cancelling as one of its answers.
        // A task heard for confirmation (`proposed`) only cancels on the Mac.
        let cancels =
            task.status == .running || task.status == .proposed
            || (task.deferred
                && !(TaskWaitText.optionsCancel(task) && ActivityOverlayModel.canReply(task)))
        if returned != nil || rates || showsPage {
            // A result: copy, useful and not useful as icons under it, the page at the far end. No
            // task folder (owner 2026-12-02).
            HStack(spacing: 8) {
                if let returned { CopyResultIcon(text: returned).id(task.id) }
                if rates {
                    IslandFeedback(feedback: task.feedback, enabled: model.connected) {
                        model.rate(task, $0)
                    }
                }
                Spacer(minLength: 0)
                if showsPage {
                    // The page unfolds from the island, so the detail makes way for it.
                    action(L10n.text("展示结果页", "Show result page")) {
                        model.onShowResult?(task)
                        model.closeDetail()
                    }
                }
            }
            .modifier(SettlingActions(ready: model.detailActionsReady))
        } else if cancels || runsNow {
            HStack(spacing: 8) {
                if runsNow {
                    action(TaskWaitText.runNow()) { model.reply(task, answer: nil) }
                }
                if cancels {
                    action(L10n.text("取消任务", "Cancel task")) { model.cancel(task: task.id) }
                        .disabled(RemotePhase(task) == .cancelling)
                }
            }
            .modifier(SettlingActions(ready: model.detailActionsReady))
            .padding(.top, 10)
        }
    }

    private func action(_ title: String, run: @escaping () -> Void) -> some View {
        Button(title, action: run).buttonStyle(SheetActionStyle())
    }
}

/// The sheet's height for what it shows.
private struct SheetMeasure: Equatable {
    let content: String?
    let height: CGFloat
}

/// Cancel and confirm before Computer Use does something that cannot be taken back. Once answered,
/// the chosen one stays lit and neither takes a click.
struct TaskConfirmationActions: View {
    let confirm: String
    let cancel: String
    var keyboardEnabled = false
    /// How the card was answered: true confirmed, false cancelled.
    var answered: Bool? = nil
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(cancel, action: onCancel)
                .keyboardShortcut(keyboardEnabled && answered == nil ? .cancelAction : nil)
                .accessibilityIdentifier("task.cancelConfirmation")
                .buttonStyle(ReplyAnswerStyle(chosen: answered.map { !$0 }))
            Button(confirm, action: onConfirm)
                .keyboardShortcut(
                    keyboardEnabled && answered == nil
                        ? KeyboardShortcut(.return, modifiers: .command) : nil
                )
                .accessibilityIdentifier("task.confirm")
                .buttonStyle(ReplyAnswerStyle(primary: true, chosen: answered))
        }
        .disabled(answered != nil)
    }
}

/// The capsule every action under a task's result wears.
private struct SheetActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(Color.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
    }
}

/// Just after the sheet switched to an arriving task, a click aimed at the previous one waits.
private struct SettlingActions: ViewModifier {
    let ready: Bool

    func body(content: Content) -> some View {
        content
            .disabled(!ready)
            .opacity(ready ? 1 : 0.45)
            .animation(.easeOut(duration: 0.15), value: ready)
    }
}

/// The round button every icon under a task's result wears, like the sheet's collapse button.
private struct SheetIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Palette.text)
            .frame(width: 26, height: 26)
            .background(Color.white.opacity(configuration.isPressed ? 0.16 : 0.07), in: Circle())
            .contentShape(Circle())
    }
}

/// Copies the task's returned text; the icon turns into a check for a moment and the sheet stays
/// open for a second copy.
private struct CopyResultIcon: View {
    let text: String
    @State private var copied = false

    var body: some View {
        let title = L10n.text("复制结果", "Copy result")
        Button {
            copied = CopyFeedback.copy(text)
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(SheetIconStyle())
        .help(title)
        .accessibilityLabel(copied ? CopyFeedback.confirmation : title)
        .copyConfirmation($copied)
    }
}

/// Useful and not useful, as in Tasks: "not useful" offers its reasons, and none is needed. The
/// latest choice shows as a filled icon.
private struct IslandFeedback: View {
    let feedback: TaskFeedbackChoice?
    let enabled: Bool
    let send: (TaskFeedbackChoice) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                send(TaskFeedbackChoice(rating: .useful))
            } label: {
                Image(
                    systemName: feedback?.rating == .useful ? "hand.thumbsup.fill" : "hand.thumbsup"
                )
            }
            .buttonStyle(SheetIconStyle())
            .help(TaskFeedbackText.useful)
            .accessibilityLabel(TaskFeedbackText.useful)
            Menu {
                TaskFeedbackReasons(send: send)
            } label: {
                Image(
                    systemName: feedback?.rating == .notUseful
                        ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.text)
                .frame(width: 26, height: 26)
                .background(Color.white.opacity(0.07), in: Circle())
                .contentShape(Circle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(feedback.map(TaskFeedbackText.choice) ?? TaskFeedbackText.notUseful)
            .accessibilityLabel(TaskFeedbackText.notUseful)
        }
        .disabled(!enabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("结果反馈", "Result feedback"))
    }
}
