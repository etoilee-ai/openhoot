import Foundation

/// A phrase belongs to the screen the speaker saw, even if transcription or
/// a busy planner delivers it several actions later. Keep no pixels or labels.
@MainActor
final class SkydiveHearing {
    struct Moment: Equatable {
        var surface: UUID?
        var action = 0
        var inFlight: String?
        var turn: UUID?
    }

    private var samples = [(ms: Double, moment: Moment)]()
    private(set) var current = Moment()
    private(set) var onset: Moment?
    private var gate: AsyncStream<Void>.Continuation?
    private var stream: AsyncStream<Void>?
    private var unchangedBytes = 0
    private(set) var revision = 0
    private var draftEndMS: Double?
    private(set) var stablePrefix = ""

    func note(at ms: Double, _ update: (inout Moment) -> Void) {
        let old = current
        update(&current)
        guard current != old else { return }
        if samples.count == 64 { samples.removeFirst() }
        samples.append((ms, current))
    }

    func begin(at ms: Double?) {
        guard onset == nil else { return }
        unchangedBytes = 0
        if let ms {
            onset = samples.last(where: { $0.ms <= ms })?.moment ?? samples.first?.moment ?? current
        } else {
            onset = current
        }
        let pair = AsyncStream<Void>.makeStream()
        stream = pair.stream
        gate = pair.continuation
    }

    /// Voice activity can stay high indefinitely even while the decoder consumes
    /// frames. Only new words count as progress, never another acoustic pause.
    func wordsChanged() { unchangedBytes = 0 }

    /// Only a scheduling hint for read-only planning. Two decodes can
    /// arrive together after a stall, so compare the audio they cover.
    func project(from previous: String, to latest: String, through endMS: Double?) {
        stablePrefix = ""
        guard !latest.isEmpty, let endMS, endMS.isFinite, endMS >= 0 else {
            draftEndMS = nil
            return
        }
        defer { self.draftEndMS = endMS }
        guard let draftEndMS, endMS - draftEndMS >= 180 else { return }
        let before = Self.comparable(previous)
        let after = Self.comparable(latest)
        var shared = String(zip(before, after).prefix(while: { $0 == $1 }).map(\.0))
        let count = shared.count
        guard count >= 3 else { return }
        // An incomplete identifier can still grow into another control.
        if before.dropFirst(count).first?.isIdentifierPart == true
            || after.dropFirst(count).first?.isIdentifierPart == true
        {
            while shared.last?.isIdentifierPart == true { shared.removeLast() }
        }
        while let last = shared.last, last.isWhitespace || last.isPunctuation { shared.removeLast() }
        if shared.count >= 3 { stablePrefix = shared }
    }

    /// A recognizer can revise spaces at script boundaries. Leave spaces
    /// between words intact and never use this representation to authorize input.
    private static func comparable(_ words: String) -> String {
        guard words.contains(" "), !words.utf8.allSatisfy({ $0 < 128 }) else { return words }
        return words.replacing(#/(\p{Han}) +(?=[A-Za-z0-9_])/#) { String($0.output.1) }
            .replacing(#/([A-Za-z0-9_]) +(?=\p{Han})/#) { String($0.output.1) }
    }

    func stalled(afterConsuming bytes: Int) -> Bool {
        guard onset != nil else { return false }
        unchangedBytes += bytes
        return unchangedBytes >= 6 * 32_000
    }

    func end() {
        onset = nil
        draftEndMS = nil
        stablePrefix = ""
        gate?.finish()
        gate = nil
        stream = nil
    }

    func resetClock() {
        // After a decoder failure, the interrupted speech might have been a correction.
        if onset != nil { revision &+= 1 }
        end()
        samples = [(0, current)]
    }

    func accepted() { revision &+= 1 }

    /// Backlogged speech is one decision, not a series of pre-authorized
    /// gestures. Preserve each clause, including deliberate repetition.
    func group(_ first: SkydiveSpeechInput, with rest: ArraySlice<SkydiveSpeechInput>) -> (text: String, count: Int) {
        var words = first.text
        var count = 1
        guard !SkydiveOngoing.starts(words), !SkydiveUtterance.isNoise(words),
            !SkydiveUtterance.isCancellation(words), SkydiveOngoing.interruption(words) == nil
        else { return (words, count) }
        for next in rest {
            guard !SkydiveOngoing.starts(next.text), !SkydiveUtterance.isCancellation(next.text),
                SkydiveOngoing.interruption(next.text) == nil, !SkydiveContinuation.incomplete(words),
                !next.unreliable, !SkydiveUtterance.isReportedSpeech(next.text)
            else { break }
            let correction = SkydiveUtterance.isCorrection(next.text)
            let backlog = first.onset?.turn != nil && first.onset?.turn == next.onset?.turn
            guard correction || backlog else { break }
            let combined = words + "\n" + next.text
            guard combined.utf8.count <= 4096 else { break }
            words = combined
            count += 1
        }
        return (words, count)
    }

    /// Only the single writer waits. A silent endpoint or a filler releases
    /// the same call. A genuine follow-up makes the old proposal obsolete.
    func permitsInput() async -> Bool {
        let before = revision
        while let stream, !Task.isCancelled, before == revision {
            for await _ in stream {}
        }
        return !Task.isCancelled && before == revision
    }

    /// Use stable, turn-local relationships rather than exposing window IDs
    /// or letting a stale surface supply an action target.
    func context(for phrase: SkydiveSpeechInput, following: ArraySlice<SkydiveSpeechInput>) -> String? {
        var notes = [String]()
        if let hint = phrase.hint { notes.append(hint) }
        if !following.isEmpty, phrase.onset != nil || following.contains(where: { $0.onset != nil }) {
            notes.append(
                "These \(following.count + 1) speech fragments were waiting together. Resolve them as one evolving request in spoken order before acting."
            )
            var previous = phrase.onset
            for (index, next) in following.enumerated() {
                defer { previous = next.onset }
                guard let before = previous, let after = next.onset else { continue }
                let change: String
                if before.surface != after.surface {
                    change = "the surface changed"
                } else if before.action != after.action || before.inFlight != after.inFlight {
                    change = "action state changed on the same surface"
                } else {
                    change = "no intervening action or surface change was observed"
                }
                let pending = after.inFlight.map { ", \($0) pending" } ?? ""
                notes.append("Before fragment \(index + 2), \(change)\(pending).")
            }
        }
        if let then = phrase.onset {
            if let tool = then.inFlight {
                notes.append("The speaker began while \(tool) was still pending.")
            }
            if then.action != current.action || then.surface != current.surface || then.inFlight != current.inFlight {
                notes.append(
                    "The desktop or pending action changed after speech began. Check what is already satisfied. Do not apply an old request to a newly opened target."
                )
            }
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

extension Character {
    fileprivate var isIdentifierPart: Bool { isASCII && (isLetter || isNumber || self == "_") }
}
