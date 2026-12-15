/// Per-track speech positions on the common capture clock. Keep enough history for the other
/// track to place a reply, even when their recognition windows close at different times.
struct DictationSpeechActivity {
    private let detector: SpeechDetector
    private var analyzed = 0
    private(set) var ranges: [Range<Int>] = []
    var lastSpeech: Int { ranges.last?.upperBound ?? 0 }

    init() throws { detector = try SpeechDetector() }

    mutating func append(_ samples: [Float], through end: Int, finishing: Bool) throws {
        var probabilities = samples.isEmpty ? [] : try detector.feed(samples)
        if finishing { probabilities += try detector.finish() }
        for probability in probabilities {
            let start = analyzed
            analyzed = min(end, start + detector.frameSamples)
            if let last = ranges.last, last.upperBound == start, probability >= 0.25 {
                ranges[ranges.count - 1] = last.lowerBound..<analyzed
            } else if probability >= 0.4 && analyzed > start {
                ranges.append(start..<analyzed)
            }
        }
    }

    func within(_ chunk: DictationChunk) -> [Range<Int>] {
        ranges.compactMap {
            let range = $0.clamped(to: chunk.start..<chunk.end)
            return range.isEmpty ? nil : (range.lowerBound - chunk.start)..<(range.upperBound - chunk.start)
        }
    }

    mutating func discard(before sample: Int) {
        ranges.removeAll { $0.upperBound <= sample }
    }
}

extension DictationChunk {
    /// An untimed recognizer produces one string per decode. Give it separate audio on either
    /// side of a paragraph break or a reply so the strings can be put back in speaking order.
    func spokenPieces(_ speech: [Range<Int>], otherTrack: [Range<Int>]) -> [(chunk: Self, speech: Range<Int>)] {
        guard var spoken = speech.first else { return [] }
        var pieces: [(chunk: Self, speech: Range<Int>)] = []
        var begin = 0
        for next in speech.dropFirst() {
            let gap = (start + spoken.upperBound)..<(start + next.lowerBound)
            let split =
                gap.count > DictationTurn.maximumGapSamples
                || otherTrack.contains {
                    $0.clamped(to: gap).count >= AudioClip.sampleRate * 160 / 1_000
                }
            // Keep the shared two seconds together on both sides of a hard cut.
            let cut = max(freshStart, min(end - trailingOverlap, gap.lowerBound + gap.count / 2))
            if split && gap.contains(cut) && cut > start + begin {
                pieces.append(piece(begin..<(cut - start), speech: spoken))
                begin = cut - start
                spoken = next
            } else {
                spoken = spoken.lowerBound..<next.upperBound
            }
        }
        if pieces.isEmpty { return [(self, spoken)] }
        pieces.append(piece(begin..<samples.count, speech: spoken))
        return pieces
    }

    private func piece(_ audio: Range<Int>, speech: Range<Int>) -> (chunk: Self, speech: Range<Int>) {
        let chunk = Self(
            start: start + audio.lowerBound, freshStart: max(freshStart, start + audio.lowerBound),
            end: start + audio.upperBound, trailingOverlap: audio.upperBound == samples.count ? trailingOverlap : 0,
            samples: Array(samples[audio]))
        return (chunk, (speech.lowerBound - audio.lowerBound)..<(speech.upperBound - audio.lowerBound))
    }
}
