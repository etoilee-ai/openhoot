import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

/// Starts, drains and finishes a capture on the main actor, including its final transcript.
extension CoreEngine {

    private func makeRun(owner: UUID, kind: CaptureKind, detector: any TaskDetecting) -> CaptureRun {
        CaptureRun(
            owner: owner, kind: kind, detector: detector,
            telemetry: CaptureTelemetry(telemetry, runID: RequestTrace.runID)
        ) { run in
            DetectionWorkflow(
                config: config, detector: detector, ledger: ledger,
                cancellationEvidence: cancellationEvidence,
                taskContexts: { [weak self, weak run] in
                    guard let self, let run else { return [] }
                    // A spoken task is the person talking to OpenHoot about anything on the live list:
                    // what an earlier spoken task started, running or ended, is what a follow-up
                    // ("所以是密码错了？", "那个别做了") refers to.
                    guard run.openHootTask else { return [] }
                    let noted = Set(
                        self.ledger.tasks.filter { $0.status == "done" }
                            .sorted {
                                ($0.finishedAt ?? $0.startedAt, $0.seq) > ($1.finishedAt ?? $1.startedAt, $1.seq)
                            }
                            .prefix(Self.openHootTaskResultNotes).map(\.id))
                    return self.context.rows(meetingID: run.captureID, including: self.ledger.tasks).map {
                        noted.contains($0.id) ? $0 : $0.withoutResultNote
                    }
                },
                transcriptChanged: { [weak self, weak run] in
                    guard let self, let run else { return }
                    self.saveTranscriptContext(run, force: false)
                    self.emitTranscript(run)
                },
                errorChanged: { [weak self, weak run] error in
                    guard let self, let run else { return }
                    if run === self.active {
                        self.detectorError = error
                        self.publishState()
                    } else {
                        // Success of a finishing capture must not clear the newer capture's error.
                        self.reportPrevious(error)
                    }
                },
                heard: { [weak self, weak run] id in
                    guard let self, let run, run === self.active else { return }
                    let finishing = self.finishing.compactMap { $0.detection.openHootTaskID }
                    let pending = self.executions.pendingDispatchWakes.union(finishing)
                    self.diagnosticVersion &+= 1
                    self.clients.wake(
                        id: id, pending: pending.sorted(), owner: run.owner, captureID: run.clientCaptureID)
                },
                typed: { [weak self, weak run] wakeID, text in
                    // Only the App that started the spoken task types its input, also when the
                    // final detection answers after a newer capture started.
                    guard let self, let run, !self.closing else { return }
                    self.traceOpenHootTask(
                        "openhoot-task-input", wakeID: wakeID, run: run, ["textLength": text.count])
                    self.clients[run.owner]?(.openHootTaskInput(wakeID: wakeID, text: text))
                },
                wakeChanged: { [weak self, weak run] in
                    guard let self, let run, run === self.active else { return }
                    self.publishState()
                },
                listeningEnded: { [weak self, weak run] in
                    // A spoken task ends when its request is dispatched or the person goes quiet,
                    // as a wake does; the person finished, so the reason is theirs.
                    guard let self, let run, run === self.active, run.capturing else { return }
                    self.stopCapture(reason: "user")
                },
                saveScreenImage: { [weak self] image, id, revision in
                    guard let self else { return nil }
                    return self.taskRepository.saveOptionalScreenImage(
                        image, taskID: id, revision: revision, log: self.telemetry.log)
                },
                effects: { [weak self] in self?.handle($0, timing: $1, wakeID: $2) })
        }
    }

    package func audio(id: UUID, data: Data) {
        guard let run = active, run.owner == id, run.capturing, data.count.isMultiple(of: 2 * run.audioChannels) else {
            return
        }
        // Audio-only counters refresh on the diagnostics heartbeat. Invalidating every PCM chunk
        // would repeatedly encode the growing transcript even when there is no new text or event.
        diagnostics.audio(data.count / run.audioChannels)
        run.telemetry.audio(data, channels: run.audioChannels)
        run.stream?.push(data)
    }

    /// A spoken task listens to everything said as one request to OpenHoot and dispatches it as the
    /// person's own; dictation only transcribes, for the App to type.
    func startCapture(
        owner: UUID, kind: CaptureKind, clientCaptureID: String? = nil,
        sensitive: Bool = false, systemAudio: Bool = false, astraReview: Bool = false, localRiskOnly: Bool = false,
        rawOnly: Bool = false, earlyReview: Bool = false
    ) {
        guard active?.capturing != true, !closing, clients[owner] != nil else { return }
        if finishing.contains(where: { $0.detector === liveDetector }) {
            do { liveDetector = try makeDetector() } catch {
                captureIssue = CaptureProblem(
                    active: CoreProblem(
                        "capture.detector_unavailable", text: "任务识别未能准备，请检查安装后重新开始采集"))
                publishState()
                return
            }
        }
        let run = makeRun(owner: owner, kind: kind, detector: liveDetector)
        if kind == .dictation, !systemAudio, clientCaptureID != nil {
            run.allowsLocalSavedVocabulary =
                clientCaptureID?.isEmpty == false && !sensitive && !localRiskOnly && !astraReview
            if sensitive && localRiskOnly { run.wordRisk = .localOnly }
            run.rawOnly = rawOnly && !sensitive && clientCaptureID?.isEmpty == false
            if !sensitive && astraReview && !run.rawOnly { run.wordRisk = .astra }
            // A raw capture can opt into prefixes without requesting a score.
            run.earlyReview =
                earlyReview && !localRiskOnly && clientCaptureID?.isEmpty == false
                && (run.astraReview || (run.rawOnly && !astraReview))
        }
        let stream: any TranscriptionStream
        do {
            if kind == .dictation, let capture = try dictationFactory?(sensitive, systemAudio, run.rawOnly) {
                stream = capture.stream
                if !run.rawOnly { run.polish = capture.polish }
            } else {
                guard !systemAudio else {
                    throw CoreFailure("System audio dictation requires a local transcription model.")
                }
                stream = try RequestTrace.$captureID.withValue(run.captureID) { try makeStream(run.captureID) }
                if kind == .dictation && !run.rawOnly { run.polish = polishDictation }
                if kind == .openHootTask {
                    stream.requireEndpointPause(milliseconds: WakeAcknowledgement.requestPause)
                }
            }
        } catch {
            captureIssue = CaptureProblem(
                active: CoreProblem.of(error).map {
                    CoreProblem($0.code, $0.params, text: error.localizedDescription)
                } ?? CoreProblem("speech.local_failed", text: error.localizedDescription))
            publishState()
            return
        }
        for run in finishing { run.detection.superseded = true }
        archiveFinishedTasks(afterPreviousCapture: true)
        run.detector.onRecovery = { [weak self, weak run] message in
            guard let self, let run, run === self.active, run.capturing, !self.closing else {
                return
            }
            if self.detectorError != message {
                self.detectorError = message
                self.publishState()
            }
        }
        run.detection.reset(captureID: run.captureID)
        run.audioChannels = systemAudio ? 2 : 1
        run.clientCaptureID = clientCaptureID
        run.sensitive = kind == .dictation && sensitive
        if run.wordRisk != .none { stream.requestWordRisk() }
        active = run
        // Listening starts with the capture: the App sounds and shows it as after a call by name.
        if kind == .openHootTask {
            run.detection.beginOpenHootTask()
            run.detection.openHootTaskScreen = pendingScreen
            if pendingHold { run.detection.holdOpenHootTask() }
        }
        pendingScreen = nil
        pendingHold = false
        stopSpeechReview(unavailable: true)
        journalCapture(run, event: "capture-start")
        diagnostics.resetCapture()
        ledger.transcriptRestarted()
        transcript = nil
        captureIssue = nil
        previousCaptureError = nil
        saveTranscriptContext(run)
        run.telemetry.started(captureID: run.captureID)
        wakeups.checkpoint(.captureStarted)
        run.stream = stream
        if run.earlyReview, let clientCaptureID {
            stream.requestReviewPrefixes { [weak self, weak run] words, endSample in
                guard let self, let run, run === self.active, run.phase == .on, !self.closing,
                    endSample > 0, !run.discarded
                else { return }
                let prefix = DictationText.format(words)
                guard !prefix.isEmpty else { return }
                var update = DictationTranscript(text: "", id: clientCaptureID)
                update.reviewPrefix = .init(text: prefix, endSample: endSample)
                self.clients[run.owner]?(.dictation(update))
            }
        }
        stream.onTokens = { [weak self, weak run] tokens in
            guard let self, let run, run.phase != .off, !self.closing else { return }
            if run === self.active { self.diagnostics.tokens() }
            run.transcript.accept(tokens)
            run.detection.accept(tokens)
        }
        stream.onReady = { [weak self, weak run] in
            guard let self, let run, run === self.active, !self.closing else { return }
            guard run.phase == .starting else { return }
            run.phase = .on
            self.journalCapture(run, event: "capture-ready")
            run.detection.capture = "on"
            self.publishState()
        }
        stream.onFailure = { [weak self, weak run] problem in
            guard let self, let run, run === self.active, run.capturing, !self.closing else {
                return
            }
            self.captureIssue = problem
            self.publishState()
            self.stopCapture(failed: true, reason: "failure")
        }
        publishState()
        stream.start()
        guard run === active, run.capturing, !closing else {
            stream.close()
            return
        }
        run.timer = Task { [weak self, weak run] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let run, !Task.isCancelled, run === self.active, run.capturing,
                    !self.closing
                else {
                    return
                }
                run.detection.tick()
                run.telemetry.tick { Self.bufferedMS(run) }
                if nowMS() - run.lastDiagnosticAt >= 5000 {
                    self.journalCapture(run, event: "capture-health")
                }
                let previous = self.context.error
                self.context.flushTranscripts()
                if previous != self.context.error { self.publishState() }
            }
        }
    }

    private static func bufferedMS(_ run: CaptureRun) -> Double {
        let bytes = run.stream?.diagnostics["bufferedBytes"] as? Int ?? 0
        return Double(bytes) / Double(32 * run.audioChannels)
    }

    static func logStopped(_ run: CaptureRun, reason: String) {
        run.telemetry.stopped(reason: reason, bufferedMS: bufferedMS(run))
    }

    /// Stopping detaches the capture at once; its transcript tail and final detection
    /// finish in the background and never hold up the next capture.
    /// What a spoken task came to, with the screen its detection saw: local diagnostics for input
    /// tasks (docs/design/core/behavior.md, 输入任务). Lengths, never the selected or typed text.
    private func traceOpenHootTask(
        _ name: String, wakeID: String, run: CaptureRun, _ fields: [String: Any]
    ) {
        var payload = fields.merging(["wakeID": wakeID]) { a, _ in a }
        if let screen = run.detection.openHootTaskScreen?.screen {
            payload["screen"] = Self.traced(screen)
        }
        RequestTrace.record(
            home: config.home, environment: config.environment, name: name, payload: payload)
    }

    /// The focused element's kind and states only (`webarea`, `editable`): its label and value
    /// can be the person's text.
    static func traced(_ screen: TaskScreen) -> [String: Any] {
        let words = screen.focused.map(TaskScreen.words(of:)) ?? []
        return [
            "app": screen.bundleID ?? screen.app, "focusedKind": words.first ?? NSNull(),
            "focusedStates": words.dropFirst().joined(separator: ","),
            "selectionLength": screen.selection?.count ?? 0,
        ]
    }

    func stopCapture(failed: Bool = false, reason: String) {
        guard let run = active, run.capturing else { return }
        run.telemetry.stopReason = reason
        run.phase = .stopping
        run.detection.beginStopping()
        run.timer?.cancel()
        run.timer = nil
        finishing.append(run)
        publishState()
        Task { await finish(run, failed: failed) }
    }

    func finish(_ run: CaptureRun, failed: Bool) async {
        // The last run stays visible after it ends. Its captured model only belongs to the recording.
        defer { run.polish = nil }
        var failed = failed
        var complete = !failed && !run.discarded
        if let stream = run.stream {
            if failed || run.discarded {
                stream.close()
            } else if let failure = await stream.stop() {
                complete = false
                failed = !failure.allowsPartialResult
                if run === active {
                    captureIssue = failure
                } else {
                    reportPrevious(failure.active)
                }
            }
        }
        Self.logStopped(run, reason: run.telemetry.stopReason ?? "user")
        telemetry.flush()
        guard !closing else { return }
        journalCapture(
            run, event: "capture-stopped", error: failed ? "Capture failed" : nil)
        let recognitionTime = run.stream?.recognitionTime
        let reviewStream = run.wordRisk != .none && complete ? run.stream : nil
        run.stream = nil
        finishTranscript(run, publish: true)
        if !failed, run.openHootTask {
            // Only a submitted spoken task reaches intent detection.
            await run.detection.drain()
        }
        guard !closing else { return }
        if run.kind == .dictation {
            var value = Self.dictated(run, ended: true, failed: failed)
            if !run.discarded, !run.sensitive, let recognitionTime {
                value.recognitionMS = Int(recognitionTime / .milliseconds(1))
            }
            if run.discarded {
                value.text = ""
            } else if !failed {
                if !run.sensitive, !value.text.isEmpty, run.astraReview || run.polish != nil {
                    // Token positions belong to the formatted first pass, even when local
                    // polish changes the wording or drops a paragraph before insertion.
                    let recognition = value.text
                    var raw = DictationTranscript(text: DictationText.format(recognition), id: value.id)
                    raw.polishing = true
                    raw.recognitionMS = value.recognitionMS
                    if run.astraReview || run.usedDictationVocabulary {
                        clients[run.owner]?(.dictation(raw))
                    } else {
                        broadcast(.dictation(raw))
                    }
                    let risk = reviewStream?.wordReviewRisk(for: raw.text)
                    if let polish = run.polish {
                        await finishPolish(run, value: &value, polish: polish)
                    }
                    // The owner may have discarded this capture while the polisher ran.
                    if !run.discarded, !value.text.isEmpty, let risk {
                        value.reviewRisk = risk
                        if risk.shouldReview { value.reviewTranscript = recognition }
                    }
                }
                value.text = DictationText.format(value.text)
                value.rawOnly = run.rawOnly && complete && !value.text.isEmpty
                if run.wordRisk == .localOnly, !value.text.isEmpty {
                    value.reviewRisk = reviewStream?.wordReviewRisk(for: value.text)
                }
            }
            guard !closing else { return }
            deliverDictation(value, for: run)
        }
        if !failed { run.detection.dispatchUnplacedRequest() }
        if !failed, let outcome = run.detection.openHootTaskOutcome {
            traceOpenHootTask(
                "openhoot-task-ended", wakeID: outcome.id, run: run, ["dispatched": outcome.dispatched]
            )
            broadcast(.openHootTaskEnded(wakeID: outcome.id, dispatched: outcome.dispatched))
        }
        run.detection.endCapture()
        run.phase = .off
        finishing.removeAll { $0 === run }
        // A newer capture owns the live state; this one only had its own records to finish.
        guard run === active else {
            archiveFinishedTasks(afterPreviousCapture: true)
            return
        }
        archiveFinishedTasks()
        publishState()
    }

    private func finishPolish(
        _ run: CaptureRun, value: inout DictationTranscript, polish: @escaping PolishDictation
    ) async {
        let assembler = run.detection.assembler
        let paragraphs = assembler.hasDictationParagraphs ? assembler.sentences : [Speech(text: value.text)]
        let task = Task { await Self.polish(paragraphs, using: polish) }
        run.polishing = task
        // Keep the complete raw update usable even when a long recording has many turns.
        let deadline = Task {
            try await Task.sleep(for: .seconds(30))
            task.cancel()
        }
        let result = await task.value
        (value.text, value.polishFailed) = (result.text, result.failed)
        if !run.discarded, let elapsed = result.elapsed {
            value.polishMS = Int(elapsed / .milliseconds(1))
        }
        deadline.cancel()
        run.polishing = nil
        if run.discarded {
            value.text = ""
            value.recognitionMS = nil
            value.polishFailed = false
        }
    }

    /// The source label and paragraph boundaries belong to the recording. Polish only the words
    /// inside each turn, keeping the original for any turn the chosen model could not finish.
    private static func polish(_ paragraphs: [Speech], using polish: PolishDictation) async -> (
        text: String, failed: Bool, elapsed: Duration?
    ) {
        var elapsed: Duration?
        var result: [Speech] = []
        var failed = false
        for var paragraph in paragraphs {
            do {
                try Task.checkCancellation()
                let started = ContinuousClock.now
                let edit = try await polish(paragraph.text)
                // A returned edit took time even if the deadline prevents applying it.
                if edit != nil { elapsed = (elapsed ?? .zero) + (ContinuousClock.now - started) }
                try Task.checkCancellation()
                paragraph.text = DictationText.acceptedPolish(edit, for: paragraph.text)
            } catch {
                failed = true
            }
            if !paragraph.text.isEmpty { result.append(paragraph) }
        }
        return (
            Speech.dictationText(result, includesSystemSpeech: result.contains(where: \.isSystemSpeech)),
            failed, elapsed
        )
    }

    func finishTranscript(_ run: CaptureRun, publish: Bool) {
        guard !run.transcriptEnded else { return }
        run.detection.flush()
        run.transcript.flush()
        run.transcriptEnded = true
        journalCapture(run, event: "capture-transcript", transcript: true)
        saveTranscriptContext(run)
        if publish { emitTranscript(run) }
    }

    /// A finishing capture's problem concerns only the capture that produced it.
    func reportPrevious(_ message: CoreProblem?) {
        guard let message, !message.legacyText.isEmpty, !closing else { return }
        previousCaptureError = message.carriedOver
        publishState()
    }
    /// Everything heard in this capture: confirmed text followed by the replaceable draft.
    private static func dictated(_ run: CaptureRun, ended: Bool = false, failed: Bool = false)
        -> DictationTranscript
    {
        let assembler = run.detection.assembler
        let confirmed = assembler.verbatimConfirmed
        let draft = ended ? "" : assembler.verbatimTail
        // The App displays confirmed text immediately followed by the draft.
        return DictationTranscript(
            text: draft.isEmpty ? confirmed.trimmingCharacters(in: .whitespacesAndNewlines) : confirmed,
            unconfirmed: confirmed.isEmpty ? draft.trimmingCharacters(in: .whitespacesAndNewlines) : draft,
            ended: ended, failed: failed, id: run.clientCaptureID)
    }
    private func deliverDictation(_ value: DictationTranscript, for run: CaptureRun) {
        diagnosticVersion &+= 1
        if run.wordRisk == .localOnly || run.rawOnly || run.usedDictationVocabulary {
            clients[run.owner]?(.dictation(value))
        } else {
            clients.dictation(value, owner: run.owner)
        }
    }

    func emitTranscript(_ run: CaptureRun) {
        // Dictation shows everything said in its own bar, not the latest sentence on the island.
        if run.kind == .dictation {
            if run === active, run.capturing { deliverDictation(Self.dictated(run), for: run) }
            return
        }
        guard run === active else { return }
        // Only the starting App opted into a spoken task draft. Other clients still see the
        // latest sentence, and the snapshot continues to hold only that sentence.
        if run.openHootTask, run.capturing, run.clientCaptureID != nil {
            clients[run.owner]?(.dictation(Self.dictated(run)))
        }
        let assembler = run.detection.assembler
        // One batch can close a sentence and start the next. Each closed sentence goes out final
        // before the one after it, so the island never reads back a request missing a sentence.
        let closed = assembler.sentences
        let unsent = assembler.tail.isEmpty ? closed.count - 1 : closed.count
        if run.sentSentences < unsent {
            for sentence in closed[run.sentSentences..<unsent] {
                broadcast(
                    .transcript(
                        Transcript(
                            text: sentence.text, speaker: sentence.speaker, final: true,
                            at: nowMS())))
            }
        }
        run.sentSentences = closed.count
        guard let latest = assembler.latest else { return }
        let value = Transcript(
            text: latest.text, speaker: latest.speaker, final: assembler.tail.isEmpty, at: nowMS())
        transcript = value
        broadcast(.transcript(value))
    }

    func saveTranscriptContext(_ run: CaptureRun, force: Bool = true) {
        guard run.openHootTask, !run.sensitive else { return }
        let previous = context.error
        let assembler = run.detection.assembler
        context.transcript(
            .init(
                meetingID: run.captureID, sentences: assembler.sentences,
                provisional: assembler.tail, ended: run.transcriptEnded),
            force: force)
        if previous != context.error { publishState() }
    }
}
