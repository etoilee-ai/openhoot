/// A local estimate of transcription error. Only the owner of a completed dictation
/// receives this. Locations address its delivered, pre-polish text in UTF-8 bytes.
package struct DictationRisk: Codable, Equatable, Sendable {
    package struct Suspect: Codable, Equatable, Sendable {
        package let startUTF8: Int
        package let endUTF8: Int
        package let risk: Double

        package init(startUTF8: Int, endUTF8: Int, risk: Double) {
            self.startUTF8 = startUTF8
            self.endUTF8 = endUTF8
            self.risk = risk
        }
    }

    package let score: Double
    package let suspects: [Suspect]
    /// Present only when an English term prompted review below the clip threshold.
    /// Older helpers omit this key and continue to use only the clip score.
    package let englishTermReview: Bool?

    package init(score: Double, suspects: [Suspect], englishTermReview: Bool? = nil) {
        self.score = score
        self.suspects = suspects
        self.englishTermReview = englishTermReview
    }

    /// Frozen selective operating point of the first-pass Qwen error detector.
    package static let reviewThreshold = 0.6391434499231643

    package var shouldReview: Bool {
        guard (0...1).contains(score) else { return false }
        return score >= Self.reviewThreshold || (englishTermReview == true && !suspects.isEmpty)
    }
}
