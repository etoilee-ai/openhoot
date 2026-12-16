import AppKit
import Observation
import OpenHootContracts
import OpenHootInterface

/// Applies core events and tracks what the island should present while a request is active.
extension ActivityOverlayModel {

    // MARK: Presence

    /// Whether a spoken task that read the front window has its capsule up: the eyes beside the notch
    /// come and go with the capsule.
    package func watchScreen(_ watching: Bool) {
        guard watching != watchingScreen else { return }
        watchingScreen = watching
    }

    /// What Computer Use is doing now, or nil when it is not at work.
    package func setComputerUse(_ presence: Presence?) {
        guard presence != computerUse else { return }
        computerUse = presence
    }

    // MARK: Glance

    /// What a task still in progress is doing: the ring's yellow, as the island can put it in words.
    /// A task worked on again after it finished is executing whatever its old page did.
    private func glanceStage(_ task: TaskSnapshot) -> Glance.Stage? {
        if task.status == .running { return .executing }
        if let phase = resultPhases[task.id] { return phase == .running ? .loading : nil }
        return task.resultMode == .pending ? .preparing : nil
    }

    /// Only model output belongs in the voice progress line. The user's words already
    /// appear in the recording capsule. Fall back to the current model-authored plan.
    package func voiceProgress(_ task: TaskSnapshot) -> String? {
        guard let live = core.voiceSession, task.id == live.taskID, task.status == .running else { return nil }
        if let line = task.progressLine(), !line.isEmpty { return line }
        guard live.planRevision == live.revision else { return nil }
        return live.plan?.first { $0.status == .inProgress }?.step
    }

    /// The newest task in progress and what it is doing now, before pacing.
    private var glanceTarget: Glance? {
        if core.voiceSession != nil {
            guard let task = islandTasks.first, let line = voiceProgress(task) else { return nil }
            return Glance(taskID: task.id, stage: .executing, text: line)
        }
        for task in tasks.reversed() {
            guard let stage = glanceStage(task) else { continue }
            let progress = task.progressLine().flatMap { $0.isEmpty ? nil : $0 }
            let text = stage == .executing ? progress ?? task.title : task.title
            return Glance(taskID: task.id, stage: stage, text: text)
        }
        return nil
    }

    /// Another task, or another stage of this one, is news and shows at once; so does the end of the
    /// last task in progress. Only an executor's next progress line waits until the one on show has
    /// stood for `glanceHold`, and then the latest of those waiting replaces it.
    func refreshGlance() {
        let target = glanceTarget
        guard target != glance else {
            glanceTimer?.cancel()
            glanceTimer = nil
            return
        }
        let now = ContinuousClock.now
        let due = (glanceSince ?? now) + .seconds(glanceHold)
        let paced =
            core.voiceSession == nil && target != nil && target?.taskID == glance?.taskID
            && target?.stage == glance?.stage
        guard paced, now < due else {
            glanceTimer?.cancel()
            glanceTimer = nil
            glance = target
            glanceSince = target == nil ? nil : now
            return
        }
        guard glanceTimer == nil else { return }
        glanceTimer = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.glanceTimer = nil
            self.refreshGlance()
        }
    }

    // MARK: Core messages

    package func apply(_ message: CoreMessage) {
        switch message {
        case .recordRemoved(let id):
            removeRecords(tasks: [id])
        case .snapshot(let state, let transcript, let tasks):
            setCore(state)
            self.transcript = transcript
            self.tasks = tasks.sorted { $0.seq < $1.seq }
            openHootTaskActivity.replaceLive(self.tasks)
        case .state(let state):
            setCore(state)
        case .transcript(let transcript):
            self.transcript = transcript
            if !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                requestWords = true
            }
        case .task(let task):
            if openHootTaskActivity.tracks(task.id) { openHootTaskActivity.updateLive(task) }
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                let wasClarified = tasks[index].hasFollowUp
                // Cancelling a native review has no result cue to close the progress sheet.
                // Leave the answered review in place, then return to listening.
                if task.status == .cancelled, tasks[index].status == .running,
                    task.id == core.voiceSession?.taskID, detailTaskID == task.id, !detailPinned
                {
                    closeDetail()
                }
                tasks[index] = task
                if wasClarified || task.hasFollowUp { refreshReplyToast(task) }
            } else {
                tasks.append(task)
                tasks.sort { $0.seq < $1.seq }
                // The open sheet shows a newly dispatched task, unless the user is reading another tab.
                // An archived task never returns to the ledger, so one seen here again is a late result
                // update, whatever its order.
                let dispatched = !archivedTasks.contains { $0.id == task.id }
                if detailOpen, !detailPinned, dispatched { showDetail(task.id) }
            }
        case .wake(let id, let pendingWakeIDs, _):
            guard !heardWakes.contains(id) else { return }
            heardWakes = Array((heardWakes + [id]).suffix(16))
            openHootTaskActivity.requestStarted(id, pendingWakeIDs: pendingWakeIDs)
            requested = []
            requestWords = false
            // Wake feedback must not wait behind task-result toasts.
            onWake?()
        case .openHootTaskEnded(let wakeID, let dispatched):
            openHootTaskActivity.requestEnded(wakeID, handled: dispatched)
            if receivingRequest { withdrawReceived() }
        case .openHootTaskGuided(let wakeID, let taskID):
            guard heardWakes.last == wakeID else { return }
            if let task = tasks.first(where: { $0.id == taskID }) {
                inform(AppText("「\(task.title)」已收到补充指令。", "“\(task.title)” received your instruction."))
            } else {
                inform(AppText("Codex 已收到补充指令。", "Codex received your instruction."))
            }
        case .openHootTaskInput:
            // Only openHootTaskEnded reports the request outcome.
            if receivingRequest { withdrawReceived() }
        case .cue(let cue, let taskID, let wakeID):
            // The dispatch that follows a wake sounds too: the wake said "listening", this says "on it".
            if let wakeID, wakeID == heardWakes.last { requested.insert(taskID) }
            let live = tasks.first { $0.id == taskID }
            // An archive can precede the cue and becomes visible when the live copy clears.
            let archived = live == nil || cue == .dispatch ? archivedTasks.first { $0.id == taskID } : nil
            if cue == .dispatch {
                openHootTaskActivity.dispatch(taskID, live: live, archived: archived, wakeID: wakeID)
            }
            // A voice turn updates the same conversation. Its dispatch must never queue
            // a second notification ahead of the actual reply, even before the first task ID arrives.
            if cue == .dispatch, wakeID == nil, let session = core.voiceSession,
                session.taskID == nil || session.taskID == taskID
            {
                break
            }
            var item = CueTask(id: taskID, snapshot: live ?? archived)
            // The request's end sounded already, also when its words came after it or the ring
            // stopped turning before the dispatch: it takes its turn without a second sound.
            let ofRequest = cue == .dispatch && wakeID != nil && wakeID == endSoundedWake
            item.quiet = ofRequest
            enqueue(.cue(cue, task: item))
            // The received request's task now takes the ring's arc.
            if ofRequest, receivingRequest, wakeID == receivedWake { stopReceiving() }
        case .tasksCleared(let ids):
            tasks.removeAll { ids.contains($0.id) }
            openHootTaskActivity.clearLive(ids)
        case .taskArchived(let task):
            if openHootTaskActivity.tracks(task.id) { openHootTaskActivity.updateArchive(task) }
            if let index = archivedTasks.firstIndex(where: { $0.id == task.id }) {
                archivedTasks[index] = task
            } else {
                archivedTasks.append(task)
            }
        case .taskSteered, .voiceRequest: break
        // Dictation has its own bar at the bottom of the screen and never reaches the island.
        case .page, .taskSessionOpened, .reviewSpeechResult,
            .reviewSpeechDecision, .reviewSpeechPartial,
            .dictation:
            break
        case .executors(let snapshot):
            let now = Date()
            for executor in snapshot.executors
            where executors?.executors.first(where: { $0.id == executor.id })?.state
                != executor.state || executorStateSince[executor.id] == nil
            {
                executorStateSince[executor.id] = now
            }
            executors = snapshot
            if executorSessionID == nil { executorSessionID = UUID() }
        }
        let listed = islandTasks
        if listed.isEmpty { detailOpen = false }
        // When the task on show leaves the list, the sheet settles on the newest running task, else the
        // newest other task, and follows arriving tasks again.
        if detailOpen, !listed.contains(where: { $0.id == detailTaskID }) {
            detailPinned = false
            if let next = listed.last(where: { $0.status == .running }) ?? listed.last {
                showDetail(next.id)
            } else {
                detailOpen = false
            }
        }
        settleQuestion()
        if let task = listed.first, task.id == core.voiceSession?.taskID, task.status == .running {
            updateVoiceSheet(task)
        }
        refreshGlance()
        scheduleRingRefresh()
    }

    /// Drop obsolete task banners, never notices or a pending native review. Otherwise a
    /// quick follow-up waits behind the previous answer's eight-second reading timer.
    private func clearVoiceBanners(for id: String? = nil) {
        queue.removeAll {
            guard case .cue(let cue, let task) = $0, cue != .asking && cue != .waiting else { return false }
            return id == nil || id == task.id
        }
        if let told, told.cue != .asking, told.cue != .waiting,
            id == nil || told.tasks.contains(where: { $0.id == id })
        {
            showNext()
        }
    }

    private func updateVoiceSheet(_ task: TaskSnapshot) {
        clearVoiceBanners(for: task.id)
        let turn = TaskResultID(task)
        guard voiceProgressShown != turn, voiceProgress(task) != nil,
            !confirmingConnectorAction, !connectorReviewFolded, toastAction == nil,
            problem == nil, hint == nil, !menuOpen
        else { return }
        voiceProgressShown = turn
        if !showsDetail || detailTaskID != task.id {
            detailPinned = false
            showDetail(task.id)
            detailOpen = true
        }
    }

    /// Changes the sheet's task without the user asking, and holds its buttons back for a moment.
    func showDetail(_ id: String) {
        detailTaskID = id
        detailActionsReady = false
        detailSettleTimer?.cancel()
        detailSettleTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.detailSettle))
            guard !Task.isCancelled else { return }
            self?.detailActionsReady = true
        }
    }

    private func setCore(_ state: CoreState) {
        let notice = state.newProblemNotice(comparedTo: core)
        // The core ended the spoken task's listening itself (quiet, or its longest wait): what was
        // said is handled now.
        let stopped = capturing && core.isCapturing && state.capture == .stopping
        let finished = core.capture != .off && state.capture == .off
        // Acknowledging a stop ends duplicate suppression. A new capture can start without
        // an intervening off state while the previous transcript finishes.
        if !state.isCapturing { captureStopPending = false }
        let startingVoice = state.voiceSession != nil && core.voiceSession?.id != state.voiceSession?.id
        core = state
        if startingVoice {
            voiceProgressShown = nil
            clearVoiceBanners()
            detailPinned = false
        }
        if let notice, localProblem == nil { enqueue(.notice(notice)) }
        if state.requestHeard == true, state.wakeID != nil, state.wakeID == heardWakes.last {
            receive()
        } else if stopped {
            requestEnded()
        } else if capturing, state.isCapturing, let receivedWake, state.wakeID == receivedWake {
            // They went on after the endpoint: still listening, and their next stop says so again.
            withdrawReceived()
        }
        // The capture is over, and whatever came of the request (its dispatch, `openhoot.task.ended`)
        // came before: a request still received, as after a failed capture, has nothing to wait
        // for.
        if finished, receivingRequest { withdrawReceived() }
        listeningChanged()
    }

    /// Sound the end of listening once. The capsule shows a pending request immediately,
    /// so its later dispatch can put the task on the ring silently.
    package func requestEnded() {
        soundRequestEnd()
        guard requestWords else { return }
        receive()
    }

    private func soundRequestEnd() {
        guard let wake = heardWakes.last, endSoundedWake != wake else { return }
        endSoundedWake = wake
        onRequestEnd?()
    }

    private func receive() {
        guard let wake = heardWakes.last, receivedWake != wake, requested.isEmpty,
            localProblem == nil
        else { return }
        receivedWake = wake
        receivingRequest = true
        soundRequestEnd()
        receivingTimer?.cancel()
        receivingTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.receivingLimit))
            guard !Task.isCancelled else { return }
            self?.stopReceiving()
        }
    }

    /// They went on after the endpoint, or the request was handled: their next stop is received
    /// anew, and sounds again.
    private func withdrawReceived() {
        receivedWake = nil
        endSoundedWake = nil
        stopReceiving()
    }

    /// Esc on the spoken task's capsule: nothing more comes of the request.
    package func openHootTaskCancelled() {
        if receivingRequest { withdrawReceived() }
    }

    private func stopReceiving() {
        guard receivingRequest else { return }
        receivingRequest = false
        receivingTimer?.cancel()
        receivingTimer = nil
        // Earlier news held behind the request shows once nothing more comes of it.
        if !listening, toast == nil, toastTimer == nil, !queue.isEmpty { showNext() }
    }

    /// A new request has the island while the person speaks: an earlier task's toast on show gives
    /// way and returns afterwards, and what waited is shown once listening ends.
    private func listeningChanged() {
        let now = listening
        defer { wasListening = now }
        if now, !wasListening {
            // A new request: the last one's ring is over, and its news waits like any other.
            if receivingRequest { withdrawReceived() }
            giveWayToRequest()
            closeResultOnShow()
        } else if !now, wasListening, toast == nil, toastTimer == nil, !queue.isEmpty {
            showNext()
        }
    }

    /// An earlier task's cue on show steps aside for the request just made and waits behind it, to
    /// return without its sound. Returns whether it did.
    @discardableResult
    func giveWayToRequest() -> Bool {
        guard let told, !told.tasks.contains(where: { requested.contains($0.id) }) else {
            return false
        }
        let back = told.tasks.map { task -> Pending in
            var task = task
            task.quiet = true
            return .cue(told.cue, task: task)
        }
        let ahead = queue.prefix { item in
            if case .cue(_, let other) = item { return requested.contains(other.id) }
            return false
        }.count
        queue.insert(contentsOf: back, at: ahead)
        toastTimer?.cancel()
        toastTimer = nil
        self.told = nil
        toastAction = nil
        toast = nil
        closeResultOnShow()
        return true
    }

    /// Closes the result the island opened by itself, unless the pointer is reading it.
    func closeResultOnShow() {
        guard resultOnShow != nil else { return }
        resultOnShow = nil
        if !pointerInside { detailOpen = false }
    }

    package func setConnected(_ connected: Bool) {
        self.connected = connected
        if !connected {
            // Without the core nothing here is current; the snapshot on reconnect restores it.
            core = .initial
            executorSessionID = nil
            captureStopPending = false
            heardWakes = []
            answeredAloud.removeAll()
            replied = nil
        }
    }

    package func setCapturing(_ capturing: Bool) {
        self.capturing = capturing
        if !capturing { core.wakeID = nil }
        listeningChanged()
    }

    /// Sets or clears the app-side problem. A new one drops the island for a moment so it is not missed.
    package func report(problem: AppText?, action: IslandAction? = nil) {
        problemAction = problem == nil ? nil : action
        guard problem != localProblemText else { return }
        localProblemText = problem
        if let problem { enqueue(.notice(problem)) }
    }

    package func show(hint: AppText?) {
        hintText = hint
    }

    /// Tells the user about something they just did; a click on the island runs `action`.
    package func inform(_ text: AppText, action: IslandAction? = nil) {
        enqueue(.info(text, action: action))
    }

    /// The island opens and says OpenHoot is connecting, until `finishLaunch` ends it.
    package func beginLaunch() {
        launchTimer?.cancel()
        launchTimer = nil
        launch = .connecting
    }

    /// Ends the launch: a ready one says so for a moment before the island closes; otherwise the
    /// island closes at once.
    package func finishLaunch(ready: Bool) {
        guard launch != nil else { return }
        launchTimer?.cancel()
        launchTimer = nil
        guard ready else {
            launch = nil
            return
        }
        launch = .ready
        if let row = rows.first, case .launch = row {
            announce(.launch(L10n.text("OpenHoot 已就绪", "OpenHoot is ready"), ready: true))
        }
        launchTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.launchReadyDuration))
            guard !Task.isCancelled, let self else { return }
            self.launchTimer = nil
            self.launch = nil
        }
    }
}
