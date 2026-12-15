import AppKit
import Observation
import OpenHootContracts

/// Keeps replies, selected cards and actions tied to their original task revisions.
extension ActivityOverlayModel {

    func publishQuestionCard() {
        let card = questionCard
        guard card != publishedQuestionCard else { return }
        publishedQuestionCard = card
        onQuestionCard?(card)
    }

    /// What the model that judges a spoken answer reads about the question on show: the question,
    /// its options as the buttons show them, and whether it takes the person's own words. OpenHoot's
    /// own keep-waiting question takes only its options.
    package func replyCard(_ question: Question) -> ReviewSpeechCard? {
        guard let task = asking(question), let ask = task.ask else { return nil }
        return ReviewSpeechCard(
            kind: .question, text: ask.question,
            options: ask.options.map { TaskWaitText.option($0, of: ask) },
            freeAnswer: ask.by != TaskWaitText.openhoot)
    }

    /// A spoken reply the model judged clear: the option it chose, or the heard words as the
    /// answer. It is sent at once (owner 2026-12-03), and the card shows it until the task moves on.
    package func answer(_ question: Question, _ decision: ReviewSpeechDecision, heard: String) {
        guard questionCard == question, connected, !answeredAloud.contains(question),
            let task = asking(question), let ask = task.ask
        else { return }
        let answer: String
        switch decision {
        case .option(let index) where ask.options.indices.contains(index):
            answer = ask.options[index]
        case .answer where ask.by != TaskWaitText.openhoot: answer = heard
        default: return
        }
        answeredAloud.insert(question)
        replyHeard = heard
        reply(task, answer: answer)
        replyHeard = nil
    }

    func asking(_ question: Question) -> TaskSnapshot? {
        tasks.first {
            $0.id == question.taskID && $0.status == .asking && $0.revision == question.revision
        }
    }

    package func listenAgain() { onListenAgain?() }

    /// Opens the sheet on a question that has just been asked and holds it open. A question another
    /// device must answer, or one the person collapsed, only has its toast.
    func holdQuestion(_ id: String) -> Bool {
        guard let task = tasks.first(where: { $0.id == id }), task.status == .asking,
            Self.canReply(task), let revision = task.revision,
            islandTasks.contains(where: { $0.id == id })
        else { return false }
        let question = Question(taskID: id, revision: revision)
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
        let task = tasks.first { $0.id == held.taskID }
        guard task?.status != .asking || task?.revision != held.revision else { return }
        questionOnShow = nil
        answeredAloud.remove(held)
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
    package static func reply(to task: TaskSnapshot, answer: String?) -> AppMessage? {
        guard canReply(task), let revision = task.revision else { return nil }
        switch task.status {
        case .waiting where answer == nil:
            return .taskReply(id: task.id, revision: revision, answer: nil)
        case .asking:
            guard let ask = task.ask,
                let answer = TaskAskSnapshot.acceptedAnswer(answer, by: ask.by, options: ask.options)
            else { return nil }
            return .taskReply(id: task.id, revision: revision, answer: answer)
        default: return nil
        }
    }

    package func reply(_ task: TaskSnapshot, answer: String?) {
        guard connected, let message = Self.reply(to: task, answer: answer) else { return }
        if let card = questionCard, card.taskID == task.id, task.status == .asking,
            let ask = task.ask
        {
            replied = AnsweredQuestion(
                question: card, title: task.title, text: task.questionText() ?? ask.question,
                options: ask.options.map { TaskWaitText.option($0, of: ask) },
                choice: answer.flatMap { ask.options.firstIndex(of: $0) }, heard: replyHeard)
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
