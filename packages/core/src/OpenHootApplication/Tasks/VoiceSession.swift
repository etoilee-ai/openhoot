import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport
import OpenHootTelemetry

/// One owner, one executor conversation and at most one active turn. Only the model
/// decides how new instructions relate to work already in progress.
@MainActor
final class VoiceSession {
    private unowned let core: CoreEngine
    let owner: UUID
    private(set) var state: VoiceSessionState
    let tools = VoiceSessionTools()
    private var plan: VoicePlan { tools.plan }
    private lazy var desktop = DesktopVoiceChannel(
        session: state.id,
        send: { [weak self] request in
            guard let self else { return }
            self.core.clients[self.owner]?(.voiceRequest(request))
        },
        ready: { [weak self] in self?.pump() })
    private var runner: any VoiceExecuting { core.voiceExecutor ?? desktop }

    private var replyAddress: VoiceTurnAddress?

    func receive(_ reply: VoiceResponse) {
        guard !closed, !stopping, core.voiceExecutor == nil else { return }
        switch reply.event {
        case .listen(let card, let mic):
            guard state.captureID == mic, desktop.canReply(to: reply.address), state.replyCardID == nil,
                !capture.speaking, draftID == nil, queue.isEmpty, state.revision == reply.address.revision
            else { return }
            replyAddress = reply.address
            state.replyCardID = card
            publish()
        case .stopListening(let card):
            guard state.replyCardID == card, replyAddress == reply.address else { return }
            detachReply(discard: true)
            publish()
        case .cancelled:
            guard desktop.canReply(to: reply.address), reply.address.revision == state.revision else { return }
            stopTurn()
        case .completed, .failed:
            if replyAddress == reply.address { detachReply(discard: true) }
            desktop.receive(reply)
        default:
            desktop.receive(reply)
        }
    }

    /// Never re-route a half-spoken confirmation to a different card or turn.
    private func detachReply(discard: Bool = false) {
        if discard, replyAddress != nil, capture.speaking { capture.discardUtterance() }
        replyAddress = nil
        state.replyCardID = nil
    }
    private var capture = VoiceCapture()
    private var frameAccess = VoiceInput.FrameAccess()
    private var usedCaptures: Set<String> = []
    private var requests: Set<UUID> = []
    private var queue: [VoiceInput] = []
    private var execution: Task<Void, Never>?
    private var delivery: Task<Void, Never>?
    private var stopping = false
    private var closed = false
    private var retiredTurn: String?
    private var sending: Int?
    private var draftID: Int?
    private var runningDraft: Int?
    private var acceptedDraftRevision: Int?
    private var withdrawnThrough = 0
    /// Held only here until the first settled instruction. An interrupted preparation
    /// can retain the executor thread, but never creates or replaces a history entry.
    private var reserved: TaskRecord?
    private var currentTurn: TaskRecord? { reserved ?? state.taskID.flatMap(core.ledger.task) }
    private var waitingForInput: CheckedContinuation<Void, Never>?
    private var betweenTurns = false
    private var undelivered = false

    /// A projection can prepare the foreground target only while it is current.
    /// A pending change suspends even that limited permission.
    private var preparing: Bool {
        !closed && !stopping && !betweenTurns && !undelivered && execution != nil
            && capture.speaking && draftID != nil && draftID == runningDraft && queue.isEmpty
            && acceptedDraftRevision == state.revision && state.revision > withdrawnThrough
    }

    init(core: CoreEngine, owner: UUID, id: String) {
        self.core = core
        self.owner = owner
        state = .init(id: id, captureID: nil)
        tools.canRequest = { [weak self] in
            guard let self else { return false }
            return !self.closed && !self.stopping && !self.capture.speaking
                && self.execution != nil && self.queue.isEmpty && self.runningDraft == nil
                && !self.betweenTurns && !self.undelivered
        }
        tools.canNavigate = { [weak self] in self?.preparing == true }
        tools.changed = { [weak self] in
            guard let self, !self.closed else { return }
            self.state.controlRequest = self.tools.request
            self.state.controlAllowed = self.tools.granted != nil
            self.publish()
        }
        plan.onChange = { [weak self] in
            guard let self, !self.closed, !self.stopping else { return }
            self.state.plan = self.plan.steps
            self.state.planRevision = self.plan.authoredAt
            self.publish()
        }
    }

    func listen(_ captureID: String) -> Bool {
        guard !closed, state.muted, state.notice != .conversationLost,
            usedCaptures.insert(captureID).inserted
        else { return false }
        state.captureID = captureID
        capture = VoiceCapture()
        return true
    }

    /// The original "Done" gesture drains the recognizer. Only final tokens from
    /// the same capture can commit. No tentative string is promoted on release.
    func finishCapture(_ tail: [SpeechToken]) {
        guard !closed, !state.muted else { return }
        hold(true)
        hear(tail)
        hold(false)
        if let commit = capture.finish() { settle(commit) }
        if draftID != nil { return mute() }
        detachReply()
        state.captureID = nil
        capture = VoiceCapture()
        publish()
    }

    func mute() {
        detachReply()
        state.captureID = nil
        let withdraw =
            draftID.map { id in
                let sent = runningDraft == id || queue.contains { $0.revision == sending && $0.stage == .preview(id) }
                discardQueuedDraft(id)
                return sent
            } ?? false
        draftID = nil
        capture = VoiceCapture()
        state.speaking = false
        state.preparingRevision = nil
        discardFrames()
        state.pending = queue.count
        if withdraw && !closed { stopTurn() }
    }

    func frame(sequence: Int, capturedAt: Double, screen: TaskScreen?, image: Data?) {
        guard !closed, !state.muted else { return }
        if capture.observe(sequence: sequence, capturedAt: capturedAt, screen: screen, image: image) {
            discardFrames()
        }
    }

    private func discardFrames() {
        frameAccess.revoke()
        frameAccess = VoiceInput.FrameAccess()
        for i in queue.indices { queue[i].frames = [] }
    }

    func activity(_ active: Bool) {
        guard !closed, !state.muted else { return }
        let starting = active && !capture.speaking
        capture.activity(active)
        if starting { tools.interrupt() }
        if state.speaking != capture.speaking { publish() }
    }

    func hear(_ tokens: [SpeechToken]) {
        guard !closed, !state.muted else { return }
        // A recognizer can flush a partial and its endpoint in one packet. There is
        // no preparation time left for that partial, so send only the final words.
        let lastEndpoint = tokens.lastIndex(where: \.isEndpoint) ?? -1
        for (index, token) in tokens.enumerated() {
            if let commit = capture.accept(token) {
                settle(commit)
            } else {
                withdrawChangedDraft()
                if index > lastEndpoint, !token.isFinal, canProject,
                    let stable = capture.preview(
                        through: token.endMS, cadence: runner is DesktopVoiceChannel ? .desktop : .standard)
                {
                    project(stable)
                }
            }
        }
        showDraft()
    }

    private var canProject: Bool {
        guard replyAddress == nil else { return false }
        // The desktop replaces its single worker on every revision. Speaking already
        // holds native writes. Preserve committed work until there are final words,
        // so an empty endpoint or mute can simply release that hold.
        guard runner is DesktopVoiceChannel else { return true }
        // While the turn is still provisional, deliver growing stable prefixes
        // under the same utterance ID. The next prefix updates this turn and
        // only its latest acknowledged revision can prepare native input.
        return execution == nil || reserved != nil
    }

    func hold(_ held: Bool) {
        guard !closed, !state.muted else { return }
        if let commit = capture.hold(held) { settle(commit) }
        if held { withdrawChangedDraft() }
        showDraft()
    }

    /// Invalidate the old target on the first disagreement. A replacement still
    /// needs two matching hypotheses. Even a late steer receipt cannot rearm it.
    private func withdrawChangedDraft() {
        guard let id = draftID, state.revision > withdrawnThrough, !capture.extendsProjection else { return }
        withdrawnThrough = state.revision
        capture.withdrawProjection()
        discardQueuedDraft(id)
        publish()
    }

    private func showDraft() {
        guard let captureID = state.captureID else { return }
        var draft = capture.transcript
        draft.id = captureID
        core.clients[owner]?(.dictation(draft))
        if state.speaking != capture.speaking { publish() }
    }

    func type(_ text: String, requestID: UUID) {
        guard !closed, !requests.contains(requestID) else { return }
        state.receivedTextID = requestID
        requests.insert(requestID)
        submit(.words(text))
    }

    /// Keep one replaceable unsent draft behind an in-flight delivery. Never turn
    /// every decoder update into an independent request or displace committed input.
    private func discardQueuedDraft(_ id: Int) {
        if let last = queue.last, last.stage == .preview(id), last.revision != sending {
            queue.removeLast()
        }
    }

    private func project(_ words: String) {
        guard !stopping, !undelivered, state.notice == nil,
            queue.allSatisfy({ $0.stage.isPreview }),
            draftID != nil
                || runner.acceptsSpeechPreviews(
                    in: currentTurn?.session)
        else { return }
        let id = draftID ?? (state.revision + 1)
        draftID = id
        discardQueuedDraft(id)
        submit(.words(words), stage: .preview(id))
    }

    private func settle(_ commit: VoiceCapture.Commit) {
        if let address = replyAddress, let card = state.replyCardID, let mic = state.captureID {
            guard case .words(let raw) = commit, raw.utf8.count <= AppMessage.maximumSteerBytes else {
                return warn(.inputTooLong)
            }
            let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return }
            detachReply()
            // Release speech suspension before the desktop can answer the pending review.
            publish()
            guard desktop.canReply(to: address), state.revision == address.revision else { return }
            core.clients[owner]?(.voiceRequest(.init(address, .reply(card: card, captureID: mic, text: words))))
            return
        }
        guard let id = draftID else { return submit(commit) }
        draftID = nil
        discardQueuedDraft(id)
        guard case .words(let text) = commit, text.utf8.count <= AppMessage.maximumSteerBytes else {
            stopTurn()
            return warn(.inputTooLong)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            stopTurn()
            return
        }
        submit(commit, stage: .settled(id))
    }

    private func submit(_ commit: VoiceCapture.Commit, stage: VoiceInput.Stage = .message) {
        guard !closed, state.notice != .conversationLost else { return }
        guard case .words(let raw) = commit,
            raw.utf8.count <= AppMessage.maximumSteerBytes
        else { return warn(.inputTooLong) }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Retain exact order and bound memory while the desktop is processing a stream.
        guard queue.count < 16 else {
            if case .settled = stage { stopTurn() }
            return warn(.queueFull)
        }
        if stage == .message, let id = draftID {
            // A typed instruction supersedes an open preparation. Its later empty
            // microphone endpoint must not stop the accepted text.
            discardQueuedDraft(id)
            draftID = nil
        }
        if !stage.isPreview { undelivered = false }
        state.notice = nil
        detachReply(discard: true)
        tools.interrupt()
        state.revision += 1
        plan.advance(to: state.revision)
        state.plan = nil
        state.planRevision = nil
        let recent = capture.recent()
        let frames = stage.isPreview ? Array(recent.suffix(1)) : recent
        queue.append(
            .init(revision: state.revision, text: text, frames: frames, frameAccess: frameAccess, stage: stage))
        pump()
        publish()
    }

    private func warn(_ notice: VoiceSessionState.Notice) {
        state.notice = notice
        publish()
    }

    private func publish() {
        guard !closed else { return }
        state.speaking = capture.speaking
        state.pending = queue.count
        state.preparingRevision = preparing ? state.revision : nil
        state.working = execution != nil && !stopping
        core.publishState()
    }

    /// The queue holds messages, never executable jobs. A pending steer stays at the
    /// head until acknowledged. An uncertain delivery must not be sent a second time.
    func pump() {
        guard !closed, !stopping, !core.closing, delivery == nil, let next = queue.first else { return }
        if betweenTurns {
            resumePreparation()
            return
        }
        if execution != nil {
            guard let task = currentTurn,
                let turn = runner.steeringID(for: task), turn != retiredTurn
            else { return }
            sending = next.revision
            delivery = Task { [weak self] in
                guard let self, !self.closed, !Task.isCancelled,
                    let input = self.queue.first, input.revision == next.revision
                else { return }
                let outcome = await self.runner.steerVoiceTurn(task, steeringID: turn, input: input)
                guard !self.closed, !Task.isCancelled else { return }
                self.delivery = nil
                self.sending = nil
                switch outcome {
                case .unavailable:
                    // The address retired before a write. Keep this input for the next turn.
                    self.retiredTurn = turn
                    if input.stage.isPreview, self.queue.count > 1 { self.queue.removeFirst() }
                case .accepted:
                    self.queue.removeFirst()
                    self.didDeliver(input, to: task)
                case .rejected, .unconfirmed:
                    self.queue.removeFirst()
                    if input.stage.isPreview {
                        // A full endpoint is authoritative and can still be sent.
                        // Never retry a speculative snapshot.
                        self.acceptedDraftRevision = nil
                        if case .preview(let id) = input.stage { self.runningDraft = id }
                    } else {
                        self.state.notice = outcome == .rejected ? .deliveryRejected : .deliveryUnknown
                        self.undelivered = true
                        self.retiredTurn = turn
                    }
                }
                self.pump()
                self.publish()
            }
            return
        }
        guard let slot = reserved ?? core.ledger.reserveVoiceTurn(taskID: state.taskID) else {
            queue.removeAll()
            return warn(state.taskID == nil ? .taskLimit : .conversationLost)
        }
        state.taskID = slot.id
        reserved = slot
        retiredTurn = nil
        queue.removeFirst()
        didDeliver(next, to: slot)
        let turn = currentTurn ?? slot
        core.diagnostics.queued(turn, timing: nil)
        execution = Task { [weak self] in
            guard let self else { return }
            if !self.closed && !Task.isCancelled { await self.run(turn, input: next) }
            self.execution = nil
            self.runningDraft = nil
            self.acceptedDraftRevision = nil
            self.stopping = false
            self.pump()
            self.publish()
        }
    }

    private func didDeliver(_ input: VoiceInput, to task: TaskRecord) {
        switch input.stage {
        case .preview(let id):
            runningDraft = id
            acceptedDraftRevision = input.revision
        case .settled, .message:
            runningDraft = nil
            acceptedDraftRevision = nil
            undelivered = false
            if let slot = reserved {
                reserved = nil
                let turn = core.ledger.beginVoiceTurn(slot, text: input.text)
                core.broadcast(.cue(.dispatch, taskId: turn.id))
            } else {
                core.ledger.voiceGuidance(task, text: input.text)
            }
        }
    }

    private func resumePreparation() {
        let continuation = waitingForInput
        waitingForInput = nil
        continuation?.resume()
    }

    /// Some providers finish a preparation turn after looking at the window. Keep
    /// the same card and thread and wait for actual words. Never save a draft reply
    /// as the final answer, or run a second process while the first one is active.
    private func nextSpeechUpdate(while available: VoiceTurnUpdates.Available) async -> VoiceInput? {
        // A final steering acknowledgement can share the completion packet.
        await delivery?.value
        guard !closed, !stopping, !Task.isCancelled, !undelivered, runningDraft != nil,
            let current = currentTurn, current.session != nil, available()
        else { return nil }
        betweenTurns = true
        defer {
            betweenTurns = false
            publish()
        }
        tools.interrupt()
        publish()
        if queue.isEmpty {
            await withCheckedContinuation { waitingForInput = $0 }
        }
        guard !closed, !stopping, !Task.isCancelled, !queue.isEmpty, available() else { return nil }
        let update = queue.removeFirst()
        didDeliver(update, to: current)
        retiredTurn = nil
        return update
    }

    private func run(_ initial: TaskRecord, input first: VoiceInput) async {
        let core = self.core
        core.diagnostics.started(initial)
        var turn = initial
        var input = first
        var result: ExecutionResult
        let updates = VoiceTurnUpdates(
            next: { [weak self] available in
                await self?.nextSpeechUpdate(while: available)
            }, closed: { [weak self] in self?.resumePreparation() })
        var current: TaskRecord
        while true {
            let activeTurn = turn
            result = await runner.runVoiceTurn(activeTurn, input: input, tools: tools, updates: updates) {
                [weak self] thread in
                guard let self, !self.closed, !self.stopping else { return }
                if self.reserved != nil {
                    if self.reserved?.session == nil, !thread.id.isEmpty { self.reserved?.session = thread }
                } else {
                    core.ledger.voiceThread(activeTurn, opened: thread)
                }
            } progress: { [weak self] progress in
                guard let self, !self.closed, !self.stopping, self.reserved == nil else { return }
                core.ledger.progress(
                    activeTurn.id, revision: activeTurn.revision, text: progress.text, problem: progress.problem)
            }
            detachReply(discard: true)
            tools.interrupt()
            // Completion can arrive alongside the final receipt.
            await delivery?.value
            guard !closed, !Task.isCancelled, let saved = currentTurn,
                saved.revision == turn.revision, saved.status == "running"
            else {
                core.diagnostics.finished(turn, state: "cancelled")
                return
            }
            current = saved
            if let thread = current.session, let reported = result.session, reported != thread {
                result = ExecutionResult(status: .failed, text: "The executor returned a different conversation.")
                state.notice = .conversationLost
                break
            }
            guard runningDraft != nil else { break }
            if undelivered {
                result = ExecutionResult(status: .failed, text: "The final instruction was not acknowledged.")
                break
            }
            guard result.status == .done, current.session != nil else {
                if result.status == .done {
                    result = ExecutionResult(status: .failed, text: "The executor lost the voice conversation.")
                }
                break
            }
            // A provider without an open pipe, or one that exited after a
            // successful draft, can still resume the same thread serially.
            guard let update = await nextSpeechUpdate(while: { true }) else {
                core.diagnostics.finished(turn, state: "cancelled")
                return
            }
            input = update
            turn = currentTurn ?? current
        }
        if reserved != nil {
            // No user instruction was committed. Do not persist a provisional
            // answer or replace a previous result with a preparation failure.
            core.diagnostics.finished(turn, state: "failed")
            if current.session == nil || state.notice == .conversationLost {
                queue.removeAll()
                state.notice = .conversationLost
                core.muteVoiceSession()
            } else {
                queue.removeAll { $0.stage.isPreview }
                if queue.isEmpty && state.notice == nil { state.notice = .deliveryRejected }
            }
            return
        }
        if result.status == .done {
            do {
                try core.taskRepository.saveResult(result.text, task: current)
            } catch {
                result.status = .failed
                result.failure = TaskFailure(.resultSave, .storage(error))
                result.problem = CoreProblem("task.result_unsaved", text: "")
                result.text = "任务结果未能保存，请检查任务目录权限和可用空间。\n\n执行结果：\n\(result.text)"
            }
        }
        core.ledger.finishVoiceTurn(
            turn, status: result.status.rawValue, text: result.text, failure: result.failure, problem: result.problem,
            session: result.session, actionReceipts: result.actionReceipts)
        let saved = core.ledger.task(turn.id)
        core.diagnostics.finished(turn, state: saved?.status ?? result.status.rawValue)
        core.broadcast(.cue(saved?.status == "done" ? .done : .failed, taskId: turn.id))
        if saved?.session == nil || state.notice == .conversationLost {
            queue.removeAll()
            state.notice = .conversationLost
            core.muteVoiceSession()
        }
    }

    /// An explicit Stop is an immediate control, independent of spoken language.
    func stopTurn() {
        detachReply()
        draftID = nil
        runningDraft = nil
        acceptedDraftRevision = nil
        sending = nil
        capture.discardUtterance()
        resumePreparation()
        queue.removeAll()
        stopping = execution != nil
        tools.interrupt(ending: closed)
        plan.clear(ending: closed)
        state.plan = nil
        state.planRevision = nil
        delivery?.cancel()
        delivery = nil
        if let execution, let id = state.taskID {
            execution.cancel()
            runner.cancel(id)
            if reserved != nil {
                if reserved?.session == nil {
                    reserved = nil
                    state.taskID = nil
                } else {
                    reserved?.startedAt = nowMS()
                }
            } else {
                _ = core.ledger.cancel(id)
            }
            if !closed, state.taskID != nil, currentTurn?.session == nil {
                state.notice = .conversationLost
                core.muteVoiceSession()
            }
        }
        publish()
    }

    func close() -> Task<Void, Never>? {
        closed = true
        mute()
        stopTurn()
        return execution
    }
}
