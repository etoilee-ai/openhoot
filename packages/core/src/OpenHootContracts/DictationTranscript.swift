import Foundation

/// What a dictation has heard, or the live draft of a tagged spoken task (`dictation` event).
package struct DictationTranscript: Codable, Equatable, Sendable {
    package struct ReviewPrefix: Codable, Equatable, Sendable {
        package let text: String
        /// Exclusive endpoint on the recording's 16 kHz microphone clock.
        package let endSample: Int

        package init(text: String, endSample: Int) {
            self.text = text
            self.endSample = endSample
        }
    }

    /// An independent owner-only update. Never display or insert this as a transcript.
    package var reviewPrefix: ReviewPrefix?
    /// Confirmed words, in order.
    package var text: String
    /// Words still being recognised after `text`; they may change.
    package var unconfirmed: String
    /// The capture has stopped and this is all it heard.
    package var ended: Bool
    /// It ended without a complete transcript (the stream failed): nothing should be typed.
    package var failed: Bool
    /// The first transcript is complete. A matching final event will follow.
    package var polishing = false
    /// The owner may use a complete audio review before the local polish finishes.
    /// Older helpers and incomplete recognition never grant this on a first pass.
    package var canDeliverReview = false
    /// The original transcript was returned because the chosen polisher could not finish.
    package var polishFailed = false
    /// Unpolished first-pass words before spacing changes. Only sent to the
    /// requesting app on a scored final event for local first-pass validation.
    package var reviewTranscript: String?
    package var reviewRisk: DictationRisk?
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
        case text, unconfirmed, ended, failed, polishing, polishFailed, recognitionMS, polishMS, id
        case reviewTranscript, reviewRisk, reviewPrefix, canDeliverReview
    }

    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        text = try box.decode(String.self, forKey: .text)
        unconfirmed = try box.decodeIfPresent(String.self, forKey: .unconfirmed) ?? ""
        ended = try box.decodeIfPresent(Bool.self, forKey: .ended) ?? false
        polishing = try box.decodeIfPresent(Bool.self, forKey: .polishing) ?? false
        polishFailed = try box.decodeIfPresent(Bool.self, forKey: .polishFailed) ?? false
        reviewTranscript = try box.decodeIfPresent(String.self, forKey: .reviewTranscript)
        reviewRisk = try box.decodeIfPresent(DictationRisk.self, forKey: .reviewRisk)
        recognitionMS = try box.decodeIfPresent(Int.self, forKey: .recognitionMS)
        polishMS = try box.decodeIfPresent(Int.self, forKey: .polishMS)
        failed = try box.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        id = try box.decodeIfPresent(String.self, forKey: .id)
        if isFirstPass { canDeliverReview = try box.decodeIfPresent(Bool.self, forKey: .canDeliverReview) ?? false }
        if canCarryPrefix { reviewPrefix = try box.decodeIfPresent(ReviewPrefix.self, forKey: .reviewPrefix) }
    }

    private var isFirstPass: Bool {
        polishing && !ended && !failed && !polishFailed && id?.isEmpty == false
            && !text.isEmpty && unconfirmed.isEmpty && reviewRisk == nil && reviewTranscript == nil
    }

    private var canCarryPrefix: Bool {
        !ended && !failed && !polishing && !polishFailed && id?.isEmpty == false
            && text.isEmpty && unconfirmed.isEmpty && reviewRisk == nil && reviewTranscript == nil
    }

    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(text, forKey: .text)
        if !unconfirmed.isEmpty { try box.encode(unconfirmed, forKey: .unconfirmed) }
        if ended { try box.encode(true, forKey: .ended) }
        if polishing { try box.encode(true, forKey: .polishing) }
        if isFirstPass && canDeliverReview { try box.encode(true, forKey: .canDeliverReview) }
        if polishFailed { try box.encode(true, forKey: .polishFailed) }
        if failed { try box.encode(true, forKey: .failed) }
        if canCarryPrefix { try box.encodeIfPresent(reviewPrefix, forKey: .reviewPrefix) }
        if ended && !failed {
            try box.encodeIfPresent(reviewTranscript, forKey: .reviewTranscript)
            try box.encodeIfPresent(reviewRisk, forKey: .reviewRisk)
        }
        try box.encodeIfPresent(recognitionMS, forKey: .recognitionMS)
        try box.encodeIfPresent(polishMS, forKey: .polishMS)
        try box.encodeIfPresent(id, forKey: .id)
    }
}

extension DictationTranscript {
    /// A desktop-only suggestion from the optional Codex review. Neither a
    /// model response nor a replacement is ever sent back to the helper.
    package struct AstraReview: Equatable, Sendable {
        package enum Failure: Error, Equatable, Sendable {
            case timeout, unavailable, model, invalid, tooLong, unscored
            case disconnected, rateLimited, rerouted, notSignedIn, unsupported, client
        }
        package struct Edit: Equatable, Sendable {
            package let original: String
            package let replacement: String
            /// An exact, unique excerpt of the inserted draft. Only the original inside it changes.
            package let anchor: String?

            package init(original: String, replacement: String, anchor: String? = nil) {
                self.original = original
                self.replacement = replacement
                self.anchor = anchor
            }

            /// Resolve against the same immutable text at parsing, validation and presentation.
            package func range(in draft: String) -> Range<String.Index>? {
                func unique(_ quote: String, within scope: Range<String.Index>) -> Range<String.Index>? {
                    guard !quote.isEmpty, let span = draft.range(of: quote, options: .literal, range: scope),
                        span == draft.range(of: quote, options: [.literal, .backwards], range: scope),
                        span.lowerBound.samePosition(in: draft) != nil,
                        span.upperBound.samePosition(in: draft) != nil
                    else { return nil }
                    return span
                }
                let full = draft.startIndex..<draft.endIndex
                guard let anchor else { return unique(original, within: full) }
                guard let excerpt = unique(anchor, within: full) else { return nil }
                return unique(original, within: excerpt)
            }
        }

        /// A complete revision is distinct from individually selectable word edits.
        package let polishedText: String?
        /// Advisory word pairs for the strip. They never authorize an edit or count as one.
        package private(set) var comparisonHints: [Edit] = []
        package var changeCount: Int { polishedText == nil ? edits.count : 1 }
        package let edits: [Edit]
        package let failure: Failure?
        /// Number of pairs before local checks. Nil if no list was received.
        package let returnedCount: Int?

        package init(polishedText: String, comparisonHints: [Edit] = []) {
            self.polishedText = polishedText
            self.comparisonHints = comparisonHints
            edits = []
            failure = nil
            returnedCount = 1
        }

        package init(edits: [Edit], returnedCount: Int? = nil) {
            polishedText = nil
            self.edits = edits
            self.returnedCount = returnedCount ?? edits.count
            failure = nil
        }

        package init(failure: Failure, returnedCount: Int? = nil) {
            polishedText = nil
            edits = []
            self.failure = failure
            self.returnedCount = returnedCount
        }
    }
}
