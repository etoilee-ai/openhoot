import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Tasks whose agent continues later or asks the person (#236): island toasts and overview, what
/// keeps OpenHoot busy, the `task.reply` command and the copy for waits and questions.
@Suite @MainActor
struct DeferredTaskTests {
    private func model() -> ActivityOverlayModel {
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900, screenWidth: 1440))
        model.islandVisible = true
        return model
    }

    private static func task(
        _ id: String, seq: Int = 1, _ status: TaskSnapshot.Status, revision: Int? = 2
    ) -> TaskSnapshot {
        var task = TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .research, title: "任务 \(id)",
            dispatchText: "请求 \(id)", status: status, progress: nil,
            summary: status == .done ? "摘要 \(id)" : nil, detail: nil, startedAt: Double(seq),
            finishedAt: nil, revision: revision)
        switch status {
        case .waiting:
            task.summary = "等客户回复报价"
            task.wait = TaskWaitSnapshot(note: "等客户回复报价", listens: true)
        case .asking:
            task.summary = "要发给全组还是只发给你？"
            task.ask = TaskAskSnapshot(
                question: "要发给全组还是只发给你？", options: ["发给全组", "只发给我"], by: "agent")
        default: break
        }
        return task
    }

    /// OpenHoot's own question whether a waiting task should go on waiting.
    private static func keepWaiting(_ id: String) -> TaskSnapshot {
        var task = task(id, .asking)
        task.wait = TaskWaitSnapshot(note: "等客户回复报价")
        task.summary = "这个任务已经等了 7 天（等客户回复报价），还要继续等吗？"
        task.summaryProblem = CoreProblem(
            "task.keep_waiting", ["note": "等客户回复报价"], text: task.summary ?? "")
        task.ask = TaskAskSnapshot(
            question: "", options: [TaskWaitText.keepWaiting, TaskWaitText.stopWaiting], by: "openhoot"
        )
        return task
    }

    private static func json(_ message: AppMessage?) -> String? {
        guard let message else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try! encoder.encode(message), as: UTF8.self)
    }

    @Test func aTypedAnswerIsKeptUntilItsQuestionIsSettled() {
        let model = model()
        let first = Self.task("a", .asking)
        let second = Self.task("b", seq: 2, .asking)
        model.apply(.task(first))
        model.apply(.task(second))
        model.setReplyDraft("先发给我", for: first.questionReference)
        #expect(model.replyDraft(for: first.questionReference) == "先发给我")
        #expect(model.replyDraft(for: second.questionReference).isEmpty)
        model.apply(.task(second))
        #expect(model.replyDraft(for: first.questionReference) == "先发给我")
        model.apply(.task(Self.task("a", .running, revision: 3)))
        #expect(model.replyDraft(for: first.questionReference).isEmpty)
        #expect(model.replyDrafts.isEmpty)
    }

    // MARK: Toasts

    @Test func waitingAndAskingCuesToastWhatTheTaskWaitsForOrAsks() {
        let waiting = model()
        waiting.apply(.task(Self.task("w", .waiting)))
        waiting.apply(.cue(.waiting, taskId: "w"))
        #expect(
            waiting.toast?.row(in: .chinese)
                == .finished(tone: .muted, chip: "稍后继续", text: "等客户回复报价"))
        #expect(
            waiting.toast?.row(in: .english)
                == .finished(tone: .muted, chip: "Continues later", text: "等客户回复报价"))

        let asking = model()
        asking.apply(.task(Self.task("a", .asking)))
        asking.apply(.cue(.asking, taskId: "a"))
        #expect(
            asking.toast?.row(in: .english)
                == .finished(
                    tone: .running, chip: "Needs your reply", text: "要发给全组还是只发给你？"))

        // OpenHoot's own question is coded, so it reads in the interface language.
        let openhoot = model()
        openhoot.apply(.task(Self.keepWaiting("v")))
        openhoot.apply(.cue(.asking, taskId: "v"))
        #expect(
            openhoot.toast?.row(in: .english)
                == .finished(
                    tone: .running, chip: "Needs your reply",
                    text: "This task has waited 7 days (等客户回复报价). Keep waiting?"))
        #expect(
            openhoot.toast?.row(in: .chinese)
                == .finished(
                    tone: .running, chip: "等你回复", text: "这个任务已经等了 7 天（等客户回复报价），还要继续等吗？"))
    }

    @Test func aCollapsedQuestionStopsListeningAndDoesNotOpenAgain() {
        let model = model()
        model.apply(.task(Self.task("a", .asking)))
        model.apply(.cue(.asking, taskId: "a"))
        #expect(model.questionCard != nil)
        model.closeDetail()
        #expect(!model.showsDetail && model.questionCard == nil)
        #expect(model.toast == nil)
        // The ring still shows it.
        #expect(model.ringTasks.map(\.id) == ["a"])
        // A new question from the same task opens again.
        model.apply(.task(Self.task("a", .asking, revision: 3)))
        model.apply(.cue(.asking, taskId: "a"))
        #expect(model.questionCard == .init(taskID: "a", revision: 3))
        // Collapsed too, the same question asked again only toasts.
        model.closeDetail()
        model.apply(.cue(.asking, taskId: "a"))
        #expect(!model.showsDetail && model.showsRows && model.questionCard == nil)
    }

    /// A question folded away is listened to again once the person opens it (owner 2026-12-04).
    @Test func aQuestionOpenedAgainListensAgain() {
        let model = model()
        var cards: [ActivityOverlayModel.Question?] = []
        model.onQuestionCard = { cards.append($0) }
        model.apply(.task(Self.task("a", .asking)))
        model.apply(.cue(.asking, taskId: "a"))
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        model.closeDetail()
        #expect(model.questionCard == nil)
        model.pointer(inside: true)
        model.click()
        #expect(model.showsDetail && model.questionCard == question)
        #expect(cards == [question, nil, question])
        // Moving on elsewhere stops listening.
        model.apply(.task(Self.task("a", .running, revision: 3)))
        #expect(model.questionCard == nil && cards.last == .some(nil))
    }

    @Test func anOccludedQuestionStopsListeningUntilThePanelIsVisible() {
        let model = model()
        model.setConnected(true)
        var cards: [ActivityOverlayModel.Question?] = []
        var sent: [AppMessage] = []
        model.onQuestionCard = { cards.append($0) }
        model.onReply = { sent.append($0) }
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        model.apply(.task(Self.task("a", .asking)))
        model.apply(.cue(.asking, taskId: "a"))
        model.islandVisible = false
        #expect(model.showsDetail && model.questionCard == nil)
        model.answer(question, .answer, heard: "后台说话")
        #expect(sent.isEmpty)
        model.islandVisible = true
        #expect(cards == [question, nil, question])
        model.answer(question, .answer, heard: "只发给我")
        #expect(sent.count == 1)
    }

    /// The main window's microphone answers its own question, whatever the island shows.
    @Test func theMainWindowListensForTheQuestionWhoseMicrophoneWasPressed() {
        let model = model()
        model.setConnected(true)
        var cards: [ActivityOverlayModel.Question?] = []
        var again = 0
        var stops = 0
        var sent: [AppMessage] = []
        model.onQuestionCard = { cards.append($0) }
        model.onListenAgain = { again += 1 }
        model.onStopListening = { stops += 1 }
        model.onReply = { sent.append($0) }
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        model.apply(.task(Self.task("a", .asking)))
        #expect(model.listeningQuestion == nil && !model.cannotListen(to: question))

        model.listen(to: question)
        #expect(cards == [question] && again == 0)
        #expect(model.cannotListen(to: question))
        model.questionListening = .listening
        #expect(model.listening(to: question) == .listening)
        #expect(model.listening(to: .init(taskID: "b", revision: 2)) == .off)
        model.questionListening = .ended
        model.listen(to: question)
        #expect(again == 1 && cards == [question])

        model.stopListening(to: question)
        #expect(stops == 1 && cards == [question, nil])
        model.answer(question, .answer, heard: "太晚了")
        #expect(sent.isEmpty)

        model.listen(to: question)
        model.answer(question, .answer, heard: "发给全组")
        #expect(sent.count == 1)
        model.apply(.task(Self.task("a", .running, revision: 3)))
        #expect(model.voiceQuestion == nil && model.listeningQuestion == nil)
    }

    @Test func aConnectorConfirmationCannotQueueATaskMicrophone() {
        let model = model()
        model.setConnected(true)
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        model.apply(.task(Self.task("a", .asking)))
        var cards: [ActivityOverlayModel.Question?] = []
        model.onQuestionCard = { cards.append($0) }
        model.onListenAgain = { Issue.record("A task cannot restart the confirmation microphone") }
        model.connectorReviewHeight = NotchGeometry.confirmation
        model.questionListening = .listening
        #expect(!model.canListen(to: question))
        model.listen(to: question)
        model.listenAgain()
        #expect(model.voiceQuestion == nil)
        #expect(model.listening(to: question) == .off)
        model.connectorReviewHeight = nil
        #expect(cards.isEmpty)
        model.listen(to: question)
        #expect(cards == [question])
        model.connectorReviewHeight = NotchGeometry.confirmation
        model.connectorReviewHeight = nil
        #expect(cards == [question, nil])
    }

    @Test func typingTakesOverAPausedVoiceReply() {
        let model = model()
        model.setConnected(true)
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        model.apply(.task(Self.task("a", .asking)))
        var stops = 0
        model.onStopListening = { stops += 1 }
        model.listen(to: question)
        model.questionListening = .paused
        model.setReplyDraft("Just me", for: question)
        model.listen(to: question)
        #expect(stops == 1 && model.voiceQuestion == nil)
        #expect(!model.canListen(to: question))
        model.apply(.cue(.asking, taskId: "a"))
        #expect(model.questionCard == question && model.listeningQuestion == nil)
        model.setReplyDraft("", for: question)
        #expect(model.canListen(to: question))
    }

    @Test func aLaterQuestionAtTheSameRevisionAcceptsAnotherReply() {
        let model = model()
        model.setConnected(true)
        var sent: [String?] = []
        model.onReply = { sent.append(Self.json($0)) }
        let question = ActivityOverlayModel.Question(taskID: "v", revision: 2)
        model.apply(.task(Self.keepWaiting("v")))
        model.apply(.cue(.asking, taskId: "v"))
        model.closeDetail()
        model.pointer(inside: true)
        model.click()
        model.answer(question, .option(0), heard: "继续等待")
        model.apply(.task(Self.task("v", .waiting)))
        model.apply(.task(Self.keepWaiting("v")))
        model.apply(.cue(.asking, taskId: "v"))
        #expect(model.questionOnShow == question)
        model.answer(question, .answer, heard: "先把进度发给我")
        #expect(sent.count == 2 && sent[1]?.contains("先把进度发给我") == true)
    }

    @Test func aReplacementQuestionRejectsTheOldCardsReplyAndKeepsLiteralText() throws {
        let model = model()
        model.setConnected(true)
        var sent: [AppMessage] = []
        model.onReply = { sent.append($0) }
        var task = Self.keepWaiting("v")
        task.ask?.id = UUID()
        model.apply(.task(task))
        model.apply(.cue(.asking, taskId: "v"))
        let first = try #require(model.questionCard)
        task.ask?.id = UUID()
        model.apply(.task(task))
        model.apply(.cue(.asking, taskId: "v"))
        let second = try #require(model.questionCard)
        #expect(first != second)
        model.answer(first, .option(1), heard: "不等了")
        #expect(sent.isEmpty)
        model.answer(second, .answer, heard: TaskWaitText.stopWaiting)
        #expect(sent.count == 1)
        guard case .taskReply(_, _, let answer, let questionID, let kind) = sent.first else {
            Issue.record("Missing reply")
            return
        }
        #expect(questionID == second.questionID && questionID != nil)
        #expect(kind == .text && answer == TaskWaitText.stopWaiting)
    }

    @Test func reconnectingAllowsANewReplyWhenTheSameQuestionIsStillOpen() {
        let model = model()
        model.setConnected(true)
        var sent: [AppMessage] = []
        model.onReply = { sent.append($0) }
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        let task = Self.task("a", .asking)
        model.apply(.task(task))
        model.apply(.cue(.asking, taskId: "a"))
        model.answer(question, .answer, heard: "只发给我")
        model.setConnected(false)
        model.setConnected(true)
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: [task]))
        model.answer(question, .answer, heard: "换成我自己处理")
        #expect(sent.count == 2)
    }

    @Test(arguments: ["只先填邮编", "怎么查邮编？", "给第二个，另外请保留原件。", "嗯。"])
    func agentQuestionsReceiveTheFullTranscript(_ reply: String) {
        let model = model()
        model.setConnected(true)
        var sent: [String?] = []
        model.onReply = { sent.append(Self.json($0)) }
        model.apply(.task(Self.task("a", .asking)))
        model.apply(.cue(.asking, taskId: "a"))
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        #expect(
            model.replyCard(question)
                == ReviewSpeechCard(
                    kind: .question, text: "要发给全组还是只发给你？", options: ["发给全组", "只发给我"],
                    freeAnswer: true))
        model.answer(question, .answer, heard: "  ")
        #expect(sent.isEmpty)
        model.answer(question, .answer, heard: reply)
        #expect(sent.count == 1 && sent[0]?.contains(reply) == true)
    }

    @Test func openHootWaitQuestionAcceptsAnOptionOrThePersonsOwnInstructions() throws {
        let openhoot = Self.keepWaiting("v")
        let waiting = self.model()
        waiting.setConnected(true)
        var stopped: [String?] = []
        waiting.onReply = { stopped.append(Self.json($0)) }
        waiting.apply(.task(openhoot))
        waiting.apply(.cue(.asking, taskId: "v"))
        let keep = ActivityOverlayModel.Question(taskID: "v", revision: 2)
        let ask = try #require(openhoot.ask)
        #expect(
            waiting.replyCard(keep)
                == ReviewSpeechCard(
                    kind: .question, text: openhoot.questionText() ?? "",
                    options: ask.options.map { TaskWaitText.option($0, of: ask) }))
        waiting.answer(keep, .option(1), heard: "不等了")
        #expect(stopped.count == 1 && stopped[0]?.contains(TaskWaitText.stopWaiting) == true)
        #expect(stopped.count == 1 && stopped[0]?.contains(#""replyKind":"option""#) == true)

        let revised = model()
        revised.setConnected(true)
        var replies: [String?] = []
        revised.onReply = { replies.append(Self.json($0)) }
        revised.apply(.task(openhoot))
        revised.apply(.cue(.asking, taskId: "v"))
        revised.answer(keep, .answer, heard: "改成明天再看")
        #expect(replies.count == 1 && replies[0]?.contains("改成明天再看") == true)
    }

    @Test func aSpokenReplyAnswersOnlyTheQuestionInSight() {
        let model = model()
        model.setConnected(true)
        var sent: [AppMessage] = []
        model.onReply = { sent.append($0) }
        model.apply(.task(Self.task("a", .asking)))
        let question = ActivityOverlayModel.Question(taskID: "a", revision: 2)
        // Not on show yet.
        model.answer(question, .option(0), heard: "发给全组")
        model.apply(.cue(.asking, taskId: "a"))
        // An earlier revision's card.
        model.answer(.init(taskID: "a", revision: 1), .option(0), heard: "发给全组")
        #expect(sent.isEmpty)
        model.answer(question, .option(0), heard: "发给全组")
        #expect(sent.count == 1)
        // A second sentence before the core's update is not another answer.
        model.answer(question, .option(1), heard: "只发给我")
        #expect(sent.count == 1)
    }

    /// The owner's rule: every task notification shows whether or not capture is on.
    @Test(arguments: [Cue.asking, .done, .failed, .waiting])
    func taskNotificationsShowWhileCaptureIsOff(_ cue: Cue) {
        let model = model()
        var played: [Cue] = []
        model.onCue = { played.append($0) }
        model.setConnected(true)
        model.setCapturing(false)
        model.apply(.snapshot(state: .initial, transcript: nil, tasks: []))
        #expect(!model.capturing && model.core.capture == .off)
        let status: TaskSnapshot.Status =
            switch cue {
            case .asking: .asking
            case .waiting: .waiting
            case .failed: .failed
            default: .done
            }
        model.apply(.task(Self.task("t", status)))
        model.apply(.cue(cue, taskId: "t"))
        #expect(played == [cue])
        #expect(model.toast?.row != nil)
        // A result opens its detail by itself (owner 2026-12-01), and so does a question
        // (owner 2026-12-03); other news is a row.
        if cue == .done || cue == .failed || cue == .asking {
            #expect(model.showsDetail && model.detailTask?.id == "t")
        } else {
            #expect(model.showsRows)
        }
    }

    // MARK: Busy and overview

    @Test func aWaitingTaskIsListedButNotOnTheRing() {
        let model = model()
        model.apply(.task(Self.task("w", .waiting)))
        #expect(model.tasks.map(\.id) == ["w"])
        #expect(model.islandTasks.map(\.id) == ["w"])
        // Parked work needs nothing now (owner 2026-12-01): no ring, the island keeps the notch.
        #expect(model.ringTasks.isEmpty)
        #expect(!model.busy && !model.open)
        #expect(model.layout.width == model.geometry.notchWidth)
        // Hovering still opens it.
        model.pointer(inside: true)
        model.click()
        #expect(model.detailTask?.id == "w" && model.showsDetail)
    }

    @Test func aQuestionKeepsItsRing() {
        let model = model()
        model.apply(.task(Self.task("a", .asking)))
        #expect(model.ringTasks.map(\.id) == ["a"])
        #expect(model.busy)
        #expect(TaskRing.latest(model.ringTasks).map(\.status) == [.asking])
    }

    @Test func theOverviewPrefersRunningThenAskingThenTheNewest() {
        let model = model()
        model.apply(.task(Self.task("a", seq: 1, .asking)))
        model.apply(.task(Self.task("d", seq: 2, .done)))
        #expect(model.overviewTask?.id == "a")
        model.apply(.task(Self.task("r", seq: 3, .running)))
        #expect(model.overviewTask?.id == "r")
        model.apply(.task(Self.task("a", seq: 1, .running)))
        model.apply(.task(Self.task("r", seq: 3, .done)))
        #expect(model.overviewTask?.id == "a")
        model.apply(.task(Self.task("a", seq: 1, .waiting)))
        #expect(model.overviewTask?.id == "r")
    }

    // MARK: Reply

    @Test func repliesEncodeAsTaskReplyForThisMacsTasksOnly() {
        let asking = Self.task("a", .asking)
        #expect(
            Self.json(ActivityOverlayModel.reply(to: asking, answer: "只发给我"))
                == #"{"answer":"只发给我","id":"a","replyKind":"text","revision":2,"type":"task.reply"}"#)
        // Suggestions still allow the person to give a different answer.
        #expect(
            Self.json(ActivityOverlayModel.reply(to: asking, answer: " 随便 "))
                == #"{"answer":"随便","id":"a","replyKind":"text","revision":2,"type":"task.reply"}"#)
        #expect(ActivityOverlayModel.reply(to: asking, answer: " \n") == nil)
        #expect(ActivityOverlayModel.reply(to: asking, answer: nil) == nil)

        // A wait question also accepts a typed change of plan alongside its two controls.
        #expect(
            Self.json(ActivityOverlayModel.reply(to: Self.keepWaiting("v"), answer: "现在再查一次"))
                == #"{"answer":"现在再查一次","id":"v","replyKind":"text","revision":2,"type":"task.reply"}"#)
        #expect(
            Self.json(ActivityOverlayModel.reply(to: Self.keepWaiting("v"), answer: "keep-waiting"))
                == #"{"answer":"keep-waiting","id":"v","replyKind":"text","revision":2,"type":"task.reply"}"#)

        // "Run now" for a waiting task carries no answer.
        let waiting = Self.task("w", .waiting)
        #expect(
            Self.json(ActivityOverlayModel.reply(to: waiting, answer: nil))
                == #"{"id":"w","revision":2,"type":"task.reply"}"#)
        #expect(ActivityOverlayModel.reply(to: waiting, answer: "发给全组") == nil)

        // Nothing to answer, no revision to name, or another device's replica.
        #expect(ActivityOverlayModel.reply(to: Self.task("r", .running), answer: nil) == nil)
        #expect(
            ActivityOverlayModel.reply(to: Self.task("n", .waiting, revision: nil), answer: nil)
                == nil)
        var replica = asking
        replica.source = RecordSource(deviceId: "phone", deviceName: "iPhone")
        #expect(!ActivityOverlayModel.canReply(replica))
        #expect(ActivityOverlayModel.reply(to: replica, answer: "只发给我") == nil)
    }

    @Test func theModelSendsRepliesOnlyWhileConnected() {
        let model = model()
        var sent: [String] = []
        model.onReply = { if let json = Self.json($0) { sent.append(json) } }
        let waiting = Self.task("w", .waiting)
        let asking = Self.task("a", .asking)
        model.reply(waiting, answer: nil)
        model.reply(asking, answer: "苏州")
        #expect(sent.isEmpty)
        model.setConnected(true)
        model.reply(waiting, answer: nil)
        model.reply(asking, answer: " ")
        model.reply(asking, answer: "苏州")
        #expect(
            sent == [
                #"{"id":"w","revision":2,"type":"task.reply"}"#,
                #"{"answer":"苏州","id":"a","replyKind":"text","revision":2,"type":"task.reply"}"#,
            ])
    }

    @Test func systemWokeEncodesAsItsCommand() {
        #expect(Self.json(.systemWoke) == #"{"type":"system.woke"}"#)
    }

    // MARK: Copy

    @Test func openHootsOwnOptionsReadInTheInterfaceLanguage() throws {
        let openhoot = Self.keepWaiting("v")
        let ask = try #require(openhoot.ask)
        #expect(TaskWaitText.option("keep-waiting", of: ask, language: .chinese) == "继续等待")
        #expect(TaskWaitText.option("keep-waiting", of: ask, language: .english) == "Keep waiting")
        #expect(TaskWaitText.option("stop-waiting", of: ask, language: .chinese) == "取消任务")
        #expect(TaskWaitText.option("stop-waiting", of: ask, language: .english) == "Cancel task")
        #expect(TaskWaitText.optionsCancel(openhoot))
        #expect(
            openhoot.questionText(in: .english)
                == "This task has waited 7 days (等客户回复报价). Keep waiting?")

        // An agent's options and question are shown as the agent wrote them, even a token.
        var agent = Self.task("a", .asking)
        agent.ask?.options = ["keep-waiting", "先等等"]
        let agentAsk = try #require(agent.ask)
        #expect(
            TaskWaitText.option("keep-waiting", of: agentAsk, language: .english) == "keep-waiting")
        #expect(TaskWaitText.option("先等等", of: agentAsk, language: .english) == "先等等")
        #expect(!TaskWaitText.optionsCancel(agent))
        #expect(agent.questionText(in: .english) == "要发给全组还是只发给你？")

        var coded = Self.task("t", .waiting)
        coded.summaryProblem = CoreProblem(
            "task.keep_waiting_turns", ["note": "盯着部署", "count": "6"], text: "")
        coded.summary = "这个任务今天已经被定时叫醒 6 次（盯着部署），还要继续等吗？"
        coded.status = .asking
        coded.ask = TaskAskSnapshot(
            question: "", options: [TaskWaitText.keepWaiting, TaskWaitText.stopWaiting], by: "openhoot"
        )
        #expect(
            coded.questionText(in: .english)
                == "This task was woken 6 times today (盯着部署). Keep waiting?")
    }

    @Test func savedWaitWithNoRemainingTriggerExplainsHowToContinue() {
        var task = Self.task("saved", .waiting)
        task.wait = TaskWaitSnapshot(note: "Earlier reminder")
        #expect(
            TaskWaitText.wakeLines(of: task, language: .english) == [
                "This task won’t resume automatically. Choose “Run now” to continue."
            ])
        #expect(TaskWaitText.wakeLines(of: task, language: .chinese) == ["此任务不会自动继续。选择“现在执行”即可继续。"])
        #expect(TaskWaitText.wakeLines(of: Self.keepWaiting("asking"), language: .english).isEmpty)
        task.revision = nil
        #expect(TaskWaitText.wakeLines(of: task, language: .english).isEmpty)
    }

    @Test func wakeLinesNameEachThingThatContinuesTheTask() throws {
        let zone = try #require(TimeZone(identifier: "Asia/Dubai"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let nine = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: 9, minute: 0)))
        let wait = TaskWaitSnapshot(
            note: "等客户回复报价", wakeAt: nine.timeIntervalSince1970 * 1000,
            listens: true, checkpointQuestion: "客户回了吗？")
        let chinese = TaskWaitText.wakeLines(wait, language: .chinese, timeZone: zone)
        #expect(chinese.count == 3)
        #expect(chinese[0].hasPrefix("11月19日") && chinese[0].hasSuffix("09:00 继续"))
        #expect(Array(chinese.dropFirst()) == ["听到相关的话时继续", "下次你回到 Mac 时会问：客户回了吗？"])
        let english = TaskWaitText.wakeLines(wait, language: .english, timeZone: zone)
        #expect(english[0].hasPrefix("Continues Nov 19") && english[0].contains("9:00"))
        #expect(
            Array(english.dropFirst()) == [
                "Continues when someone mentions it",
                "Will ask when you're back: 客户回了吗？",
            ])
        #expect(TaskWaitText.wakeLines(TaskWaitSnapshot(note: "只等着"), language: .english).isEmpty)

        // While the checkpoint question is being asked it is on show, not still to come.
        var asking = Self.task("a", .asking)
        asking.wait = wait
        #expect(TaskWaitText.wakeLines(of: asking, language: .chinese, timeZone: zone).count == 2)
        #expect(TaskWaitText.wakeLines(of: Self.task("r", .running), language: .chinese).isEmpty)
    }
}
