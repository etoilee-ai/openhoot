import AppKit
import Observation
import OpenHootContracts

/// Keeps replies, selected cards and actions tied to their original task revisions.
extension ActivityOverlayModel {

    func publishQuestionCard() {
        let card = listeningQuestion
        guard card != publishedQuestionCard else { return }
        publishedQuestionCard = card
        onQuestionCard?(card)
    }

    /// Only OpenHoot's own wait controls need option recognition. Agent questions receive
    /// every reply verbatim, even when the card also offers suggested answers.
    package func replyCard(_ question: Question) -> ReviewSpeechCard? {
        guard let task = asking(question), let ask = task.ask else { return nil }
        return ReviewSpeechCard(
            kind: .question, text: task.questionText() ?? ask.question,
            options: ask.options.map { TaskWaitText.option($0, of: ask) },
            freeAnswer: ask.by != TaskWaitText.openhoot)
    }

    /// The first spoken reply belongs to the visible question and its current revision.
    package func answer(_ question: Question, _ decision: ReviewSpeechDecision, heard: String) {
        guard listeningQuestion == question, connected, !answeredAloud.contains(question),
            let task = asking(question), let ask = task.ask
        else { return }
        guard !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        answeredAloud.insert(question)
        if ask.by == TaskWaitText.openhoot, case .option(let index) = decision, ask.options.indices.contains(index) {
            reply(task, answer: ask.options[index], kind: .option, heard: heard)
        } else {
            reply(task, answer: heard, heard: heard)
        }
    }

    func asking(_ question: Question) -> TaskSnapshot? {
        tasks.first { $0.questionReference == question }
    }

    /// A manually reopened card has no questionOnShow. When a task returns to waiting, it
    /// can ask again at the same revision, so its previous reply and collapse no longer apply.
    func clearSettledQuestions() {
        if !answeredAloud.isEmpty { answeredAloud = answeredAloud.filter { asking($0) != nil } }
        if !replyDrafts.isEmpty { replyDrafts = replyDrafts.filter { asking($0.key) != nil } }
        if let voiceQuestion, asking(voiceQuestion) == nil { self.voiceQuestion = nil }
        if !foldedQuestions.isEmpty { foldedQuestions = foldedQuestions.filter { asking($0) != nil } }
    }

    package func replyDraft(for question: Question?) -> String {
        question.flatMap { replyDrafts[$0] } ?? ""
    }

    package func setReplyDraft(_ text: String, for question: Question?) {
        guard let question, asking(question) != nil else { return }
        // Take over before the next microphone callback, even if dictation has paused the reply.
        if !text.isEmpty, replyDrafts[question] == nil { stopListening(to: question) }
        replyDrafts[question] = text.isEmpty ? nil : text
        publishQuestionCard()
    }

    package func listenAgain() {
        guard listeningQuestion != nil else { return }
        onListenAgain?()
    }

    /// What the microphone does for this question; it only ever listens for one.
    package func listening(to question: Question?) -> ReplyListening {
        question != nil && question == listeningQuestion ? questionListening : .off
    }

    /// The person pressed this question's microphone and nothing can listen.
    package func cannotListen(to question: Question?) -> Bool {
        question != nil && question == voiceQuestion && question == listeningQuestion && questionListening == .off
    }

    package func canListen(to question: Question?) -> Bool {
        guard connected, !confirmingConnectorAction, let question, replyDrafts[question] == nil,
            let task = asking(question)
        else { return false }
        return Self.canReply(task)
    }

    package func listen(to question: Question) {
        guard canListen(to: question) else { return }
        let already = listeningQuestion == question
        voiceQuestion = question
        // Pressing a question's microphone again starts over after its window ran out or failed.
        if already { listenAgain() }
    }

    package func stopListening(to question: Question?) {
        guard let question else { return }
        if listeningQuestion == question { onStopListening?() }
        if voiceQuestion == question { voiceQuestion = nil }
    }

    /// Opens the sheet on a question that has just been asked and holds it open. A question another
    /// device must answer, or one the person collapsed, only has its toast.
    func holdQuestion(_ id: String) -> Bool {
        guard let task = islandTasks.first(where: { $0.id == id }),
            Self.canReply(task), let question = task.questionReference
        else { return false }
        guard !foldedQuestions.contains(question) else { return false }
        questionCloseTimer?.cancel()
        questionCloseTimer = nil
        answeredQuestion = nil
        if questionOnShow != question || detailTaskID != id { showDetail(id) }
        questionOnShow = question
        detailPinned = true
        detailOpen = true
        return true
    }

    /// The question on show was answered, here or elsewhere, or its task moved on: its card stays a
    /// moment to show what happened, and the next question or toast follows.
    func settleQuestion() {
        guard let held = questionOnShow else { return }
        guard asking(held) == nil else { return }
        questionOnShow = nil
        answeredQuestion = replied?.question == held ? replied : nil
        replied = nil
        questionCloseTimer?.cancel()
        questionCloseTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.answeredQuestionDuration))
            guard !Task.isCancelled, let self else { return }
            self.questionCloseTimer = nil
            self.answeredQuestion = nil
            // A pointer on the island keeps it open until it leaves.
            guard self.questionOnShow == nil, self.resultOnShow == nil, !self.pointerInside else {
                return
            }
            self.detailOpen = false
        }
        guard let told, told.cue == .asking, told.tasks.contains(where: { $0.id == held.taskID })
        else { return }
        // The rest of the question's group comes back without its sound.
        let others = told.tasks.filter { item in
            item.id != held.taskID && tasks.contains { $0.id == item.id && $0.status == .asking }
        }
        queue.insert(
            contentsOf: others.map { item -> Pending in
                var item = item
                item.quiet = true
                return .cue(.asking, task: item)
            }, at: 0)
        showNext()
    }

    package func rate(_ task: TaskSnapshot, _ choice: TaskFeedbackChoice) {
        guard connected, task.status == .done, task.revision != nil else { return }
        onFeedback?(task, choice)
    }

    /// Whether this Mac can answer the task or run it now. Another device's replica is read-only:
    /// its own device holds the agent conversation.
    package static func canReply(_ task: TaskSnapshot) -> Bool {
        task.deferred && task.source == nil && task.revision != nil
    }

    /// Builds the same reply the core will accept for the current question or wait.
    package static func reply(
        to task: TaskSnapshot, answer: String?, kind: TaskReplyKind = .text
    ) -> AppMessage? {
        guard canReply(task), let revision = task.revision else { return nil }
        switch task.status {
        case .waiting where answer == nil:
            return .taskReply(id: task.id, revision: revision, answer: nil)
        case .asking:
            guard let ask = task.ask,
                let answer = TaskAskSnapshot.acceptedAnswer(answer, by: ask.by)
            else { return nil }
            return .taskReply(
                id: task.id, revision: revision, answer: answer, questionID: ask.id, replyKind: kind)
        default: return nil
        }
    }

    package func reply(
        _ task: TaskSnapshot, answer: String?, kind: TaskReplyKind = .text, heard: String? = nil
    ) {
        guard connected, let message = Self.reply(to: task, answer: answer, kind: kind) else { return }
        if let card = questionCard, card == task.questionReference, let ask = task.ask {
            replied = AnsweredQuestion(
                question: card, title: task.title, text: task.questionText() ?? ask.question,
                options: ask.options.map { TaskWaitText.option($0, of: ask) },
                choice: kind == .option ? answer.flatMap { ask.options.firstIndex(of: $0) } : nil, heard: heard)
        }
        onReply?(message)
    }

    /// Whether this Mac holds the task's agent conversation. Another device's replica, or a task
    /// another device runs, keeps it there.
    package static func canOpenSession(_ task: TaskSnapshot) -> Bool {
        task.session != nil && task.source == nil && task.remote == nil
    }

    /// Asks the core to open the conversation in the agent's own app. A running turn still writes
    /// to it, so only a task that is not running opens.
    package func openSession(_ task: TaskSnapshot) {
        guard connected, Self.canOpenSession(task), task.status != .running else { return }
        onOpenSession?(.taskOpenSession(id: task.id))
    }

}
