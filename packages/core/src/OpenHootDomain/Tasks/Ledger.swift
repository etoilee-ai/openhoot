import Foundation
import OpenHootSupport

import struct OpenHootConnectorContracts.ConnectorActionReceipt
import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.TaskAskSnapshot
import enum OpenHootContracts.TaskReplyKind
import struct OpenHootContracts.TaskScreen

package struct TaskUpdate: Codable, Equatable, Sendable {
    package var action: String
    package let id: String?
    package let key: String
    package let origin: String
    package let kind: String
    package let title: String
    package let dispatchText: String
    package let instruction: String
    package let quote: String
    package let repo: String?
    /// Only for kind "answer": the answer Catch gives itself, without an agent.
    package let answer: String?
    /// Only for kind "input" (`TaskUpdate.inputKind`): the text the detector wrote itself, typed
    /// where the person is writing instead of dispatching an agent. It never becomes a task.
    package let text: String?
    package let presentationOnly: Bool?

    /// A spoken task's request for text the detector writes in the same call (translate, polish,
    /// rewrite the selection or what was said); the App types it like dictation.
    package static let inputKind = "input"

    package init(
        action: String, id: String?, key: String, origin: String, kind: String,
        title: String, dispatchText: String, instruction: String, quote: String, repo: String?,
        answer: String? = nil, text: String? = nil, presentationOnly: Bool? = nil
    ) {
        self.action = action
        self.id = id
        self.key = key
        self.origin = origin
        self.kind = kind
        self.title = title
        self.dispatchText = dispatchText
        self.instruction = instruction
        self.quote = quote
        self.repo = repo
        self.answer = answer
        self.text = text
        self.presentationOnly = presentationOnly
    }

}

package enum TaskEffect: Equatable {
    case start(String)
    /// An amend or resume: a new request for a task already on the island, dispatched like a start.
    case restart(String)
    /// Finish the underlying work and carry its report into the revised presentation.
    case revisePresentation(String)
    /// The words that started a task, read again with more of them: the task restarts with the fuller
    /// request, which was already dispatched once.
    case reread(String)
    case cancel(String)
    /// An answer task, finished as it was created: nothing to execute.
    case answered(String)
    /// A waiting or asking task woken for its next turn, which continues its agent conversation.
    case continued(String)
}

package enum TaskUpdateRejection: LocalizedError {
    case unknownTask, taskLimit, missingTask
    package var errorDescription: String? {
        switch self {
        case .unknownTask: "Detector referred to an unknown task"
        case .taskLimit: "Task limit reached"
        case .missingTask: "Task update has no existing task"
        }
    }
}

@MainActor
package final class TaskLedger {
    package init() {}
    /// Keep all saved tasks in history. Only a request in this session can create live work.
    package func restore(_ saved: [TaskRecord]) {
        precondition(tasks.isEmpty && history.isEmpty)
        history = saved
        sequence = saved.map(\.seq).max() ?? 0
    }

    package private(set) var tasks: [TaskRecord] = []
    /// Archived tasks, kept for the tasks page; detection and execution never see them.
    package private(set) var history: [TaskRecord] = []
    private var sequence = 0
    package var onTask: (TaskRecord) -> Void = { _ in }

    package func task(_ id: String) -> TaskRecord? { tasks.first { $0.id == id } }

    /// What was on screen when the spoken task that started this revision began; nil when the App
    /// read nothing. Set before the revision is dispatched.
    package func setScreen(_ screen: TaskScreen?, for id: String) {
        guard let index = index(id) else { return }
        tasks[index].screen = screen
    }
    package func resultTask(_ id: String) -> TaskRecord? {
        task(id) ?? history.last { $0.id == id }
    }
    /// The application persists the decision before publishing or requesting a page.
    package func present(_ result: TaskRecord) {
        guard let current = resultTask(result.id), current.revision == result.revision,
            current.status == "done", current.resultMode == .pending
        else { return }
        if let position = index(result.id) {
            tasks[position] = result
        } else if let position = history.lastIndex(where: { $0.id == result.id }) {
            history[position] = result
        }
        onTask(result)
    }
    /// The latest revision of a completed task with `feedback`, or nil when `revision` is not the
    /// latest completed one. Nothing changes until the application saved it and calls `keep`.
    package func rated(_ id: String, revision: Int, feedback: TaskFeedback) -> TaskRecord? {
        guard var task = resultTask(id), task.revision == revision, task.status == "done" else {
            return nil
        }
        task.feedback = feedback
        return task
    }

    /// Keeps a saved rating; the application has already published it.
    package func keep(rated task: TaskRecord) {
        guard resultTask(task.id)?.revision == task.revision else { return }
        if let position = index(task.id) {
            tasks[position].feedback = task.feedback
        } else if let position = history.lastIndex(where: { $0.id == task.id }) {
            history[position].feedback = task.feedback
        }
    }

    private func index(_ id: String) -> Int? { tasks.firstIndex { $0.id == id } }
    private func changed(_ index: Int) { onTask(tasks[index]) }

    /// By id, or by key among the tasks of the capture `context` names, when it names one.
    package func resolveTarget(_ update: TaskUpdate, in context: TaskTranscriptContext? = nil)
        -> TaskRecord?
    {
        if let id = update.id { return task(id) }
        return tasks.first { sameKey($0, update, context) }
    }

    private func sameKey(
        _ task: TaskRecord, _ update: TaskUpdate, _ context: TaskTranscriptContext?
    ) -> Bool {
        normalize(task.key) == normalize(update.key)
            && normalize(task.repo) == normalize(update.repo) && inCapture(task, context)
    }

    /// A create meets an existing task only if that task was dispatched (or last changed) this
    /// recently, or as the very words the task started from: the same request said again later is
    /// a new request, whatever became of the earlier task.
    package static let duplicateWindow = 10_000.0

    private func isRecent(_ task: TaskRecord, now: Double, spoken: Range<Int>?) -> Bool {
        now - task.startedAt < Self.duplicateWindow
            || (spoken.map { span in task.spoken.contains { $0.overlaps(span) } } ?? false)
    }

    /// Keys and quotes are scoped to one capture. An explicit ID can refer to an earlier task.
    private func inCapture(_ task: TaskRecord, _ context: TaskTranscriptContext?) -> Bool {
        guard let meetingID = context?.meetingID else { return true }
        return task.contexts?.contains { $0.meetingID == meetingID } == true
    }

    package struct DetectionBatch {
        fileprivate let creates: [TaskUpdate]
        fileprivate let previousSequence: Int
    }

    package func detectionBatch(_ updates: [TaskUpdate]) -> DetectionBatch {
        DetectionBatch(
            creates: updates.filter { $0.action == "create" && $0.id == nil && $0.presentationOnly != true },
            previousSequence: sequence)
    }

    /// Keys are short English names. On a reread of one quote, each key must identify a
    /// different target in the speaker's words before it can exempt an earlier dispatch.
    private func namesSeparateTargets(_ left: TaskUpdate, _ right: TaskUpdate) -> Bool {
        func tokens(_ text: String) -> Set<Substring> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber })
        }
        func namesTarget(_ proposal: TaskUpdate, absentFrom other: TaskUpdate) -> Bool {
            let otherWords = tokens([other.key, other.title, other.instruction].joined(separator: " "))
            let target = tokens(proposal.key).subtracting(otherWords)
            return !target.isDisjoint(with: tokens(proposal.quote))
        }
        return namesTarget(left, absentFrom: right) && namesTarget(right, absentFrom: left)
    }

    /// `spoken` is where the update's quote stands in the current transcript, when it could be found.
    package func apply(
        _ update: TaskUpdate, at now: Double = nowMS(), spoken: Range<Int>? = nil,
        context: TaskTranscriptContext? = nil, batch: DetectionBatch? = nil,
        completedPresentation: (revision: Int, report: String)? = nil,
        dispatch: CoreProblem? = nil
    ) throws -> [TaskEffect] {
        var target = resolveTarget(update, in: context).flatMap { index($0.id) }
        let presentation = update.presentationOnly == true
        if presentation {
            // Ignore an ineligible presentation row without losing the rest of a valid detector batch.
            guard update.action == "amend", let id = update.id, let target,
                tasks[target].id == id, tasks[target].allowsLocalConnectors,
                tasks[target].status == "running"
                    || (tasks[target].status == "done" && completedPresentation?.revision == tasks[target].revision)
            else { return [] }
        }
        if update.action == "create", update.id == nil {
            // An older task with the same key does not swallow a new request for the same thing,
            // nor hide a newer one of that key that the request does repeat.
            target = tasks.firstIndex {
                sameKey($0, update, context) && isRecent($0, now: now, spoken: spoken)
            }
        } else if update.action == "create", let found = target,
            !isRecent(tasks[found], now: now, spoken: spoken)
        {
            target = nil
        }
        if update.id != nil && target == nil { throw TaskUpdateRejection.unknownTask }
        if let target, tasks[target].status == "cancelled" { return [] }
        // An answer is finished the moment it is created: nothing amends, resumes, restarts or
        // cancels it, and nothing turns it into agent work.
        if let target, tasks[target].kind == "answer", update.action != "create" { return [] }
        if update.action == "create" {
            if target != nil { return [] }
            // A create quoting the words that started a task is the detector reading them again under
            // another key: within the duplicate window, or at any time while the quote is still that
            // same stretch of the transcript. The same words said again later are a new request.
            // A longer copy of an answered question is never merged into the answer: that would
            // restart it as agent work.
            let heard = tasks.firstIndex { task in
                guard
                    task.status != "cancelled"
                        && (update.kind == "answer" || task.kind != "answer")
                        && inCapture(task, context) && isRecent(task, now: now, spoken: spoken)
                        && task.quotes.contains(where: { Self.sameUtterance($0, update.quote) })
                else { return false }
                guard let batch else { return true }
                return !batch.creates.contains { sibling in
                    guard sameKey(task, sibling, context),
                        Self.sameUtterance(sibling.quote, update.quote)
                    else { return false }
                    if task.kind != update.kind || normalize(task.repo) != normalize(update.repo) {
                        return true
                    }
                    if namesSeparateTargets(sibling, update) { return true }
                    // A first answer may name two new deliverables for the same utterance.
                    // Once dispatched, changes to generated titles or instructions prove nothing.
                    return task.seq > batch.previousSequence
                        && normalize(task.title) != normalize(update.title)
                        && normalize(task.instruction) != normalize(update.instruction)
                }
            }
            if let heard {
                // A question already answered or handed to an agent is not answered again.
                if update.kind == "answer" { return [] }
                guard
                    tasks[heard].quotes.allSatisfy({
                        Self.words($0).count < Self.words(update.quote).count
                    })
                else {
                    return []
                }
                target = heard
            } else {
                guard tasks.count < 80 else { throw TaskUpdateRejection.taskLimit }
                sequence += 1
                let title = String(
                    update.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
                let id =
                    "t"
                    + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
                    .lowercased()
                // `dispatch` is the line a created task shows instead of the detector's.
                let shown =
                    dispatch.map { (text: $0.legacyText, problem: Optional($0)) }
                    ?? toast(update.dispatchText, title: title)
                var task = TaskRecord(
                    id: id, seq: sequence, key: update.key, origin: update.origin,
                    kind: update.kind,
                    title: title,
                    dispatchText: shown.text,
                    instruction: update.instruction.isEmpty ? title : update.instruction,
                    quote: update.quote, repo: update.repo, startedAt: now,
                    quotes: update.quote.isEmpty ? [] : [update.quote],
                    spoken: spoken.map { [$0] } ?? [],
                    contexts: context.map { [$0.created(revision: 1)] })
                task.dispatchProblem = shown.problem
                let answer = update.kind == "answer" ? update.answer ?? title : nil
                if let answer {
                    // The answer is the whole result: shown as text, never routed to a page.
                    task.status = "done"
                    task.summary = answer
                    task.spokenResult = TaskSpokenReply.select(answer)
                    task.detail = answer
                    task.resultMode = .text
                    task.finishedAt = now
                }
                tasks.append(task)
                changed(tasks.count - 1)
                return [answer != nil ? .answered(id) : .start(id)]
            }
        }
        guard let target else { throw TaskUpdateRejection.missingTask }
        if update.action == "cancel" { return cancel(tasks[target].id, at: now) }
        let previous = tasks[target]
        let followsQuestion =
            previous.status == TaskRecord.asking && previous.ask?.by == .agent
            && (update.action == "resume" || update.action == "amend")
        let correcting =
            !presentation && previous.status == "running" && previous.continuation?.followUpText != nil
            && update.action == "amend"
        let deferred = tasks[target].deferred
        // A waiting or asking task is resumed with words about what it waits for or asks.
        if update.action == "resume", tasks[target].blocker == nil, !deferred { return [] }
        if update.action == "resume", deferred,
            update.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return []
        }
        if update.action != "resume", !followsQuestion, !correcting,
            normalize(update.instruction) == normalize(tasks[target].instruction)
        {
            return []
        }
        let priorQuotes = presentation ? [tasks[target].quote] : tasks[target].quotes
        if update.action != "resume", tasks[target].status != "failed",
            priorQuotes.contains(where: {
                !Self.words($0).isEmpty && Self.words($0) == Self.words(update.quote)
            })
        {
            return []
        }
        // Speech may be judged just after the work it referred to finished. Reuse that saved
        // report and session only if the detector saw this exact revision running.
        if presentation, tasks[target].status == "done", let completedPresentation {
            tasks[target].continuation = .presenting(completedPresentation.report, at: now)
        }
        tasks[target].beginLocalRevision()
        if let context {
            tasks[target].contexts =
                (tasks[target].contexts ?? []).map(\.withoutExcerpt)
                + [context.created(revision: tasks[target].revision)]
        }
        tasks[target].title = String(update.title.prefix(200))
        let dispatch = toast(update.dispatchText, title: tasks[target].title)
        tasks[target].dispatchText = dispatch.text
        tasks[target].dispatchProblem = dispatch.problem
        if !update.instruction.isEmpty { tasks[target].instruction = update.instruction }
        if let repo = update.repo { tasks[target].repo = repo }
        tasks[target].quote = update.quote
        tasks[target].quotes = Array(
            (tasks[target].quotes + [update.quote]).filter { !$0.isEmpty }.suffix(12))
        if let spoken { tasks[target].spoken = Array((tasks[target].spoken + [spoken]).suffix(12)) }
        if tasks[target].status != "running" { tasks[target].startedAt = now }
        tasks[target].status = "running"
        tasks[target].finishedAt = nil
        tasks[target].summary = nil
        tasks[target].spokenResult = nil
        tasks[target].summaryProblem = nil
        tasks[target].detail = presentation ? tasks[target].continuation?.presentationReport : nil
        if !presentation { tasks[target].progress = nil }
        tasks[target].blocker = nil
        tasks[target].failure = nil
        tasks[target].feedback = nil
        if !presentation && !deferred && !correcting {
            tasks[target].actionReceipts = nil
            tasks[target].remoteConnectorCalls = nil
        }
        tasks[target].resultPageInput = nil
        tasks[target].resultMode = nil
        tasks[target].resultSummary = nil
        tasks[target].resultError = nil
        tasks[target].resultProblem = nil
        if followsQuestion || correcting, normalize(tasks[target].instruction) == normalize(previous.instruction) {
            // Keep the clarification even if the detector copied the old request.
            tasks[target].instruction +=
                "\n\n" + [previous.ask?.question, update.quote].compactMap { $0 }.joined(separator: "\n")
        }
        if deferred || correcting {
            // The agent conversation goes on with what was said; it decides what the words mean.
            let source = context.map { " in capture \($0.meetingID)" } ?? ""
            let previousReport = Self.lastReport(previous) ?? previous.continuation?.previous
            tasks[target].continuation =
                update.action == "resume"
                ? TaskContinuation(
                    reason: .speech,
                    text:
                        "Someone said\(source), about what this task waits for or asked: \"\(update.quote)\"",
                    at: now, previous: previousReport)
                : TaskContinuation(
                    reason: .amend,
                    text:
                        "The person changed the request\(source) (\"\(update.quote)\"). The request is now: \(tasks[target].instruction)",
                    at: now, previous: previousReport)
            tasks[target].wait = nil
            tasks[target].ask = nil
            tasks[target].cleanup = nil
        } else if !presentation {
            tasks[target].continuation = nil
            // A running turn changed: what its agent arranged elsewhere still stands.
            Self.endWaiting(&tasks[target], keepingExternal: true)
        }
        if followsQuestion || correcting {
            let description =
                TaskDispatchDescription.spoken(update, previous: previous)
                ?? previous.ask?.dispatch(for: update.quote)
            tasks[target].title = previous.title
            tasks[target].recordFollowUp(update.quote, description: description)
        }
        changed(target)
        // A create only gets this far as words read again; an amend or resume is a request of its own.
        let id = tasks[target].id
        if presentation { return [.revisePresentation(id)] }
        return [update.action == "create" ? .reread(id) : .restart(id)]
    }

    /// Carry the completed work into the executor turn that will present it.
    package func preparePresentation(
        _ id: String, revision: Int, report: String, session: TaskSession?,
        actionReceipts: [ConnectorActionReceipt]? = nil
    ) {
        guard let position = index(id), tasks[position].revision == revision,
            tasks[position].status == "running", tasks[position].allowsLocalConnectors
        else { return }
        tasks[position].session = session
        tasks[position].detail = report
        tasks[position].progress = nil
        tasks[position].progressProblem = nil
        tasks[position].continuation = .presenting(report, at: nowMS())
        if let actionReceipts { tasks[position].actionReceipts = actionReceipts }
        changed(position)
    }

    package func cancel(_ id: String, at now: Double = nowMS()) -> [TaskEffect] {
        guard let position = index(id),
            tasks[position].status == "running" || tasks[position].deferred
                || (tasks[position].status == "failed" && tasks[position].blocker != nil)
        else { return [] }
        if tasks[position].cleanup != true, let external = tasks[position].external,
            tasks[position].deferred
                || tasks[position].status == "running"
        {
            // One more turn undoes what the agent arranged elsewhere; the task then ends cancelled.
            // A turn still running is stopped first: the clean-up turn waits for it to end.
            let running = tasks[position].status == "running"
            let previous = Self.lastReport(tasks[position])
            let report = tasks[position].continuation?.presentationReport
            tasks[position].beginLocalRevision()
            tasks[position].status = "running"
            tasks[position].cleanup = true
            tasks[position].ask = nil
            tasks[position].summary = nil
            tasks[position].spokenResult = nil
            tasks[position].summaryProblem = nil
            tasks[position].detail = report
            tasks[position].progress = nil
            tasks[position].continuation = TaskContinuation(
                reason: .cancel,
                text:
                    "The person cancelled this task. Undo what you arranged outside OpenHoot for it (\(external)) and do nothing else. Then reply SUMMARY: with what you undid, or BLOCKED: with what you could not undo.",
                at: now, previous: report ?? previous)
            if report != nil { tasks[position].continuation?.forPresentation = true }
            changed(position)
            return running ? [.cancel(id), .continued(id)] : [.continued(id)]
        }
        let running = tasks[position].status == "running"
        tasks[position].blocker = nil
        tasks[position].failure = nil
        tasks[position].feedback = nil
        tasks[position].actionReceipts = nil
        tasks[position].remoteConnectorCalls = nil
        tasks[position].revision += 1
        tasks[position].status = "cancelled"
        tasks[position].progress = nil
        tasks[position].finishedAt = now
        tasks[position].resultPageInput = nil
        tasks[position].resultMode = nil
        tasks[position].continuation = nil
        Self.endWaiting(&tasks[position])
        changed(position)
        return running ? [.cancel(id)] : []
    }

    // MARK: Waiting and asking

    /// One day, for the timer-turn limit.
    package static let day = 86_400_000.0
    /// Timer turns of one task are at least this far apart, and at most `timerTurnsPerDay` a day.
    package static let timerSpacing = 600_000.0
    package static let timerTurnsPerDay = 24
    /// A task waiting this long is asked once at a checkpoint whether to keep waiting.
    package static let keepAliveAfter = 7 * day
    /// A checkpoint question is not put again sooner than this.
    package static let checkpointSpacing = 3_600_000.0

    /// Starts the next turn of a waiting or asking task with `text` as its supplementary context.
    package func wake(
        _ id: String, reason: TaskContinuation.Reason, text: String,
        answer: String? = nil, at now: Double = nowMS()
    ) -> [TaskEffect] {
        guard let position = index(id), tasks[position].deferred else { return [] }
        var task = tasks[position]
        task.beginLocalRevision()
        task.continuation = TaskContinuation(
            reason: reason, text: text, at: now, previous: Self.lastReport(task))
        if let answer, let ask = task.ask, reason == .reply {
            task.recordFollowUp(answer, description: ask.dispatch(for: answer))
            task.instruction += "\n\n" + text
        }
        switch reason {
        case .timer:
            task.timerTurns = (task.timerTurns ?? []).filter { now - $0 < Self.day } + [now]
        case .reply, .run: task.timerTurns = nil
        default: break
        }
        task.status = "running"
        task.wait = nil
        task.ask = nil
        task.summary = nil
        task.spokenResult = nil
        task.summaryProblem = nil
        task.detail = nil
        task.progress = nil
        task.progressProblem = nil
        task.startedAt = now
        task.finishedAt = nil
        tasks[position] = task
        changed(position)
        return [.continued(id)]
    }

    /// The person's answer to an asking task, or "do it now" (`answer` nil) for a waiting one.
    package func reply(
        _ id: String, revision: Int, answer: String?, questionID: UUID? = nil,
        replyKind: TaskReplyKind? = nil, at now: Double = nowMS()
    ) -> [TaskEffect] {
        guard let position = index(id), tasks[position].revision == revision else { return [] }
        let task = tasks[position]
        if task.status == TaskRecord.waiting {
            guard answer == nil, questionID == nil, replyKind == nil else { return [] }
            return wake(
                id, reason: .run,
                text: "The person asked to do this now instead of waiting any longer.", at: now)
        }
        // Older clients sent a bare answer for both agent replies and waiting buttons.
        let legacy = questionID == nil && replyKind == nil
        guard task.status == TaskRecord.asking, let ask = task.ask,
            legacy || (questionID == ask.id && replyKind != nil),
            let answer = TaskAskSnapshot.acceptedAnswer(answer, by: ask.by.rawValue),
            replyKind != .option || ask.options.contains(answer)
        else { return [] }
        let waitingControl = ask.by == .openhoot && (legacy || replyKind == .option)
        if waitingControl, answer == TaskAsk.stopWaiting { return cancel(id, at: now) }
        if waitingControl, answer == TaskAsk.keepWaiting {
            tasks[position].status = TaskRecord.waiting
            tasks[position].ask = nil
            tasks[position].summary = tasks[position].wait?.note
            tasks[position].summaryProblem = nil
            tasks[position].keptAt = now
            tasks[position].timerTurns = nil
            changed(position)
            return []
        }
        let asker = ask.by == .agent ? "You" : "OpenHoot"
        var text = "\(asker) asked the person: \"\(ask.question)\"."
        // A fresh session still needs the choices to interpret a reply such as "the second one, but…".
        if !ask.options.isEmpty {
            let choices = ask.options.enumerated().map { "\($0.offset + 1). \"\($0.element)\"" }
            text += " Options: " + choices.joined(separator: ", ") + "."
        }
        text += " They answered: \"\(answer)\"."
        return wake(id, reason: .reply, text: text, answer: answer, at: now)
    }

    /// The first specific description of this live revision earns its single dispatch cue.
    package func describeReply(_ id: String, revision: Int, description: TaskDispatchDescription) -> Bool {
        guard let position = index(id), tasks[position].revision == revision, tasks[position].status == "running",
            tasks[position].continuation?.dispatchState != nil,
            Self.words(description.title) != Self.words(tasks[position].title)
        else { return false }
        tasks[position].setDispatch(description)
        tasks[position].continuation?.dispatchState = nil
        changed(position)
        return true
    }

    /// Puts a waiting task's checkpoint question to the person; false when it is not due.
    @discardableResult
    package func askAtCheckpoint(_ id: String, at now: Double = nowMS()) -> Bool {
        guard let position = index(id), tasks[position].status == TaskRecord.waiting,
            let question = tasks[position].wait?.checkpointQuestion,
            tasks[position].wait?.askedAt.map({ now - $0 >= Self.checkpointSpacing }) ?? true
        else { return false }
        tasks[position].wait?.askedAt = now
        tasks[position].status = TaskRecord.asking
        tasks[position].ask = TaskAsk(
            question: question.text, options: question.options, by: .agent, at: now,
            replyDispatch: question.replyDispatch)
        tasks[position].summary = question.text
        changed(position)
        return true
    }

    /// OpenHoot's own question whether a waiting task should go on waiting: after a week, or once its
    /// timer used up a day's turns. Clients localize the question and options. A reply in the
    /// person's own words continues the agent with the question and their reply.
    @discardableResult
    package func askToKeepWaiting(
        _ id: String, question: CoreProblem, at now: Double = nowMS()
    ) -> Bool {
        guard let position = index(id), tasks[position].status == TaskRecord.waiting else {
            return false
        }
        tasks[position].status = TaskRecord.asking
        tasks[position].ask = TaskAsk(
            question: question.legacyText, options: [TaskAsk.keepWaiting, TaskAsk.stopWaiting],
            by: .openhoot, at: now)
        tasks[position].summary = question.legacyText
        tasks[position].summaryProblem = question
        changed(position)
        return true
    }

    /// What a waiting or asking task last reported, for its next turn: the `WAIT:`/`ASK:` line
    /// and what the agent prepared.
    private static func lastReport(_ task: TaskRecord) -> String? {
        guard task.deferred else { return task.detail }
        // A question OpenHoot put while the task waits (its agent's checkpoint question, or whether to
        // keep waiting) is not the agent's report: the agent last reported its WAIT.
        let line =
            task.status == TaskRecord.waiting || task.wait != nil
            ? "WAIT: " + (task.wait?.note ?? task.summary ?? "")
            : "ASK: " + (task.ask?.question ?? task.summary ?? "")
        return task.detail.map { line + "\n\n" + $0 } ?? line
    }

    /// Fields that only mean something while a task waits or asks.
    private static func endWaiting(_ task: inout TaskRecord, keepingExternal: Bool = false) {
        if !keepingExternal { task.external = nil }
        task.wait = nil
        task.ask = nil
        task.waitingSince = nil
        task.keptAt = nil
        task.timerTurns = nil
        task.cleanup = nil
    }
    /// Deleted records: every revision leaves the island and the history, without a save.
    package func forget(_ ids: Set<String>) {
        tasks.removeAll { ids.contains($0.id) }
        history.removeAll { ids.contains($0.id) }
    }

    /// `problem` is the line's code when the core wrote it; an agent's own line has none.
    package func progress(_ id: String, revision: Int, text: String, problem: CoreProblem? = nil) {
        guard let position = index(id), tasks[position].revision == revision,
            tasks[position].status == "running"
        else { return }
        let line = String(
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
        guard !line.isEmpty, line != tasks[position].progress else { return }
        tasks[position].progress = line
        tasks[position].progressProblem = problem
        changed(position)
    }
    /// `failure` is why the run failed; a `BLOCKED:` reply is recorded as `TaskFailure.blocked`
    /// whatever the run reported, and a task that ends done keeps none.
    @discardableResult
    package func finish(
        _ id: String, revision: Int, status: String, text: String, failure: TaskFailure? = nil,
        problem: CoreProblem? = nil, session: TaskSession? = nil, actionReceipts: [ConnectorActionReceipt]? = nil,
        at now: Double = nowMS()
    ) -> Bool {
        guard let position = index(id), tasks[position].revision == revision,
            tasks[position].status == "running"
        else { return false }
        let originalReport = tasks[position].continuation?.presentationReport
        if let actionReceipts { tasks[position].actionReceipts = actionReceipts }
        func publishOutcome() {
            if let original = originalReport, tasks[position].status != "done" {
                tasks[position].detail = [tasks[position].detail, original].compactMap { $0 }.joined(separator: "\n\n")
            }
            changed(position)
        }
        if let session { tasks[position].session = session }
        tasks[position].continuation = nil
        if tasks[position].cleanup == true {
            let result = Self.result(status: status, text: text)
            let external = tasks[position].external ?? ""
            tasks[position].status = "cancelled"
            tasks[position].summaryProblem =
                result.status == "done"
                ? CoreProblem(
                    "task.cleanup_done", ["summary": result.summary],
                    text: "已取消；\(result.summary)")
                : CoreProblem(
                    "task.cleanup_failed", ["external": external],
                    text: "已取消；撤销外部安排没有完成，请手动检查：\(external)")
            tasks[position].summary = tasks[position].summaryProblem?.legacyText
            tasks[position].detail = result.detail
            tasks[position].blocker = nil
            tasks[position].failure = nil
            tasks[position].progress = nil
            tasks[position].finishedAt = now
            tasks[position].resultPageInput = nil
            tasks[position].resultMode = nil
            Self.endWaiting(&tasks[position])
            publishOutcome()
            return true
        }
        if status == "done", let report = TaskReport.parse(text) {
            switch report {
            case .wait(let wait, let detail):
                tasks[position].status = TaskRecord.waiting
                tasks[position].wait = wait
                if let external = wait.external { tasks[position].external = external }
                tasks[position].ask = nil
                tasks[position].summary = wait.note
                tasks[position].detail = detail.isEmpty ? nil : detail
            case .ask(let question, let detail):
                tasks[position].status = TaskRecord.asking
                tasks[position].wait = nil
                tasks[position].ask = TaskAsk(
                    question: question.text, options: question.options, by: .agent, at: now,
                    replyDispatch: question.replyDispatch)
                tasks[position].summary = question.text
                tasks[position].detail = detail.isEmpty ? nil : detail
            case .invalid(let problem):
                tasks[position].status = "failed"
                tasks[position].summary = problem.legacyText
                tasks[position].summaryProblem = problem
                tasks[position].detail = text.trimmingCharacters(in: .whitespacesAndNewlines)
                tasks[position].blocker = nil
                tasks[position].failure = TaskFailure(.running, code: "executor.no_result")
                tasks[position].progress = nil
                tasks[position].finishedAt = now
                tasks[position].resultPageInput = nil
                tasks[position].resultMode = nil
                Self.endWaiting(&tasks[position])
                publishOutcome()
                return true
            }
            tasks[position].waitingSince = tasks[position].waitingSince ?? now
            tasks[position].summaryProblem = nil
            tasks[position].blocker = nil
            tasks[position].failure = nil
            tasks[position].progress = nil
            tasks[position].finishedAt = nil
            tasks[position].resultPageInput = nil
            tasks[position].resultMode = nil
            publishOutcome()
            return true
        }
        tasks[position] = Self.finishedRecord(
            tasks[position], status: status, text: text,
            failure: failure, problem: problem, at: now)
        publishOutcome()
        return true
    }
    /// The terminal snapshot for a completed executor report, including an earlier revision whose
    /// work was kept while a presentation amendment waited.
    package static func finishedRecord(
        _ original: TaskRecord, status: String, text: String,
        failure: TaskFailure? = nil, problem: CoreProblem? = nil, at now: Double = nowMS()
    ) -> TaskRecord {
        var task = original
        task.continuation = nil
        let result = Self.result(status: status, text: text)
        task.status = result.status
        task.summary = result.summary
        task.spokenResult = result.status == "done" ? TaskSpokenReply.select(text) : nil
        task.summaryProblem = Self.summaryProblem(result, problem)
        task.detail = result.detail
        task.blocker = result.blocker
        task.failure =
            result.blocker != nil ? .blocked : result.status == "failed" ? failure : nil
        task.progress = nil
        task.finishedAt = now
        task.resultMode = result.status == "done" ? .pending : nil
        Self.endWaiting(&task)
        return task
    }

    /// A new capture starts a new transcript, in which the tasks' earlier spans name other words.
    package func transcriptRestarted() {
        for position in tasks.indices { tasks[position].spoken = [] }
    }
    /// Finished tasks marked archived, for the caller to save before `archive` takes them off the island.
    package var finishedForArchive: [TaskRecord] { finishedForArchive(keeping: 0) }
    /// The same, except that the `kept` that ended last stay on the live list for follow-ups.
    package func finishedForArchive(keeping kept: Int) -> [TaskRecord] {
        let finished = tasks.filter { $0.status != "running" && !$0.deferred }
        let newest = Set(
            finished.sorted {
                ($0.finishedAt ?? $0.startedAt, $0.seq) > ($1.finishedAt ?? $1.startedAt, $1.seq)
            }.prefix(max(0, kept)).map(\.id))
        return finished.filter { !newest.contains($0.id) }.map { task in
            var task = task
            task.archived = true
            return task
        }
    }
    package func archive(_ saved: [TaskRecord]) {
        let ids = Set(saved.map(\.id))
        tasks.removeAll { ids.contains($0.id) }
        history += saved
    }

    /// A failure the run reported with a code keeps it; the ledger's own two sentences have theirs.
    /// `legacyText` is the summary as written, so it matches `summary` byte for byte.
    private static func summaryProblem(
        _ result: (status: String, summary: String, detail: String, blocker: String?),
        _ problem: CoreProblem?
    ) -> CoreProblem? {
        guard result.status == "failed" else { return nil }
        if result.blocker != nil {
            if let problem, problem.code == "task.action_outcome" {
                return CoreProblem(problem.code, problem.params, text: result.summary)
            }
            return result.summary == missingInformation
                ? CoreProblem("task.blocked_missing_info", text: result.summary) : nil
        }
        if let problem { return CoreProblem(problem.code, problem.params, text: result.summary) }
        return result.summary == noResult ? CoreProblem("task.no_result", text: result.summary) : nil
    }
    private static let missingInformation = "缺少必要的信息"
    private static let noResult = "执行结束，但没有返回结果"

    package static func result(status: String, text: String) -> (
        status: String, summary: String, detail: String, blocker: String?
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.components(separatedBy: .newlines)
        let first = lines.first ?? ""
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(
            in: .whitespacesAndNewlines)
        if first.uppercased().hasPrefix("BLOCKED:") {
            let reason = String(first.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            let summary = reason.isEmpty ? missingInformation : reason
            return ("failed", String(summary.prefix(200)), rest.isEmpty ? trimmed : rest, summary)
        }
        guard status == "done", !trimmed.isEmpty else {
            let reason = trimmed.isEmpty ? noResult : trimmed
            return ("failed", String(reason.prefix(200)), reason, nil)
        }
        let summary = TaskSpokenReply.explicitSummary(first[...]) ?? first
        return ("done", String(summary.prefix(200)), rest.isEmpty ? trimmed : rest, nil)
    }
    private func normalize(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    package nonisolated static func words(_ text: String) -> String {
        text.replacingOccurrences(of: "[^\\p{L}\\p{N}]", with: "", options: .regularExpression)
            .lowercased()
    }
    package nonisolated static func sameUtterance(_ left: String, _ right: String) -> Bool {
        let a = words(left)
        let b = words(right)
        let shorter = a.utf16.count <= b.utf16.count ? a : b
        let longer = a.utf16.count > b.utf16.count ? a : b
        return shorter.utf16.count >= 4 && longer.contains(shorter)
    }
    private func toast(_ text: String, title: String) -> (text: String, problem: CoreProblem?) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let han = "\\p{Han}"
        if title.range(of: han, options: .regularExpression) != nil
            && line.range(of: han, options: .regularExpression) == nil
        {
            let text = String("正在\(title)".prefix(200))
            return (text, CoreProblem("task.starting", ["title": title], text: text))
        }
        return (String((line.isEmpty ? title : line).prefix(200)), nil)
    }
}

/// One voice conversation occupies one live card. A new turn keeps the executor's thread and
/// increments the durable revision. Mid-turn speech does neither.
extension TaskLedger {
    /// Reserving an ID gives the runner a workspace and a continuation, without
    /// changing the last completed card, context, or anything in the task store.
    package func reserveVoiceTurn(taskID: String?, at now: Double = nowMS()) -> TaskRecord? {
        let previous = taskID.flatMap(task)
        if taskID != nil {
            guard let previous, previous.status != "running", !previous.deferred, previous.remote == nil,
                previous.session != nil
            else { return nil }
        } else {
            guard tasks.count < 80 else { return nil }
            sequence += 1
        }
        let id = taskID ?? "t" + UUID().uuidString.prefix(8).lowercased()
        var turn = TaskRecord(
            id: id, seq: previous?.seq ?? sequence, key: "voice-\(id)", origin: "user", kind: "action",
            title: "", dispatchText: "", instruction: "", quote: "", repo: nil,
            revision: (previous?.revision ?? 0) + 1, startedAt: now, session: previous?.session)
        turn.actionReceipts = previous?.actionReceipts?.filter { $0.state == .unconfirmed }
        return turn
    }

    package func beginVoiceTurn(_ reserved: TaskRecord, text: String) -> TaskRecord {
        var turn = reserved
        turn.title = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
        turn.dispatchText = turn.title
        turn.instruction = text
        turn.quote = text
        turn.quotes = [text]
        if let position = index(turn.id) {
            tasks[position] = turn
            changed(position)
        } else {
            tasks.append(turn)
            changed(tasks.count - 1)
        }
        return turn
    }

    package func voiceThread(_ turn: TaskRecord, opened session: TaskSession) {
        guard let position = index(turn.id), tasks[position].revision == turn.revision,
            tasks[position].status == "running", tasks[position].session == nil,
            !session.id.isEmpty
        else { return }
        tasks[position].session = session
        changed(position)
    }

    package func voiceGuidance(_ turn: TaskRecord, text: String) {
        guard let position = index(turn.id), tasks[position].revision == turn.revision,
            tasks[position].status == "running"
        else { return }
        tasks[position].quotes = Array((tasks[position].quotes + [text]).suffix(12))
        tasks[position].progress = nil
        tasks[position].progressProblem = nil
        tasks[position].dispatchText = String(text.prefix(200))
        changed(position)
    }

    /// A reply may ask a question or discuss a future plan. Only the next user input starts
    /// another turn. Even literal WAIT and ASK examples cannot schedule a second job here.
    package func finishVoiceTurn(
        _ turn: TaskRecord, status: String, text: String, failure: TaskFailure?, problem: CoreProblem?,
        session: TaskSession?, actionReceipts: [ConnectorActionReceipt]?
    ) {
        guard let position = index(turn.id), tasks[position].revision == turn.revision,
            tasks[position].status == "running"
        else { return }
        var record = Self.finishedRecord(
            tasks[position], status: status, text: text, failure: failure, problem: problem)
        if record.session == nil { record.session = session }
        record.actionReceipts = actionReceipts ?? record.actionReceipts
        if record.status == "done" { record.resultMode = .text }
        tasks[position] = record
        changed(position)
    }
}
