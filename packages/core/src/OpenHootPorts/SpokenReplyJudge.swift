import OpenHootContracts

/// Judges the spoken replies to one card waiting for the person with the selected local intent
/// model (owner 2026-12-04). It lives while the card listens; `close` releases its model.
@MainActor
package struct SpokenReplyJudge {
    /// A deferred launch can fail before the person says anything.
    package let preparation: Task<Void, Error>?
    package let judge: (_ card: ReviewSpeechCard, _ heard: String) async throws -> ReviewSpeechDecision
    package let close: () -> Void

    package init(
        preparation: Task<Void, Error>? = nil,
        judge: @escaping @MainActor (ReviewSpeechCard, String) async throws -> ReviewSpeechDecision,
        close: @escaping @MainActor () -> Void
    ) {
        self.preparation = preparation
        self.judge = judge
        self.close = close
    }
}
