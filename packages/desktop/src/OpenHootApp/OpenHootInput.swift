import AppKit
import Carbon.HIToolbox
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation

/// Handles shortcut gestures, dictation and text delivery to the focused App.
extension AppController {

    // MARK: Capture

    /// A second press on the shared shortcut promotes a live dictation to a spoken task.
    func shortcutPressed(_ press: ShortcutPress, trigger: ShortcutGesture.Trigger) {
        if mainWindow.blocksCapture(press, trigger: trigger) {
            shortcutGesture.cancelPending()
            if !capturing, captureAudio == nil, let practice = mainWindow.practiceToggle(press, trigger: trigger) {
                togglePractice(practice)
            }
            return
        }
        guard
            let (use, origin) = shortcutGesture.use(
                press, hasCapture: captureAudio != nil, dictating: dictating, trigger: trigger,
                current: { CaptureOrigin.current() })
        else { return }
        switch use {
        case .startOpenHootInput:
            if let origin { beginDictation(origin: origin) }
        case .startOpenHootTask:
            if !capturing { toggleCapture(trigger: .shortcut, origin: origin ?? .current(pid: nil)) }
            if press == .held { holdOpenHootTask() }
        case .upgradeToOpenHootTask: upgradeToOpenHootTask()
        case .hold:
            // Held, a spoken task listens through its pauses until the shortcut is released.
            holdOpenHootTask()
        case .endVoiceSession:
            if voice.open {
                endVoice()
            } else {
                // The tap can beat microphone authorization. Retire its callback too.
                cancelPendingCapture()
            }
        case .finish:
            if dictating {
                guard capturing else { return cancelPendingCapture() }
                finishDictation()
            } else if voiceHeld {
                releaseVoiceHold()
            } else if holdOnTaskStart == true {
                holdOnTaskStart = false
            }
        case .discard:
            // The press was part of something else, a symbol typed with ⌥ or an ⌥-click.
            guard capturing else { return cancelPendingCapture() }
            if dictating { cancelDictation() } else { cancelOpenHootTask() }
        }
    }

    /// The second press of a double press: the dictation the first one started becomes a voice
    /// task, and the words of that first moment are dropped with it, so nothing is typed.
    private func upgradeToOpenHootTask() {
        guard dictating, let audio = captureAudio else { return }
        clearCaptureProblem()
        refreshProblem()
        guard model.connected, !voice.lost, !lacksSpeechModel(), !lacksVoiceModel() else {
            cancelDictation()
            return
        }
        dismissDictation()
        if !capturing {
            // Authorization is still pending. Its callback will start the task with the
            // original destination. Nothing has reached the helper yet.
            dictating = false
            holdOnTaskStart = false
            return
        }
        audio.suspendFrames()
        client.send(.dictationDiscard)
        startCapture(continuing: audio)
        // The first press sounded dictation's start; the second adds the rest of the wake now,
        // so the two read as one start (owner 2026-12-04).
        guard capturing else { return }
        startSounded = true
        sounds.play(.taskFromInput)
    }

    // MARK: Dictation

    /// Starts dictation: the bar at the bottom, the microphone, transcription only. It sounds
    /// at once (owner 2026-12-04), without waiting to see whether a second tap follows.
    @objc(menuDictation) func startDictation() {
        beginDictation(origin: nil)
    }

    private func beginDictation(origin: CaptureOrigin?) {
        guard voice.allowsDictation(alongside: model.core.voiceSession),
            !mainWindow.showsOnboarding, !capturing, captureAudio == nil
        else { return }
        guard model.captureControl != .stopAttached else { return }
        // The previous text is still coming (the core may be polishing it): a new bar now would
        // drop it.
        guard dictation.phase != .finishing else { return }
        guard !needsMicrophoneSettings(), !lacksSpeechModel(forDictation: true) else { return }
        guard model.connected else {
            connectionProblem =
                connectionProblem ?? AppText("还没连上核心，正在重试", "Connecting to the core. Retrying.")
            return refreshProblem()
        }
        if UserDefaults.standard.bool(forKey: AppPreferences.dictationSystemAudioKey),
            model.core.supportsSystemAudioDictation != true
        {
            captureProblem = AppText(
                "如需在语音输入时录制系统音频，请重新启动 OpenHoot", "Reopen OpenHoot to use system audio in dictation.")
            return refreshProblem()
        }
        sounds.play(.inputStart)
        dictationRecognitionTimeout = speechModels.dictation.liveTextSpeed == .finalOnly ? .seconds(120) : .seconds(15)
        dictation.begin()
        dictationAttempt = nil
        sensitiveDictation = nil
        clearCaptureProblem()
        refreshProblem()
        installEscapeMonitor()
        startCapture(dictation: true, origin: origin)
    }

    /// The tap or ✓ that ends dictation, with the end sound a spoken task ends with: the text
    /// follows with the last words.
    func finishDictation() {
        guard capturing, dictating else { return }
        sounds.play(.end)
        dictation.finishing()
        stopCapture(tellCore: true)
    }

    /// Invalidate the permission callback without sending a stop for a capture that never started.
    func cancelPendingCapture() {
        guard !capturing, captureAudio != nil else { return }
        shortcutGesture.cancelPending()
        if dictating { dismissDictation() }
        stopCapture(tellCore: false)
    }

    /// Esc: nothing is typed.
    private func cancelDictation() {
        guard dictation.kind == .input, dictating || dictation.phase == .finishing else { return }
        shortcutGesture.cancelPending()
        if !capturing, captureAudio != nil { return cancelPendingCapture() }
        if !capturing { client.send(.cancelFinishingDictation(id: dictation.id)) }
        dictationAttempt?.finish(.cancelled)
        dismissDictation()
        // The core drops its words instead of finishing and polishing what will not be typed.
        if capturing, dictating { stopCapture(tellCore: true, discard: true) }
    }

    private func dismissDictation() {
        dictationDeadline?.cancel()
        dictationDeadline = nil
        dictation.hide()
        removeEscapeMonitor()
    }

    func dictationHeard(_ value: DictationTranscript) {
        // Only the dictation the capsule shows: never one cancelled before, nor in a spoken task.
        guard dictation.owns(value) else { return }
        guard value.ended else {
            dictation.heard(value)
            if value.polishing { awaitDictationEnd(raw: value) }
            return
        }
        dictationDeadline?.cancel()
        dictationDeadline = nil
        removeEscapeMonitor()
        dictation.heard(value)
        let attempt = dictationAttempt
        func finish(_ outcome: UsageEvent.DictationOutcome) {
            attempt?.finish(
                outcome, recognitionMS: value.recognitionMS, polishMS: value.polishMS, polishFailed: value.polishFailed)
        }
        if value.failed {
            finish(.recognitionFailed)
            return dictation.show(.failed)
        }
        if value.polishFailed {
            model.inform(
                AppText("润色未完成的段落已保留原文", "Kept the original wording for paragraphs that couldn’t be polished."))
        }
        // Nothing heard: the capsule just leaves.
        guard let text = dictation.takeTextForInsertion(value) else {
            finish(.empty)
            return dictation.hide()
        }
        // Keep the capsule visible while the receiving app reads the pasteboard.
        let id = value.id
        let spoken = dictation.speakingTime()
        dictationAttempt = nil
        let sensitive = sensitiveDictation == id
        Task { [weak self] in
            let outcome = await TextInsertion.insert(text, sensitive: sensitive)
            if !sensitive, !outcome.concealed {
                switch outcome {
                case .inserted: finish(.inserted)
                case .unconfirmedPaste: finish(.unconfirmed)
                case .copied: finish(.copied)
                case .copyFailed: finish(.copyFailed)
                case .copiedPrivately: break
                }
            }
            self?.dictationTyped(text, outcome, spoken: spoken, id: id, sensitive: sensitive)
        }
    }

    private func dictationTyped(
        _ text: String, _ outcome: TextInsertion.Outcome, spoken: TimeInterval, id: String?, sensitive: Bool
    ) {
        if sensitiveDictation == id { sensitiveDictation = nil }
        if outcome.deliveryConfirmed, !sensitive, !outcome.concealed {
            openHootInputTally.record(text, spoken: spoken)
        }
        // Words said at a password field or under secure input are not kept.
        if !outcome.concealed, !sensitive, let id {
            openHootInputHistory.record(text, id: id)
        }
        // A spoken task may have taken the capsule meanwhile.
        guard dictation.id == id, dictation.phase == .finishing else { return }
        switch outcome {
        // The words appearing where the person types are the confirmation (owner 2026-12-02).
        case .inserted: dictation.hide()
        case .unconfirmedPaste: dictation.show(.pasteUnconfirmed)
        case .copied, .copiedPrivately: dictation.show(.copied)
        case .copyFailed: dictation.show(.deliveryFailed)
        }
    }

    /// An unreadable file is set aside rather than overwritten; one that can't be set aside is
    /// never written over. A failed save is said once on the island, and the dictation stays
    /// listed until OpenHoot quits.
    func loadOpenHootInputHistory() -> OpenHootInputHistory {
        let file = OpenHootInputHistoryFile(home: openHootHome)
        var items: [OpenHootInputHistory.Item] = []
        var writable = true
        do {
            if let data = try file.read() { items = try OpenHootInputHistory.decode(data) }
        } catch {
            do { try file.setAside() } catch { writable = false }
        }
        var told = false
        let history = OpenHootInputHistory(items: items) { [weak self] data in
            if writable, (try? file.write(data)) != nil { return }
            guard !told else { return }
            told = true
            self?.model.inform(
                AppText("语音记录没能保存到这台 Mac", "Couldn't save History on this Mac"))
        }
        openHootInputExpiry = Task { [weak history] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60 * 60))
                history?.expire()
            }
        }
        return history
    }

    /// Once recognition is complete, even a lost final polish event can deliver the original text.
    func awaitDictationEnd(raw: DictationTranscript? = nil) {
        let timeout: Duration = raw == nil ? dictationRecognitionTimeout : .seconds(35)
        dictationDeadline?.cancel()
        dictationDeadline = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            if var raw {
                raw.ended = true
                raw.polishing = false
                raw.polishFailed = true
                self.dictationHeard(raw)
                return
            }
            self.dictationDeadline = nil
            self.removeEscapeMonitor()
            if self.dictation.kind == .input,
                self.dictation.phase == .listening || self.dictation.phase == .finishing
            {
                self.dictationAttempt?.finish(.timeout)
                self.dictation.show(.failed)
            }
        }
    }

    var hasActiveDictation: Bool {
        dictating && dictation.kind == .input && (captureAudio != nil || dictation.phase == .finishing)
    }

    private func cancelCurrentCapture() {
        if hasActiveDictation {
            cancelDictation()
        } else {
            cancelOpenHootTask()
        }
    }

    func installEscapeMonitor() {
        if voice.open, voiceLocalEscape == nil {
            voiceLocalEscape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == UInt16(kVK_Escape), !ComputerUseKeyOrigin.isOwnEscape(event.cgEvent),
                    let self, self.voice.open
                else { return event }
                self.cancelCurrentCapture()
                return nil
            }
        }
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape), !ComputerUseKeyOrigin.isOwnEscape(event.cgEvent) else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cancelCurrentCapture()
            }
        }
    }

    func removeEscapeMonitor() {
        defer { updateDesktopControl() }
        // Esc remains available after a dictation ends inside a muted conversation.
        guard !voice.open else { return }
        if let voiceLocalEscape { NSEvent.removeMonitor(voiceLocalEscape) }
        voiceLocalEscape = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }
}
