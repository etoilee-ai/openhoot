import Foundation
import OpenHootConnectorContracts
import OpenHootDomain

@MainActor
package protocol TaskRepository {
    func save(_ task: TaskRecord) throws
    func loadTasks() throws -> [TaskRecord]
    /// Share reads within one snapshot and retain only the sentences needed for missing quotes.
    func makeQuoteLookup(for sources: some Sequence<TaskSource>) -> @MainActor (TaskSource) -> String?
    func find(id: String, revision: Int) throws -> TaskRecord?
    func saveResult(_ text: String, task: TaskRecord) throws
    /// Keeps a spoken task's JPEG picture of the window with the revision it started; returns the
    /// file's path on this Mac, which only this Mac's agents read.
    func saveScreenImage(_ image: Data, taskID: String, revision: Int) throws -> String
    func callSummaries(taskID: String) throws -> [ExecutorToolCall.Summary]
    func call(taskID: String, id: String) throws -> ExecutorToolCall?
    /// Every saved revision of the task.
    func revisions(id: String) throws -> [TaskRecord]
    /// Removes every revision. The task's work directory is the person's and stays.
    func delete(id: String) throws
}

extension TaskRepository {
    package func makeQuoteLookup(for sources: some Sequence<TaskSource>) -> @MainActor (TaskSource) -> String? {
        { _ in nil }
    }

    package func saveScreenImage(_ image: Data, taskID: String, revision: Int) throws -> String {
        throw ScreenImageUnsupported()
    }
    package func callSummaries(taskID: String) throws -> [ExecutorToolCall.Summary] { [] }
    package func call(taskID: String, id: String) throws -> ExecutorToolCall? { nil }

    package func revisions(id: String) throws -> [TaskRecord] { [] }
    package func delete(id: String) throws { throw RecordDeletionUnsupported() }
}
