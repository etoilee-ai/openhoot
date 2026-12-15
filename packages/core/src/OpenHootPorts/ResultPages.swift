import OpenHootDomain

/// Earlier versions stored HTML alongside task revisions. New tasks only save text.
@MainActor
package protocol ResultPageRepository {
    func validate() throws
    func find(taskID: String, revision: Int) throws -> ResultPageRecord?
}
