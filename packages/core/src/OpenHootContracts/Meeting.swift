import Foundation

/// A source is evidence about where speech came from. A mixed output device never identifies a person.
package enum MeetingSource: Codable, Hashable, Sendable {
    case microphone
    case system
    case participant(String)
}

package struct MeetingTurn: Codable, Equatable, Sendable {
    package let source: MeetingSource
    package let startMS: Double
    package let endMS: Double
    package let text: String
    package let isFinal: Bool

    package init(source: MeetingSource, startMS: Double, endMS: Double, text: String, isFinal: Bool = true) {
        self.source = source
        self.startMS = startMS
        self.endMS = endMS
        self.text = text
        self.isFinal = isFinal
    }
}

/// Only the owner receives updates. Live updates replace all drafts, even with an empty list.
/// An empty terminal update preserves drafts on interruption and discards them on success.
package struct MeetingUpdate: Codable, Equatable, Sendable {
    package let id: UUID
    package let turns: [MeetingTurn]
    package let ended: Bool
    package let problem: CoreProblem?

    package init(id: UUID, turns: [MeetingTurn] = [], ended: Bool = false, problem: CoreProblem? = nil) {
        self.id = id
        self.turns = turns
        self.ended = ended
        self.problem = problem
    }
}

/// One finished note, without its local identifier, existing title or previous summary.
package struct MeetingGenerationRequest: Codable, Equatable, Sendable {
    package static let maximumBytes = 96 * 1024
    package let id: UUID
    package let agent: ExecutorsSnapshot.ID
    package let transcript: String
    package let thoughts: String
    package let title: Bool
    package let summary: Bool

    package init(
        id: UUID, agent: ExecutorsSnapshot.ID, transcript: String, thoughts: String, title: Bool, summary: Bool
    ) {
        self.id = id
        self.agent = agent
        self.transcript = transcript
        self.thoughts = thoughts
        self.title = title
        self.summary = summary
    }

    package var isValid: Bool {
        (title || summary) && transcript.utf8.count + thoughts.utf8.count <= Self.maximumBytes
            && (transcript.rangeOfCharacter(from: .alphanumerics) != nil
                || thoughts.rangeOfCharacter(from: .alphanumerics) != nil)
    }
}

/// Failure carries only the request ID. Never relay a CLI error that might echo the input.
package struct MeetingGenerationResult: Codable, Equatable, Sendable {
    package let id: UUID
    package let title: String?
    package let summary: String?

    package init(id: UUID, title: String? = nil, summary: String? = nil) {
        self.id = id
        self.title = title
        self.summary = summary
    }
}
