import Observation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootDesktop
import OpenHootPresentation
import SwiftUI

/// The island owns the visible review. A decision belongs to exactly one queued tool call.
@MainActor @Observable package final class ConnectorActionQueue {
    struct Content {
        var height: CGFloat = NotchGeometry.confirmation
        let view: AnyView
        let reply: Reply?
    }

    /// Spoken replies and button clicks share one completion for this review.
    struct Reply {
        let card: ReviewSpeechCard
        let decide: (Answer) -> Void

        func click(approved: Bool) {
            decide(Answer(decision: approved ? .approved : .declined(userReply: nil), heard: nil))
        }
    }

    struct Review: Identifiable {
        let id: UUID
        let content: Content
    }

    /// How the review on show was answered: it stays a moment, saying so, before the next review
    /// or the island's tasks (owner 2026-12-04).
    struct Answer: Equatable {
        let decision: LocalActionDecision
        let heard: String?

        var confirmed: Bool? {
            switch decision {
            case .approved: true
            case .declined: false
            case .reply: nil
            }
        }
    }

    private struct Entry {
        let id: UUID
        let connector: ConnectorID
        let build: () -> Content
        let cancel: () -> Void
    }

    @ObservationIgnored private var entries: [Entry] = []
    private(set) var review: Review?
    /// The review on show was answered and stays until `answeredDuration` passes.
    private(set) var answered: Answer?
    @ObservationIgnored private var answeredTimer: Task<Void, Never>?
    /// How long an answered review stays.
    @ObservationIgnored var answeredDuration = Duration.seconds(2.5)
    /// The person folded the card away by hand; pointing at the island unfolds it (owner
    /// 2026-12-03). Each new review starts unfolded.
    private(set) var collapsed = false
    private var islandVisible = false
    private var mountedID: UUID?
    private var visibleID: UUID?
    var keyboardEnabled = false
    var onReviewChange: (() -> Void)?
    package var onVisible: ((UUID?) -> Void)?
    /// A new review waits for the person: the App plays the same sound as a task's question.
    package var onAsk: (() -> Void)?
    /// "Listen again" on the card after the listening window ran out.
    package var onListenAgain: (() -> Void)?
    package var replyState: SpokenReplyState = .unavailable

    package init() {}

    func confirm(
        connector: ConnectorID,
        content: @escaping (@escaping (Answer) -> Void) -> Content
    ) async -> LocalActionDecision? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                entries.append(
                    Entry(
                        id: id, connector: connector,
                        build: { [weak self] in
                            content { [weak self] answer in
                                self?.finish(id, answer: answer) {
                                    continuation.resume(returning: answer.decision)
                                }
                            }
                        }, cancel: { continuation.resume(returning: nil) }))
                present()
            }
        } onCancel: {
            Task { @MainActor in self.finish(id) }
        }
    }

    func appeared(_ id: UUID) {
        guard review?.id == id else { return }
        mountedID = id
        updateVisibility()
    }

    func setIslandVisible(_ visible: Bool) {
        islandVisible = visible
        updateVisibility()
    }

    func disappeared(_ id: UUID) {
        guard mountedID == id else { return }
        mountedID = nil
        updateVisibility()
    }

    private func updateVisibility() {
        let id = islandVisible && !collapsed && review?.content.reply != nil && answered == nil ? mountedID : nil
        guard visibleID != id else { return }
        visibleID = id
        replyState = .unavailable
        onVisible?(id)
    }

    func collapse() {
        guard review != nil, !collapsed else { return }
        collapsed = true
        updateVisibility()
        onReviewChange?()
    }

    package func expand() {
        guard review != nil, collapsed else { return }
        collapsed = false
        updateVisibility()
        onReviewChange?()
    }

    /// What the model reads about the review in sight.
    package func replyCard(for id: UUID) -> ReviewSpeechCard? {
        guard visibleID == id, let review, review.id == id else { return nil }
        return review.content.reply?.card
    }

    package func handle(_ decision: ReviewSpeechDecision, heard: String, for id: UUID) {
        guard visibleID == id, let review, review.id == id, let reply = review.content.reply,
            !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        if reply.card.kind == .question {
            reply.decide(Answer(decision: .reply(heard), heard: heard))
            return
        }
        let action: LocalActionDecision =
            switch decision {
            case .confirm: .approved
            case .cancel: .declined(userReply: heard)
            case .answer, .option: .reply(heard)
            }
        reply.decide(Answer(decision: action, heard: heard))
    }

    package func dismiss(_ connector: ConnectorID? = nil) {
        let pending = entries.filter { connector == nil || $0.connector == connector }
        entries.removeAll { connector == nil || $0.connector == connector }
        present()
        for action in pending { action.cancel() }
    }

    private func finish(_ id: UUID, answer: Answer? = nil, decision: (() -> Void)? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let entry = entries.remove(at: index)
        if review?.id == id, let answer {
            hold(answer)
        } else {
            present()
        }
        (decision ?? entry.cancel)()
    }

    /// The answered review stays, no longer listening, then the next one or the tasks follow.
    private func hold(_ answer: Answer) {
        answered = answer
        updateVisibility()
        answeredTimer?.cancel()
        answeredTimer = Task { [weak self] in
            try? await Task.sleep(for: self?.answeredDuration ?? .zero)
            guard !Task.isCancelled, let self else { return }
            self.answeredTimer = nil
            self.answered = nil
            self.present()
        }
    }

    private func present() {
        guard answered == nil, review?.id != entries.first?.id else { return }
        if let id = review?.id { disappeared(id) }
        review = entries.first.map { Review(id: $0.id, content: $0.build()) }
        collapsed = false
        onReviewChange?()
        if review != nil { onAsk?() }
    }
}
