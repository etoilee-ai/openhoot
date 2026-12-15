import OpenHootDomain
import OpenHootPorts

@MainActor
package final class LocalPageRepository: ResultPageRepository {
    private let store: SQLiteStore
    package init(store: SQLiteStore) {
        self.store = store
    }
    package func validate() throws { try store.validate() }
    package func find(taskID: String, revision: Int) throws -> ResultPageRecord? {
        try store.load(ResultPageRecord.self, kind: "page", id: taskID, revision: revision).first
    }
}
