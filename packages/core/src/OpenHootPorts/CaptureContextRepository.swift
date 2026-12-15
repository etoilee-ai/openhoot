import Foundation
import OpenHootDomain

package struct CaptureTranscript: Codable, Equatable, Sendable {
    /// The capture identifier in existing transcript files.
    package let meetingID: String
    package let sentences: [DetectionFrame.Sentence]
    package let provisional: [Speech]
    package let ended: Bool
    package var recovered: [RecoveredSpeech]?
    package init(meetingID: String, sentences: [Speech], provisional: [Speech], ended: Bool) {
        self.meetingID = meetingID
        self.sentences = sentences.enumerated().map { .init(n: $0.offset + 1, speech: $0.element) }
        self.provisional = provisional
        self.ended = ended
    }
}

/// Backfilled speech has its own stable coordinates so it cannot renumber live task references.
package struct RecoveredSpeech: Codable, Equatable, Sendable {
    package let source: String
    package let sentences: [DetectionFrame.Sentence]
    package init(source: String, speech: [Speech]) {
        self.source = source
        sentences = speech.enumerated().map { .init(n: $0.offset + 1, speech: $0.element) }
    }
}

/// Agent-readable projections; the task database remains authoritative.
@MainActor
package protocol CaptureContextRepository {
    func saveTranscript(_ transcript: CaptureTranscript) throws
    func saveTasks(_ tasks: [TaskContext], meetingID: String) throws
    func transcriptPath(meetingID: String) throws -> String
    func tasksPath(meetingID: String) throws -> String
    func saveResult(_ text: String, taskID: String, revision: Int) throws -> String
    func resultPath(taskID: String, revision: Int) throws -> String
    func removeResults(taskID: String) throws
}

extension CaptureContextRepository {
    package func removeResults(taskID: String) throws { throw RecordDeletionUnsupported() }
}
