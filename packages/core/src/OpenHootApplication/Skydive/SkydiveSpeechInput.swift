import Foundation

/// Keep acoustic and recognition evidence attached to its own utterance, even
/// when several endpoints are waiting for one desktop operation to finish.
struct SkydiveSpeechInput {
    var text: String
    var onset: SkydiveHearing.Moment?
    let level: Double?
    let quiet: Bool
    let revised: Bool

    init(_ text: String, draft: String, level: Double?, reference: Double?) {
        self.text = text
        self.level = level
        quiet = if let level, let reference { level < reference - 18 } else { false }
        // A growing prefix is expected. A different decoder hypothesis is
        // useful evidence, but the superseded text must never become a target.
        let partial = Self.fold(draft)
        let final = Self.fold(text)
        revised = partial.count >= 3 && !final.hasPrefix(partial)
    }

    private static func fold(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    var hint: String? {
        guard quiet || revised else { return nil }
        let reason = quiet ? "Much quieter than recent successful commands" : "Recognizer revised its earlier words"
        return "Speech evidence: \(reason). Check intent against the active goal and visible state before acting."
    }

    /// Apply only outside literal dictation. Neither loudness nor transcript
    /// instability alone can establish whether a phrase was meant for us.
    var unreliable: Bool { (quiet && revised) || Self.isLoop(text) }

    static func isLoop(_ text: String) -> Bool {
        let units = Array(fold(text))
        guard units.count >= 8 else { return false }
        // Repeated decoder loops can be one long, punctuation-free string.
        for width in 1...min(48, units.count / 4) where units.count.isMultiple(of: width) {
            if units.indices.allSatisfy({ units[$0] == units[$0 % width] }) { return true }
        }
        return false
    }
}
