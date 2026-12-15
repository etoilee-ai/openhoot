import Foundation

/// The person's rating of one completed task revision.
/// Only the latest choice is kept; a new revision starts without one. It is local personal data
/// like the task itself.
package struct TaskFeedback: Codable, Equatable, Sendable {
    package enum Rating: String, Codable, Sendable {
        case useful
        case notUseful = "not_useful"
    }

    /// Why a result was not useful; optional, and only for `notUseful`.
    package enum Reason: String, Codable, Sendable, CaseIterable {
        case wrongResult = "wrong_result"
        case incomplete
        case notRequested = "not_requested"
        case tooSlow = "too_slow"
        case other
    }

    package var rating: Rating
    package var reason: Reason?
    /// Epoch milliseconds of the choice.
    package var at: Double

    package init(rating: Rating, reason: Reason?, at: Double) {
        self.rating = rating
        self.reason = rating == .notUseful ? reason : nil
        self.at = at
    }
}
