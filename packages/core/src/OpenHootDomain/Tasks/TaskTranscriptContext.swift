import Foundation
import OpenHootSupport

/// Captured with a task revision, before it enters the execution queue.
/// Sentence numbers name confirmed speech only; provisional words have no stable number yet.
package struct TaskTranscriptContext: Codable, Equatable, Sendable {
    /// The capture ID. Keep the stored key so earlier task sources still resolve.
    package let meetingID: String
    package let confirmedThrough: Int
    package let sourceSentences: [Int]
    package let includesProvisional: Bool
    /// Only on approved historical instructions saved before 2026-11-16: their sentence coordinates
    /// belong to this recovered batch, not to the live numbered transcript. Recovered speech no
    /// longer makes tasks, so no new context carries it.
    package let recoverySource: String?
    /// The words this create/amend/resume quoted, and when it was heard; nil on contexts saved
    /// before 2026-11-17.
    package let quote: String?
    package let at: Double?
    /// The task revision this change created, set by the ledger when it accepts the change; nil on
    /// contexts saved before 2026-11-17.
    package var revision: Int?
    package private(set) var excerpt: String

    /// This change as accepted: it created `revision` of its task.
    package func created(revision: Int) -> TaskTranscriptContext {
        var context = self
        context.revision = revision
        return context
    }

    /// Earlier revisions remain in SQLite; the latest row only needs their source coordinates.
    package var withoutExcerpt: TaskTranscriptContext {
        var context = self
        context.excerpt = ""
        return context
    }

    package init(
        meetingID: String, sentences: [Speech], provisional: [Speech], quote: String,
        at: Double = nowMS()
    ) {
        self.meetingID = meetingID
        recoverySource = nil
        self.quote = quote
        self.at = at
        confirmedThrough = sentences.count
        let wanted = TaskLedger.words(quote)
        let words = sentences.map { TaskLedger.words($0.text) }
        let confirmed = words.joined()
        let all = confirmed + TaskLedger.words(provisional.map(\.text).joined())
        if !wanted.isEmpty, let range = all.range(of: wanted, options: .backwards) {
            let start = all.distance(from: all.startIndex, to: range.lowerBound)
            let end = all.distance(from: all.startIndex, to: range.upperBound)
            includesProvisional = end > confirmed.count
            var offset = 0
            sourceSentences = words.enumerated().compactMap { index, word in
                defer { offset += word.count }
                return offset < end && offset + word.count > start ? index + 1 : nil
            }
        } else {
            sourceSentences = []
            includesProvisional = false
        }
        let first = max(0, sentences.count - 40)
        let recent = sentences.enumerated().dropFirst(first).map {
            "[\($0.offset + 1)] \($0.element.speaker ?? "?"): \($0.element.text)"
        }.joined(separator: "\n")
        let tail = provisional.map { "[provisional] \($0.speaker ?? "?"): \($0.text)" }
            .joined(separator: "\n")
        let range = sentences.isEmpty ? "none" : "\(first + 1)...\(sentences.count)"
        excerpt =
            "Confirmed excerpt: sentences \(range) of \(sentences.count) at dispatch (text capped at 12000 characters). Full history is in the transcript file.\n"
            + String((recent + "\n" + tail).suffix(12_000))
    }
}
