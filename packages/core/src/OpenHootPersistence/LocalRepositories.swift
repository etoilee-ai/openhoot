import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

@MainActor
package final class LocalTaskRepository: TaskRepository {
    private let home: URL
    private let store: SQLiteStore
    package init(home: URL, store: SQLiteStore) {
        self.home = home
        self.store = store
    }

    package func save(_ task: TaskRecord) throws {
        try store.save(
            task, kind: "task", id: task.id, revision: task.revision)
    }

    package func revisions(id: String) throws -> [TaskRecord] {
        try store.load(TaskRecord.self, kind: "task", id: id)
    }

    package func delete(id: String) throws {
        try store.write([
            .delete(kind: "task", id: id, revision: nil), .deleteKinds(prefix: TaskCallRecords.prefix(id)),
            .delete(kind: "page", id: id, revision: nil),
        ])
    }

    /// Independent of request tracing. Only the expanded call loads its bodies.
    package func saveCall(_ call: ExecutorToolCall, taskID: String) throws {
        guard try store.record(kind: "task", id: taskID, revision: call.summary.revision) != nil else { return }
        let prefix = TaskCallRecords.prefix(taskID)
        let summary = StoredRecord(
            kind: prefix + "summary", id: call.summary.id, payload: try JSONEncoder().encode(call.summary))
        try store.save(call, kind: prefix + "detail", id: call.summary.id, also: [.put(summary)])
    }

    package func callSummaries(taskID: String) throws -> [ExecutorToolCall.Summary] {
        try store.load(ExecutorToolCall.Summary.self, kind: TaskCallRecords.prefix(taskID) + "summary")
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    package func call(taskID: String, id: String) throws -> ExecutorToolCall? {
        try store.load(ExecutorToolCall.self, kind: TaskCallRecords.prefix(taskID) + "detail", id: id).first
    }

    package func find(id: String, revision: Int) throws -> TaskRecord? {
        guard
            let task = try store.load(TaskRecord.self, kind: "task", id: id, revision: revision)
                .first
        else { return nil }
        try validate(task)
        guard task.id == id, task.revision == revision else {
            throw CoreFailure("Stored task identity does not match its key")
        }
        return task
    }

    package func loadTasks() throws -> [TaskRecord] {
        var latest: [String: TaskRecord] = [:]
        for task in try validatedTasks() {
            if latest[task.id].map({ $0.revision < task.revision }) ?? true {
                latest[task.id] = task
            }
        }
        return latest.values.sorted { $0.seq < $1.seq }
    }

    /// Only the original live sentence numbers identify task sources. Recovered speech has no number.
    package func makeQuoteLookup(for sources: some Sequence<TaskSource>) -> @MainActor (TaskSource) -> String? {
        var needed: [String: Set<Int>] = [:]
        for source in sources where source.quote == nil && !source.sentences.isEmpty {
            guard let id = source.meetingID, UUID(uuidString: id) != nil else { continue }
            needed[id, default: []].formUnion(source.sentences)
        }
        var transcripts: [String: [Int: String]] = [:]
        return { [self] source in
            guard let id = source.meetingID, !source.sentences.isEmpty else { return nil }
            if let numbers = needed.removeValue(forKey: id) {
                transcripts[id] = try? sourceSentences(id, numbers: numbers)
            }
            guard let text = transcripts[id] else { return nil }
            let quote = source.sentences.compactMap { text[$0] }.joined(separator: " ")
            return quote.isEmpty ? nil : quote
        }
    }

    private struct ArchivedTranscript: Decodable {
        let id: String
        let sentences: [TranscriptSentence]
    }

    private func sourceSentences(_ id: String, numbers: Set<Int>) throws -> [Int: String] {
        // A deletion marker covers the database, any older JSON file and the task transcript.
        guard try store.record(kind: "meeting.deleted", id: id) == nil else { return [:] }
        if let data = try? archivedTranscript(id),
            let archived = try? JSONDecoder().decode(ArchivedTranscript.self, from: data)
        {
            guard archived.id == id else { return [:] }
            if archived.sentences.contains(where: { $0.n != nil }) {
                var text: [Int: String] = [:]
                for sentence in archived.sentences {
                    if let n = sentence.n, numbers.contains(n), text[n] == nil { text[n] = sentence.text }
                }
                return text
            }
        }
        // An unreadable or unnumbered archive can still have a matching, numbered task transcript.
        let context = try LocalCaptureContextRepository(home: home).readTranscript(meetingID: id).value
        let selected = context.sentences.lazy.filter { numbers.contains($0.n) }
        return Dictionary(selected.map { ($0.n, $0.text) }, uniquingKeysWith: { first, _ in first })
    }

    private func archivedTranscript(_ id: String) throws -> Data? {
        if let row = try store.record(kind: "meeting", id: id) { return row.payload }
        let file = home.appendingPathComponent("meetings/\(id).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    private func validatedTasks() throws -> [TaskRecord] {
        let tasks = try store.load(TaskRecord.self, kind: "task")
        for task in tasks { try validate(task) }
        return tasks
    }

    private func validate(_ task: TaskRecord) throws {
        guard task.id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
            task.revision > 0, task.seq > 0,
            // Keep both historical approval statuses readable without changing their records.
            [
                "running", "done", "failed", "cancelled", TaskRecord.waiting, TaskRecord.asking,
                TaskRecord.legacyAwaitingApproval, TaskRecord.proposed,
            ].contains(task.status),
            ["user", "catch"].contains(task.origin),
            TaskRecord.kinds.contains(task.kind)
        else {
            throw CoreFailure("Invalid stored task; existing data was preserved")
        }
    }

    /// Next to the work directory, so the agent's results stay apart from what OpenHoot gave it.
    package func saveScreenImage(_ image: Data, taskID: String, revision: Int) throws -> String {
        let directory = home.appendingPathComponent("tasks/\(taskID)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("screen-\(revision).jpg")
        try image.write(to: file, options: .atomic)
        return file.path
    }

    package func saveResult(_ text: String, task: TaskRecord) throws {
        let directory = home.appendingPathComponent("tasks/\(task.id)/work")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(
            to: directory.appendingPathComponent("result.md"), atomically: true, encoding: .utf8)
    }
}
