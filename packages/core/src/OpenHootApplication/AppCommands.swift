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
                .taskSteer, .cancelFinishingOpenHootTask, .systemWoke, .taskOpenSession:
                return
            default: break
            }
        }
        if !allowsLegacyTaskCapture {
            switch command {
            case .openHootTaskStart:
                var status = state
                status.error = "Voice tasks require a current OpenHoot desktop session."
                clients[id]?(.state(status))
                return
            case .openHootTaskHold, .openHootTaskScreen, .cancelFinishingOpenHootTask: return
            default: break
            }
        }
        if retiringVoice != nil {
            switch command {
            case .taskReply, .systemWoke: return
            case .taskOpenSession(let taskID):
                clients[id]?(.taskSessionOpened(.unavailable(taskID, running: true)))
                return
            default: break
            }
        }
        if let session = voiceSession {
            switch command {
            case .dictationStart, .dictationDiscard, .captureStop:
                // A muted conversation reserves its thread, not its owner's microphone.
                // The ordinary capture messages must never stop or replace live speech.
                guard session.owner == id, session.state.muted else { return }
            case .openHootTaskStart, .taskReply, .openHootTaskHold, .openHootTaskScreen, .systemWoke:
                return
            case .reviewSpeechStart(let reviewID, _, _):
                clients[id]?(.reviewSpeechResult(id: reviewID, text: nil))
                return
            case .taskCancel(let taskID):
                if session.owner == id, session.state.taskID == taskID { session.stopTurn() }
                return
            case .taskSteer(_, _, _, let requestID, _, _):
                clients[id]?(.taskSteered(requestID: requestID, outcome: .unavailable))
                return
            case .taskOpenSession(let taskID):
                clients[id]?(.taskSessionOpened(.unavailable(taskID, running: true)))
                return
            default: break
            }
        }
        switch command {
        case .voiceResponse(let response):
            guard let session = voiceSession, session.owner == id, session.state.id == response.address.session else {
                return
            }
            session.receive(response)
        case .voiceSessionStart(let sessionID, let captureID):
            startVoiceSession(owner: id, id: sessionID, captureID: captureID)
        case .voiceSessionFinish(let sessionID, let captureID):
            guard let live = voiceSession, live.owner == id, live.state.id == sessionID,
                live.state.captureID == captureID, let run = active, run.kind == .voiceSession,
                run.capturing, run.owner == id, run.clientCaptureID == captureID
            else { return }
            run.voiceTail = []
            stopCapture(reason: "user")
        case .voiceSessionMute(let sessionID, let captureID):
            guard let live = voiceSession, live.owner == id, live.state.id == sessionID,
                live.state.captureID == captureID
            else { return }
            muteVoiceSession()
        case .voiceSessionEnd(let sessionID):
            guard voiceSession?.owner == id, voiceSession?.state.id == sessionID else { return }
            endVoiceSession()
        case .voiceSessionControl(let sessionID, let requestID, let allow):
            guard let live = voiceSession, live.owner == id, live.state.id == sessionID else { return }
            live.tools.decide(requestID, allow: allow)
        case .voiceSessionText(let sessionID, let requestID, let text):
            guard let live = voiceSession, live.owner == id, live.state.id == sessionID else { return }
            live.type(text, requestID: requestID)
        case .voiceSessionHold(let captureID, let held):
            guard let live = voiceSession, live.owner == id, live.state.captureID == captureID else { return }
            live.hold(held)
        case .voiceSessionFrame(let captureID, let sequence, let capturedAt, let screen, let image):
            guard let live = voiceSession, live.owner == id, live.state.captureID == captureID else { return }
            live.frame(sequence: sequence, capturedAt: capturedAt, screen: screen, image: image)
        case .reviewSpeechStart(let reviewID, let capturing, let card):
            guard let reply = clients[id] else { return }
            // Even an older client must never route dictation or a new task into a reply.
            guard !capturing, active?.capturing != true,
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
        case .taskReply(let taskID, let revision, let answer, let questionID, let kind):
            // A closed desktop conversation has no resumable CLI thread.
            if let task = ledger.task(taskID), task.session?.executor == "openhoot" || task.key == "voice-" + taskID {
                clients[id]?(.task(wire(task)))
                return
            }
            // Only a built-in waiting control is handled locally. Other replies resume the agent.
            let effects = ledger.reply(
                taskID, revision: revision, answer: answer, questionID: questionID, replyKind: kind)
            handle(effects)
            archiveFinishedTasks()
        case .taskSteer(let taskID, let revision, let turn, let requestID, let text, let image):
            let guidance = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !guidance.isEmpty, text.utf8.count <= AppMessage.maximumSteerBytes,
                (1...128).contains(requestID.utf8.count),
                AppMessage.validSteerImage(image), command.json.utf8.count <= AppMessage.maximumSteerFrameBytes
            else {
                clients[id]?(.taskSteered(requestID: requestID, outcome: .rejected))
                return
            }
            guard let task = ledger.task(taskID), task.revision == revision, steeringID(for: task) == turn else {
                clients[id]?(.taskSteered(requestID: requestID, outcome: .unavailable))
                return
            }
            // The task can end, restart or move to another turn before the send gets to run.
            let result: Task<TaskSteerOutcome, Never>
            if let previous = steeringReceipts[taskID]?[requestID] {
                result = previous
            } else {
                // Bound memory per turn without evicting receipts that protect against replay.
                guard (steeringReceipts[taskID]?.count ?? 0) < 256 else {
                    clients[id]?(.taskSteered(requestID: requestID, outcome: .rejected))
                    return
                }
                result = Task {
                    guard clients[id] != nil, let live = ledger.task(taskID),
                        live.revision == revision, steeringID(for: live) == turn
                    else { return .unavailable }
                    return await runner.steer(live, steeringID: turn, text: guidance, image: image)
                }
                steeringReceipts[taskID, default: [:]][requestID] = result
            }
            Task {
                let outcome = await result.value
                clients[id]?(.taskSteered(requestID: requestID, outcome: outcome))
            }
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
        guard active?.capturing != true, pendingStart == nil,
            kind == .dictation || (voiceSession == nil && retiringVoice == nil)
        else { return }
        pendingScreen = nil
        pendingHold = false
        let request = UUID()
        let ownerOnlyDictation = kind == .dictation && voiceSession != nil
        pendingStart = (request, owner)
        Task {
            guard pendingStart?.request == request else { return }
            pendingStart = nil
            startCapture(
                owner: owner, kind: kind, clientCaptureID: captureID, sensitive: sensitive, systemAudio: systemAudio,
                ownerOnlyDictation: ownerOnlyDictation)
        }
    }

    func stopSpeechReview(unavailable: Bool = false) {
        speechReview?.stop(unavailable: unavailable)
        speechReview = nil
    }
}
