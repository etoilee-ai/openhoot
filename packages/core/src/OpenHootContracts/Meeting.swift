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

/// Sent only to the owner. Append new finals and replace the entire draft suffix, including when empty.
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
