import Foundation

package struct CancellationEvidence {
    private let direct: NSRegularExpression
    private let excluded: NSRegularExpression
    private let clauseBoundary: NSRegularExpression
    private let closed: NSRegularExpression

    package init(direct: String, excluded: String, clauseBoundary: String, closed: String) throws {
        self.direct = try NSRegularExpression(pattern: direct, options: .caseInsensitive)
        self.excluded = try NSRegularExpression(pattern: excluded, options: .caseInsensitive)
        self.clauseBoundary = try NSRegularExpression(pattern: clauseBoundary)
        self.closed = try NSRegularExpression(pattern: closed)
    }

    package func rejection(
        quote: String, speech: [String], unconfirmed: [String], paused: Bool,
        previousQuotes: [String]
    ) -> String? {
        let wanted = TaskLedger.words(quote)
        guard !wanted.isEmpty else { return "cancel rejected: no new withdrawal evidence" }
        guard matches(direct, quote), !matches(excluded, quote) else {
            return "cancel rejected: quote is not a direct withdrawal"
        }
        let current =
            speech
            + unconfirmed.filter {
                paused || matches(closed, $0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        let grounded = current.filter {
            TaskLedger.words($0).contains(wanted) && matches(direct, $0) && !matches(excluded, $0)
        }
        guard !grounded.isEmpty else {
            return "cancel rejected: withdrawal is not in current complete speech"
        }
        // A new withdrawal can share a sentence with the old request. Compare its supporting clause;
        // exact clause matches also reject short repeated quotes without changing ledger dedup.
        let previousClauses = previousQuotes.flatMap { clauses($0) }
        let fresh = grounded.contains { text in
            // Final punctuation may split an old request into a short directive without adding words.
            guard
                !previousQuotes.contains(where: { TaskLedger.words($0) == TaskLedger.words(text) })
            else {
                return false
            }
            return clauses(text).contains { clause in
                let evidence = TaskLedger.words(clause)
                return !evidence.isEmpty
                    && (evidence.contains(wanted) || wanted.contains(evidence))
                    && matches(direct, clause) && !matches(excluded, clause)
                    && !previousQuotes.contains { TaskLedger.sameUtterance($0, clause) }
                    && !previousClauses.contains { TaskLedger.words($0) == evidence }
            }
        }
        guard fresh else { return "cancel rejected: no new withdrawal evidence" }
        return nil
    }

    private func clauses(_ text: String) -> [String] {
        clauseBoundary.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n"
        ).components(separatedBy: "\n")
    }

    private func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
