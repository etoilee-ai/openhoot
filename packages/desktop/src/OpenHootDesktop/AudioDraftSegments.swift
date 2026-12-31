import Foundation
import OpenHootContracts

/// The helper reports cumulative, stable microphone checkpoints. Each turn owns only the
/// audio and words since the preceding accepted checkpoint, even when turns finish out of order.
@MainActor
final class AudioDraftSegments {
    typealias Checkpoint = DictationTranscript.ReviewPrefix
    typealias Generate = @MainActor (Request) async -> AudioDraftOutput?

    struct Request {
        let pcm: Data
        let raw: String
        let terms: [String]
        let previous: String
        let rawEnd: String
        let final: Bool
    }

    @MainActor private final class Part {
        let through: Checkpoint
        let previous: String
        var task: Task<Void, Never>?
        var output: AudioDraftOutput?

        init(_ through: Checkpoint, previous: String) {
            self.through = through
            self.previous = previous
        }
    }

    private var parts = [Part]()
    private var sealed = false
    private var cancelled = false
    private var finalRaw: String?
    var hasParts: Bool { !parts.isEmpty }

    func stage(
        _ next: Checkpoint, audio: Data, terms: [String],
        enabled: @escaping @MainActor () -> Bool, generate: @escaping Generate
    ) {
        // A busy checkpoint is covered by the next cumulative update or the final tail.
        guard !sealed, enabled(), parts.lazy.filter({ $0.task != nil }).prefix(2).count < 2 else { return }
        launch(next, audio: audio, terms: terms, final: false, enabled: enabled, generate: generate)
    }

    private func launch(
        _ next: Checkpoint, audio: Data, terms: [String], final: Bool,
        enabled: @escaping @MainActor () -> Bool, generate: @escaping Generate
    ) {
        let start = parts.last?.through.endSample ?? 0
        let previous = parts.last?.through.text ?? ""
        guard next.endSample > start, next.endSample <= audio.count / 2,
            let raw = Self.suffix(next.text, after: previous), !raw.isEmpty
        else { return }
        let range = (audio.startIndex + start * 2)..<(audio.startIndex + next.endSample * 2)
        let request = Request(
            pcm: audio.subdata(in: range), raw: raw, terms: terms,
            previous: AudioDraftOutput.previousContext(assemble(previous).text),
            rawEnd: String(previous.suffix(48)), final: final)
        let part = Part(next, previous: request.previous)
        parts.append(part)
        let index = parts.count
        part.task = Task { [weak part] in
            defer { part?.task = nil }
            guard part != nil, !Task.isCancelled, enabled() else { return }
            let start = ContinuousClock.now
            let output = await generate(request)
            guard !Task.isCancelled, enabled() else { return }
            part?.output = output
            let ms = Int(start.duration(to: .now) / .milliseconds(1))
            InputDiagnostics.record(
                "astraPolish",
                "part=\(index) final=\(request.final) audioMS=\(request.pcm.count / 32) ms=\(ms) ready=\(output != nil)"
            )
        }
    }

    func seal() {
        sealed = true
    }

    func cancel() {
        sealed = true
        cancelled = true
        for part in parts { part.task?.cancel() }
        parts.removeAll()
        finalRaw = nil
    }

    func finish(
        audio: Data, raw: String, terms: [String],
        enabled: @escaping @MainActor () -> Bool, generate: @escaping Generate
    ) async {
        guard sealed, !cancelled, finalRaw == nil else { return }
        guard !Task.isCancelled, enabled(), !raw.isEmpty, !audio.isEmpty, audio.count.isMultiple(of: 2) else {
            return cancel()
        }
        finalRaw = raw
        // If final ASR changed a boundary, replay from the last matching audio sample.
        while let point = parts.last?.through {
            if point.endSample <= audio.count / 2, let tail = Self.suffix(raw, after: point.text),
                tail.isEmpty || point.endSample < audio.count / 2
            {
                break
            }
            parts.removeLast().task?.cancel()
        }
        // Reserve the tail's turn immediately, even if both prefix turns are still busy.
        launch(
            .init(text: raw, endSample: audio.count / 2), audio: audio, terms: terms,
            final: true, enabled: enabled, generate: generate)
        let tasks = parts.compactMap(\.task)
        await withTaskCancellationHandler {
            for task in tasks { await task.value }
        } onCancel: {
            for task in tasks { task.cancel() }
        }
        if Task.isCancelled || !enabled() { cancel() }
    }

    private static func suffix(_ text: String, after prefix: String) -> String? {
        guard text.utf8.starts(with: prefix.utf8),
            let start = String.Index(text.utf8.index(text.utf8.startIndex, offsetBy: prefix.utf8.count), within: text)
        else { return nil }
        return text[start...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func snapshot(raw: String) -> (text: String, complete: Bool)? {
        guard let finalRaw, finalRaw.utf8.elementsEqual(raw.utf8), !cancelled else { return nil }
        let ready = parts.compactMap(\.output).count
        InputDiagnostics.record("astraPolish", "parts=\(parts.count) ready=\(ready) original=\(parts.count - ready)")
        guard ready > 0 else { return nil }
        let draft = assemble(raw)
        return (draft.text, draft.complete && ready == parts.count)
    }

    /// Pending and failed parts contribute only their own ASR span. Later turns can revise
    /// earlier wording, including a speaker withdrawing a date already heard in another part.
    private func assemble(_ raw: String) -> (text: String, complete: Bool) {
        var text = ""
        var complete = true
        var start = raw.startIndex
        for part in parts {
            let end = raw.utf8.index(raw.utf8.startIndex, offsetBy: part.through.text.utf8.count)
            let source = raw[start..<end]
            defer { start = end }
            var output = part.output?.text ?? String(source)
            if let edits = part.output?.revisions, !edits.isEmpty {
                if let revised = Self.revise(text, previous: part.previous, with: edits) {
                    text = revised
                } else {
                    // A concurrent turn changed the target. Preserve the spoken
                    // correction instead of losing it along with the stale edit.
                    output = String(source)
                    complete = false
                }
            }
            let content = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            if !text.isEmpty {
                let gap =
                    String(raw[..<start].reversed().prefix(while: \.isWhitespace).reversed())
                    + String(source.prefix(while: \.isWhitespace))
                let lineBreak = String(output.prefix(while: \.isNewline).prefix(2))
                if !lineBreak.isEmpty {
                    text += lineBreak
                } else if !gap.isEmpty {
                    text += gap
                } else if Self.needsSpace(text.last, content.first) {
                    text += " "
                }
            }
            text += content
        }
        return (text, complete)
    }

    private static func needsSpace(_ left: Character?, _ right: Character?) -> Bool {
        guard let left, let right else { return false }
        func ideograph(_ c: Character) -> Bool { c.unicodeScalars.first?.properties.isIdeographic == true }
        func latin(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
        return ideograph(left) && latin(right) || latin(left) && ideograph(right)
    }

    /// Resolve every edit in the original coordinates before changing any text.
    static func revise(_ draft: String, previous text: String, with edits: [AudioDraftOutput.Revision]) -> String? {
        guard !text.isEmpty else { return nil }
        var ranges: [(range: Range<String.Index>, replacement: String)] = []
        for edit in edits {
            guard let range = text.range(of: edit.before, options: .literal),
                range == text.range(of: edit.before, options: [.literal, .backwards])
            else { return nil }
            ranges.append((range, edit.after))
        }
        if !AudioDraftOutput.hasWholeSuffix(text, in: draft) {
            // Only rebase a single end-of-draft replacement at the cut.
            guard edits.count == 1, let edit = edits.first, AudioDraftOutput.hasWholeSuffix(edit.before, in: text)
            else { return nil }
            // A completed prefix can drop the ASR sentence stop when the next
            // segment continues a name or a clause. Still require the exact words
            // at the join. Never strip a question mark or normalize an identifier.
            var quote = edit.before
            if !draft.hasSuffix(quote), quote.last == "。" || quote.last == "." {
                quote.removeLast()
            }
            if AudioDraftOutput.hasWholeSuffix(quote, in: draft) {
                return (String(draft.dropLast(quote.count)) + edit.after)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // Both turns can correct the same words. If the pending prefix
            // already produced the entire new paragraph up to the cut, append
            // only its missing continuation. Never overwrite different words.
            guard !edit.after.isEmpty else { return nil }
            if AudioDraftOutput.hasWholeSuffix(edit.after, in: draft) { return draft }
            guard let boundary = draft.lastIndex(where: \.isNewline) else { return nil }
            var line = draft[draft.index(after: boundary)...]
            if line.last == "。" || line.last == "." { line = line.dropLast() }
            let continuation = edit.after.drop(while: \.isNewline)
            guard !line.isEmpty, continuation.hasPrefix(line), edit.before.last == "。" || edit.before.last == ".",
                !AudioDraftOutput.splitsNumber(continuation, at: continuation.dropFirst(line.count).startIndex)
            else { return nil }
            return String(draft[...boundary] + continuation)
        }
        var result = String(draft.dropLast(text.count))
        var start = text.startIndex
        for (range, replacement) in ranges.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard start <= range.lowerBound else { return nil }
            result += text[start..<range.lowerBound] + replacement
            start = range.upperBound
        }
        result += text[start...]
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
