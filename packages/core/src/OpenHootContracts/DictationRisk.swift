/// A local estimate of transcription error. Only the owner of a completed dictation
/// receives this. Locations address the spacing-formatted first pass in UTF-8 bytes,
/// even when the final text was polished locally.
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
    /// The verified recognizer's operating point. Older helpers and the original
    /// Chinese and automatic-language profiles omit it.
    package let threshold: Double?
    package let suspects: [Suspect]
    /// Present only when an English term prompted review below the clip threshold.
    /// Older helpers omit this key and continue to use only the clip score.
    package let englishTermReview: Bool?
    /// A verified position in an individual decode triggered review but the
    /// overlapping words could not be located safely in the merged draft.
    package let localWindowEvidence: Bool?

    package init(
        score: Double, suspects: [Suspect], englishTermReview: Bool? = nil, localWindowEvidence: Bool? = nil,
        threshold: Double? = nil
    ) {
        self.score = score
        self.threshold = threshold
        self.suspects = suspects
        self.englishTermReview = englishTermReview
        self.localWindowEvidence = localWindowEvidence
    }

    /// Frozen selective operating point of the first-pass Qwen error detector.
    package static let reviewThreshold = 0.6391434499231643

    /// Both sides of the threshold are eligible for audio review.
    package var isValid: Bool {
        (0...1).contains(score) && (threshold.map { $0 > 0 && $0 <= 1 } ?? true)
    }

    package var shouldReview: Bool {
        guard (0...1).contains(score) else { return false }
        if let threshold { return threshold > 0 && threshold <= 1 && score >= threshold }
        return score >= Self.reviewThreshold
            || (englishTermReview == true && (!suspects.isEmpty || localWindowEvidence == true))
    }
}
