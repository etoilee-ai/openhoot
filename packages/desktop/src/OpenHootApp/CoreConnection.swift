import AppKit
import Carbon.HIToolbox
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation

/// Reconciles helper messages, connection changes and the desktop presentation.
extension AppController {

    // MARK: Core connection

    func received(_ message: CoreMessage) {
        if case .reviewSpeechResult(let id, let text, let retryable) = message {
            spokenReply.result(text, session: id, retryable: retryable)
            return
        }
        if case .reviewSpeechDecision(let id, let text, let decision) = message {
            spokenReply.decided(text, decision, session: id)
            return
        }
        if case .reviewSpeechPartial(let id, let text, let tentative) = message {
            spokenReply.partial(text, tentative: tentative, session: id)
            return
        }
        if case .dictation(let value) = message {
            if dictation.kind == .task { return dictation.heardTaskDraft(value) }
            return dictationHeard(value)
        }
        switch message {
        case .wake(let id, let pending, let captureID):
            taskInputTargets.acknowledge(captureID: captureID, wakeID: id, pending: pending)
        case .openHootTaskEnded(let id, _):
            taskInputTargets.finish(id)
        default: break
        }
        // Typed here; the island still hears it, to stop the ring of the request it answers.
        if case .openHootTaskInput(let wakeID, let text) = message {
            typeOpenHootTaskInput(text, wakeID: wakeID)
        }
        switch message {
        case .state(let state) where state.isCapturing && !model.core.isCapturing:
            mainWindow?.details.newCapture(
                excluding: model.transcript, observedStart: state.capture == .starting)
        case .state(let state) where !state.isCapturing && model.core.isCapturing:
            mainWindow?.details.captureEnded()
        case .snapshot(_, let transcript, _) where transcript == nil:
            mainWindow?.details.newCapture()
        default: break
        }
        resultWindows.receive(message)
        if case .executors = message {
            refreshPolishProviders()
            checkPolishAuthorization()
            if !model.codexConnected {
                if lunaDictation == nil { cancelAstraReview() }
                cancelDictionaryLearning()
            }
        }
        followOpenHootTaskRequest(message)
        switch message {
        case .snapshot(let state, _, _):
            follow(state)
            finishLaunchIfReady()
            recordActions.available = (state.protocolVersion ?? 0) >= 6
        case .state(let state):
            follow(state)
            finishLaunchIfReady()
        case .taskSessionOpened(let handoff):
            Task { [weak self] in
                if case .failed(let problem) = await AgentClientHandoff.open(handoff) {
                    self?.model.inform(problem?.appText ?? TaskSessionText.openFailed(handoff.executor))
                }
            }
        default: break
        }
    }

    func refreshPolishProviders(force: Bool = false) {
        guard let snapshot = model.currentExecutors else { return }
        polishCatalog.update(snapshot, preferred: intentModels.agent, force: force)
    }

    func canPolish(_ route: SubscriptionPolishRoute) -> Bool {
        coreConnected && speechModels.polishProvider == route.provider
            && route.provider.connected(to: model.currentExecutors)
            && (!route.proofreading || model.codexConnected && AppPreferences.proofreadingEnabled())
            && (!route.audioPolish || AppPreferences.astraPolishRequested())
            && (!route.parallel
                || AppPreferences.parallelProofreadingRequested() && AppPreferences.mayExtractVisibleBody())
    }

    func checkPolishAuthorization() {
        if let trial = lunaDictation, !canPolish(trial.route) { cancelAstraReview() }
    }

    /// A spoken reply is transcribed on this Mac, so it needs a speech model.
    func updateSpokenReplyConnection() {
        spokenReply.connected =
            coreConnected && coreProcess != nil && speechModels.selectionID != nil
    }

    /// OpenHoot listens for a reply to the card in sight on the island: a Computer Use confirmation,
    /// else the question on show there or being answered by voice in the main window. Not while it reads a line aloud, which it would hear: the card
    /// says so and listens once the line ends.
    func updateReplyCard() {
        let wanted =
            visibleReview.map(ReplyCard.confirmation)
            ?? model.listeningQuestion.map(ReplyCard.question)
        guard wanted != spokenReply.card else { return }
        let context: ReviewSpeechCard? =
            switch wanted {
            case .confirmation(let id): connectorActions.replyCard(for: id)
            case .question(let question): model.replyCard(question)
            case nil: nil
            }
        spokenReply.begin(wanted, context: context)
    }

    func connectionChanged(_ connected: Bool) {
        intentModels.invalidateCatalog()
        if connected, let since = disconnectedAt {
            runtimeLog.record(
                .clientReconnected, ["gap_ms": .int(Int(Date().timeIntervalSince(since) * 1000))])
            disconnectedAt = nil
        } else if !connected, model.connected {
            disconnectedAt = Date()
            runtimeLog.record(.clientDisconnected, ["capturing": .bool(capturing)])
        }
        model.setConnected(connected)
        coreConnected = connected
        updateSpokenReplyConnection()
        if !connected {
            dictationArchive.cancel()
            polishCatalog.update(nil, preferred: nil)
            cancelAstraReview()
            cancelDictionaryLearning()
            taskInputTargets = TaskInputTargets()
            recordActions.available = false
            recordActions.dialog = nil
        }
        if connected {
            client.send(.dictationModelsChanged)
            failedAttempts = 0
            connectionProblem = nil
            coreProcess?.attached()
            finishLaunchIfReady()
        } else {
            if capturing { stopCapture(tellCore: false) } else { cancelPendingCapture() }
        }
        refreshProblem()
    }

    func coreUnreachable() {
        if let coreProcess {
            connectionProblem = coreProcess.connectionProblem()
        } else {
            failedAttempts += 1
            connectionProblem =
                failedAttempts >= 5
                ? AppText("连不上核心，正在重试", "Cannot reach the core. Retrying.") : nil
        }
        refreshProblem()
    }

    func refreshProblem() {
        model.report(
            problem: connectionProblem ?? captureProblem,
            action: connectionProblem == nil ? captureProblemAction : nil)
    }

    func clearCaptureProblem() {
        captureProblem = nil
        captureProblemAction = nil
    }
}
