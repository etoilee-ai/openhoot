import Foundation

package enum DictationSourceLabel {
    package static let microphone = "You"
    package static let system = "Them"

    package static func isSystemSpeech(speaker: String?, text: String) -> Bool {
        speaker?.trimmingCharacters(in: .whitespacesAndNewlines) == system && text.contains { !$0.isWhitespace }
    }

    package static func visible(_ speaker: String?, includesSystemSpeech: Bool) -> String? {
        speaker == microphone && !includesSystemSpeech ? nil : speaker
    }
}

package struct TranscriptSentence: Codable, Equatable, Sendable {
    package init(speaker: String? = nil, text: String, n: Int? = nil) {
        self.speaker = speaker
        self.text = text
        self.n = n
    }
    package var speaker: String?
    package var text: String
    /// The live sentence number task sources refer to; absent on recovered speech, older records
    /// and older helpers.
    package var n: Int?
}
