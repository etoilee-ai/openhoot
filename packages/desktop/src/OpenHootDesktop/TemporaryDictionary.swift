import Foundation
import OpenHootContracts
import OpenHootInterface

/// A single delivery owns its evidence, its classifier and its rollback receipt.
/// The editor never waits for a classification or a file write.
@MainActor
package final class DictionaryLearning {
    private struct Evidence {
        let original: String
        let context: [String]
        let hints: [String]
        let edits: [DictationTranscript.AstraReview.Edit]
    }

    private let enabled: @MainActor () -> Bool
    private let classify: @MainActor (String, [String], [String]) async -> [String]?
    private let cancelRequest: @MainActor () -> Void
    private var staged: Evidence?
    private var inserted = Set<UUID>()
    private(set) var work: Task<Void, Never>?

    package convenience init(enabled: @escaping @MainActor () -> Bool = { AppPreferences.mayExtractVisibleBody() }) {
        let reviewer = LunaPrivateNameReviewer()
        self.init(enabled: enabled, cancel: reviewer.cancel, classify: reviewer.classify)
    }

    init(
        enabled: @escaping @MainActor () -> Bool = { true },
        cancel: @escaping @MainActor () -> Void = {},
        classify: @escaping @MainActor (String, [String], [String]) async -> [String]?
    ) {
        self.enabled = enabled
        self.cancelRequest = cancel
        self.classify = classify
    }

    func stage(original: String, context: [String], hints: [String], edits: [DictationTranscript.AstraReview.Edit]) {
        guard enabled(), !hints.isEmpty || !edits.isEmpty else { return }
        staged = Evidence(original: original, context: context, hints: hints, edits: edits)
    }

    /// The user may have excluded edits. Send only kept spellings and the delivered
    /// text. Nearby lines and the uncorrected draft stay local to check the result.
    package func keep(
        _ draft: String, in dictionary: ProofreadingDictionary, finished: @escaping @MainActor () -> Void = {}
    ) {
        let evidence = staged
        staged = nil
        guard let evidence, enabled(), !draft.isEmpty else { return finished() }
        work = Task(priority: .utility) { [self] in
            defer {
                work = nil
                finished()
            }
            guard !Task.isCancelled, enabled(), dictionary.loadError == nil else { return }
            func contains(_ name: String, in text: String) -> Bool {
                AstraDictationReview.matchesWholeSpan(name, in: text, requireUnique: false)
            }
            func visible(_ name: String) -> Bool {
                evidence.context.contains { contains(name, in: $0) }
            }
            let hints = dictionary.allowedTemporaryHints(evidence.hints).filter {
                contains($0, in: draft) && visible($0)
            }
            let corrections = dictionary.allowedTemporaryHints(evidence.edits.map(\.replacement)).filter {
                contains($0, in: draft) && !contains($0, in: evidence.original)
            }
            guard !hints.isEmpty || !corrections.isEmpty else { return }
            let result = await classify(draft, hints, corrections)
            guard !Task.isCancelled, enabled() else { return }
            guard let result else {
                InputDiagnostics.record("dictionary", "classification-unavailable")
                return
            }
            var seen = Set<String>()
            let names = result.filter { name in
                guard AstraWordReviewExchange.validSpelling(name), contains(name, in: draft), seen.insert(name).inserted
                else { return false }
                return visible(name)
                    || (!contains(name, in: evidence.original) && corrections.contains { contains(name, in: $0) })
            }
            do {
                inserted = try dictionary.learn(names)
                InputDiagnostics.record(
                    "dictionary", "privateNames=\(result.count) retained=\(names.count) added=\(inserted.count)")
            } catch {
                InputDiagnostics.record("dictionary", "automatic-save-failed")
            }
        }
    }

    package func cancel() {
        staged = nil
        work?.cancel()
        cancelRequest()
    }

    /// Called only after the editor confirms it restored the original draft.
    package func undo(in dictionary: ProofreadingDictionary) {
        cancel()
        guard !inserted.isEmpty else { return }
        do {
            let count = try dictionary.undoLearning(inserted)
            inserted.removeAll()
            InputDiagnostics.record("dictionary", "undo=\(count)")
        } catch {
            InputDiagnostics.record("dictionary", "automatic-undo-failed")
        }
    }
}

/// One recording owns a snapshot. The first audio frame can prewarm a context-only session
/// while the local read is pending. Only a verified snapshot can start a turn.
@MainActor
final class TemporaryDictionary {
    struct Reading {
        let lines: [String]
        let frontmost: @MainActor () -> Bool
        let isCurrent: @MainActor () async -> Bool
    }

    // Fixed status codes only. Never send a line, spelling, destination or recording ID to the log.
    enum Phase: String {
        case reading, unavailable, focusChanged, ready
    }

    let trace: ContextTrace?
    private(set) var phase = Phase.reading {
        didSet { trace?.entry.phase = phase.rawValue }
    }
    private let enabled: @MainActor () -> Bool
    typealias Extract = @MainActor ([String]) async -> [String]?
    private enum ExtractionState { case idle, preparing, submitted }
    private var extractionState = ExtractionState.idle
    private let prepareExtraction: @MainActor () -> Void
    private let cancelExtraction: @MainActor () -> Void
    private let extract: Extract?
    private let frame: DictationContextReader.WindowFrame?
    private var recording = false
    private var sealed = false
    private var extracted: [String]?
    private(set) var extraction: Task<Void, Never>?
    private var onVerified: (@MainActor ([String]?) -> Void)?
    private let verifyEditor: (@MainActor () async -> Bool)?
    private var stopDeadline: Task<Void, Never>?
    private var reading: Reading?
    private var verified = false
    private(set) var work: Task<Void, Never>?
    private(set) var verification: Task<Void, Never>?

    convenience init(
        origin: CaptureOrigin, trace: ContextTrace? = nil, windowOnly: Bool = false,
        extractDuringRecording: Bool = true,
        enabled: @escaping @MainActor () -> Bool
    ) {
        let start = DispatchTime.now().uptimeNanoseconds
        let frame = AppPreferences.mayReadFrontWindow() ? DictationContextReader.WindowFrame() : nil
        let timing = trace?.timing
        let reviewer = LunaContextReviewer { timing?.reviewer("context", $0) }
        self.init(
            enabled: enabled, trace: trace, frame: frame, extractDuringRecording: extractDuringRecording && !windowOnly,
            prepareExtraction: reviewer.prepare, cancelExtraction: reviewer.cancel, extract: reviewer.extract,
            verifyEditor: { await origin.permitsSavedSpellings() },
            read: {
                guard
                    let snapshot = await DictationContextReader.read(
                        from: origin, trace: trace, windowOnly: windowOnly, frame: frame), !Task.isCancelled,
                    enabled()
                else {
                    return nil
                }
                let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                InputDiagnostics.record(
                    "context",
                    "source=\(snapshot.source.rawValue) lines=\(snapshot.lines.count) ms=\(ms)"
                )
                trace?.update {
                    $0.source = snapshot.source.rawValue
                    $0.lineCount = snapshot.lines.count
                    $0.readMS = ms
                }
                let target = snapshot.target
                return Reading(lines: snapshot.lines, frontmost: target.frontmost, isCurrent: target.isCurrent)
            })
    }

    init(
        enabled: @escaping @MainActor () -> Bool, trace: ContextTrace? = nil,
        frame: DictationContextReader.WindowFrame? = nil, extractDuringRecording: Bool = true,
        prepareExtraction: @escaping @MainActor () -> Void = {},
        cancelExtraction: @escaping @MainActor () -> Void = {}, extract: Extract? = nil,
        verifyEditor: (@MainActor () async -> Bool)? = nil,
        read: @escaping @MainActor () async -> Reading?
    ) {
        self.trace = trace
        self.frame = frame
        self.verifyEditor = verifyEditor
        self.prepareExtraction = prepareExtraction
        self.cancelExtraction = cancelExtraction
        self.extract = extractDuringRecording ? extract : nil
        self.enabled = enabled
        guard enabled() else { return }
        if !extractDuringRecording { trace?.entry.extraction = "disabled" }
        work = Task { [weak self] in
            guard !Task.isCancelled, enabled(), let reading = await read(), !reading.lines.isEmpty,
                !Task.isCancelled, enabled()
            else {
                self?.phase = .unavailable
                self?.stopExtraction()
                return
            }
            guard await reading.isCurrent(), !Task.isCancelled, enabled(), reading.frontmost() else {
                self?.phase = .focusChanged
                self?.stopExtraction()
                return
            }
            guard let self else { return }
            self.reading = reading
            trace?.timing.mark("readReady")
            phase = .ready
            if sealed {
                verified = frame?.captured == true
            } else {
                startIfReady()
            }
        }
    }

    deinit {
        work?.cancel()
        verification?.cancel()
        extraction?.cancel()
        stopDeadline?.cancel()
    }

    func recordingStarted() {
        guard !recording, !sealed else { return }
        recording = true
        guard extract != nil, enabled(), work != nil, phase == .reading || phase == .ready,
            reading?.frontmost() != false
        else { return }
        extractionState = .preparing
        prepareExtraction()
        startIfReady()
    }

    private func stopExtraction() {
        guard extractionState != .idle else { return }
        extractionState = .idle
        extraction?.cancel()
        cancelExtraction()
    }

    private func startIfReady() {
        guard extractionState == .preparing, !sealed, extraction == nil, let extract, let reading else { return }
        extraction = Task { [weak self, enabled] in
            guard !Task.isCancelled, enabled(), reading.frontmost(), await reading.isCurrent(),
                !Task.isCancelled, self?.sealed == false, enabled(), reading.frontmost()
            else {
                self?.stopExtraction()
                return
            }
            let start = DispatchTime.now().uptimeNanoseconds
            self?.extractionState = .submitted
            self?.trace?.entry.extraction = "pending"
            let names = await extract(reading.lines)
            self?.extractionState = .idle
            guard !Task.isCancelled, enabled(), reading.frontmost(), let self else { return }
            extracted = names
            let ms = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            trace?.update {
                $0.extraction = names == nil ? "failed" : sealed ? "afterRelease" : "duringRecording"
                $0.extracted = names ?? []
                $0.extractionMS = ms
            }
            InputDiagnostics.record(
                "context", "extracted=\(names?.count ?? 0) success=\(names != nil) duringCapture=\(!sealed) ms=\(ms)")
        }
    }

    /// Send verified, already available hints to local ASR independently of whether audio is segmented.
    func sealVocabulary(
        dictionary: ProofreadingDictionary, includeSaved: Bool, deliver: (@MainActor ([String], [String]) -> Void)?
    ) {
        guard let deliver else { return seal() }
        seal(hasSaved: includeSaved && dictionary.hasEnabledTerms) { [weak self] verified in
            guard let self, enabled(), let verified else { return deliver([], []) }
            let vocabulary = dictionary.localVocabulary(verified, includeSaved: includeSaved)
            trace?.firstPass(vocabulary.context)
            deliver(vocabulary.context, vocabulary.saved)
        }
    }

    /// Freeze screen candidates at release. A verified empty list permits local saved
    /// spellings. Nil rejects both sources, including on timeout, cancellation or lost focus.
    func seal(hasSaved: Bool = false, deliver: (@MainActor ([String]?) -> Void)? = nil) {
        guard !sealed else {
            deliver?(nil)
            return
        }
        sealed = true
        frame?.sealed = true
        // The extraction task can still be waiting for its focus check. An already
        // submitted turn can finish for proofreading, but never change this first pass.
        if extractionState == .preparing { stopExtraction() }
        let early = extracted ?? []
        if let deliver, hasSaved || !early.isEmpty {
            onVerified = deliver
            stopDeadline = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                self?.deliverVocabulary(nil)
            }
        } else {
            deliver?(nil)
        }
        // No snapshot is needed to use a saved spelling. Check the original editor
        // without reading any new text and without waiting for Luna or OCR.
        guard let reading else {
            let finishingFrame = frame?.captured == true && enabled() && phase == .reading
            if !finishingFrame { work?.cancel() }
            guard hasSaved, enabled(), phase != .focusChanged, let verifyEditor else {
                if !finishingFrame { cancel() }
                return
            }
            verification = Task { [weak self] in
                let current = await verifyEditor()
                guard let self, !Task.isCancelled else { return }
                deliverVocabulary(current && enabled() && phase != .focusChanged ? [] : nil)
            }
            return
        }
        guard enabled(), reading.frontmost() else {
            phase = .focusChanged
            return cancel()
        }
        verification = Task { [weak self] in
            guard !Task.isCancelled, self?.enabled() == true else { return }
            let current = await reading.isCurrent()
            guard let self, !Task.isCancelled else { return }
            guard current, enabled(), reading.frontmost() else {
                phase = .focusChanged
                return cancel()
            }
            verified = true
            deliverVocabulary(early)
        }
    }

    private func deliverVocabulary(_ terms: [String]?) {
        let send = onVerified
        onVerified = nil
        stopDeadline?.cancel()
        stopDeadline = nil
        send?(terms)
    }

    /// During capture a stale target must not trigger an upload, even without screen hints.
    func recordingHints() async -> [String]? { await recordingContext(includeBody: false) }

    func recordingBody() async -> [String]? { await recordingContext(includeBody: true) }

    private func recordingContext(includeBody: Bool) async -> [String]? {
        guard recording, !sealed, enabled(), let verifyEditor, await verifyEditor(),
            !Task.isCancelled, !sealed, enabled()
        else { return nil }
        guard let reading else { return [] }
        guard reading.frontmost(), await reading.isCurrent(), !Task.isCancelled, !sealed, enabled(),
            reading.frontmost()
        else { return nil }
        let names = extracted ?? []
        guard includeBody else { return names }
        return names.isEmpty ? reading.lines : VisibleBody.window(names + reading.lines)
    }

    private var current: Bool { verified && enabled() && reading?.frontmost() == true }
    var candidates: [String]? { current ? extracted : nil }

    /// No wait for recognition. Revalidate the same window before using a deferred snapshot.
    func verifiedLines() async -> [String] {
        guard current, let reading else { return [] }
        guard !Task.isCancelled, await reading.isCurrent(), current, !Task.isCancelled else {
            phase = .focusChanged
            cancel()
            return []
        }
        return reading.lines
    }

    func lines() -> [String] {
        let lines = current ? reading?.lines ?? [] : []
        InputDiagnostics.record("context", "atReview=\(phase.rawValue) verified=\(verified) eligible=\(lines.count)")
        return lines
    }

    func cancel() {
        sealed = true
        frame?.sealed = true
        deliverVocabulary(nil)
        if trace?.entry.extraction == "pending" { trace?.entry.extraction = "cancelled" }
        stopExtraction()
        extraction = nil
        extracted = nil
        work?.cancel()
        verification?.cancel()
        work = nil
        verification = nil
        reading = nil
        verified = false
    }
}
