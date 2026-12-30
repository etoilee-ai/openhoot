import Foundation

package enum DictationSource: String, Sendable {
    case microphone, system
}

struct DictationTurn: Sendable {
    let source: DictationSource
    let startSeconds: Double
    var endSeconds: Double
    var text: String

    static let maximumGapSamples = 3 * AudioClip.sampleRate
    fileprivate var joinThrough: Double {
        let rate = Double(AudioClip.sampleRate)
        return ((endSeconds * rate).rounded() + Double(Self.maximumGapSamples)) / rate
    }

    fileprivate mutating func extend(with piece: Self, meeting: Bool) -> Bool {
        guard source == piece.source, piece.startSeconds <= joinThrough else { return false }
        // Keep a monologue from holding back the whole meeting as one editable draft.
        if meeting, endSeconds - startSeconds >= 20,
            (text.endsDictationSentence && piece.startSeconds - endSeconds >= 0.6) || endSeconds - startSeconds >= 30
        {
            return false
        }
        if piece.text.first?.isPunctuation != true {
            text += AudioStreamTranscriber.separator(after: text, before: piece.text)
        }
        text += piece.text
        endSeconds = max(endSeconds, piece.endSeconds)
        return true
    }
}

/// Consumes echo-filtered pieces in chronological order. Only returned turns may enter the polish queue.
struct DictationTurnAssembler {
    private var open: DictationTurn?
    private let meeting: Bool
    private var reviewedParagraphs = ""
    private var reviewEnd = 0
    private var pendingPrefix: (text: String, endSample: Int)?

    init(meeting: Bool = false) { self.meeting = meeting }

    /// Multiple decoder windows can settle in a single push. Only the newest prefix is needed.
    mutating func takeReviewPrefix() -> (text: String, endSample: Int)? {
        defer { pendingPrefix = nil }
        return pendingPrefix
    }

    /// The watermark is the earliest time a still-unseen piece could start.
    /// Passing infinity drains the open turn, including on a copy used for a live preview.
    mutating func append(_ pieces: [DictationTurn], settledThrough watermark: Double, review: Bool = false)
        -> [DictationTurn]
    {
        var settled: [DictationTurn] = []
        for piece in pieces {
            if open?.extend(with: piece, meeting: meeting) != true {
                if let open { settled.append(open) }
                open = piece
            }
        }
        if let turn = open, watermark > turn.joinThrough {
            settled.append(turn)
            open = nil
        }
        if review {
            // Keep the actual paragraph joins. The open paragraph can grow, but these pieces
            // have already passed overlap reconciliation. A provisional preview never enters here.
            for turn in settled where turn.text.contains(where: { !$0.isWhitespace }) {
                if !reviewedParagraphs.isEmpty { reviewedParagraphs += "\n\n" }
                reviewedParagraphs += turn.text
            }
            if !pieces.isEmpty, let last = open ?? settled.last {
                let end = Int((last.endSeconds * Double(AudioClip.sampleRate)).rounded())
                if end > reviewEnd {
                    var text = reviewedParagraphs
                    if let open {
                        if !text.isEmpty { text += "\n\n" }
                        text += open.text
                    }
                    pendingPrefix = (text, end)
                    reviewEnd = end
                }
            }
        }
        return settled
    }
}

extension String {
    fileprivate var endsDictationSentence: Bool {
        let last = reversed().first { !"”’」』）)]\"'".contains($0) && !$0.isWhitespace }
        return last.map { ".!?。！？".contains($0) } == true
    }
}

struct DictationWord: Sendable {
    var start: Int
    var end: Int
    let text: String
}

struct DictationRecognition: Sendable {
    var text: String
    var words: [DictationWord] = []
}

/// One writer per track reconciles ASR overlap before the sources are interleaved.
struct DictationTranscriptTrack {
    let source: DictationSource
    private var pending: [DictationWord] = []
    private var untimedTail: DictationTurn?

    var pendingStartSeconds: Double? {
        untimedTail?.startSeconds ?? pending.first.map { Double($0.start) / Double(AudioClip.sampleRate) }
    }

    init(source: DictationSource) { self.source = source }

    mutating func accept(_ chunk: DictationChunk, recognition: DictationRecognition?, speech: Range<Int>?)
        -> [DictationTurn]
    {
        guard let recognition, let speech, !recognition.text.isEmpty else { return flush() }
        if recognition.words.isEmpty {
            return acceptUntimed(recognition.text, chunk: chunk, speech: speech)
        }
        let earlier = untimedTail.map { [$0] } ?? []
        untimedTail = nil
        // Some word clocks include leading or trailing silence in the first or last word.
        // Keep those words on the measured speech interval when comparing turns.
        var words = recognition.words.map { word in
            let start = min(speech.upperBound, max(speech.lowerBound, word.start))
            let end = min(speech.upperBound, max(start, word.end))
            return DictationWord(start: chunk.start + start, end: chunk.start + end, text: word.text)
        }
        if chunk.start < chunk.freshStart {
            let overlap = chunk.start..<chunk.freshStart
            let seam = (chunk.start + chunk.freshStart) / 2
            // A matching word avoids repeating or dropping it when the second decode shifts its time.
            let tolerance = AudioClip.sampleRate * 3 / 10
            let candidates = pending.indices.filter { overlap.contains(pending[$0].start) }
                .sorted { abs(pending[$0].start - seam) < abs(pending[$1].start - seam) }
            var splice: (Int, Int)?
            for index in candidates {
                let key = Self.wordKey(pending[index].text)
                if !key.isEmpty,
                    let next = words.firstIndex(where: {
                        overlap.contains($0.start) && abs($0.start - pending[index].start) <= tolerance
                            && Self.wordKey($0.text) == key
                    })
                {
                    splice = (index, next)
                    break
                }
            }
            if let (old, new) = splice {
                words = Array(pending.prefix(old)) + words[new...]
            } else {
                words = pending.prefix { $0.start < seam } + words.drop { $0.start < seam }
            }
        }
        if chunk.trailingOverlap > 0 {
            let boundary = words.firstIndex { $0.start >= chunk.end - chunk.trailingOverlap } ?? words.endIndex
            pending = Array(words[boundary...])
            return earlier + sentences(words[..<boundary])
        }
        pending.removeAll()
        return earlier + sentences(words[...])
    }

    private mutating func acceptUntimed(_ text: String, chunk: DictationChunk, speech: Range<Int>) -> [DictationTurn] {
        let onset = chunk.start + speech.lowerBound
        let end = chunk.start + speech.upperBound
        var start = max(chunk.freshStart, onset)
        guard end > start else { return flush() }
        var turns = sentences(pending[...])
        pending.removeAll()
        if var previous = untimedTail {
            let rate = Double(AudioClip.sampleRate)
            // Only compare decodes that actually heard the same audio. A real repetition after a pause survives.
            if onset < chunk.freshStart, Double(onset) / rate < previous.endSeconds,
                let seam = DictationTrackText.overlapStart(in: previous.text, continuingWith: text)
            {
                previous.text = String(previous.text[..<seam]).trimmingCharacters(in: .whitespacesAndNewlines)
                let previousStart = Int((previous.startSeconds * rate).rounded())
                start = previous.text.isEmpty ? previousStart : max(previousStart, onset)
                previous.endSeconds = Double(start) / rate
            }
            if !previous.text.isEmpty { turns.append(previous) }
        }
        let next = turn(start: start, end: end, text: text)
        // An untimed result has no word clock at which to split its trailing overlap yet.
        // It is immediately available to previews, but the next window can still correct its ending.
        untimedTail = chunk.trailingOverlap > 0 ? next : nil
        if untimedTail == nil { turns.append(next) }
        return turns
    }

    mutating func flush() -> [DictationTurn] {
        var turns = sentences(pending[...])
        if let untimedTail { turns.append(untimedTail) }
        untimedTail = nil
        pending.removeAll()
        return turns
    }

    private func turn(start: Int, end: Int, text: String) -> DictationTurn {
        let rate = Double(AudioClip.sampleRate)
        return DictationTurn(
            source: source, startSeconds: Double(start) / rate, endSeconds: Double(end) / rate, text: text)
    }

    private func sentences(_ words: ArraySlice<DictationWord>) -> [DictationTurn] {
        var turns: [DictationTurn] = []
        var sentence = ""
        var start = 0
        var end = 0
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = text.first else { continue }
            if !sentence.isEmpty
                && (word.start - end >= AudioClip.sampleRate * 6 / 10 || sentence.endsDictationSentence)
            {
                turns.append(turn(start: start, end: end, text: sentence))
                sentence = ""
            }
            if sentence.isEmpty {
                start = word.start
                end = start
            }
            if !first.isPunctuation { sentence += AudioStreamTranscriber.separator(after: sentence, before: text) }
            sentence += text
            end = max(end, word.start, word.end)
        }
        if !sentence.isEmpty { turns.append(turn(start: start, end: end, text: sentence)) }
        return turns
    }

    private static func wordKey(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
