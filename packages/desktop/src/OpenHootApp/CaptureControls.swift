import AppKit
import Carbon.HIToolbox
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootTelemetry
import OpenHootViews

/// Coordinates the local microphone and dictation session with the helper.
extension AppController {

    /// The capsule shows dictation and spoken requests. Only spoken tasks also appear on the island.
    private func setCapturing(_ on: Bool) {
        capturing = on
        // A capture that ended before its wake leaves nothing for a later wake to skip.
        if !on { startSounded = false }
        model.setCapturing(on && !dictating)
        guard !dictating else { return }
        if on {
            // A double press can replace a provisional dictation with a task on the same microphone.
            dictationAttempt = nil
            openHootTaskWake = nil
            typingOpenHootTaskInput = nil
            dictation.begin(.task)
        } else if dictation.kind == .task {
            // Only a capsule still listening leaves: one turning waits for its result, and a
            // result already showing (copied, nothing to do) keeps its time, as when an input
            // typed at an endpoint is copied just before the core stops listening.
            if dictation.phase == .listening, model.receivingRequest {
                dictation.handling()
            } else if dictation.phase == .listening {
                dictation.hide()
            }
        }
    }

    func holdOpenHootTask() {
        guard !dictating, captureAudio != nil else { return }
        if holdOnTaskStart != nil {
            holdOnTaskStart = true
        } else if capturing {
            client.send(.openHootTaskHold)
        }
    }

    func toggleCapture(origin: CaptureOrigin? = nil) {
        guard !mainWindow.showsOnboarding else { return }
        if capturing && dictating { return finishDictation() }
        clearCaptureProblem()
        refreshProblem()
        switch model.captureControl {
        case .stopping: return
        case .stopAttached:
            // Only the connection that started this recording can feed it audio.
            model.requestedCaptureStop()
            client.send(.captureStop)
            return
        case .stopLocal:
            // The island says it got the request before anything else can take it.
            model.requestEnded()
            stopCapture(tellCore: true)
            return
        case .start:
            // A permission prompt or a finishing dictation still belongs to the previous request.
            guard captureAudio == nil, !(dictating && dictation.phase == .finishing) else { return }
        }
        guard !needsMicrophoneSettings(), !lacksSpeechModel(), !lacksAgent() else { return }
        if model.connected {
            startCapture(origin: origin)
        } else {
            connectionProblem =
                connectionProblem ?? AppText("还没连上核心，正在重试", "Connecting to the core. Retrying.")
            refreshProblem()
        }
    }

    /// Check before the start sound, capsule, or any audio reservation. Keep synthetic input offline.
    func needsMicrophoneSettings() -> Bool {
        guard microphone.isPhysicalMicrophone, SystemPermissions.microphoneStatus == .denied else { return false }
        clearCaptureProblem()
        refreshProblem()
        mainWindow.openMicrophoneSettings()
        return true
    }

    /// An unavailable model keeps the microphone off. The island opens transcription settings for recovery.
    func lacksSpeechModel(forDictation: Bool = false) -> Bool {
        guard let notice = speechModels.captureNotice(forDictation: forDictation) else { return false }
        captureProblem = notice.message
        captureProblemAction = ActivityOverlayModel.IslandAction(label: notice.action) {
            [weak self] in
            self?.endLaunch(ready: false)
            self?.mainWindow.showSettings(.transcription)
        }
        refreshProblem()
        return true
    }

    /// Both roles need a selected local CLI. Loading a saved choice never starts that CLI.
    func lacksAgent() -> Bool {
        guard model.connected else { return false }
        switch model.voiceAssistantReadiness(intent: intentModels.agent) {
        case .ready: return false
        case .checking:
            model.inform(AppText("正在检查 AI 订阅，请稍后重试", "Checking the AI subscription. Try again in a moment."))
            return true
        case .needsSetup: break
        }
        let action = ActivityOverlayModel.IslandAction(label: AppText("连接", "Connect")) {
            [weak self] in
            self?.endLaunch(ready: false)
            self?.mainWindow.showSettings(.subscription)
        }
        model.inform(
            AppText("连接 Claude 或 ChatGPT 后，才能使用语音助手", "Connect Claude or ChatGPT to use Voice Assistant"),
            action: action)
        return true
    }

    /// Do not acquire a second microphone for a recording owned by another connection.
    func updateIdleReplyInput() {
        guard captureAudio == nil, !mainWindow.showsOnboarding else { return }
        spokenReply.input = microphone.isPhysicalMicrophone && !model.core.isCapturing ? .idle : .unavailable
    }

    /// The helper can end a local capture. A recording already in progress on attach is observable
    /// from Home, but receiving a snapshot or a later update never opens a microphone for it.
    func follow(_ state: CoreState) {
        updateIdleReplyInput()
        if awaitingHandoffWake, state.source == .microphone {
            guard state.isCapturing, state.wakeID != nil else { return }
            awaitingHandoffWake = false
        }
        if state.isCapturing {
            if capturing { coreAcknowledgedCapture = true }
        } else if state.capture == .off {
            // A start is never resent here: the core accepts it while the previous capture is
            // still finishing, so an `off` before its answer is that capture ending, not a refusal.
            if capturing, coreAcknowledgedCapture {
                shortcutListeningEnded()
                stopCapture(tellCore: false)
            }
        }
        if capturing, !dictating, dictation.kind == .task {
            if let wake = state.wakeID { openHootTaskWake = wake }
            // The person finished the request at an endpoint: the capsule turns while it is
            // handled, and listens again if they go on while the core still listens.
            if state.capture == .on, state.requestHeard == true {
                dictation.handling()
            } else if state.capture == .on, state.wakeID != nil {
                dictation.listenAgain()
            }
        }
        if state.capture == .stopping, capturing, coreAcknowledgedCapture {
            // The core ended the capture it confirmed (a spoken task at its request's pause): the
            // microphone closes now, not after the final detection, and a press to end it right
            // after starts nothing.
            shortcutListeningEnded()
            stopCapture(tellCore: false)
        }
    }

    private func shortcutListeningEnded() {
        let binding = hotkey.shortcuts[dictating ? .openHootInput : .openHootTask]
        shortcutGesture.listeningEnded(
            at: ProcessInfo.processInfo.systemUptime,
            trigger: hotkey.shortcuts.trigger(for: binding.physical))
    }

    private func sendTaskScreen(generation: Int, origin: CaptureOrigin) {
        guard connectors.computerUse?.connected == true else { return }
        Task { @MainActor [weak self] in
            await TaskScreenReader.send(from: origin) {
                self?.captureGeneration == generation && self?.connectors.computerUse?.connected == true
            } send: { screen, image in
                guard let self else { return }
                self.client.send(.openHootTaskScreen(screen, image: image))
                if image == nil {
                    self.screenReadGeneration = generation
                    self.updateWatchingScreen()
                }
            }
        }
    }

    /// A spoken task can write only to the field captured at the first press.
    func typeOpenHootTaskInput(_ text: String, wakeID: String) {
        let target = taskInputTargets.take(wakeID)
        guard target != .cancelled else { return }
        // The capsule turning for this request ends as dictation's does.
        let turning = turnsFor(wakeID)
        if turning { typingOpenHootTaskInput = wakeID }
        Task { [weak self] in
            guard let outcome = await TextInsertion.deliverTask(text, to: target), let self else { return }
            // Private copies, including unverified destinations, stay out of History.
            if !outcome.concealed { self.openHootInputHistory.record(text, id: wakeID) }
            if self.typingOpenHootTaskInput == wakeID { self.typingOpenHootTaskInput = nil }
            let hasCapsule = turning && self.turnsFor(wakeID)
            switch outcome {
            case .inserted, .pasteSent, .unconfirmedPaste:
                if hasCapsule { self.dictation.hide() }
            case .copied, .copiedPrivately:
                if hasCapsule {
                    self.dictation.show(.copied)
                } else {
                    self.model.inform(AppText("已复制到剪贴板", "Copied to clipboard"))
                }
            case .copyFailed:
                if hasCapsule {
                    self.dictation.show(.deliveryFailed)
                } else {
                    self.model.inform(AppText("未能写入或复制到剪贴板", "Couldn’t insert or copy to the clipboard"))
                }
            }
        }
    }

    /// Whether the capsule turns for this spoken task's request.
    private func turnsFor(_ wakeID: String) -> Bool {
        dictation.kind == .task && dictation.phase == .finishing && openHootTaskWake == wakeID
    }

    /// What came of the request the spoken task's capsule turns for: its agent
    /// task, or the quick result shown for it, appears on the island and the capsule leaves;
    /// something handled without a new task (an answer to a question, a cancel) leaves it too;
    /// nothing to do says so in the capsule. Typed text ends it when typed. A capture that ends
    /// with none of these failed, and the island reports the problem.
    func followOpenHootTaskRequest(_ message: CoreMessage) {
        guard let wake = openHootTaskWake, turnsFor(wake), typingOpenHootTaskInput != wake else { return }
        switch message {
        case .cue(_, _, let wakeID?) where wakeID == wake:
            dictation.hide()
        case .openHootTaskEnded(let wakeID, let dispatched) where wakeID == wake:
            if dispatched { dictation.hide() } else { dictation.show(.unheard) }
        case .state(let state) where state.capture == .off:
            dictation.show(.failed)
        default: break
        }
    }

    private func monitorCancellation(for purpose: ShortcutPurpose) {
        guard let key = purpose.cancelKey else { return removeEscapeMonitor() }
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == key else { return }
            MainActor.assumeIsolated { self?.cancelOpenHootTask() }
        }
    }

    func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    /// Escape discards a spoken task before dispatch or insertion.
    func cancelOpenHootTask() {
        guard dictation.kind == .task, !dictation.practice, typingOpenHootTaskInput == nil,
            dictation.phase == .listening || dictation.phase == .finishing
        else { return }
        taskInputTargets.cancel(captureID: dictation.id, wakeID: openHootTaskWake)
        dictation.hide()
        removeEscapeMonitor()
        model.openHootTaskCancelled()
        if capturing, !dictating {
            stopCapture(tellCore: true, discard: true)
            // The core may have ended the capture at the request's pause before the stop reaches
            // it; the wake names the request in either state.
            if let wake = openHootTaskWake { client.send(.cancelFinishingOpenHootTask(wakeID: wake)) }
        } else if let wake = openHootTaskWake {
            client.send(.cancelFinishingOpenHootTask(wakeID: wake))
        }
    }

    /// The island's eyes come and go with the capsule of the spoken task that read the screen, and Esc
    /// with the capsule.
    func followCapsule() {
        withObservationTracking {
            _ = dictation.visible
            _ = dictation.kind
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.updateWatchingScreen()
                // Esc means something only while the capsule is up.
                if !self.dictation.visible { self.removeEscapeMonitor() }
                self.followCapsule()
            }
        }
    }

    private func updateWatchingScreen() {
        model.watchScreen(
            screenReadGeneration == captureGeneration && dictation.visible
                && dictation.kind == .task)
    }

    func startCapture(
        dictation: Bool = false, continuing: CaptureAudioSession? = nil, origin: CaptureOrigin? = nil
    ) {
        guard !mainWindow.showsOnboarding else { return }
        if continuing == nil {
            if origin == nil { shortcutGesture.cancelPending() }
            captureOrigin = origin ?? .current()
        }
        guard let origin = captureOrigin else { return }
        cancelAstraReview(newRecording: true)
        stopSystemDictationAudio(deliverTail: false)
        let systemAudio =
            dictation && UserDefaults.standard.bool(forKey: AppPreferences.dictationSystemAudioKey)
        dictating = dictation
        captureGeneration += 1
        let generation = captureGeneration
        holdOnTaskStart = dictation ? nil : false
        coreAcknowledgedCapture = false
        awaitingHandoffWake = continuing != nil
        let session = continuing ?? microphone.capture()
        captureAudio = session
        spokenReply.input = microphone.isPhysicalMicrophone ? .capture : .unavailable
        // Let macOS present the consent dialog on its own.
        let asksFirst = !session.running && session.needsPermissionPrompt
        if !asksFirst {
            setCapturing(true)
            if continuing == nil { captureStateChanged(true) }
        }
        Task { [self] in
            let allowed = if session.running { true } else { await session.authorize() }
            guard generation == captureGeneration else { return }
            guard allowed else {
                // Respect a fresh refusal. A later press can take the person to Settings.
                abandonCapture(tellCore: false, problem: nil)
                if !asksFirst && microphone.isPhysicalMicrophone { mainWindow.openMicrophoneSettings() }
                return
            }
            // The agent can become unavailable while macOS is asking for the microphone.
            if !dictating && lacksAgent() {
                abandonCapture(tellCore: false, problem: nil)
                return
            }
            if asksFirst {
                setCapturing(true)
                captureStateChanged(true)
            }
            // A second press during authorization can turn this capture into a spoken task.
            monitorCancellation(for: dictating ? .openHootInput : .openHootTask)
            if dictating {
                // A later focus change must never relax the original field's privacy.
                let privacy = await origin.privacy
                let sensitive = privacy.requiresPrivateDictation
                guard generation == captureGeneration, dictating else { return }
                privateDictationID = sensitive ? self.dictation.id : nil
                dictationArchive.begin(
                    id: self.dictation.id, privacy: privacy, microphone: microphone.isPhysicalMicrophone,
                    systemAudio: systemAudio, practice: self.dictation.practice)
                dictationAttempt = sensitive ? nil : openHootInputTally.beginAttempt()
                let supported =
                    model.codexConnected && microphone.isPhysicalMicrophone
                    && speechModels.supportsAstraReview
                let eligible = AppPreferences.mayReviewWithAstra(
                    sensitive: privacy == .sensitive, systemAudio: systemAudio, supported: supported)
                // Resolve both choices once. A later sign-in cannot opt a capture into sharing.
                let microphoneInput = !sensitive && !systemAudio && microphone.isPhysicalMicrophone
                let parallel =
                    eligible && microphoneInput && AppPreferences.mayExtractVisibleBody()
                    && AppPreferences.parallelProofreadingRequested()
                let localRiskOnly = eligible && privacy == .unknown && origin.pid != nil
                let windowDraft =
                    localRiskOnly && AppPreferences.polishWithWindow()
                    && speechModels.polishProvider == .codex
                if let route = SubscriptionPolishRoute(
                    provider: speechModels.polishProvider, ordinaryMicrophone: microphoneInput || windowDraft,
                    audioReview: eligible, parallel: parallel,
                    audioPolish: microphoneInput && AppPreferences.astraPolishRequested())
                {
                    lunaDictation = LunaDictation.subscription(
                        route: route, origin: origin, dictionary: proofreadingDictionary, windowDraft: windowDraft,
                        connected: { [weak self] in self?.canPolish(route) == true })
                }
                let useAstra = lunaDictation == nil && eligible && !sensitive
                if let lunaDictation {
                    lunaDestination = (self.dictation.id, lunaDictation.current)
                }
                if microphoneInput, speechModels.supportsSavedVocabulary {
                    localVocabularyTarget = (self.dictation.id, origin)
                }
                if useAstra || localRiskOnly || lunaDictation != nil {
                    astraCaptureID = self.dictation.id
                    reviewDraftPID = origin.pid
                    if lunaDictation == nil && (useAstra || localRiskOnly) {
                        astraReview.begin(
                            id: self.dictation.id, deferPreparation: localRiskOnly, origin: origin,
                            parallel: parallel)
                    }
                }
                client.send(
                    .dictationStart(
                        id: self.dictation.id, sensitive: sensitive, systemAudio: systemAudio,
                        astraReview: useAstra, localRiskOnly: localRiskOnly,
                        rawOnly: lunaDictation != nil && !sensitive,
                        earlyReview: (useAstra && parallel) || lunaDictation?.acceptsStablePrefixes == true)
                )
                if systemAudio {
                    let audio = SystemDictationAudio(
                        output: { [weak self] packet in
                            guard let self, generation == captureGeneration, capturing else { return }
                            client.sendAudio(packet)
                        },
                        failure: { [weak self] problem in
                            guard let self, generation == captureGeneration else { return }
                            abandonCapture(tellCore: true, problem: problem.message, discard: true)
                        })
                    systemDictationAudio = audio
                    audio.start()
                }
            } else {
                taskInputTargets.begin(captureID: self.dictation.id, origin: origin)
                client.send(.openHootTaskStart(id: self.dictation.id))
                if holdOnTaskStart == true { client.send(.openHootTaskHold) }
                holdOnTaskStart = nil
                sendTaskScreen(generation: generation, origin: origin)
            }
            do throws(AudioSourceError) {
                try session.listen(
                    meter: meter,
                    onFrame: { [weak self] frame in
                        self?.forward(frame, generation: generation)
                    },
                    onFailure: { [weak self] problem in
                        self?.captureAudioFailed(problem, generation: generation)
                    })
            } catch {
                captureAudioFailed(error, generation: generation)
                return
            }
            try? await Task.sleep(for: .seconds(Self.startAcknowledgeTimeout))
            if generation == captureGeneration, !coreAcknowledgedCapture {
                abandonCapture(
                    tellCore: true,
                    problem: model.core.problemText
                        ?? AppText("核心没有开始采集", "The core did not start capturing."))
            }
        }
    }

    private func captureAudioFailed(_ problem: AudioSourceError, generation: Int) {
        guard generation == captureGeneration else { return }
        captureProblemAction = SettingsPage.microphoneRecoveryAction(for: problem.reason) { [weak self] page in
            self?.endLaunch(ready: false)
            self?.mainWindow.showSettings(page)
        }
        abandonCapture(tellCore: true, problem: problem.message)
    }

    private func forward(_ frame: SampledAudioFrame, generation: Int) {
        guard generation == captureGeneration, capturing, model.core.source == .microphone
        else {
            return
        }
        if let systemDictationAudio {
            systemDictationAudio.microphone(frame)
        } else {
            if dictating { dictationArchive.append(frame.bytes, id: dictation.id) }
            if dictating, astraCaptureID == dictation.id {
                if let lunaDictation {
                    lunaDictation.append(frame.bytes)
                } else {
                    astraReview.append(frame.bytes, id: dictation.id)
                }
            }
            client.sendAudio(frame.bytes)
        }
    }

    func stopSystemDictationAudio(deliverTail: Bool) {
        let audio = systemDictationAudio
        systemDictationAudio = nil
        audio?.stop(deliverTail: deliverTail)
    }

    /// Session state for the crash sentinel and App resource samples while a capture runs.
    private func captureStateChanged(_ capturing: Bool) {
        sentinel.update(state: capturing ? "capturing" : "idle")
        resourceSampling?.cancel()
        resourceSampling = nil
        guard capturing else { return }
        let log = runtimeLog!
        resourceSampling = Task {
            var sampler = ResourceSampler()
            _ = sampler.sample()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                let sample = sampler.sample()
                var values: [String: LogValue] = ["rss_mb": .double(sample.rssMB)]
                if let cpu = sample.cpuPercent { values["cpu_pct"] = .double(cpu) }
                log.record(.resourceSampled, values)
            }
        }
    }

    /// `discard`: a cancelled dictation or spoken task, whose words the core drops.
    func stopCapture(tellCore: Bool, discard: Bool = false) {
        let releasedAt = ContinuousClock.now
        hotkey.captureEnded()
        if discard || !tellCore {
            dictationArchive.cancel()
            cancelAstraReview()
        }
        if tellCore, !discard, let systemDictationAudio, !systemDictationAudio.isRecording {
            abandonCapture(
                tellCore: true,
                problem: AppText(
                    "系统音频尚未开始录制，请确认录音权限后重新开始语音输入",
                    "System audio hadn't started. Check recording permission and start dictation again."),
                discard: true)
            return
        }
        if dictating, capturing {
            if dictation.phase == .listening {
                let reviewing =
                    astraCaptureID == dictation.id && model.codexConnected && AppPreferences.proofreadingEnabled()
                dictation.finishing(subscriptionPolish: lunaDictation != nil, reviewing: reviewing)
            }
            if dictation.phase == .finishing { awaitDictationEnd() }
        }
        stopSystemDictationAudio(deliverTail: tellCore && !discard)
        captureGeneration += 1
        awaitingHandoffWake = false
        holdOnTaskStart = nil
        // A start the core never confirmed must not be credited to a capture joined later.
        if capturing { captureStateChanged(false) }
        setCapturing(false)
        captureAudio?.stop()
        captureAudio = nil
        captureOrigin = nil
        let localTarget = localVocabularyTarget
        localVocabularyTarget = nil
        updateIdleReplyInput()
        if tellCore {
            model.requestedCaptureStop()
            if !discard, dictating, astraCaptureID == dictation.id {
                if let lunaDictation {
                    if lunaDictation.deliversVocabulary {
                        let id = dictation.id
                        lunaDictation.seal(releasedAt: releasedAt, includeSaved: localTarget?.id == id) {
                            [weak self, weak lunaDictation] terms, saved in
                            guard let self else { return }
                            let authorized =
                                lunaDictation != nil && self.lunaDictation === lunaDictation
                                && self.astraCaptureID == id && AppPreferences.mayExtractVisibleBody()
                            self.finishVocabulary(
                                id: id, context: authorized ? terms : [], saved: authorized ? saved : [])
                        }
                        return
                    }
                    lunaDictation.seal(releasedAt: releasedAt)
                } else if privateDictationID != dictation.id, AppPreferences.mayExtractVisibleBody() {
                    let id = dictation.id
                    astraReview.seal(
                        id: id, dictionary: proofreadingDictionary, includeSaved: localTarget?.id == id
                    ) { [weak self] terms, saved in
                        self?.finishVocabulary(id: id, context: terms, saved: saved)
                    }
                    return
                } else {
                    astraReview.seal(id: dictation.id)
                }
            }
            if !discard, dictating, let localTarget, localTarget.id == dictation.id,
                privateDictationID != dictation.id, proofreadingDictionary.hasEnabledTerms
            {
                let id = localTarget.id
                proofreadingDictionary.localSpellings(at: localTarget.origin) { [weak self] saved in
                    self?.finishVocabulary(id: id, context: [], saved: saved)
                }
                return
            }
            client.send(discard ? .dictationDiscard : .captureStop)
        }
    }

    private func finishVocabulary(id: String, context: [String], saved: [String]) {
        // A late focus callback still owes the helper its scoped stop. Keep the
        // spellings out of that message if the user already cancelled or moved on.
        let current = dictation.id == id && dictation.phase == .finishing
        if current, astraCaptureID == id { astraReview.contextTrace?.firstPass(context) }
        client.send(.dictationStop(id: id, vocabulary: current ? context : [], savedVocabulary: current ? saved : []))
    }

    private func abandonCapture(tellCore: Bool, problem: AppText?, discard: Bool = false) {
        dictationArchive.cancel()
        cancelAstraReview()
        if dictating {
            dictationAttempt?.finish(.captureFailed)
            dictation.hide()
            removeEscapeMonitor()
        }
        stopCapture(tellCore: tellCore, discard: discard)
        captureProblem = problem
        refreshProblem()
    }
}
