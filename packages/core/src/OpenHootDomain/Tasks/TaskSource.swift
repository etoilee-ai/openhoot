import Foundation

/// Where a task was dispatched or changed: one per accepted create/amend/resume, oldest first.
package struct TaskSource: Equatable, Sendable {
    package let meetingID: String?
    package let quote: String?
    /// Live sentence numbers the quote covers (`TaskTranscriptContext.sourceSentences`). Words still
    /// provisional at dispatch count as the sentence confirmed next. Empty when it cannot be placed.
    package let sentences: [Int]
    package let at: Double?
    /// The task revision this change created; nil on changes saved before 2026-11-17.
    package var revision: Int? = nil
}

extension TaskRecord {
    /// The words that dispatched this task and each later change, in order. Words read again with
    /// more of them (a re-read) replace the shorter copy, as the ledger does.
    package var sources: [TaskSource] {
        guard let contexts, !contexts.isEmpty else {
            return quotes.map { TaskSource(meetingID: nil, quote: $0, sentences: [], at: nil) }
        }
        // Contexts saved before 2026-11-17 carry no quote; while each accepted change also kept one
        // quote, the two lists line up.
        let aligned = contexts.allSatisfy { $0.quote == nil } && quotes.count == contexts.count
        var result: [TaskSource] = []
        for (offset, context) in contexts.enumerated() {
            let quote = (context.quote ?? (aligned ? quotes[offset] : nil))
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            // Recovered-batch coordinates are not live sentence numbers.
            let sentences =
                context.recoverySource != nil
                ? []
                : context.sourceSentences
                    + (context.includesProvisional ? [context.confirmedThrough + 1] : [])
            let source = TaskSource(
                meetingID: context.meetingID, quote: quote,
                sentences: Array(Set(sentences)).sorted(), at: context.at,
                revision: context.revision)
            if let quote,
                let earlier = result.firstIndex(where: {
                    $0.meetingID == source.meetingID
                        && $0.quote.map {
                            TaskLedger.sameUtterance($0, quote)
                                && TaskLedger.words($0).count < TaskLedger.words(quote).count
                        } == true
                })
            {
                result[earlier] = TaskSource(
                    meetingID: source.meetingID, quote: quote,
                    sentences: Array(Set(result[earlier].sentences + source.sentences)).sorted(),
                    at: result[earlier].at, revision: source.revision)
            } else {
                result.append(source)
            }
        }
        return result
    }
}
