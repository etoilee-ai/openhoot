import Foundation
import OpenHootContracts

// Swift 6.1 isolates the generated task-local storage to its enclosing actor.
private enum LunaPolishScope {
    @TaskLocal static var continuation = false
}

/// One recording. Luna's decision determines whether to retain each parallel audio result.
@MainActor
final class LunaParallelReview {
    typealias Result = DictationTranscript.AstraReview
    typealias Session = AstraDictationReview.Session

    // A later segment can request a leading break. Never send the preceding
    // segment again, as the model can echo it into the next response.
    nonisolated static var continuation: Bool { LunaPolishScope.continuation }

    let prefixes = PrefixReview()
    private let tailDecision = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let context: TemporaryDictionary?
    private let dictionary: ProofreadingDictionary
    private let verify: @MainActor () async -> Bool
    private let prepare: @MainActor () -> Session
    private let tail: Session
    private var pending: Task<Result, Never>?
    var started: Bool { pending != nil && !cancelled }
    private var transcript: String?
    private var cancelled = false
    typealias Polish = @MainActor (String, [String]) async -> LunaPolishResult?
    private let polishPrefix: Polish?
    private var parts = [(prefix: String, response: Task<LunaPolishResult?, Never>)]()
    // Appending a second reply may change the first from bridged UTF-16
    // storage to native UTF-8. A String.Index cannot survive that mutation.
    private var referrals = [(raw: Range<Int>, draft: Range<Int>)]()

    init(
        dictionary: ProofreadingDictionary, context: TemporaryDictionary? = nil,
        tailSession: Session? = nil, verify: @escaping @MainActor () async -> Bool,
        polishPrefix: Polish? = nil, prepare: @escaping @MainActor () -> Session
    ) {
        self.dictionary = dictionary
        self.context = context
        self.verify = verify
        self.polishPrefix = polishPrefix
        self.prepare = prepare
        tail = tailSession ?? prepare()
    }

    func stage(_ point: DictationTranscript.ReviewPrefix, audio: Data, enabled: @escaping @MainActor () -> Bool) {
        guard !cancelled else { return }
        prefixes.stage(
            point, audio: audio,
            recordingHints: { [context, verify] in
                if let context { return await context.recordingHints() }
                return await verify() ? [] : nil
            }, dictionary: dictionary, enabled: enabled,
            onVerified: { [weak self] prefix, text, hints in
                guard let self, let polishPrefix else { return nil }
                let continuation = !parts.isEmpty
                let task = Task<LunaPolishResult?, Never> {
                    guard !Task.isCancelled, enabled() else { return nil }
                    return await LunaPolishScope.$continuation.withValue(continuation) {
                        await polishPrefix(text, hints)
                    }
                }
                parts.append((prefix, task))
                return task
            }, prepare: prepare)
    }

    func seal(includeSaved: Bool, deliver: (@MainActor ([String], [String]) -> Void)?) {
        prefixes.seal()
        guard let context else {
            deliver?([], [])
            return
        }
        context.sealVocabulary(dictionary: dictionary, includeSaved: includeSaved, deliver: deliver)
    }

    func start(_ raw: String, audio: Data, enabled: @escaping @MainActor () -> Bool) {
        guard !cancelled, !prefixes.cancelled, pending == nil, !audio.isEmpty else { return }
        transcript = raw
        let tailGate: PrefixReview.Gate?
        if parts.isEmpty {
            tailGate = nil
        } else {
            tailGate = { [stream = tailDecision.stream] in
                for await review in stream { return review }
                return false
            }
        }
        pending = Task { [prefixes, context, tail, dictionary] in
            guard !Task.isCancelled, enabled() else { return Result(failure: .unavailable) }
            let start = DispatchTime.now().uptimeNanoseconds
            let result = await prefixes.complete(
                audio: audio, raw: raw, draft: raw, session: tail, trace: context?.trace, tailGate: tailGate
            ) {
                remaining, draft in
                let nearby = context?.candidates ?? []
                let matches = dictionary.concurrentMatches(raw: remaining, draft: draft, nearby: nearby)
                AstraDictationReview.recordHints(matches, nearby: nearby, trace: context?.trace)
                return matches
            }
            if !Task.isCancelled {
                context?.trace?.entry.astraMS = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
            return result
        }
    }

    func tailCharacters(in raw: String) -> Int {
        guard let last = parts.prefix(while: { raw.utf8.starts(with: $0.prefix.utf8) }).last else { return raw.count }
        return raw.dropFirst(last.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    // Reuse only a byte-exact leading sequence. Start the tail before joining
    // any in-flight parts. The final transcript owns the cut and the separators.
    func polish(_ raw: String, tail: @MainActor (String) async -> LunaPolishResult?) async -> LunaPolishResult? {
        let aligned = parts.prefix { raw.utf8.starts(with: $0.prefix.utf8) }
        for part in parts.dropFirst(aligned.count) { part.response.cancel() }
        if aligned.isEmpty {
            let result = await tail(raw)
            tailDecision.continuation.yield(result?.review == true)
            return result
        }
        let suffix =
            aligned.last.map {
                raw.dropFirst($0.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            } ?? raw
        var ending: LunaPolishResult?
        if !suffix.isEmpty {
            ending = await LunaPolishScope.$continuation.withValue(!aligned.isEmpty) { await tail(suffix) }
            guard ending != nil, !cancelled, !Task.isCancelled else { return nil }
        }
        tailDecision.continuation.yield(ending?.review == true)
        var draft = ""
        var start = raw.startIndex
        func include(_ result: LunaPolishResult, through end: String.Index) {
            let source = raw[start..<end]
            defer { start = end }
            guard !result.text.isEmpty else { return }
            if !draft.isEmpty {
                let preceding = raw[..<start].reversed().prefix(while: { $0.isWhitespace })
                let gap = String(preceding.reversed()) + String(source.prefix(while: { $0.isWhitespace }))
                draft += result.separator.isEmpty || gap.contains(where: \.isNewline) ? gap : result.separator
            }
            let begin = draft.utf16.count
            draft += result.text
            let span = begin..<draft.utf16.count
            if result.review {
                let input = start.utf16Offset(in: raw)..<end.utf16Offset(in: raw)
                referrals.append((input, span))
            }
        }
        for part in aligned {
            guard !Task.isCancelled, !cancelled, let result = await part.response.value else { return nil }
            include(result, through: raw.index(raw.startIndex, offsetBy: part.prefix.count))
        }
        if let ending { include(ending, through: raw.endIndex) }
        guard !Task.isCancelled, !cancelled else { return nil }
        return .init(text: draft, review: !referrals.isEmpty)
    }

    func result(for draft: String, learning: DictionaryLearning?, localFallback: Bool = false) async -> Result {
        guard let pending, let transcript, !cancelled else { return .init(failure: .unavailable) }
        let result = await withTaskCancellationHandler {
            await pending.value
        } onCancel: {
            pending.cancel()
        }
        guard !cancelled, !Task.isCancelled else { return .init(failure: .unavailable) }
        guard result.failure == nil else { return result }
        let proposals = result.edits.compactMap { edit -> Result.Edit? in
            guard let located = PrefixReview.locate(edit, raw: transcript, draft: draft) else { return nil }
            guard !referrals.isEmpty else { return located }
            guard let source = edit.range(in: transcript), let target = located.range(in: draft) else { return nil }
            let input = source.lowerBound.utf16Offset(in: transcript)..<source.upperBound.utf16Offset(in: transcript)
            let output = target.lowerBound.utf16Offset(in: draft)..<target.upperBound.utf16Offset(in: draft)
            guard
                referrals.contains(where: {
                    // A local fallback has different formatting. Only its unique source quote
                    // and the original ASR interval can anchor a late referral.
                    input.clamped(to: $0.raw) == input && (localFallback || output.clamped(to: $0.draft) == output)
                })
            else { return nil }
            return located
        }
        let verified = AstraDictationReview.validated(
            .init(edits: proposals, returnedCount: result.returnedCount), in: draft)
        context?.trace?.update {
            $0.proposed = result.returnedCount
            $0.valid = verified.edits.count
        }
        learning?.stage(
            original: draft, context: context?.lines() ?? [], hints: context?.candidates ?? [], edits: verified.edits)
        return verified
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        for part in parts { part.response.cancel() }
        parts.removeAll()
        referrals.removeAll()
        tailDecision.continuation.finish()
        prefixes.cancel()
        pending?.cancel()
        pending = nil
        transcript = nil
        context?.cancel()
        tail.cancel()
    }
}
