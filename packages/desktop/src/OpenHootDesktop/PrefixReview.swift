import Foundation
import OpenHootContracts

/// One recording, one in-flight prefix at a time. A cumulative checkpoint lets us skip
/// updates while busy without skipping the intervening audio. Never publish a partial edit.
@MainActor
final class PrefixReview {
    typealias Result = DictationTranscript.AstraReview
    typealias Session = AstraDictationReview.Session
    typealias Checkpoint = DictationTranscript.ReviewPrefix

    private struct Block {
        let checkpoint: Checkpoint
        let task: Task<Result, Never>
        let stop: @MainActor () -> Void
        var failed = false
    }

    private var blocks = [Block]()
    private var sealed = false
    private(set) var cancelled = false
    private(set) var preparing: Task<Void, Never>?
    private var busy = false
    var latest: Task<Result, Never>? { blocks.last?.task }

    func stage(
        _ next: Checkpoint, audio: Data, recordingHints: @escaping @MainActor () async -> [String]?,
        dictionary: ProofreadingDictionary?,
        enabled: @escaping @MainActor () -> Bool,
        onVerified: (@MainActor (String, String, [String]) -> Task<LunaPolishResult?, Never>?)? = nil,
        prepare: @escaping @MainActor () -> Session
    ) {
        let start = blocks.last?.checkpoint.endSample ?? 0
        let previous = blocks.last?.checkpoint.text ?? ""
        guard !sealed, !busy, preparing == nil, blocks.last?.failed != true,
            next.endSample >= start + 16_000 * 18, next.endSample <= audio.count / 2,
            next.text.utf8.starts(with: previous.utf8)
        else { return }
        let text = String(next.text.dropFirst(previous.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let pcm = audio.subdata(in: start * 2..<next.endSample * 2)
        preparing = Task { [weak self] in
            defer { self?.preparing = nil }
            guard !Task.isCancelled, enabled() else { return }
            let verified = await recordingHints()
            guard let self, !self.sealed, !Task.isCancelled else { return }
            // A failed focus check revokes this capture. A later cumulative update
            // must not retransmit the interval that failed verification.
            guard let names = verified, enabled() else { return self.cancel() }
            let response = onVerified?(next.text, text, names)
            let session = prepare()
            self.busy = true
            let task = Task { [weak self] in
                defer { self?.busy = false }
                guard enabled(), !Task.isCancelled, self?.cancelled == false else {
                    return Result(failure: .unavailable)
                }
                let hints = dictionary?.concurrentMatches(raw: text, draft: text, nearby: names) ?? .init()
                let gate: Gate?
                if let response {
                    gate = { await response.value?.review == true }
                } else {
                    gate = nil
                }
                let result = await Self.request(session, pcm, text, hints, gate: gate)
                if result.failure != nil, let self, !self.blocks.isEmpty {
                    self.blocks[self.blocks.count - 1].failed = true
                }
                return AstraDictationReview.validated(result, in: text)
            }
            self.blocks.append(Block(checkpoint: next, task: task, stop: session.cancel))
        }
    }

    typealias Gate = @MainActor () async -> Bool

    /// Start both requests immediately. A released section cannot delay or invalidate
    /// another section, even if its audio transport ignores cancellation.
    private static func request(
        _ session: Session, _ pcm: Data, _ text: String, _ hints: ProofreadingDictionary.Matches, gate: Gate?
    ) async -> Result {
        guard let gate else { return await session.request(pcm, text, hints) }
        let audio = Task {
            guard !Task.isCancelled else { return Result(failure: .unavailable) }
            return await session.request(pcm, text, hints)
        }
        defer { audio.cancel() }
        guard await gate(), !Task.isCancelled else {
            session.cancel()
            return .init(edits: [])
        }
        return await audio.value
    }

    func seal() {
        sealed = true
        preparing?.cancel()
    }

    func cancel() {
        seal()
        cancelled = true
        for block in blocks {
            block.task.cancel()
            block.stop()
        }
        blocks.removeAll()
    }

    /// Match raw audio boundaries to the actual insertion. Ignore punctuation and spacing
    /// for alignment only. Never synthesize a replacement or rewrite a returned quote.
    private static func boundary(_ prefix: String, raw: String, draft: String) -> String.Index? {
        if draft.utf8.starts(with: prefix.utf8) {
            return draft.index(draft.startIndex, offsetBy: prefix.count, limitedBy: draft.endIndex)
        }
        let indices = draft.indices.filter { draft[$0].isLetter || draft[$0].isNumber }
        let letters = String(indices.map { draft[$0] })
        func unique(_ needle: String) -> Range<String.Index>? {
            guard needle.count >= 6, let match = letters.range(of: needle, options: [.literal, .caseInsensitive]),
                match == letters.range(of: needle, options: [.literal, .caseInsensitive, .backwards])
            else { return nil }
            return match
        }
        let left = prefix.filter { $0.isLetter || $0.isNumber }
        let right = raw.dropFirst(prefix.count).filter { $0.isLetter || $0.isNumber }
        let before = unique(String(left.suffix(7)))?.upperBound
        let after = unique(String(right.prefix(7)))?.lowerBound
        if let before, let after, before != after { return nil }
        guard let cut = before ?? after else { return nil }
        let offset = letters.distance(from: letters.startIndex, to: cut)
        return offset == indices.count ? draft.endIndex : indices[offset]
    }

    /// Relocate a quote across local formatting. Each character must still agree
    /// in order, including individual numeric values. No spelling or replacement
    /// is generated here. An explicit model anchor must always resolve literally.
    static func locate(_ edit: Result.Edit, raw: String, draft: String) -> Result.Edit? {
        guard edit.range(in: raw) != nil else { return nil }
        if raw.utf8.elementsEqual(draft.utf8) { return edit }
        if edit.anchor != nil { return edit.range(in: draft) == nil ? nil : edit }
        // Polish can fix one occurrence and give a different one the exact old spelling.
        // Require a single formatting-equivalent occurrence in each version, even for a literal hit.
        let quote = edit.original.filter { !$0.isWhitespace }
        guard !quote.isEmpty else { return nil }
        func agrees(_ a: Character, _ b: Character) -> Bool {
            if a == b || a.lowercased() == b.lowercased() { return true }
            guard let number = a.wholeNumberValue, (0...9).contains(number) else { return false }
            return b.wholeNumberValue == number
        }
        func unique(in text: String) -> Range<String.Index>? {
            let positions = text.indices.filter { !text[$0].isWhitespace }
            guard positions.count >= quote.count else { return nil }
            var result: Range<String.Index>?
            for index in 0...(positions.count - quote.count) {
                let end = index + quote.count
                guard zip(positions[index..<end], quote).allSatisfy({ agrees(text[$0], $1) }) else { continue }
                guard result == nil else { return nil }
                result = positions[index]..<text.index(after: positions[end - 1])
            }
            return result
        }
        guard unique(in: raw) != nil, let range = unique(in: draft) else { return nil }
        if edit.range(in: draft) != nil { return edit }
        guard draft.range(of: edit.original, options: .literal) == nil,
            edit.original.first?.isWhitespace == false, edit.original.last?.isWhitespace == false,
            draft[range].count <= 80, !draft[range].contains(where: { $0.isNewline })
        else { return nil }
        let located = Result.Edit(original: String(draft[range]), replacement: edit.replacement)
        return located.range(in: draft) == range ? located : nil
    }

    func complete(
        audio: Data, raw: String, draft: String, session: Session, trace: ContextTrace?,
        tailGate: Gate? = nil, hints: (String, String) -> ProofreadingDictionary.Matches
    ) async -> Result {
        guard !cancelled, !Task.isCancelled else { return .init(failure: .unavailable) }
        var offset = 0
        var cut = draft.startIndex
        var queued = [(Task<Result, Never>, Range<String.Index>)]()
        for (index, block) in blocks.enumerated() {
            let point = block.checkpoint
            guard !block.failed, point.endSample <= audio.count / 2,
                raw.utf8.starts(with: point.text.utf8)
            else { break }
            // A polish edit at an internal boundary need not invalidate the next
            // checkpoint. Group consecutive blocks until a reliable cut is found.
            guard let end = Self.boundary(point.text, raw: raw, draft: draft), end > cut,
                (point.endSample == audio.count / 2) == draft[end...].allSatisfy({ $0.isWhitespace })
            else { continue }
            for item in blocks[queued.count...index] {
                queued.append((item.task, cut..<end))
            }
            offset = point.endSample * 2
            cut = end
        }
        for block in blocks.dropFirst(queued.count) {
            block.task.cancel()
            block.stop()
        }
        let suffix = String(draft[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
        trace?.update {
            $0.prefixCount = queued.count
            $0.tailMS = (audio.count - offset) / 32
        }
        // Start the tail immediately. A final in-flight prefix must not delay its upload.
        let tail: Result
        if offset == audio.count {
            tail = .init(edits: [])
        } else {
            let pcm = offset == 0 ? audio : audio.subdata(in: offset..<audio.count)
            let text = offset == 0 ? draft : suffix
            let rawTail = queued.isEmpty ? raw : String(raw.dropFirst(blocks[queued.count - 1].checkpoint.text.count))
            let matches = hints(rawTail, text)
            // A fallback spanning earlier blocks is gated by the aggregate decision.
            let result = await Self.request(session, pcm, text, matches, gate: offset == 0 ? nil : tailGate)
            tail = AstraDictationReview.validated(result, in: text)
        }
        guard !cancelled, !Task.isCancelled else { return .init(failure: .unavailable) }
        guard !queued.isEmpty, tail.failure == nil else { return tail }

        var count = 0
        var edits = [Result.Edit]()
        func collect(_ result: Result, within bounds: Range<String.Index>, firstPass: Bool) {
            count += result.returnedCount ?? 0
            for proposal in result.edits {
                guard let edit = firstPass ? Self.locate(proposal, raw: raw, draft: draft) : proposal,
                    let range = edit.range(in: draft), range.lowerBound >= bounds.lowerBound,
                    range.upperBound <= bounds.upperBound
                else { continue }
                edits.append(edit)
            }
        }
        for (task, span) in queued {
            let result = await task.value
            guard !cancelled, !Task.isCancelled else { return .init(failure: .unavailable) }
            guard result.failure == nil else { return result }
            collect(result, within: span, firstPass: true)
        }
        collect(tail, within: cut..<draft.endIndex, firstPass: false)
        return AstraDictationReview.validated(.init(edits: edits, returnedCount: count), in: draft)
    }
}
