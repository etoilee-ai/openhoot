/// Detect utterances on the original PCM sample clock, independently of upload size.
struct SpeechSegmenter {
    enum Event: Equatable {
        case window(Range<Int>)
        case utteranceEnded(Range<Int>)
    }

    private let frameSamples: Int
    // Meeting's rolling recognizer adds its own overlapping cuts.
    private let maxSamples: Int?
    /// The shortest silence that ends an utterance, whatever its length.
    private let minimumPause: Int
    private let dictation: Bool
    private let preRoll = AudioClip.sampleRate * 450 / 1000
    private let onset = AudioClip.sampleRate * 64 / 1000
    private var candidateStart: Int?
    private var utteranceStart: Int?
    private var windowStart = 0
    private var firstSpeech = 0
    private var lastSpeech = 0
    private var replyDuringPause = 0
    private var voicedSamples = 0
    private var lastBoundary = 0
    private var analyzed = 0

    init(frameSamples: Int, maxSamples: Int, minimumPauseMS: Int = 0, dictation: Bool = false) {
        self.frameSamples = frameSamples
        self.maxSamples = min(maxSamples, 25 * AudioClip.sampleRate)
        minimumPause = AudioClip.sampleRate * minimumPauseMS / 1_000
        self.dictation = dictation
    }

    init(meetingFrameSamples: Int) {
        frameSamples = meetingFrameSamples
        maxSamples = nil
        minimumPause = 0
        dictation = false
    }

    var active: Range<Int>? {
        guard utteranceStart != nil, lastSpeech > windowStart else { return nil }
        return windowStart..<analyzed
    }

    /// A hint only, never an endpoint. Resumed speech invalidates an older decode.
    func quietAfterDraft(decodedThrough: Int, unchangedSince: Int) -> Bool {
        guard utteranceStart != nil, windowStart == utteranceStart,
            decodedThrough >= lastSpeech, analyzed - unchangedSince >= AudioClip.sampleRate / 4
        else { return false }
        let pause = voicedSamples < AudioClip.sampleRate * 3 / 2 ? 1_100 : 960
        return analyzed - lastSpeech >= AudioClip.sampleRate * pause / 1_000
    }

    /// Keep the start of a quiet syllable while waiting for the onset decision.
    var retainFrom: Int {
        utteranceStart != nil ? windowStart : max(lastBoundary, (candidateStart ?? analyzed) - preRoll)
    }

    mutating func accept(_ probabilities: [Float], through received: Int, otherTrack: [Float] = []) -> [Event] {
        var events: [Event] = []
        for (index, probability) in probabilities.enumerated() {
            let frameStart = analyzed
            analyzed = min(analyzed + frameSamples, received)  // The flushed final frame can be short.
            if utteranceStart == nil {
                if probability >= 0.4 {
                    let start = candidateStart ?? frameStart
                    candidateStart = start
                    if analyzed - start >= onset {
                        windowStart = max(lastBoundary, start - preRoll)
                        utteranceStart = windowStart
                        firstSpeech = start
                        replyDuringPause = 0
                        lastSpeech = analyzed
                        voicedSamples = analyzed - start
                    }
                } else {
                    candidateStart = nil
                }
            } else if probability >= 0.25 {
                lastSpeech = analyzed
                voicedSamples += analyzed - frameStart
                replyDuringPause = 0
            } else if index < otherTrack.count, otherTrack[index] >= 0.4 {
                replyDuringPause += analyzed - frameStart
            }

            // Preserve continuous speech on both sides of the model's context limit.
            while let maxSamples, utteranceStart != nil, analyzed - windowStart >= maxSamples {
                let end = windowStart + maxSamples
                if lastSpeech > windowStart { events.append(.window(windowStart..<end)) }
                windowStart = end
                if dictation { voicedSamples = max(0, lastSpeech - end) }
            }
            if let start = utteranceStart,
                analyzed - lastSpeech
                    >= requiredSilenceSamples(segmentLength: analyzed - (dictation ? windowStart : start))
            {
                events += finish()
            }
        }
        return events
    }

    /// Silence or the end of capture closes the utterance, even when the last window ended exactly at its limit.
    mutating func finish() -> [Event] {
        guard let start = utteranceStart else { return [] }
        var events: [Event] = []
        if let active { events.append(.window(active)) }
        events.append(.utteranceEnded(start..<analyzed))
        lastBoundary = analyzed
        utteranceStart = nil
        candidateStart = nil
        return events
    }

    private func requiredSilenceSamples(segmentLength: Int) -> Int {
        if maxSamples == nil {
            // Only speech in this track's pause can interrupt. Preserve true overlap.
            if replyDuringPause >= AudioClip.sampleRate * 160 / 1_000 {
                return AudioClip.sampleRate * 300 / 1_000
            }
            return lastSpeech - firstSpeech < 6 * AudioClip.sampleRate
                ? 3 * AudioClip.sampleRate : AudioClip.sampleRate * 600 / 1_000
        }
        // Count voiced frames so a hesitation cannot age a short phrase out of its longer grace period.
        if voicedSamples < AudioClip.sampleRate * 3 / 2 {
            return max(minimumPause, AudioClip.sampleRate * 1_100 / 1_000)
        }
        let milliseconds = segmentLength >= 8 * AudioClip.sampleRate ? 300 : 600
        return max(minimumPause, AudioClip.sampleRate * milliseconds / 1_000)
    }
}
