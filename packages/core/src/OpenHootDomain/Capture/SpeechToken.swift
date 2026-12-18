import Foundation

/// A provider token or a source-attributed paragraph from local dictation.
package struct SpeechToken: Equatable, Sendable {
    package let text: String
    /// A local dictation turn. Draft turns are delivered together and may be replaced.
    package let isDictationParagraph: Bool
    package let isFinal: Bool
    /// First confirmed voice frame of a Skydive utterance. Its startMS excludes decoder pre-roll.
    package let isSpeechBegan: Bool
    /// A short acoustic pause, before the recognizer has sealed its current draft.
    package let isSpeechPause: Bool
    package let speaker: String?
    package let startMS: Double?
    package let endMS: Double?
    /// Full acoustic utterance on an endpoint, when the provider knows its bounds even for unrecognized audio.
    package let utteranceRangeMS: Range<Double>?
    package init(
        text: String, isFinal: Bool, speaker: String? = nil, startMS: Double? = nil,
        endMS: Double? = nil, utteranceRangeMS: Range<Double>? = nil, isDictationParagraph: Bool = false,
        isSpeechPause: Bool = false, isSpeechBegan: Bool = false
    ) {
        self.text = text
        self.isDictationParagraph = isDictationParagraph
        self.isFinal = isFinal
        self.isSpeechBegan = isSpeechBegan
        self.isSpeechPause = isSpeechPause
        self.speaker = speaker
        self.startMS = startMS
        self.endMS = endMS
        self.utteranceRangeMS = utteranceRangeMS
    }
    package var isEndpoint: Bool { isFinal && (text == "<end>" || text == "<fin>") }
}
