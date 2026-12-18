/// Detect utterances on the original PCM sample clock, independently of upload size.
struct SpeechSegmenter {
    enum Event: Equatable {
        case speechBegan(Int)
        case window(Range<Int>)
        case utteranceEnded(Range<Int>)
    }

    private let frameSamples: Int
    private let maxSamples: Int
    /// The shortest silence that ends an utterance, whatever its length.
    private let minimumPause: Int
    private let dictation: Bool
    private let skydive: Bool
    private let preRoll = AudioClip.sampleRate * 450 / 1000
    private let onset = AudioClip.sampleRate * 64 / 1000
    private var candidateStart: Int?
    private var utteranceStart: Int?
    private var windowStart = 0
    private var lastSpeech = 0
    private var voicedSamples = 0
    private var lastBoundary = 0
    private var analyzed = 0

    init(
        frameSamples: Int, maxSamples: Int, minimumPauseMS: Int = 0, dictation: Bool = false,
        skydive: Bool = false
    ) {
        self.frameSamples = frameSamples
        self.maxSamples = min(maxSamples, 25 * AudioClip.sampleRate)
        minimumPause = AudioClip.sampleRate * minimumPauseMS / 1_000
        self.dictation = dictation
        self.skydive = skydive
    }

    var hearingSpeech: Bool { utteranceStart != nil || candidateStart != nil }

    /// Share the detector's speech clock. This hint never shortens the endpoint silence.
    var approachingEndpoint: Bool {
        skydive && utteranceStart != nil && analyzed - lastSpeech >= AudioClip.sampleRate * 64 / 1_000
    }

    var active: Range<Int>? {
        guard utteranceStart != nil, lastSpeech > windowStart else { return nil }
        return windowStart..<analyzed
    }

    /// Keep the start of a quiet syllable while waiting for the onset decision.
    var retainFrom: Int {
        utteranceStart != nil ? windowStart : max(lastBoundary, (candidateStart ?? analyzed) - preRoll)
    }

    mutating func accept(_ probabilities: [Float], through received: Int) -> [Event] {
        var events: [Event] = []
        for probability in probabilities {
            let frameStart = analyzed
            analyzed = min(analyzed + frameSamples, received)  // The flushed final frame can be short.
            if utteranceStart == nil {
                if probability >= 0.4 {
                    let start = candidateStart ?? frameStart
                    candidateStart = start
                    if analyzed - start >= onset {
                        // The decoder needs pre-roll. An interruption belongs to
                        // the first voiced frame, not to the preceding silence.
                        if skydive { events.append(.speechBegan(start)) }
                        windowStart = max(lastBoundary, start - preRoll)
                        utteranceStart = windowStart
                        lastSpeech = analyzed
                        voicedSamples = analyzed - start
                    }
                } else {
                    candidateStart = nil
                }
            } else if probability >= 0.25 {
                lastSpeech = analyzed
                voicedSamples += analyzed - frameStart
            }

            // Preserve continuous speech on both sides of the model's context limit.
            while utteranceStart != nil, analyzed - windowStart >= maxSamples {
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
        // Keep the actual last voiced sample for command latency measurements.
        events.append(.utteranceEnded(start..<(skydive ? lastSpeech : analyzed)))
        lastBoundary = analyzed
        utteranceStart = nil
        candidateStart = nil
        return events
    }

    private func requiredSilenceSamples(segmentLength: Int) -> Int {
        if skydive { return max(minimumPause, AudioClip.sampleRate * 96 / 1_000) }
        // Count voiced frames so a hesitation cannot age a short phrase out of its longer grace period.
        if voicedSamples < AudioClip.sampleRate * 3 / 2 {
            return max(minimumPause, AudioClip.sampleRate * 1_100 / 1_000)
        }
        let milliseconds = segmentLength >= 8 * AudioClip.sampleRate ? 300 : 600
        return max(minimumPause, AudioClip.sampleRate * milliseconds / 1_000)
    }
}
