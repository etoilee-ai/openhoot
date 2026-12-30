import Foundation
import OpenHootContracts

/// One capture. Checkpoints are cumulative, but each turn owns only its new PCM and text.
@MainActor
final class AudioDraftSegments {
    typealias Checkpoint = DictationTranscript.ReviewPrefix
    typealias Generate = @MainActor (Request) async -> String?

    struct Request {
        let pcm: Data
        let raw: String
        let context: [String]
        let terms: [String]
        let previous: String
        let final: Bool
    }

    @MainActor private final class Part {
        let through: Checkpoint
        var task: Task<Void, Never>?
        var output: String?

        init(_ through: Checkpoint) { self.through = through }
    }

    private var parts = [Part]()
    private(set) var preparing: Task<Void, Never>?
    private var sealed = false
    private var cancelled = false
    private var verified = false

    func stage(
        _ next: Checkpoint, audio: Data, context: TemporaryDictionary,
        spellings: @escaping @MainActor (String) -> [String],
        enabled: @escaping @MainActor () -> Bool, generate: @escaping Generate
    ) {
        let start = parts.last?.through.endSample ?? 0
        let previous = parts.last?.through.text ?? ""
        // Skip a busy checkpoint, never its words. The next checkpoint includes them.
        guard !sealed, preparing == nil, parts.lazy.filter({ $0.task != nil }).prefix(2).count < 2,
            next.endSample > start, next.endSample <= audio.count / 2,
            next.text.utf8.starts(with: previous.utf8),
            let raw = Self.suffix(next.text, after: previous), !raw.isEmpty
        else { return }
        let pcm = audio.subdata(in: start * 2..<next.endSample * 2)
        preparing = Task { [weak self] in
            defer { self?.preparing = nil }
            guard let lines = await context.recordingBody(), let self, !sealed, enabled(), !Task.isCancelled else {
                return
            }
            launch(
                next,
                request: Request(
                    pcm: pcm, raw: raw, context: lines, terms: spellings(raw),
                    previous: String(previous.suffix(96)), final: false), enabled: enabled, generate: generate)
        }
    }

    private func launch(
        _ point: Checkpoint, request: Request, enabled: @escaping @MainActor () -> Bool, generate: @escaping Generate
    ) {
        let part = Part(point)
        parts.append(part)
        let index = parts.count
        part.task = Task { [weak part, weak self] in
            defer { part?.task = nil }
            guard !Task.isCancelled, enabled(), request.final || self?.sealed == false else { return }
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
        preparing?.cancel()
        preparing = nil
    }

    func cancel() {
        seal()
        cancelled = true
        for part in parts { part.task?.cancel() }
        parts.removeAll()
    }

    /// The final transcript wins if the recognizer revised an earlier boundary.
    func finish(
        audio: Data, raw: String, context: [String], terms: [String],
        enabled: @escaping @MainActor () -> Bool, generate: @escaping Generate
    ) async {
        guard sealed, !cancelled, !verified else { return }
        verified = true
        while let last = parts.last {
            let point = last.through
            if raw.utf8.starts(with: point.text.utf8), let tail = Self.suffix(raw, after: point.text),
                tail.isEmpty || point.endSample < audio.count / 2
            {
                break
            }
            parts.removeLast().task?.cancel()
        }
        let previous = parts.last?.through.text ?? ""
        let offset = (parts.last?.through.endSample ?? 0) * 2
        if let tail = Self.suffix(raw, after: previous), !tail.isEmpty {
            let pcm = offset == 0 ? audio : audio.subdata(in: offset..<audio.count)
            launch(
                .init(text: raw, endSample: audio.count / 2),
                request: Request(
                    pcm: pcm, raw: tail, context: context, terms: terms,
                    previous: String(previous.suffix(96)), final: true), enabled: enabled, generate: generate)
        }
        // The tail is already running, even when the last prefix is still in flight.
        for part in parts {
            if cancelled || Task.isCancelled { return }
            await part.task?.value
        }
    }

    private static func suffix(_ text: String, after prefix: String) -> String? {
        guard prefix.utf8.count <= text.utf8.count,
            let start = String.Index(text.utf8.index(text.utf8.startIndex, offsetBy: prefix.utf8.count), within: text)
        else { return nil }
        return text[start...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Snapshot once. Preserve ASR verbatim in unfinished ranges, including a stalled tail.
    func snapshot(raw: String) -> (text: String, complete: Bool)? {
        guard verified, !cancelled else { return nil }
        let ready = parts.compactMap(\.output).count
        InputDiagnostics.record("astraPolish", "parts=\(parts.count) ready=\(ready) original=\(parts.count - ready)")
        guard ready > 0 else { return nil }
        var text = ""
        var start = raw.startIndex
        for part in parts {
            let end = raw.utf8.index(raw.utf8.startIndex, offsetBy: part.through.text.utf8.count)
            let source = raw[start..<end]
            defer { start = end }
            let output = part.output ?? String(source)
            let content = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            if !text.isEmpty {
                let gap =
                    String(raw[..<start].reversed().prefix(while: \.isWhitespace).reversed())
                    + String(source.prefix(while: \.isWhitespace))
                let lineBreak = String(output.prefix(while: \.isNewline).prefix(2))
                text += lineBreak.isEmpty || gap.contains(where: \.isNewline) ? gap : lineBreak
            }
            text += content
        }
        return (text, ready == parts.count)
    }
}
