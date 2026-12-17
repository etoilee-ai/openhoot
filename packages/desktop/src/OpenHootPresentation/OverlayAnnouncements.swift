import AppKit
import Observation
import OpenHootContracts
import OpenHootInterface

/// Schedules task notices and read-aloud cues in the order people hear or see them.
extension ActivityOverlayModel {

    // MARK: Toasts

    /// With nothing on show, a cue sounds and drops its toast in the same turn of the run loop: the
    /// drop is how the speaker learns the request was heard, so nothing may sit between the two.
    func enqueue(_ pending: Pending) {
        if case .cue(let cue, let task) = pending, let told, told.cue == cue,
            ContinuousClock.now < told.joinUntil
        {
            // Cues of one detector answer arrive within the same instant: the toast already up names them
            // all, with the one sound it has played.
            let cueTasks = Self.adding(task, to: told.tasks)
            self.told?.tasks = cueTasks
            let wasEmpty = toast?.row == nil
            let joined = Toast.cue(cue, tasks: cueTasks.compactMap(cueSnapshot))
            toast = joined
            // An empty done turn that gains a summary gives the summary its full time.
            if cue == .done, wasEmpty, joined.row != nil { startToastTimer(Self.doneToastDuration) }
            return
        }
        if case .cue(_, let task) = pending, requested.contains(task.id) {
            // The request just made goes ahead of earlier tasks' news, in its own order.
            let ahead = queue.prefix { item in
                if case .cue(_, let other) = item { return requested.contains(other.id) }
                return false
            }.count
            queue.insert(pending, at: ahead)
            if giveWayToRequest() { return showNext() }
        } else {
            queue.append(pending)
        }
        if toast == nil, toastTimer == nil { showNext() }
    }

    /// A reply advances the card immediately, even while the previous question is on the island.
    func refreshReplyToast(_ task: TaskSnapshot) {
        func obsolete(_ cue: Cue, _ item: CueTask) -> Bool {
            guard item.id == task.id, cue == .asking || cue == .dispatch else { return false }
            return item.snapshot?.revision != task.revision
                || (cue == .asking ? task.status != .asking : task.status != .running)
        }
        queue.removeAll {
            if case .cue(let cue, let item) = $0 { return obsolete(cue, item) }
            return false
        }
        guard let told, told.tasks.contains(where: { $0.id == task.id }),
            told.cue == .asking || told.cue == .dispatch
        else { return }
        let remaining = told.tasks.filter { !obsolete(told.cue, $0) }
        guard !remaining.isEmpty else {
            showNext()
            return
        }
        self.told?.tasks = remaining
        toast = .cue(told.cue, tasks: remaining.compactMap(cueSnapshot))
        if told.cue == .asking, let first = remaining.first {
            toastAction = IslandAction(label: AppText("回答", "Answer")) { [weak self] in self?.openDetail(on: first.id) }
        }
    }

    /// While the person is speaking a request, or it is received and not yet dispatched, only its
    /// own cues, problems and notices show.
    private var holdsNews: Bool { listening || receivingRequest }

    private func showsNow(_ pending: Pending) -> Bool {
        // A reply may arrive during the checkmark on an answered card. Start its
        // reading time only once the card actually gives the island back.
        if confirmingConnectorAction, case .cue(_, let task) = pending, task.id == core.voiceSession?.taskID {
            return false
        }
        guard holdsNews else { return true }
        switch pending {
        case .cue(_, let task): return requested.contains(task.id)
        case .notice, .info: return true
        }
    }

    func showNext() {
        toastTimer?.cancel()
        toastTimer = nil
        told = nil
        toastAction = nil
        closeResultOnShow()
        if holdsNews, !queue.contains(where: showsNow) {
            // Everything waiting is earlier news: it waits until the person has finished.
            toast = nil
            return
        }
        guard let index = queue.firstIndex(where: showsNow) else {
            toast = nil
            return
        }
        let next = queue[index]
        let nextToast: Toast
        var duration = Self.toastDuration
        // A done summary on show keeps its full time even with others waiting; every other toast gives
        // way, including a done cue whose task was unknown when it arrived.
        var yields = true
        // A question held open has no timer: its answer or the person moves the island on.
        var held = false
        switch next {
        case .cue(let cue, let first):
            let cueTasks = takeCues(cue, requested: requested.contains(first.id))
            guard !cueTasks.isEmpty else { return showNext() }
            if cueTasks.contains(where: { !$0.quiet }) { onCue?(cue) }
            told = (cue, cueTasks, ContinuousClock.now + .seconds(Self.gatherWindow))
            nextToast = .cue(cue, tasks: cueTasks.compactMap(cueSnapshot))
            if cue == .done, nextToast.row != nil {
                duration = Self.doneToastDuration
                let shown = cueTasks.compactMap(cueSnapshot)
                if shown.count == 1, let answer = shown.first, answer.kind == .answer {
                    duration = Self.answerToastDuration(answer.summary ?? answer.title)
                }
                yields = false
            }
            // A question waits for the person (owner 2026-12-03): the island opens on it and stays
            // open until it is answered or collapsed. One this Mac cannot answer, or one already
            // collapsed, stays up like a notice with an action, and a click opens the sheet on it.
            if cue == .asking, nextToast.row != nil {
                yields = false
                if let asking = cueTasks.first?.id, holdQuestion(asking) {
                    held = true
                } else if let asking = cueTasks.first?.id {
                    duration = Self.actionNoticeDuration
                    toastAction = IslandAction(label: AppText("回答", "Answer")) { [weak self] in
                        self?.openDetail(on: asking)
                    }
                }
            }
        case .notice(let text):
            queue.remove(at: index)
            let action = text == localProblemText ? problemAction?.title : nil
            if action != nil { duration = Self.actionNoticeDuration }
            nextToast = .notice(text, action: action)
        case .info(let text, let action):
            queue.remove(at: index)
            toastAction = action
            if action != nil { duration = Self.actionNoticeDuration }
            nextToast = .info(text, action: action?.title)
        }
        if yields, !queue.isEmpty { duration = min(duration, Self.crowdedToastDuration) }
        toast = nextToast
        if let row = nextToast.row { announce(row) }
        // A result opens its detail by itself, for long enough to read (owner 2026-12-01).
        if case .cue(let cue, let shown) = nextToast, cue == .done || cue == .failed,
            let result = shown.first, !showsInputWait, voiceFailureLine == nil, !pointerInside,
            !confirmingConnectorAction,
            questionOnShow == nil, islandTasks.contains(where: { $0.id == result.id })
        {
            resultOnShow = result.id
            detailPinned = false
            showDetail(result.id)
            detailOpen = true
            duration = max(duration, Self.resultDetailDuration(result))
        }
        if !held { startToastTimer(duration) }
    }

    private func startToastTimer(_ duration: Double) {
        toastTimer?.cancel()
        toastTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.showNext()
        }
    }

    /// A cue retains its content even when the core archives the task before its turn.
    private func cueSnapshot(_ task: CueTask) -> TaskSnapshot? {
        tasks.first { $0.id == task.id } ?? archivedTasks.first { $0.id == task.id }
            ?? task.snapshot
    }

    /// Removes every waiting cue of this kind and returns their tasks: cues that arrive together are
    /// told in one toast with one sound. A dispatch whose task has meanwhile finished is left to its
    /// "done" toast, which is already waiting.
    /// Takes every waiting cue of this kind, of the request just made or of earlier tasks.
    private func takeCues(_ kind: Cue, requested wanted: Bool) -> [CueTask] {
        var finished = Set<String>()
        for case .cue(let cue, let task) in queue where cue != .dispatch {
            finished.insert(task.id)
        }
        var cueTasks: [CueTask] = []
        queue.removeAll { pending in
            guard case .cue(let cue, let task) = pending, cue == kind,
                requested.contains(task.id) == wanted
            else { return false }
            if kind != .dispatch || !finished.contains(task.id) {
                cueTasks = Self.adding(task, to: cueTasks)
            }
            return true
        }
        return cueTasks
    }

    /// One task named twice in a toast, such as a request and its amendment waiting together, is told
    /// once, with what the later cue knew of it.
    private static func adding(_ task: CueTask, to tasks: [CueTask]) -> [CueTask] {
        var tasks = tasks
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.append(task)
        }
        return tasks
    }

    func announce(_ row: RowContent) {
        let text: String =
            switch row {
            case .finished(.failed, let chip, let text):
                L10n.text("失败：\(chip)，\(text)", "Failed: \(chip), \(text)")
            case .finished(.done, let chip, let text):
                L10n.text("已完成：\(chip)，\(text)", "Completed: \(chip), \(text)")
            // A task waiting or asking is not finished: its chip says which.
            case .finished(_, let chip, let text): L10n.text("\(chip)：\(text)", "\(chip): \(text)")
            case .notice(let text, _), .problem(let text, _), .launch(let text, _): text
            default: ""
            }
        guard !text.isEmpty, let app = NSApp else { return }
        NSAccessibility.post(
            element: app, notification: .announcementRequested,
            userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }

    // MARK: Copy

    package static func kindLabel(
        _ kind: TaskSnapshot.Kind, language: AppLanguage = AppPreferences.language()
    ) -> String {
        switch kind {
        case .code: L10n.text("代码", "Code", language: language)
        case .metric: L10n.text("数据", "Data", language: language)
        case .research: L10n.text("调研", "Research", language: language)
        case .note: L10n.text("记录", "Note", language: language)
        case .action: L10n.text("操作", "Action", language: language)
        case .answer: L10n.text("回答", "Answer", language: language)
        }
    }

    /// What a dispatch reads aloud: the task's dispatch line, or the titles of several.
    private static func dispatchLine(_ tasks: [TaskSnapshot], language: AppLanguage) -> String? {
        guard let task = tasks.first else { return nil }
        guard tasks.count > 1 else { return task.dispatchLine(in: language) }
        return L10n.text("\(tasks.count) 个任务：", "Tasks (\(tasks.count)): ", language: language)
            + tasks.map(\.title).joined(separator: L10n.text("、", ", ", language: language))
    }

    static func toastRow(_ cue: Cue, _ tasks: [TaskSnapshot], language: AppLanguage)
        -> RowContent?
    {
        func text(_ chinese: String, _ english: String) -> String {
            L10n.text(chinese, english, language: language)
        }
        guard let task = tasks.first else { return nil }
        if tasks.count > 1 {
            let titles =
                text("\(tasks.count) 个任务：", "Tasks (\(tasks.count)): ")
                + tasks.map(\.title).joined(separator: text("、", ", "))
            switch cue {
            case .dispatch: return nil
            case .done: return .finished(tone: .done, chip: text("已完成", "Completed"), text: titles)
            case .failed:
                return .finished(tone: .failed, chip: text("没有完成", "Not completed"), text: titles)
            case .waiting:
                return .finished(tone: .muted, chip: waitingChip(language), text: titles)
            case .asking:
                return .finished(tone: .running, chip: askingChip(language), text: titles)
            }
        }
        switch cue {
        // A dispatch shows no line (owner 2026-12-05): it still sounds and takes its turn, and the
        // ring and the line under the notch show the task.
        case .dispatch: return nil
        case .done:
            return .finished(
                tone: .done, chip: kindLabel(task.kind, language: language),
                text: task.summaryText(in: language) ?? task.title)
        case .failed:
            return .finished(
                tone: .failed, chip: kindLabel(task.kind, language: language),
                text: task.summaryText(in: language)
                    ?? text("\(task.title)没有完成", "\(task.title) did not complete"))
        case .waiting:
            return .finished(
                tone: .muted, chip: waitingChip(language), text: task.wait?.note ?? task.title)
        case .asking:
            return .finished(
                tone: .running, chip: askingChip(language),
                text: task.questionText(in: language) ?? task.title)
        }
    }

    /// A task whose agent continues later: "continues later",
    /// one of the four states a task shows (owner 2026-12-03).
    package static func waitingChip(_ language: AppLanguage = AppPreferences.language()) -> String {
        L10n.text("稍后继续", "Continues later", language: language)
    }

    /// Anything that waits for the person's reply: a task's question or a Computer Use
    /// confirmation, one of the four states a task shows (owner 2026-12-03).
    package static func askingChip(_ language: AppLanguage = AppPreferences.language()) -> String {
        L10n.text("等你回复", "Needs your reply", language: language)
    }

    static func overviewRow(_ task: TaskSnapshot) -> RowContent {
        if let phase = RemotePhase(task) {
            return .finished(tone: phase == .sending ? .running : .muted, chip: phase.word(), text: task.title)
        }
        return switch task.status {
        case .running: .running(title: task.title, startedAt: task.startedAt)
        case .done:
            .finished(tone: .done, chip: kindLabel(task.kind), text: task.summaryText() ?? task.title)
        case .failed:
            .finished(
                tone: .failed, chip: kindLabel(task.kind),
                text: task.summaryText()
                    ?? L10n.text("\(task.title)没有完成", "\(task.title) did not complete"))
        case .cancelled:
            .finished(tone: .muted, chip: L10n.text("已取消", "Cancelled"), text: task.title)
        case .waiting:
            .finished(tone: .muted, chip: waitingChip(), text: task.wait?.note ?? task.title)
        // Only continuous capture can produce a proposal. The Mac displays it as needing
        // a reply and offers cancellation.
        case .asking, .proposed:
            .finished(tone: .running, chip: askingChip(), text: task.questionText() ?? task.title)
        }
    }
}
