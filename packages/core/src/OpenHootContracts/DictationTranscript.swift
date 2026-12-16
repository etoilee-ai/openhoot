import Foundation

/// What a dictation has heard, or the live draft of a tagged spoken task (`dictation` event).
package struct DictationTranscript: Codable, Equatable, Sendable {
    /// Confirmed words, in order.
    package var text: String
    /// Words still being recognised after `text`; they may change.
    package var unconfirmed: String
    /// The capture has stopped and this is all it heard.
    package var ended: Bool
    /// It ended without a complete transcript (the stream failed): nothing should be typed.
    package var failed: Bool
    /// Confirmed words survived a recognition failure. Useful for editing, unsafe as an instruction.
    package var incomplete = false
    /// The raw transcript is complete. Keep it until polish finishes.
    package var polishing = false
    /// The original transcript was returned because the chosen polisher could not finish.
    package var polishFailed = false
    /// On-device processing times. No sample means the stage did not run or supplied no timing.
    package var recognitionMS: Int?
    package var polishMS: Int?
    /// The App's id for the capture, so another capture cannot accept late words.
    package var id: String?

    package init(
        text: String, unconfirmed: String = "", ended: Bool = false, failed: Bool = false,
        id: String? = nil
    ) {
        self.text = text
        self.unconfirmed = unconfirmed
        self.ended = ended
        self.failed = failed
        self.id = id
    }

    private enum Key: String, CodingKey {
        case text, unconfirmed, ended, failed, incomplete, polishing, polishFailed, recognitionMS, polishMS, id
    }

    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        text = try box.decode(String.self, forKey: .text)
        unconfirmed = try box.decodeIfPresent(String.self, forKey: .unconfirmed) ?? ""
        ended = try box.decodeIfPresent(Bool.self, forKey: .ended) ?? false
        polishing = try box.decodeIfPresent(Bool.self, forKey: .polishing) ?? false
        polishFailed = try box.decodeIfPresent(Bool.self, forKey: .polishFailed) ?? false
        recognitionMS = try box.decodeIfPresent(Int.self, forKey: .recognitionMS)
        polishMS = try box.decodeIfPresent(Int.self, forKey: .polishMS)
        failed = try box.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        incomplete = try box.decodeIfPresent(Bool.self, forKey: .incomplete) ?? false
        id = try box.decodeIfPresent(String.self, forKey: .id)
    }

    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(text, forKey: .text)
        if !unconfirmed.isEmpty { try box.encode(unconfirmed, forKey: .unconfirmed) }
        if ended { try box.encode(true, forKey: .ended) }
        if polishing { try box.encode(true, forKey: .polishing) }
        if polishFailed { try box.encode(true, forKey: .polishFailed) }
        if failed { try box.encode(true, forKey: .failed) }
        if incomplete { try box.encode(true, forKey: .incomplete) }
        try box.encodeIfPresent(recognitionMS, forKey: .recognitionMS)
        try box.encodeIfPresent(polishMS, forKey: .polishMS)
        try box.encodeIfPresent(id, forKey: .id)
    }
}
