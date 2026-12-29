import AppKit
import Carbon.HIToolbox
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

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
        // A second tap still belongs to the first while macOS asks for microphone access.
        let listening: ShortcutGesture.Listening? =
            captureAudio == nil ? nil : (dictating ? .openHootInput : .openHootTask)
        guard
            let (use, origin) = shortcutGesture.use(
                press, listening: listening, trigger: trigger, current: { CaptureOrigin.current() })
        else { return }
        switch use {
        case .startOpenHootInput:
            if let origin { beginDictation(origin: origin) }
        case .startOpenHootTask:
            if !capturing { toggleCapture(origin: origin ?? .current(pid: nil)) }
            if press == .held { holdOpenHootTask() }
        case .upgradeToOpenHootTask: upgradeToOpenHootTask()
        case .hold:
            // Held, a spoken task listens through its pauses until the shortcut is released.
            holdOpenHootTask()
        case .finish:
            // A release can also arrive while microphone authorization or startup is pending.
            if trigger == .sharedTaskSingle, press == .up(long: true, alone: true),
                holdOnTaskStart == true
            {
                holdOnTaskStart = false
                return
            }
            guard capturing else { return cancelPendingCapture() }
            if dictating { finishDictation() } else { toggleCapture() }
        case .discard:
            // A click on the capsule belongs to its buttons. The recording then goes on until the
            // next press.
            if PanelClick.joinedShortcut() { return }
            // The press was part of something else, a symbol typed with ⌥ or an ⌥-click.
            guard capturing else { return cancelPendingCapture() }
            if dictating { discardDictation() } else { cancelOpenHootTask(silently: true) }
        }
    }

    /// The second press of a double press: the dictation the first one started becomes a voice
    /// task, and the words of that first moment are dropped with it, so nothing is typed.
    private func upgradeToOpenHootTask() {
        guard dictating, let audio = captureAudio else { return }
        clearCaptureProblem()
        refreshProblem()
        guard model.connected, !lacksSpeechModel(), !lacksAgent() else {
            discardDictation()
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
        guard !mainWindow.showsOnboarding, !capturing, captureAudio == nil else { return }
        guard model.captureControl != .stopAttached else { return }
        // The previous text is still coming (the core may be polishing it): a new bar now would
        // drop it.
        guard !dictation.awaitsText else { return }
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
        privateDictationID = nil
        passwordDictationID = nil
        systemAudioDictationID = nil
        forgetDictation()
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

    /// Esc or ✕. Whether Esc meant the capsule.
    @discardableResult
    func dismissCapsule() -> Bool {
        let phase = dictation.phase
        if phase == .changed {
            dictation.hide()
        } else if dictation.kind == .task {
            cancelOpenHootTask()
        } else {
            cancelDictation()
        }
        return dictation.phase != phase
    }

    /// Nothing is typed. For a moment Undo can bring the dictation back, so the helper goes on to
    /// the final text as if it had ended.
    private func cancelDictation() {
        // The helper drops a recording it has not confirmed, and one that waits for system audio.
        let finishes = !capturing || (coreAcknowledgedCapture && systemDictationAudio?.isRecording != false)
        switch dictation.cancelStep(finishes: finishes) {
        case .none: return
        case .discard: discardDictation()
        case .drop: dictation.hide()
        case .keep:
            shortcutGesture.cancelPending()
            dictationDeadline?.cancel()
            dictationDeadline = nil
            // First, so the stop waits for nothing.
            dictation.cancel()
            if capturing { stopCapture(tellCore: true) }
        }
    }

    /// The text goes to the field with the keyboard focus now, with the privacy decided at the start.
    func undoCancel() {
        guard let events = dictation.undoCancel() else { return }
        installEscapeMonitor()
        awaitDictationEnd(raw: recognizedDictation?.id == dictation.id ? recognizedDictation : nil)
        for event in events { dictationHeard(event) }
    }

    /// The time for Undo is over, or something else took the capsule.
    func giveUpCanceledDictation(_ id: String) {
        // Only useful while the helper still works on it.
        client.send(.cancelFinishingDictation(id: id))
        dictationAttempt?.finish(.cancelled)
        cancelAstraReview()
        forgetDictation()
    }

    /// Nothing is typed and nothing shows.
    private func discardDictation() {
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
        cancelAstraReview()
        dictationDeadline?.cancel()
        dictationDeadline = nil
        forgetDictation()
        dictation.hide()
        removeEscapeMonitor()
    }

    /// Nothing was delivered, so the first transcript and the sound leave memory.
    private func forgetDictation() {
        recognizedDictation = nil
        dictationRecording = nil
    }

    func cancelAstraReview(newRecording: Bool = false) {
        guard let id = astraCaptureID else { return }
        astraCaptureID = nil
        reviewDraftPID = nil
        astraReview.cancel(id: id)
        corrections.dismiss(newRecording: newRecording)
    }

    func dictationHeard(_ value: DictationTranscript) {
        if dictation.hold(value) { return }
        // Only the dictation the capsule shows: never one cancelled before, nor in a spoken task.
        guard dictation.owns(value) else { return }
        dictation.heard(value)
        guard value.ended || value.polishing else { return }
        let sensitive = privateDictationID == value.id
        let cloud =
            astraCaptureID == dictation.id && !sensitive
            && AppPreferences.proofreadingEnabled()
        guard value.ended else {
            recognizedDictation = value
            if cloud, !value.failed, value.unconfirmed.isEmpty {
                astraReview.stageDraft(value.text, id: dictation.id)
            }
            awaitDictationEnd(raw: value)
            return
        }
        dictationDeadline?.cancel()
        dictationDeadline = nil
        removeEscapeMonitor()
        let attempt = dictationAttempt
        func finish(_ outcome: UsageEvent.DictationOutcome) {
            attempt?.finish(
                outcome, recognitionMS: value.recognitionMS, polishMS: value.polishMS, polishFailed: value.polishFailed)
        }
        if value.failed {
            cancelAstraReview()
            forgetDictation()
            finish(.recognitionFailed)
            return dictation.show(.failed)
        }
        // The dictionary has the last word on spelling, after recognition and polish. A password is
        // typed as it was spoken.
        var corrected = value
        if passwordDictationID != value.id { corrected.text = dictationDictionary.correct(value.text) }
        let privateReview =
            astraCaptureID == value.id && sensitive && dictation.flaggedInsertion(corrected)
            && AppPreferences.proofreadingEnabled()
        let review = dictation.canReview(corrected, enabled: cloud, sensitive: sensitive)
        guard let text = dictation.takeTextForInsertion(corrected) else {
            cancelAstraReview()
            forgetDictation()
            finish(.empty)
            return dictation.hide()
        }
        // Keep the capsule visible until the paste shortcut and clipboard check finish.
        let id = dictation.id
        let spoken = dictation.speakingTime()
        dictationAttempt = nil
        if !review && !privateReview { cancelAstraReview() }
        let ownDraftPID = reviewDraftPID
        let words = (recognizedDictation?.id == id ? recognizedDictation?.text : nil) ?? value.text
        let recognized = words.trimmingCharacters(in: .whitespacesAndNewlines)
        recognizedDictation = nil
        let mayOffer =
            !sensitive && systemAudioDictationID != id && !value.polishFailed
            && DictationOffer.possible(spoken: recognized, typed: text)
        // Long texts take a while to compare, which must not hold up the paste.
        let comparison = mayOffer ? Task.detached { DictationOffer(spoken: recognized, typed: text) } : nil
        let uncorrected = value.text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { [weak self] in
            // The keyboard can have gone to a password field since the start.
            if text != uncorrected, await CaptureOrigin.current().privacy == .sensitive {
                self?.cancelAstraReview()
                let (outcome, _) = await TextInsertion.insert(uncorrected, sensitive: true, review: false)
                self?.dictationTyped(
                    uncorrected, outcome, spoken: spoken, recognized: recognized, app: nil, id: id,
                    sensitive: true, editor: nil, final: value, comparison: nil)
                return
            }
            let app = Self.frontApp()
            let (outcome, editor) = await TextInsertion.insert(
                text, sensitive: sensitive, review: review, keepsEditor: mayOffer, ownDraftPID: ownDraftPID)
            if !sensitive, !outcome.concealed {
                switch outcome {
                case .inserted, .pasteSent: finish(.inserted)
                case .unconfirmedPaste: finish(.unconfirmed)
                case .copied: finish(.copied)
                case .copyFailed: finish(.copyFailed)
                case .copiedPrivately: break
                }
            }
            self?.dictationTyped(
                text, outcome, spoken: spoken, recognized: recognized, app: app, id: id,
                sensitive: sensitive, editor: editor, final: corrected, comparison: comparison)
        }
    }

    private func dictationTyped(
        _ text: String, _ outcome: TextInsertion.Outcome, spoken: TimeInterval, recognized: String,
        app: DictationApp?, id: String, sensitive: Bool, editor: DictationEditor?, final: DictationTranscript,
        comparison: Task<DictationOffer?, Never>?
    ) {
        if privateDictationID == id { privateDictationID = nil }
        if outcome.countsAsDelivery, !sensitive, !outcome.concealed {
            openHootInputTally.record(text, spoken: spoken)
            dictationUsage.record(text, seconds: spoken, app: app)
        }
        // Private dictations stay out of OpenHoot History, and their sound never reaches the disk.
        if !outcome.concealed, !sensitive {
            openHootInputHistory.record(text, id: id, spoken: recognized, seconds: spoken, app: app)
            saveDictationRecording(id: id)
        } else if dictationRecording?.id == id {
            dictationRecording = nil
        }
        // A later paste must never attach to a different recording.
        guard dictation.id == id, dictation.phase == .finishing else {
            if astraCaptureID == id { cancelAstraReview() }
            return
        }
        switch outcome {
        case .inserted, .pasteSent:
            let privateDelivery = sensitive || outcome.concealed
            if astraCaptureID == id, let editor,
                !privateDelivery || editor.usesKeyboardVerification
            {
                dictation.waitForReview(id: id)
                return reviewInsertion(
                    text, id: id, editor: editor, final: final, sensitive: sensitive, privateDelivery: privateDelivery)
            }
            if !privateDelivery, let comparison {
                offerChanges(
                    comparison, restore: DictationRestore(id: id, typed: text, spoken: recognized, editor: editor))
            } else {
                dictation.delivered(.typed, polishFailed: final.polishFailed)
            }
        case .unconfirmedPaste: dictation.delivered(.unconfirmed)
        case .copied, .copiedPrivately: dictation.delivered(.copied)
        case .copyFailed: dictation.delivered(.failed)
        }
        cancelAstraReview()
    }

    /// After a paste that changed a lot, the capsule offers a look at what changed instead of the tick.
    /// The comparison never holds up the next recording, and a slow one not even the tick.
    private func offerChanges(_ comparison: Task<DictationOffer?, Never>, restore: DictationRestore) {
        dictation.place(id: restore.id)
        let tick = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, dictation.id == restore.id, dictation.phase == .finishing
            else { return }
            dictation.delivered(.typed)
        }
        Task { [weak self] in
            let offer = await comparison.value
            let ready = offer == nil ? false : await restore.ready()
            tick.cancel()
            guard let self, dictation.id == restore.id, [.finishing, .pasted, .hidden].contains(dictation.phase)
            else { return }
            guard offer != nil else {
                if dictation.phase == .finishing { dictation.delivered(.typed) }
                return
            }
            dictation.delivered(.typed, offer: offer, restorable: ready)
            dictationRestore = restore
            installEscapeMonitor()
            restore.watch { [weak self] in
                // The key can also be the shortcut that has just begun the next recording.
                guard let self, dictation.id == restore.id, dictation.phase == .changed else { return }
                dictation.restorable = false
                // Esc is the editor's again, unless it still has the open card to close.
                if !dictation.changesOpen { removeEscapeMonitor() }
            }
        }
    }

    /// Replaces the typed text with the recognised words, in History too. If the field no longer
    /// takes them, they go to the clipboard.
    func useAsSpoken() {
        guard dictation.restorable, let restore = dictationRestore else { return }
        dictation.restorable = false
        Task { [weak self] in
            let result = await restore.replace()
            guard let self else { return }
            if result == .restored {
                openHootInputHistory.revise(id: restore.id, from: restore.typed, to: restore.spoken)
            }
            // The person closed the card or began to speak again.
            guard dictation.id == restore.id, dictation.phase == .changed else { return }
            if result == .restored { return dictation.delivered(.typed) }
            guard TextPasteboard.copy(restore.spoken) else { return dictation.delivered(.failed) }
            if result == .unconfirmed { dictation.delivered(.unconfirmed) } else { dictation.showRestoreFailed() }
        }
    }

    func stopOfferingChanges() {
        dictationRestore?.stop()
        dictationRestore = nil
    }

    private func reviewInsertion(
        _ text: String, id: String, editor: DictationEditor, final: DictationTranscript,
        sensitive: Bool, privateDelivery: Bool
    ) {
        corrections.begin(
            id: id, original: text, editor: editor,
            astra: { [weak self] in
                guard let self, self.astraCaptureID == id, self.dictation.id == id, !Task.isCancelled else {
                    return .init(failure: .unavailable)
                }
                let review = await self.astraReview.finish(
                    id: id, text: text, risk: final.reviewRisk,
                    transcript: sensitive ? final.text : final.reviewTranscript,
                    permitted: { [weak self] in
                        self?.model.codexConnected == true && (editor.reviewOwnDraft?() ?? true)
                    })
                return review.corrected(by: self.dictationDictionary.correct)
            },
            cancelAstra: { [weak self] in
                guard let self, self.astraCaptureID == id else { return }
                self.astraCaptureID = nil
                self.reviewDraftPID = nil
                self.astraReview.cancel(id: id)
            },
            autoReplace: { [weak self] in
                self?.astraCaptureID == id && self?.dictation.id == id && AppPreferences.autoReplaceAstra()
            },
            status: { [weak self] status in
                self?.dictation.reviewStatus(status, id: id)
                if privateDelivery {
                    InputDiagnostics.traceReview(status.rawValue)
                    return
                }
                guard self?.dictation.id == id, self?.astraCaptureID == id,
                    status != .checking, status != .interrupted, status != .newRecording
                else { return }
                InputDiagnostics.record("review", "result=\(status.rawValue)")
            },
            didChange: { [weak self] previous, revised in
                guard !privateDelivery else { return }
                self?.openHootInputHistory.revise(id: id, from: previous, to: revised)
            })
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
            self.cancelAstraReview()
            self.forgetDictation()
            self.removeEscapeMonitor()
            if self.dictation.kind == .input,
                self.dictation.phase == .listening || self.dictation.phase == .finishing
            {
                self.dictationAttempt?.finish(.timeout)
                self.dictation.show(.failed)
            }
        }
    }

    func installEscapeMonitor() {
        guard escapeMonitors.isEmpty else { return }
        let others = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // A key held a little long is still one press, not a second one that gives up Undo.
            guard event.keyCode == UInt16(kVK_Escape), !event.isARepeat else { return }
            MainActor.assumeIsolated { _ = self?.dismissCapsule() }
        }
        // The global monitor never sees keys pressed in OpenHoot. There the capsule comes first.
        let own = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return event }
            if event.isARepeat { return MainActor.assumeIsolated { self?.dictation.visible == true } ? nil : event }
            return MainActor.assumeIsolated { self?.dismissCapsule() == true } ? nil : event
        }
        escapeMonitors = [others, own].compactMap { $0 }
    }

    func removeEscapeMonitor() {
        for monitor in escapeMonitors { NSEvent.removeMonitor(monitor) }
        escapeMonitors = []
    }
}
