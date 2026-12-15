import Foundation

package struct ResultPage: Codable, Equatable, Sendable {
    package enum Status: String, Codable, Sendable { case running, done, failed, cancelled }
    /// Consumed attempts for this task revision, retained to reject delayed replay after newer retries.
    package var previousAttempts: [UUID]?
    /// UTF-8 offset for an incremental running update; nil denotes a complete snapshot.
    package var htmlOffset: Int? = nil
    package var storageError: String? = nil
    /// Coded forms of `storageError` and `error`, when the core wrote them.
    package var storageProblem: CoreProblem? = nil
    package var problem: CoreProblem? = nil
    package let taskID: String
    package let revision: Int
    package let attempt: UUID
    package let status: Status
    package let html: String
    package let error: String?

    package init(
        taskID: String, revision: Int, attempt: UUID, status: Status, html: String, error: String?
    ) {
        self.taskID = taskID
        self.revision = revision
        self.attempt = attempt
        self.status = status
        self.html = html
        self.error = error
    }
    /// Reject missing/out-of-order bases rather than silently corrupting a streamed page.
    package func resolving(after previous: ResultPage?) -> ResultPage? {
        guard let offset = htmlOffset else { return self }
        guard offset >= 0, status == .running, let previous,
            previous.taskID == taskID, previous.revision == revision, previous.attempt == attempt,
            previous.status == .running
        else { return nil }
        if offset < previous.html.utf8.count,
            previous.html.utf8.dropFirst(offset).starts(with: html.utf8)
        {
            return previous
        }
        guard offset == previous.html.utf8.count else { return nil }
        var merged = ResultPage(
            taskID: taskID, revision: revision, attempt: attempt, status: status,
            html: previous.html + html, error: error)
        merged.previousAttempts = previousAttempts
        merged.storageError = storageError
        merged.storageProblem = storageProblem
        merged.problem = problem
        return merged
    }

}
