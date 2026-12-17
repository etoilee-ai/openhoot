import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

extension AppController {
    func connectVoiceSession() {
        ChatGPTPlan.shared.prepareAtLaunch()
        ChatGPTPlan.shared.onDisconnect = { [weak self] in self?.endVoice() }
        voice.onNotice = { [weak self] in self?.model.inform($0) }
        voiceHarness.onModelWaiting = { [weak self] waiting in
            self?.model.voiceThinking = waiting
        }
        voiceHarness.ask = { [weak self] question in
            guard let self, let provider = self.connectors.computerUse else { return nil }
            return await self.connectorActions.ask(question, connector: provider.id)
        }
        voiceHarness.cards.onState = { [weak self] id, state in
            guard let self, self.visibleReview == id else { return }
            self.connectorActions.replyState = state
        }
        voiceHarness.cards.onDecision = { [weak self] id, decision, heard in
            guard let self, self.visibleReview == id, self.voice.ready, !self.voice.muted,
                !self.voice.lost, !self.voice.speaking
            else { return }
            self.connectorActions.handle(decision, heard: heard, for: id)
        }
    }

    func startVoice(generation: Int, origin: CaptureOrigin) {
        guard let id = voice.id, let mic = voice.captureID else { return }
        computerUsePresence.setVoiceSessionActive(true)
        voiceHarness.begin(id)
        ChatGPTPlan.shared.prepareForVoice()
        client.send(.voiceSessionStart(id: id, captureID: mic))
        if holdOnTaskStart == true {
            voiceHeld = true
            client.send(.voiceSessionHold(captureID: mic, held: true))
        }
        holdOnTaskStart = nil
        installEscapeMonitor()
        if !startSounded { sounds.play(.wake) }
        startSounded = false
        startVoiceFrames(generation: generation, captureID: mic, origin: origin)
    }

    func followVoice(_ state: CoreState) {
        guard let id = voice.id else { return }
        guard let live = state.voiceSession, live.id == id else {
            // A provisional dictation can finish just before the new capture is acknowledged.
            if coreAcknowledgedCapture || voice.muted || state.error != nil {
                endVoice(tellCore: state.voiceSession?.id == id)
            }
            return
        }
        if live.muted, !voice.muted, coreAcknowledgedCapture {
            closeVoiceMicrophone()
        }
        let changingMic = live.captureID != voice.state?.captureID
        guard voice.accept(live) else { return }
        voiceHarness.update(live)
        if changingMic, visibleReview != nil { updateReplyCard() }
        if !live.muted, state.isCapturing { coreAcknowledgedCapture = true }
        updateDesktopControl()
    }

    func releaseVoiceHold() {
        voiceHeld = false
        if let mic = voice.captureID { client.send(.voiceSessionHold(captureID: mic, held: false)) }
    }

    @objc func toggleVoiceMute() {
        guard let id = voice.id, !voice.lost else { return }
        if let mic = voice.captureID {
            voiceHarness.clearScreen()
            closeVoiceMicrophone()
            client.send(.voiceSessionMute(id: id, captureID: mic))
        } else {
            resumeVoiceCapture()
        }
    }

    func resumeVoiceCapture(origin: CaptureOrigin? = nil) {
        guard voice.ready, voice.muted, !voice.lost, model.connected, captureAudio == nil, !hasActiveDictation,
            !needsMicrophoneSettings(), !lacksSpeechModel(), !lacksVoiceModel()
        else { return }
        startCapture(origin: origin)
    }

    private func closeVoiceMicrophone() {
        stopVoiceFrames()
        voiceHeld = false
        voice.mute()
        voiceHarness.cards.present(nil, card: nil, captureID: nil)
        stopCapture(tellCore: false, discard: true)
    }

    @objc func endVoiceFromMenu() { endVoice() }

    func endVoice(tellCore: Bool = true) {
        guard let id = voice.id else { return }
        voiceHarness.end()
        model.voiceThinking = false
        computerUsePresence.invalidateActions()
        if !hasActiveDictation { shortcutGesture.cancelPending() }
        if captureAudio != nil && !dictating {
            closeVoiceMicrophone()
        } else {
            stopVoiceFrames()
        }
        if tellCore { client.send(.voiceSessionEnd(id: id)) }
        computerUsePresence.setVoiceSessionActive(false)
        voice.close()
        updateDesktopControl()
        if !hasActiveDictation { removeEscapeMonitor() }
        updateIdleReplyInput()
        if tellCore { sounds.play(.end) }
    }

    private func stopVoiceFrames() {
        voiceFrames?.cancel()
        voiceFrames = nil
        voiceHarness.scenes.stop()
        voiceHarness.clearScreen()
        computerUsePresence.discardVoicePicture()
        voice.sharing = false
        model.watchScreen(false)
    }

    /// Sample locally during speech and active Dev work. Never queue missed
    /// captures. Only the current task can decide whether a frame goes to inference.
    private func startVoiceFrames(generation: Int, captureID: String, origin: CaptureOrigin) {
        stopVoiceFrames()
        voiceFrames = Task { @MainActor [weak self] in
            guard let self else { return }
            @MainActor func active() -> Bool {
                !Task.isCancelled && self.captureGeneration == generation && self.voice.captureID == captureID
                    && self.capturing && self.model.connected
            }
            let connection = self.connectors.voiceGeneration
            @MainActor func allowed() -> Bool {
                active() && self.voice.ready && !self.voice.lost && connection != nil
                    && self.connectors.voiceGeneration == connection && self.voice.state?.replyCardID == nil
                    && self.visibleReview == nil
            }
            self.voiceHarness.clearScreen()
            let scenes = self.voiceHarness.scenes
            if self.voiceHarness.liveScenes {
                scenes.start { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            }
            var initial = true
            var cadence = VoiceFrameCadence()
            var next = ContinuousClock.now
            var lastReading: ContinuousClock.Instant?
            var lastWindow: TaskScreenReader.SampleWindow?
            while active() {
                let speaking = self.voice.speaking
                let busy =
                    scenes.running
                    && (self.voice.state?.working == true || (self.voice.state?.pending ?? 0) > 0)
                guard allowed(), initial || speaking || busy || scenes.requested else {
                    if self.voice.sharing,
                        !allowed() || lastReading.map({ ContinuousClock.now - $0 >= .seconds(4) }) == true
                    {
                        self.computerUsePresence.discardVoicePicture()
                        self.voiceHarness.sample(nil, image: nil, time: Date())
                        self.voice.sharing = false
                        self.model.watchScreen(false)
                        lastWindow = nil
                    }
                    cadence = VoiceFrameCadence()
                    next = .now
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if scenes.focus(pid) {
                    self.computerUsePresence.discardVoicePicture()
                    self.voiceHarness.clearScreen()
                    lastWindow = nil
                    next = .now
                }
                let start = ContinuousClock.now
                if scenes.awaitingStability, let lastReading {
                    next = min(next, lastReading + .milliseconds(85))
                }
                if !scenes.requested, start < next {
                    try? await Task.sleep(for: min(next - start, .milliseconds(40)))
                    continue
                }
                let epoch = scenes.epoch
                let source = initial && (!scenes.running || origin.pid == pid) ? origin : CaptureOrigin.current()
                initial = false
                var time = Date()
                var observation: (TaskScreen, Data?)?
                var window: TaskScreenReader.SampleWindow?
                @MainActor func current() -> Bool {
                    allowed() && scenes.epoch == epoch
                        && source.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
                }
                await TaskScreenReader.send(
                    from: source, live: true, presence: self.computerUsePresence,
                    stageScene: scenes.running && (busy || speaking || scenes.requested), onWindow: { window = $0 },
                    onCapture: { time = $0 }, active: current
                ) { observation = ($0, $1) }
                if scenes.running, observation == nil, let pid = source.pid, current() {
                    time = Date()
                    observation = await TaskScreenReader.voiceOverview(pid: pid)
                }
                guard active() else { return }
                guard current() else {
                    if scenes.epoch == epoch {
                        self.voiceHarness.sample(nil, image: nil, time: time)
                        self.computerUsePresence.discardVoicePicture()
                    }
                    next = .now
                    continue
                }
                if let (screen, image) = observation {
                    let changed = window != lastWindow
                    if screen.liveView == nil, changed || !scenes.running || speaking {
                        self.computerUsePresence.discardVoicePicture()
                    }
                    self.voiceHarness.sample(
                        screen, image: image, time: time, pid: source.pid, window: window, resetBurst: changed)
                    lastWindow = window
                    lastReading = start
                } else {
                    self.computerUsePresence.discardVoicePicture()
                    self.voiceHarness.sample(nil, image: nil, time: time)
                    lastWindow = nil
                }
                self.voice.sharing = observation != nil
                self.model.watchScreen(observation != nil)
                let interval = cadence.interval(after: observation == nil ? nil : self.voiceHarness.screenVersion)
                next = start + (scenes.running ? min(interval, .milliseconds(speaking ? 200 : 350)) : interval)
            }
        }
    }
}
