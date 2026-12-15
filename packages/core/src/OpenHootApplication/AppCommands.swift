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
        case .reviewSpeechStart(let reviewID, let capturing, let card):
            guard let reply = clients[id] else { return }
            let ownsCapture = active?.capturing == true && active?.owner == id
            let transcribe = capturing ? nil : try? makeReviewTranscriber?()
            guard makeReviewTranscriber != nil,
                capturing ? ownsCapture : (active?.capturing != true && transcribe != nil),
                speechReview == nil || speechReview?.owner == id
            else {
                reply(.reviewSpeechResult(id: reviewID, text: nil))
                return
            }
            stopSpeechReview()
            // Only a model judges a reply; without one the card takes only its buttons.
            guard let judge = try? openReplyJudge?() else {
                reply(.reviewSpeechResult(id: reviewID, text: nil))
                return
            }
            let review = ReviewSpeechSession(
                owner: id, id: reviewID, card: card, judge: judge,
                captureStartMS: capturing ? Double(diagnostics.audioBytes) / 32 : nil,
                discardOpenUtterance: capturing && active?.hasOpenFinalSpeech == true,
                transcribe: transcribe,
                openTranscription: capturing ? nil : try? makeReplyTranscription?(), reply: reply)
            speechReview = review
            if let preparation = judge.preparation {
                // Close only this card if its CLI cannot start. A newer card may already be listening.
                Task { [weak self, weak review] in
                    do { try await preparation.value } catch {
                        guard let self, let review, self.speechReview === review else { return }
                        self.stopSpeechReview(unavailable: true)
                    }
                }
            }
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
        case .dictationStart(let captureID, let sensitive, let systemAudio):
            queueCapture(
                owner: id, kind: .dictation, captureID: captureID, sensitive: sensitive, systemAudio: systemAudio)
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
        case .cancelFinishingDictation(let dictationID):
            if let run = finishing.first(where: {
                $0.owner == id && $0.kind == .dictation && $0.clientCaptureID == dictationID
            }) {
                run.discarded = true
                run.polishing?.cancel()
                run.stream?.close()
            }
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
        case .taskReply(let taskID, let revision, let answer):
            // OpenHoot's own question offers cancelling: that is the person's click, not speech.
            let effects = ledger.reply(taskID, revision: revision, answer: answer)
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

    private func queueCapture(
        owner: UUID, kind: CaptureKind, captureID: String?, sensitive: Bool = false, systemAudio: Bool = false
    ) {
        // A stopped capture finishes on its own. Only one still recording blocks a new one.
        guard active?.capturing != true, pendingStart == nil else { return }
        pendingScreen = nil
        pendingHold = false
        let request = UUID()
        pendingStart = (request, owner)
        Task {
            guard pendingStart?.request == request else { return }
            pendingStart = nil
            startCapture(
                owner: owner, kind: kind, clientCaptureID: captureID, sensitive: sensitive, systemAudio: systemAudio)
        }
    }

    func stopSpeechReview(unavailable: Bool = false) {
        speechReview?.stop(unavailable: unavailable)
        speechReview = nil
    }
}
