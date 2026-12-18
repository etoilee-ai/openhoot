import Foundation

/// Times are positions on the 16 kHz input clock. A final model window can be part of a longer utterance.
package enum LiveSegmentEvent: Sendable {
    case speechBegan(startSample: Int)
    case speechPause
    case partial(startSample: Int, text: String)
    case final(samples: Range<Int>, text: String)
    case dictationParagraph(samples: Range<Int>, source: DictationSource?, text: String, isFinal: Bool = true)
    case utteranceEnded(samples: Range<Int>)
}

/// Stop can return recovered words and still report that part of the recording is missing.
package struct IncompleteLocalTranscript: LocalizedError {
    static let message = "The local model reached its output limit. The transcript is incomplete."
    package let segments: [LiveSegmentEvent]
    package var errorDescription: String? { Self.message }
}
