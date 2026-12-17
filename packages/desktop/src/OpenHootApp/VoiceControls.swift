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
        computerUsePresence.discardVoicePicture()
        voice.sharing = false
        model.watchScreen(false)
    }

    /// Read once on entry, then sample only while local VAD hears speech. Wait for each
    /// read to finish and skip missed intervals. Keep the samples in this process.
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
            @MainActor func send(_ screen: TaskScreen?, _ image: Data?, _ time: Date) {
                if screen?.liveView == nil { self.computerUsePresence.discardVoicePicture() }
                self.voiceHarness.sample(screen, image: image, time: time)
                self.voice.sharing = screen != nil
                self.model.watchScreen(screen != nil)
            }
            var initial = true
            var cadence = VoiceFrameCadence()
            var next = ContinuousClock.now
            var lastReading: ContinuousClock.Instant?
            var lastWindow: TaskScreenReader.SampleWindow?
            while active() {
                guard allowed(), initial || self.voice.speaking else {
                    if self.voice.sharing,
                        !allowed() || lastReading.map({ ContinuousClock.now - $0 >= .seconds(4) }) == true
                    {
                        send(nil, nil, Date())
                        lastWindow = nil
                    }
                    // The next utterance should never inherit a slow idle cadence.
                    cadence = VoiceFrameCadence()
                    next = .now
                    try? await Task.sleep(for: .milliseconds(80))
                    continue
                }
                let start = ContinuousClock.now
                if start < next {
                    try? await Task.sleep(for: min(next - start, .milliseconds(80)))
                    continue
                }
                let source = initial ? origin : CaptureOrigin.current()
                initial = false
                let time = Date()
                var observation: (TaskScreen, Data?)?
                var window: TaskScreenReader.SampleWindow?
                await TaskScreenReader.send(
                    from: source, live: true, presence: self.computerUsePresence,
                    onWindow: { window = $0 }, active: allowed
                ) { observation = ($0, $1) }
                guard active() else { return }
                if let (screen, image) = observation, allowed() {
                    if window != lastWindow { self.voiceHarness.clearScreen() }
                    lastWindow = window
                    send(screen, image, time)
                    lastReading = start
                    next = start + cadence.interval(after: self.voiceHarness.screenVersion)
                } else {
                    send(nil, nil, time)
                    lastWindow = nil
                    next = start + cadence.interval(after: nil)
                }
            }
        }
    }
}
