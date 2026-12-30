import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootSupport

/// Routes messages from a registered App connection to the active workflow.
extension CoreEngine {
    private func unreadablePage(_ id: String, _ revision: Int, _ requestID: UUID) -> ResultPage {
        WireMapping.page(
            ResultPageRecord(
                taskID: id, revision: revision, attempt: requestID, status: .failed,
                problem: CoreProblem("page.history_unreadable", text: "无法读取已保存的结果页面，请检查本机存储。")))
    }

    package func send(id: UUID, command: AppMessage) {
        guard !closing, clients[id] != nil else { return }
        if !openHootTasksEnabled {
            switch command {
            case .openHootTaskStart, .openHootTaskScreen, .openHootTaskHold, .taskApprove, .taskCancel, .taskReply,
                .cancelFinishingOpenHootTask, .systemWoke, .taskOpenSession:
                return
            default: break
            }
        }
        switch command {
        case .meetingStart(let meetingID): startMeeting(owner: id, id: meetingID)
        case .meetingAudio(let meetingID, let pcm): meetingAudio(owner: id, id: meetingID, pcm: pcm)
        case .meetingStop(let meetingID): stopMeeting(owner: id, id: meetingID)
        case .meetingGenerate(let request): startMeetingGeneration(owner: id, request: request)
        case .meetingCancel(let request): cancelMeetingGeneration(owner: id, id: request)
        case .reviewSpeechStart(let reviewID, let capturing, let card):
            guard let reply = clients[id] else { return }
            // Even an older client must never route dictation or a new task into a reply.
            guard !capturing, active?.capturing != true, meeting == nil,
                speechReview == nil || speechReview?.owner == id,
                let transcribe = try? makeReviewTranscriber?()
            else {
                reply(.reviewSpeechResult(id: reviewID, text: nil))
                return
            }
            stopSpeechReview()
            // Only a built-in action needs classification. A missing judge still allows a reply.
            let judge = card.needsDecision ? try? openReplyJudge?() : nil
            speechReview = ReviewSpeechSession(
                owner: id, id: reviewID, card: card, judge: judge, transcribe: transcribe,
                openTranscription: try? makeReplyTranscription?(), reply: reply)
        case .reviewSpeechAudio(let reviewID, let pcm, let offset):
            guard let review = speechReview, review.id == reviewID, review.owner == id,
                active?.capturing != true
            else { return }
            review.audio(pcm, offset: offset)
        case .reviewSpeechClip(let reviewID, let pcm):
            guard let review = speechReview, review.id == reviewID, review.owner == id,
                active?.capturing != true
            else { return }
            review.clip(pcm)
        case .reviewSpeechStop(let reviewID):
            if speechReview?.id == reviewID, speechReview?.owner == id { stopSpeechReview() }
        case .dictationStart(
            let captureID, let sensitive, let systemAudio, let astraReview, let localRiskOnly, let earlyReview):
            queueCapture(
                owner: id, kind: .dictation, captureID: captureID, sensitive: sensitive, systemAudio: systemAudio,
                astraReview: astraReview, localRiskOnly: localRiskOnly, earlyReview: earlyReview)
        case .openHootTaskStart(let captureID):
            queueCapture(owner: id, kind: .openHootTask, captureID: captureID)
        case .openHootTaskScreen(let screen, let image):
            RequestTrace.record(
                home: config.home, environment: config.environment, name: "openhoot-task-screen",
                payload: Self.traced(screen).merging(["image": image != nil]) { a, _ in a })
            let shown = OpenHootTaskScreen(screen: screen, image: image)
            if let run = active, run.capturing, run.kind == .openHootTask, run.owner == id {
                run.detection.openHootTaskScreen = shown
            } else if pendingStart?.client == id {
                pendingScreen = shown
            }
        case .openHootTaskHold:
            if let run = active, run.capturing, run.kind == .openHootTask, run.owner == id {
                run.detection.holdOpenHootTask()
            } else if pendingStart?.client == id {
                pendingHold = true
            }
        case .captureStop:
            pendingStart = nil
            stopCapture(reason: "user")
        case .dictationStop(let captureID, let vocabulary, let savedVocabulary):
            stopDictation(
                owner: id, captureID: captureID, discard: false, vocabulary: vocabulary,
                savedVocabulary: savedVocabulary)
        case .cancelFinishingDictation(let dictationID):
            stopDictation(owner: id, captureID: dictationID, discard: true)
        case .dictationDiscard:
            pendingStart = nil
            if let run = active, run.capturing {
                run.discarded = true
                if run.kind == .openHootTask { run.detection.discardOpenHootTask() }
            }
            stopCapture(reason: "user")
        case .cancelFinishingOpenHootTask(let wakeID):
            if let run = finishing.first(where: {
                $0.owner == id && $0.kind == .openHootTask && $0.detection.openHootTaskID == wakeID
            }) {
                run.discarded = true
                run.detection.discardOpenHootTask()
                run.stream?.close()
            }
        case .taskCancel(let taskID):
            let effects = ledger.cancel(taskID)
            handle(effects)
            archiveFinishedTasks()
        case .taskApprove:
            // Decode requests from older clients without authorizing any work.
            return
        case .pageGenerate(let taskID, let revision, _, let requestID):
            // The original wire command, including a retry, is now a read-only lookup.
            do {
                let task =
                    try ledger.task(taskID).flatMap { $0.revision == revision ? $0 : nil }
                    ?? taskRepository.find(id: taskID, revision: revision)
                if let task, let page = try pages.savedPage(for: task) {
                    clients[id]?(.page(WireMapping.page(page)))
                    return
                }
                let problem =
                    task?.resultMode == .generativeUI
                    ? CoreProblem("page.unavailable", text: "此版本只支持查看已保存的结果页面。")
                    : CoreProblem("page.not_selected", text: "此任务没有已保存的结果页面。")
                let page = ResultPageRecord(
                    taskID: taskID, revision: revision, attempt: requestID, status: .failed, problem: problem)
                clients[id]?(.page(WireMapping.page(page)))
            } catch {
                clients[id]?(.page(unreadablePage(taskID, revision, requestID)))
            }
        case .pageCancel:
            return
        case .executorsCheck(let id): executorSetup?.check(id.map(WireMapping.executor))
        case .executorLogin(let id): executorSetup?.login(WireMapping.executor(id))
        case .executorLoginCode(let id, let code):
            executorSetup?.submitLoginCode(WireMapping.executor(id), code: code)
        case .executorSelect(let id, let path):
            executorSetup?.select(WireMapping.executor(id), path: path)
        case .executorPrefer(let id): executorSetup?.prefer(WireMapping.executor(id))
        case .executorSetModel(let id, let model, let tuning):
            executorSetup?.setModel(model, for: WireMapping.executor(id), tuning: tuning)
        case .executorCancel(let id): executorSetup?.cancel(WireMapping.executor(id))
        case .recordDelete(let id):
            deleteTask(id: id)
        case .taskFeedback(let taskID, let revision, let choice):
            saveFeedback(taskID: taskID, revision: revision, choice: choice)
        case .captureAudioEvent(let event):
            if let run = active, run.owner == id, run.capturing { run.telemetry.audioEvent(event) }
        case .taskReply(let taskID, let revision, let answer, let questionID, let kind):
            // Only a built-in waiting control is handled locally. Other replies resume the agent.
            let effects = ledger.reply(
                taskID, revision: revision, answer: answer, questionID: questionID, replyKind: kind)
            handle(effects)
            archiveFinishedTasks()
        case .systemWoke: wakeups.checkpoint(.woke)
        case .taskOpenSession(let taskID):
            let reply = clients[id]
            guard let task = ledger.resultTask(taskID), task.remote == nil, task.session != nil
            else {
                reply?(.taskSessionOpened(.unavailable(taskID)))
                break
            }
            // Two processes writing one conversation can lose messages, so a running turn keeps it.
            guard ledger.task(taskID)?.status != "running" else {
                reply?(.taskSessionOpened(.unavailable(taskID, running: true)))
                break
            }
            Task { [runner] in reply?(.taskSessionOpened(await runner.openSession(task))) }
        case .intentModelChanged: prepareIntentModel()
        case .dictationModelsChanged:
            prepareDictationModels()
        }
    }

    private func stopDictation(
        owner: UUID, captureID: String, discard: Bool, vocabulary: [String] = [], savedVocabulary: [String] = []
    ) {
        guard !captureID.isEmpty else { return }
        // A discard can arrive before the vocabulary stop or while the recognizer is finishing.
        if discard,
            let run = finishing.first(where: {
                $0.owner == owner && $0.kind == .dictation && $0.clientCaptureID == captureID
            })
        {
            run.discarded = true
            run.polishing?.cancel()
            run.stream?.close()
            return
        }
        if pendingStart?.client == owner, pendingStart?.dictationID == captureID {
            pendingStart = nil
            return
        }
        guard let run = active, run.capturing, run.kind == .dictation, run.owner == owner,
            run.clientCaptureID == captureID
        else { return }
        if discard {
            run.discarded = true
        } else if !run.discarded, let stream = run.stream,
            run.astraReview || (run.allowsLocalSavedVocabulary && stream.acceptsLocalSavedVocabulary)
        {
            let hints = AppMessage.dictationVocabulary(vocabulary, savedVocabulary: savedVocabulary)
            let context = run.astraReview ? hints.vocabulary : []
            if !context.isEmpty || !hints.savedVocabulary.isEmpty {
                run.usedDictationVocabulary = true
                stream.setDictationVocabulary(context, savedVocabulary: hints.savedVocabulary)
            }
        }
        stopCapture(reason: "user")
    }

    private func queueCapture(
        owner: UUID, kind: CaptureKind, captureID: String?, sensitive: Bool = false, systemAudio: Bool = false,
        astraReview: Bool = false, localRiskOnly: Bool = false, earlyReview: Bool = false
    ) {
        // A stopped capture finishes on its own. Only one still recording blocks a new one.
        guard meeting == nil, active?.capturing != true, pendingStart == nil else { return }
        pendingScreen = nil
        pendingHold = false
        let request = UUID()
        pendingStart = (request, owner, kind == .dictation ? captureID : nil)
        Task {
            guard pendingStart?.request == request else { return }
            pendingStart = nil
            startCapture(
                owner: owner, kind: kind, clientCaptureID: captureID, sensitive: sensitive, systemAudio: systemAudio,
                astraReview: astraReview, localRiskOnly: localRiskOnly, earlyReview: earlyReview)
        }
    }

    func stopSpeechReview(unavailable: Bool = false) {
        speechReview?.stop(unavailable: unavailable)
        speechReview = nil
    }
}
