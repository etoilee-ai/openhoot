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
        let privateNames: [String]
        let candidates: [String]
        let edits: [DictationTranscript.AstraReview.Edit]
    }

    private let enabled: @MainActor () -> Bool
    private let classify: @MainActor (String, [String], [String]) async -> [String]?
    private let cancelRequest: @MainActor () -> Void
    private var staged: Evidence?
    private var inserted = Set<UUID>()
    private(set) var work: Task<Void, Never>?

    package convenience init(enabled: @escaping @MainActor () -> Bool = { AppPreferences.mayExtractVisibleBody() }) {
        self.init(privacy: .init(), enabled: enabled)
    }

    convenience init(privacy: DictationReviewPrivacy, enabled: @escaping @MainActor () -> Bool) {
        let reviewer = LunaPrivateNameReviewer(privacy: privacy)
        self.init(
            enabled: { privacy.allowsReview() && enabled() }, cancel: reviewer.cancel, classify: reviewer.classify)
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

    func stage(
        original: String, context: [String], privateNames: [String], edits: [DictationTranscript.AstraReview.Edit],
        candidates: [String] = []
    ) {
        guard enabled() else { return }
        staged = Evidence(
            original: original, context: context, privateNames: privateNames, candidates: candidates, edits: edits)
    }

    /// Save collected names that survived editing before asking Luna about other
    /// corrections. Both writes belong to the same delivery and share one undo.
    package func keep(
        _ draft: String, in dictionary: ProofreadingDictionary, corrected: [String] = [],
        finished: @escaping @MainActor () -> Void = {}
    ) {
        let evidence = staged
        staged = nil
        guard let evidence, enabled(), !draft.isEmpty,
            !evidence.privateNames.isEmpty || !evidence.edits.isEmpty || !evidence.candidates.isEmpty
                || !corrected.isEmpty
        else { return finished() }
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
            let direct = dictionary.allowedTemporaryHints(evidence.privateNames).filter {
                AstraWordReviewExchange.validSpelling($0) && contains($0, in: draft) && visible($0)
            }
            if !direct.isEmpty {
                do {
                    let added = try dictionary.learn(direct)
                    inserted.formUnion(added)
                    InputDiagnostics.record("dictionary", "collected=\(direct.count) added=\(added.count)")
                } catch {
                    InputDiagnostics.record("dictionary", "automatic-save-failed")
                    return
                }
            }
            // Re-learning a spelling marks it as reused by a later delivery and
            // would prevent this delivery from undoing the first write.
            var seen = Set(direct.map(ProofreadingDictionary.normalized))
            // Extraction supplies candidates, not a decision to save them. Only classify
            // the spellings that made it into the retained draft.
            let hints = dictionary.allowedTemporaryHints(evidence.candidates).filter {
                AstraWordReviewExchange.validSpelling($0) && visible($0) && contains($0, in: draft)
                    && !seen.contains(ProofreadingDictionary.normalized($0))
            }
            let replacements =
                evidence.edits.map(\.replacement) + corrected.filter(AstraWordReviewExchange.validSpelling)
            let corrections = dictionary.allowedTemporaryHints(replacements).filter {
                (!visible($0) || hints.contains($0) || corrected.contains($0))
                    && !seen.contains(ProofreadingDictionary.normalized($0))
                    && contains($0, in: draft) && !contains($0, in: evidence.original)
            }
            guard !corrections.isEmpty || !hints.isEmpty else { return }
            let result = await classify(draft, hints, corrections)
            guard !Task.isCancelled, enabled() else { return }
            guard let result else {
                InputDiagnostics.record("dictionary", "classification-unavailable")
                return
            }
            let names = result.filter { name in
                AstraWordReviewExchange.validSpelling(name) && contains(name, in: draft)
                    && (hints.contains(name)
                        || ((!visible(name) || corrected.contains(name)) && !contains(name, in: evidence.original)
                            && corrections.contains { contains(name, in: $0) }))
                    && seen.insert(ProofreadingDictionary.normalized(name)).inserted
            }
            do {
                let added = try dictionary.learn(names)
                inserted.formUnion(added)
                InputDiagnostics.record(
                    "dictionary", "privateNames=\(result.count) retained=\(names.count) added=\(added.count)")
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
        let mayUse: @MainActor () -> Bool
        let verifyColumn: (@MainActor () async -> Bool)?

        init(
            lines: [String], frontmost: @escaping @MainActor () -> Bool,
            isCurrent: @escaping @MainActor () async -> Bool
        ) {
            self.lines = lines
            mayUse = frontmost
            verifyColumn = isCurrent
        }

        init(window: [String], permitted: @escaping @MainActor () -> Bool) {
            lines = window
            mayUse = permitted
            verifyColumn = nil
        }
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
    private let extractDuringRecording: Bool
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
        extractDuringRecording: Bool = true, privacy: DictationReviewPrivacy = .init(),
        enabled: @escaping @MainActor () -> Bool
    ) {
        let start = DispatchTime.now().uptimeNanoseconds
        let frame = AppPreferences.mayReadFrontWindow() ? DictationContextReader.WindowFrame() : nil
        let timing = trace?.timing
        let reviewer = LunaContextReviewer(privacy: privacy) { timing?.reviewer("context", $0) }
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
                if snapshot.source == .windowOCR {
                    return Reading(window: snapshot.lines, permitted: DictationContextReader.windowAccessAllowed)
                }
                let target = snapshot.target
                return Reading(lines: snapshot.lines, frontmost: target.columnActive, isCurrent: target.verifyColumn)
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
        self.extract = extract
        self.extractDuringRecording = extractDuringRecording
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
            guard await reading.verifyColumn?() != false, !Task.isCancelled, enabled(), reading.mayUse() else {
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
        guard extractDuringRecording, extract != nil, enabled(), work != nil, phase == .reading || phase == .ready,
            reading?.mayUse() != false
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
            guard !Task.isCancelled, enabled(), reading.mayUse(), await reading.verifyColumn?() != false,
                !Task.isCancelled, self?.sealed == false, enabled(), reading.mayUse()
            else {
                self?.stopExtraction()
                return
            }
            let start = DispatchTime.now().uptimeNanoseconds
            self?.extractionState = .submitted
            self?.trace?.entry.extraction = "pending"
            let names = await extract(reading.lines)
            self?.extractionState = .idle
            guard !Task.isCancelled, enabled(), reading.mayUse(), let self else { return }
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
        // A window frame belongs to the recording. Only local decoder hints need
        // a fresh editor check. Losing that check cannot invalidate the OCR text.
        guard let reading, let verifyColumn = reading.verifyColumn else {
            if let reading {
                verified = enabled() && reading.mayUse()
            } else if frame?.captured != true {
                work?.cancel()
            }
            guard onVerified != nil, enabled(), phase != .focusChanged, let verifyEditor else {
                return deliverVocabulary(nil)
            }
            verification = Task { [weak self] in
                let allowed = await verifyEditor()
                guard let self, !Task.isCancelled else { return }
                deliverVocabulary(allowed && enabled() && phase != .focusChanged ? (current ? early : []) : nil)
            }
            return
        }
        guard enabled(), reading.mayUse() else {
            phase = .focusChanged
            return cancel()
        }
        verification = Task { [weak self] in
            guard !Task.isCancelled, self?.enabled() == true else { return }
            let current = await verifyColumn()
            guard let self, !Task.isCancelled else { return }
            guard current, enabled(), reading.mayUse() else {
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

    var current: Bool { verified && enabled() && reading?.mayUse() == true }
    var candidates: [String]? { current ? extracted : nil }

    /// Extraction verifies the recording's source before it starts. The separate
    /// check at release belongs to the final local decoder vocabulary.
    var recordingCandidates: [String]? {
        !sealed && enabled() && reading?.mayUse() == true ? extracted : nil
    }

    /// A deferred window uses only the frame already captured for this recording.
    func verifiedLines() async -> [String] {
        guard current, let reading else { return [] }
        guard !Task.isCancelled, await reading.verifyColumn?() != false, current, !Task.isCancelled else {
            phase = .focusChanged
            cancel()
            return []
        }
        return reading.lines
    }

    /// Only a verified paste can authorize extracting one-use spellings from this local snapshot.
    func deferredNames() async -> [String] {
        let body = await verifiedLines()
        guard !body.isEmpty, let extract else { return [] }
        extractionState = .submitted
        let names = await extract(body)
        extractionState = .idle
        guard let names, !Task.isCancelled, await verifiedLines() == body else { return [] }
        var seen = Set<String>()
        return Array(
            names.filter { name in
                AstraWordReviewExchange.validSpelling(name) && seen.insert(name).inserted
                    && body.contains { $0.range(of: name, options: .literal) != nil }
            }.prefix(20))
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
