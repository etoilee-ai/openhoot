import OpenHootContracts

/// Optional classifier for one card action. Closing the card releases its model.
@MainActor
package struct SpokenReplyJudge {
    package let judge: (_ card: ReviewSpeechCard, _ heard: String) async throws -> ReviewSpeechDecision
    package let close: () -> Void

    package init(
        judge: @escaping @MainActor (ReviewSpeechCard, String) async throws -> ReviewSpeechDecision,
        close: @escaping @MainActor () -> Void
    ) {
        self.judge = judge
        self.close = close
    }
}
