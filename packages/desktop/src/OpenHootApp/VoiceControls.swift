import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

extension AppController {
    func connectVoiceSession() {
        ChatGPTPlan.shared.restore()
        ChatGPTPlan.shared.onDisconnect = { [weak self] in self?.endVoice() }
        voice.onNotice = { [weak self] in self?.model.inform($0) }
        voice.onReview = { [weak self] in
            guard let self, let provider = self.connectors.computerUse, provider.activeGeneration != nil else {
                return false
            }
            return await self.connectorActions.confirm(
                .init(
                    title: L10n.text("允许本次会话", "Allow for this session"),
                    detail: L10n.text(
                        "允许 OpenHoot 在本次语音会话中点击、输入和打开应用？会话结束后授权失效。敏感操作、坐标手势和批量操作仍会单独确认。",
                        "Allow OpenHoot to click, type and open apps until this voice session ends? Sensitive actions, gestures and batches still require confirmation."
                    )),
                connector: provider.id) == .approved
        }
        voice.onControl = { [weak self] request, allow in
            guard let self, let id = self.voice.id else { return }
            let granted = allow && self.connectors.voiceGeneration != nil
            self.client.send(.voiceSessionControl(id: id, requestID: request, allow: granted))
        }
    }

    func startVoice(generation: Int, origin: CaptureOrigin) {
        guard let id = voice.id, let mic = voice.captureID else { return }
        voiceHarness.begin(id)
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
        guard voice.accept(live) else { return }
        voiceHarness.update(live)
        if !live.muted, state.isCapturing { coreAcknowledgedCapture = true }
        updateDesktopControl()
    }

    func releaseVoiceHold() {
        voiceHeld = false
        if let mic = voice.captureID { client.send(.voiceSessionHold(captureID: mic, held: false)) }
    }

    /// Hand off the last words immediately, preserving the ongoing task. Explicit
    /// mute discards an unfinished phrase and Esc ends the whole conversation.
    @objc func finishVoiceCapture() {
        guard let id = voice.id, let mic = voice.captureID else { return }
        closeVoiceMicrophone()
        client.send(.voiceSessionFinish(id: id, captureID: mic))
        sounds.play(.end)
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
        stopCapture(tellCore: false, discard: true)
    }

    @objc func endVoiceFromMenu() { endVoice() }

    func endVoice(tellCore: Bool = true) {
        guard let id = voice.id else { return }
        voiceHarness.end()
        computerUsePresence.invalidateActions()
        if !hasActiveDictation { shortcutGesture.cancelPending() }
        if captureAudio != nil && !dictating {
            closeVoiceMicrophone()
        } else {
            stopVoiceFrames()
        }
        if tellCore { client.send(.voiceSessionEnd(id: id)) }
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
            @MainActor func allowed() -> Bool {
                active() && self.voice.ready && self.connectors.voiceGeneration != nil
            }
            self.voiceHarness.clearScreen()
            @MainActor func send(_ screen: TaskScreen?, _ image: Data?, _ time: Date) {
                if screen?.liveView == nil { self.computerUsePresence.discardVoicePicture() }
                self.voiceHarness.sample(screen, image: image, time: time)
                self.voice.sharing = screen != nil
                self.model.watchScreen(screen != nil)
            }
            var initial = true
            var lastReading: ContinuousClock.Instant?
            while active() {
                guard allowed(), initial || self.voice.speaking else {
                    if self.voice.sharing,
                        !allowed() || lastReading.map({ ContinuousClock.now - $0 >= .seconds(4) }) == true
                    {
                        send(nil, nil, Date())
                    }
                    try? await Task.sleep(for: .milliseconds(80))
                    continue
                }
                let source = initial ? origin : CaptureOrigin.current()
                initial = false
                let time = Date()
                let next = ContinuousClock.now + .milliseconds(400)
                var observation: (TaskScreen, Data?)?
                await TaskScreenReader.send(
                    from: source, live: true, presence: self.computerUsePresence, active: allowed
                ) { observation = ($0, $1) }
                guard active() else { return }
                if let (screen, image) = observation, allowed() {
                    send(screen, image, time)
                    lastReading = .now
                } else {
                    send(nil, nil, time)
                }
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }
}
