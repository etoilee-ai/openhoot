import AppKit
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
        guard model.connected, !lacksSpeechModel(), !lacksAgent() else {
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
        guard !mainWindow.showsOnboarding, !capturing, captureAudio == nil, meetings.session?.isLive != true else {
            return
        }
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
        dictationSpoken = nil
        privateDictationID = nil
        clearCaptureProblem()
        refreshProblem()
        startCapture(dictation: true, origin: origin)
    }

    /// The tap or ✓ that ends dictation, with the end sound a spoken task ends with: the text
    /// follows with the last words.
    func finishDictation() {
        guard capturing, dictating else { return }
        sounds.play(.end)
        stopCapture(tellCore: true)
    }

    /// Invalidate the permission callback without sending a stop for a capture that never started.
    func cancelPendingCapture() {
        guard !capturing, captureAudio != nil else { return }
        shortcutGesture.cancelPending()
        if dictating { dismissDictation() }
        stopCapture(tellCore: false)
    }

    /// Discard an interrupted shortcut or a failed handoff to a spoken task.
    func cancelDictation() {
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
        discardInlineDictation()
        dictationArchive.cancel()
        dictationRecordings.cancel()
        cancelAstraReview()
        dictationDeadline?.cancel()
        dictationDeadline = nil
        dictation.hide()
        removeEscapeMonitor()
    }

    func discardInlineDictation() {
        guard let draft = inlineDictation else { return }
        inlineDictation = nil
        inlineCleanup.discard(draft)
    }

    /// Already delivered text can finish learning across subsequent dictations.
    /// Only revocation, disconnect or termination cancels the entire set.
    func cancelDictionaryLearning() {
        for request in pendingDictionaryLearning.values { request.cancel() }
        pendingDictionaryLearning.removeAll()
    }

    private func keepDictionaryTerms(_ learning: DictionaryLearning, draft: String, id: String) {
        pendingDictionaryLearning[id] = learning
        learning.keep(draft, in: proofreadingDictionary) { [weak self] in
            self?.pendingDictionaryLearning[id] = nil
        }
    }

    func cancelAstraReview(newRecording: Bool = false) {
        guard let id = astraCaptureID else { return }
        astraCaptureID = nil
        reviewDraftPID = nil
        astraReview.cancel(id: id)
        corrections.dismiss(newRecording: newRecording)
    }

    func dictationHeard(_ value: DictationTranscript) {
        // Only the dictation the capsule shows: never one cancelled before, nor in a spoken task.
        guard dictation.owns(value) else { return }
        if let prefix = value.reviewPrefix {
            guard value.id == dictation.id, astraCaptureID == dictation.id, dictation.phase == .listening,
                privateDictationID == nil, model.codexConnected, AppPreferences.mayExtractVisibleBody()
            else { return }
            astraReview.stagePrefix(prefix, id: dictation.id, dictionary: proofreadingDictionary) { [weak self] in
                self?.model.codexConnected == true && self?.astraCaptureID == value.id
                    && AppPreferences.parallelProofreadingRequested()
            }
            return
        }
        dictation.heard(value)
        guard value.ended || value.polishing else {
            if let inlineDictation, dictation.phase == .listening, !value.failed {
                if AppPreferences.inlineDictationEnabled {
                    inlineDictation.preview(dictation.liveCaption ?? "")
                } else {
                    inlineDictation.stopUpdating()
                }
            }
            return
        }
        inlineDictation?.stopUpdating()
        let sensitive = privateDictationID == value.id
        if value.polishing, !value.ended, !value.failed, !sensitive { dictationSpoken = (dictation.id, value.text) }
        let cloud =
            astraCaptureID == dictation.id && !sensitive
            && AppPreferences.proofreadingEnabled()
        guard value.ended else {
            if cloud, !value.failed, value.unconfirmed.isEmpty {
                astraReview.stageDraft(value.text, id: dictation.id)
            }
            awaitDictationEnd(raw: value)
            return
        }
        dictationDeadline?.cancel()
        dictationDeadline = nil
        if value.failed || !value.unconfirmed.isEmpty {
            dictationArchive.cancel()
            dictationRecordings.cancel()
        } else {
            dictationArchive.finish(id: dictation.id)
        }
        deliverDraft(value, sensitive: sensitive, cloud: cloud)
    }

    private func deliverDraft(
        _ value: DictationTranscript, sensitive: Bool, cloud: Bool
    ) {
        removeEscapeMonitor()
        let attempt = dictationAttempt
        func finish(_ outcome: UsageEvent.DictationOutcome) {
            attempt?.finish(
                outcome, recognitionMS: value.recognitionMS, polishMS: value.polishMS, polishFailed: value.polishFailed)
        }
        if value.failed {
            discardInlineDictation()
            cancelAstraReview()
            finish(.recognitionFailed)
            return dictation.show(.failed)
        }
        // Unknown fields can have a deferred capture. Detected secure fields never have one.
        let deferredReview =
            astraCaptureID == value.id && sensitive
            && dictation.canReviewDeferredDraft(value)
            && AppPreferences.proofreadingEnabled()
        let review =
            dictation.canReview(
                value, enabled: cloud, sensitive: sensitive,
                hasLunaDraft: astraReview.hasLunaDraft(id: dictation.id))
        guard let text = dictation.takeTextForInsertion(value) else {
            discardInlineDictation()
            cancelAstraReview()
            finish(.empty)
            return dictation.hide()
        }
        // The capsule remains in its current activity through the paste and clipboard check.
        let id = dictation.id
        let heard = dictationSpoken?.id == id ? dictationSpoken?.text : nil
        dictationSpoken = nil
        let recording = sensitive ? nil : dictationRecordings.finish(id: id)
        let stoppedAt = dictation.stoppedAt ?? Date()
        let spoken = dictation.speakingTime(at: stoppedAt)
        dictationAttempt = nil
        if cloud, AppPreferences.mayExtractVisibleBody() {
            let decision: String
            if review {
                decision = value.reviewRisk?.shouldReview == true ? "withFallback" : "needsReferral"
            } else if value.reviewRisk != nil {
                decision = "ineligible"
            } else {
                decision = "unscored"
            }
            InputDiagnostics.record("context", "localCheck=\(decision)")
        }
        let trace = astraCaptureID == id ? astraReview.contextTrace : nil
        trace?.draftReady(text, polishMS: value.polishMS, polishFailed: value.polishFailed)
        if !review && !deferredReview { cancelAstraReview() }
        let ownDraftPID = reviewDraftPID
        let inline = inlineDictation
        inlineDictation = nil
        Task { [weak self] in
            let (outcome, editor, bundleID) = await TextInsertion.insert(
                text, sensitive: sensitive, review: review, ownDraftPID: ownDraftPID, inline: inline)
            if !sensitive, !outcome.concealed {
                switch outcome {
                case .inserted, .pasteSent:
                    finish(.inserted)
                case .unconfirmedPaste: finish(.unconfirmed)
                case .copied: finish(.copied)
                case .copyFailed: finish(.copyFailed)
                case .copiedPrivately: break
                }
            }
            if let trace, !sensitive, !outcome.concealed, outcome.countsAsDelivery,
                self?.dictation.id == id, AppPreferences.mayExtractVisibleBody()
            {
                trace.status(
                    review ? (editor == nil ? "noEditor" : "verifying") : "notReviewed")
                self?.contextDiagnostics.delivered(trace)
            }
            self?.dictationTyped(
                text, outcome, spoken: spoken, stoppedAt: stoppedAt, app: bundleID, id: id,
                sensitive: sensitive, editor: editor, final: value, heard: heard, recording: recording)
        }
    }

    private func dictationTyped(
        _ text: String, _ outcome: TextInsertion.Outcome, spoken: TimeInterval, stoppedAt: Date,
        app: String?, id: String, sensitive: Bool, editor: DictationEditor?, final: DictationTranscript,
        heard: String?, recording: DictationRecordings.Clip?
    ) {
        if privateDictationID == id { privateDictationID = nil }
        var delivery: OpenHootInsights.Delivery?
        if outcome.countsAsDelivery, !sensitive, !outcome.concealed {
            openHootInputTally.record(text, spoken: spoken)
            delivery = openHootInsights.record(text, spoken: spoken, app: app, at: stoppedAt)
        }
        // Private dictations stay out of OpenHoot History.
        if !outcome.concealed, !sensitive {
            openHootInputHistory.record(
                text, id: id, at: stoppedAt, countsAsDictation: outcome.countsAsDelivery, spoken: heard, app: app,
                seconds: spoken)
            if let recording { keep(recording) }
        }
        // A later paste must never attach to a different recording.
        guard dictation.id == id, dictation.phase == .finishing else {
            if astraCaptureID == id { cancelAstraReview() }
            return
        }
        switch outcome {
        case .inserted, .pasteSent:
            let privateDelivery = sensitive || outcome.concealed
            // A concealed paste is eligible only through our own monitored keyboard editor.
            if astraCaptureID == id, let editor, !privateDelivery || editor.usesKeyboardVerification {
                dictation.waitForReview(id: id)
                return reviewInsertion(
                    text, id: id, editor: editor, final: final, sensitive: sensitive, privateDelivery: privateDelivery,
                    delivery: delivery)
            }
            if !privateDelivery, astraCaptureID == id, AppPreferences.mayExtractVisibleBody() {
                InputDiagnostics.record("context", "noEditor")
            }
            if final.polishFailed { dictation.show(.polishFailed) } else { dictation.hide() }
        case .unconfirmedPaste: dictation.show(.pasteUnconfirmed)
        case .copied, .copiedPrivately: dictation.show(.copied)
        case .copyFailed: dictation.show(.deliveryFailed)
        }
        cancelAstraReview()
    }

    private func reviewInsertion(
        _ text: String, id: String, editor: DictationEditor, final: DictationTranscript,
        sensitive: Bool, privateDelivery: Bool, delivery: OpenHootInsights.Delivery?
    ) {
        // A newly concealed paste must drop all ordinary context. An originally unknown field
        // may have its own one-use window snapshot, gated by keyboard verification below.
        if privateDelivery && !sensitive { astraReview.discardContext() }
        let trace = astraReview.contextTrace
        let parallel = astraReview.usingParallelReview
        let learning: DictionaryLearning? =
            privateDelivery || !AppPreferences.mayExtractVisibleBody()
            ? nil
            : DictionaryLearning(enabled: { [weak self] in
                self?.coreConnected == true && self?.model.codexConnected == true
                    && AppPreferences.mayExtractVisibleBody()
            })
        corrections.begin(
            id: id, original: text, editor: editor,
            astra: { [weak self] in
                guard let self, self.astraCaptureID == id, self.dictation.id == id, !Task.isCancelled else {
                    return .init(failure: .unavailable)
                }
                // The controller validated the paste. It checks the exact draft again
                // before editing. The intervening model turns need no live editor.
                return await self.astraReview.finish(
                    id: id, text: text, risk: final.reviewRisk,
                    transcript: sensitive ? final.text : final.reviewTranscript,
                    dictionary: privateDelivery ? nil : self.proofreadingDictionary, learning: learning,
                    permitted: { [weak self] in
                        self?.model.codexConnected == true
                    })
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
                self?.dictation.reviewStatus(status, id: id, parallel: parallel)
                trace?.status(status.rawValue)
                if privateDelivery {
                    InputDiagnostics.traceReview(status.rawValue)
                    return
                }
                guard self?.dictation.id == id, self?.astraCaptureID == id,
                    status != .checking, status != .interrupted, status != .newRecording
                else { return }
                InputDiagnostics.record("review", "result=\(status.rawValue)")
            },
            didKeep: { [weak self] retainedDraft in
                guard let self, self.astraCaptureID == id, let learning else { return }
                trace?.editorText(retainedDraft)
                keepDictionaryTerms(learning, draft: retainedDraft, id: id)
            },
            didUndo: { [weak self] in
                guard let self else { return }
                learning?.undo(in: self.proofreadingDictionary)
            },
            didChange: { [weak self] previous, revised in
                guard !privateDelivery else { return }
                trace?.editorText(revised)
                guard let self, self.openHootInputHistory.revise(id: id, from: previous, to: revised),
                    let delivery
                else { return }
                let delta = OpenHootInputTally.count(revised) - OpenHootInputTally.count(previous)
                self.openHootInsights.revise(delivery, by: delta)
                self.openHootInputTally.adjustWords(by: delta)
            })
    }

    /// Saves the recording beside its dictation, unless the dictation was deleted first.
    private func keep(_ clip: DictationRecordings.Clip) {
        Task { [weak self] in
            guard let self else { return }
            guard await dictationRecordings.save(clip).value else {
                return model.inform(AppText("录音没能保存到这台 Mac", "Couldn't save the recording on this Mac"))
            }
            if !openHootInputHistory.attachRecording(id: clip.id) { try? dictationRecordings.remove(id: clip.id) }
        }
    }

    /// Asks first when a shorter time would delete something now.
    func chooseRetention(_ retention: RecordingRetention) {
        guard retention != openHootInputHistory.retention else { return }
        guard !openHootInputHistory.loses(to: retention) else {
            recordActions.dialog = .shortenRetention(retention)
            return
        }
        applyRetention(retention)
    }

    func applyRetention(_ retention: RecordingRetention) {
        UserDefaults.standard.set(retention.rawValue, forKey: AppPreferences.recordingRetentionKey)
        openHootInputHistory.retain(retention)
        dictationRecordings.expire(keptFor: retention.recordings)
    }

    /// The recording goes first: a dictation stays listed while its recording cannot be removed.
    func deleteDictation(_ id: String) {
        do {
            try dictationRecordings.remove(id: id)
            openHootInputHistory.delete(id: id)
        } catch {
            model.inform(AppText("录音没能删除，请重试", "Couldn't delete the recording. Try again."))
        }
    }

    /// The bug report form on GitHub, with versions only. The person writes and submits it.
    func openProblemReport() {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
            let chip = "Apple silicon"
        #else
            let chip = "Intel"
        #endif
        var form = URLComponents(string: "https://github.com/etoilee-ai/openhoot/issues/new")
        form?.queryItems = [
            .init(name: "template", value: "bug_report.yml"),
            .init(
                name: "environment",
                value:
                    "\(appUpdates.updates.currentVersion), macOS \(system.majorVersion).\(system.minorVersion), \(chip)"
            ),
        ]
        if let url = form?.url { NSWorkspace.shared.open(url) }
    }

    /// The counts behind Insights, with the same care for an unreadable file as History.
    func loadOpenHootInsights() -> OpenHootInsights {
        let file = OpenHootInputHistoryFile(home: openHootHome, name: "insights")
        var days: [String: OpenHootInsights.Day]?
        var setAsideError: Error?
        do {
            if let data = try file.read() { days = try OpenHootInsights.decode(data) }
        } catch {
            do { try file.setAside() } catch { setAsideError = error }
        }
        var told = false
        let save: (Data) throws -> Void = { [weak self] data in
            do {
                if let setAsideError { throw setAsideError }
                try file.write(data)
            } catch {
                if !told {
                    told = true
                    self?.model.inform(
                        AppText("统计没能保存到这台 Mac", "Couldn't save Insights on this Mac"))
                }
                throw error
            }
        }
        return days.map { OpenHootInsights(days: $0, save: save) }
            ?? OpenHootInsights(history: openHootInputHistory.items, save: save)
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
        let retention = AppPreferences.recordingRetention()
        let history = OpenHootInputHistory(items: items, retention: retention) { [weak self] data in
            if writable, (try? file.write(data)) != nil { return }
            guard !told else { return }
            told = true
            self?.model.inform(
                AppText("语音记录没能保存到这台 Mac", "Couldn't save History on this Mac"))
        }
        dictationRecordings.expire(keptFor: retention.recordings)
        openHootInputExpiry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60 * 60))
                guard !Task.isCancelled, let self else { return }
                self.openHootInputHistory.expire()
                self.dictationRecordings.expire(keptFor: self.openHootInputHistory.retention.recordings)
                self.openHootInsights.expireApps()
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
            self.discardInlineDictation()
            self.dictationArchive.cancel()
            self.dictationRecordings.cancel()
            self.cancelAstraReview()
            self.removeEscapeMonitor()
            if self.dictation.kind == .input,
                self.dictation.phase == .listening || self.dictation.phase == .finishing
            {
                self.dictationAttempt?.finish(.timeout)
                self.dictation.show(.failed)
            }
        }
    }
}
