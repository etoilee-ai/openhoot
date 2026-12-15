import Foundation

/// Read-only trace detail. WebSocket events remain authoritative for tasks and capture.
package struct CaptureDetail: Decodable, Equatable, Sendable {
    package typealias Sentence = TranscriptSentence
    package struct Event: Decodable, Equatable, Sendable {
        package var at: Double
        package var taskId: String
        package var kind: String
        package var text: String
    }
    /// The capture these sentences belong to, absent on older helpers.
    package var captureID: String? = nil
    package let sentences: [Sentence]
    package let tail: [Sentence]
    package let events: [Event]?

    package func events(for id: String) -> [Event] {
        (events ?? []).filter { $0.taskId == id }.sorted { $0.at < $1.at }
    }
}
