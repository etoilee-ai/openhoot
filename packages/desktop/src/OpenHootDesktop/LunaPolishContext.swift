import AppKit
import Carbon.HIToolbox

/// One Preview dictation owns this local snapshot. No model or pasteboard is touched here.
@MainActor
final class LunaPolishContext {
    struct Reading {
        let lines: [String]
        let isCurrent: @MainActor () async -> Bool
    }

    private let dictionary: ProofreadingDictionary
    private let enabled: @MainActor () -> Bool
    private let checkField: @MainActor () async -> Bool
    private var reading: Reading?
    private let frame: DictationContextReader.WindowFrame?
    private var sealed = false
    private var consumed = false
    private var cancelled = false
    private(set) var work: Task<Void, Never>?

    convenience init(
        origin: CaptureOrigin, dictionary: ProofreadingDictionary, readBody: Bool = true,
        window: DictationContextReader.Target? = nil, enabled: @escaping @MainActor () -> Bool
    ) {
        let frame = readBody && window != nil ? DictationContextReader.WindowFrame() : nil
        self.init(
            dictionary: dictionary, enabled: enabled, frame: frame,
            current: {
                if let window { return await window.isCurrent() }
                guard let pid = origin.pid, pid > 0 else { return false }
                @MainActor func active() -> Bool {
                    !Task.isCancelled && !IsSecureEventInputEnabled() && AXIsProcessTrusted()
                        && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                }
                guard active(), await origin.field.value.stillCurrent() else { return false }
                return active()
            },
            read: {
                guard readBody else { return nil }
                let started = ContinuousClock.now
                if let window, !window.frontmost() { return nil }
                guard
                    let snapshot = await DictationContextReader.read(
                        from: origin, windowOnly: window != nil, frame: frame)
                else { return nil }
                let target = snapshot.target
                if let window, target.layout != window.layout { return nil }
                let ms = Int(started.duration(to: .now) / Duration.milliseconds(1))
                InputDiagnostics.record(
                    "context", "source=\(snapshot.source.rawValue) lines=\(snapshot.lines.count) ms=\(ms)")
                return Reading(lines: snapshot.lines, isCurrent: target.isCurrent)
            })
    }

    init(
        dictionary: ProofreadingDictionary, enabled: @escaping @MainActor () -> Bool,
        frame: DictationContextReader.WindowFrame? = nil,
        current: @escaping @MainActor () async -> Bool, read: @escaping @MainActor () async -> Reading?
    ) {
        self.dictionary = dictionary
        self.frame = frame
        self.enabled = enabled
        checkField = current
        guard enabled() else {
            cancel()
            return
        }
        work = Task { [weak self] in
            guard !Task.isCancelled, enabled(), let snapshot = await read(), !snapshot.lines.isEmpty,
                !Task.isCancelled, enabled(), let self, !cancelled, !sealed || frame?.captured == true
            else { return }
            reading = snapshot
        }
    }

    deinit { work?.cancel() }

    func seal() {
        // Only OCR already in progress may overlap the recognition tail.
        sealed = true
        frame?.sealed = true
        if frame?.captured != true {
            work?.cancel()
            work = nil
        }
        if !enabled() { cancel() }
    }

    func cancel() {
        cancelled = true
        work?.cancel()
        work = nil
        reading = nil
    }

    /// Even a fallback draft must still go to the original destination.
    func current() async -> Bool {
        guard !Task.isCancelled, await checkField() else { return false }
        return !Task.isCancelled
    }

    func payload(raw: String) async -> (context: [String], terms: [String])? {
        guard sealed, !consumed, !cancelled else { return nil }
        consumed = true
        defer {
            work?.cancel()
            work = nil
            reading = nil
        }
        // On a short recording Vision can complete during the focus check.
        // Claim this request once, then snapshot the finished lines without waiting for OCR.
        guard enabled(), !Task.isCancelled, raw.contains(where: { !$0.isWhitespace }),
            await current(), !cancelled, enabled()
        else { return nil }
        let snapshot = reading
        if let snapshot, !(await snapshot.isCurrent()) { return nil }
        guard !Task.isCancelled, !cancelled, enabled() else { return nil }
        return (snapshot?.lines ?? [], spellings(raw: raw))
    }

    func spellings(raw: String) -> [String] {
        guard dictionary.loadError == nil else { return [] }
        // Aliases participate only in local lookup. The stored term is the sendable spelling.
        let matched = dictionary.hints(raw: raw, draft: raw)
        let active = dictionary.entries.lazy.filter(\.enabled)
        var ordered = matched
        for source in [ProofreadingDictionary.Source.manual, .automatic] {
            ordered += active.filter { $0.source == source }.map(\.term)
        }
        var seen = Set<String>()
        let eligible = dictionary.allowedTemporaryHints(ordered)
        var result = [String]()
        for spelling in eligible {
            guard AstraWordReviewExchange.validSpelling(spelling), seen.insert(spelling).inserted else { continue }
            result.append(spelling)
            if result.count == 20 { break }
        }
        return result
    }
}
