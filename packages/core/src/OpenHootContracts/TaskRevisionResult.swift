import Foundation

/// One saved revision of a task, as `GET /api/tasks/<id>/revisions/<revision>` returns it: the App
/// reads an earlier change's outcome on demand instead of every task message carrying them all.
package struct TaskRevisionResult: Codable, Equatable, Sendable {
    package init(
        revision: Int, status: TaskSnapshot.Status, summary: String?, detail: String?,
        resultMode: TaskSnapshot.ResultMode?, finishedAt: Double?, endedBy: Ending? = nil,
        late: TaskRemoteSnapshot.Late? = nil
    ) {
        self.revision = revision
        self.status = status
        self.summary = summary
        self.detail = detail
        self.resultMode = resultMode
        self.finishedAt = finishedAt
        self.endedBy = endedBy
        self.late = late
    }

    package enum Ending: String, Codable, Sendable {
        /// Another change replaced it before it finished.
        case change
        /// Its run was cancelled.
        case cancel
    }
    package var revision: Int
    /// As saved: an earlier revision still `running` never finished; `endedBy` says why, if known.
    package var status: TaskSnapshot.Status
    package var summary: String?
    package var detail: String?
    package var resultMode: TaskSnapshot.ResultMode?
    package var finishedAt: Double?
    /// Only on a `running` revision whose ending the core could read; absent when unknown.
    package var endedBy: Ending?
    /// A result that arrived after the original run was cancelled or dismissed on another device.
    package var late: TaskRemoteSnapshot.Late?
}
