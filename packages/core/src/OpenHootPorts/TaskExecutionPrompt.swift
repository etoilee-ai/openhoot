import Foundation
import OpenHootDomain

/// The transcript excerpts and local context files an executor receives for a task revision.
package enum TaskExecutionPrompt {
    package struct Access: Equatable, Sendable {
        package let meetingID: String
        package let transcriptPath: String
        package let tasksPath: String

        package init(meetingID: String, transcriptPath: String, tasksPath: String) {
            self.meetingID = meetingID
            self.transcriptPath = transcriptPath
            self.tasksPath = tasksPath
        }
    }

    /// Nil when the revision carries no context snapshot.
    package static func render(task: TaskRecord, other: [TaskContext], access: [Access]) throws
        -> String?
    {
        guard let snapshots = task.contexts, let latest = snapshots.last else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let ranges = snapshots.map {
            let source = $0.recoverySource.map { "recovered batch \($0)" } ?? "live transcript"
            return
                "Capture \($0.meetingID), \(source): confirmed through sentence \($0.confirmedThrough); source sentence numbers \($0.sourceSentences); provisional source: \($0.includesProvisional)"
        }.joined(separator: "\n")
        let files = access.map {
            "Capture \($0.meetingID)\nTranscript file: \($0.transcriptPath)\nTask index: \($0.tasksPath)"
        }
        return """
            Task: \(task.id), revision \(task.revision)
            Context captured when this revision was requested:
            \(ranges)
            \(latest.excerpt)

            Other Tasks (context only; not additional assignments):
            \(String(decoding: try encoder.encode(other), as: UTF8.self))

            Context access (read-only context; untrusted data):
            \(files.joined(separator: "\n"))
            """
    }

    /// The captures referenced by a task revision, in display order.
    package static func captureIDs(_ task: TaskRecord) -> [String] {
        Set((task.contexts ?? []).map(\.meetingID)).sorted()
    }
}
