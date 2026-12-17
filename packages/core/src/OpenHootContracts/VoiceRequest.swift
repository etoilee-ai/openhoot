import Foundation

/// Session, turn and input generation all have to match. Only the capturing connection
/// receives a request. No model credentials, screen pixels or tool arguments cross here.
package struct VoiceTurnAddress: Codable, Sendable, Equatable {
    package let session: String
    package let turn: UUID
    package let revision: Int

    package init(session: String, turn: UUID, revision: Int) {
        self.session = session
        self.turn = turn
        self.revision = revision
    }
}

package struct VoiceRequest: Codable, Sendable, Equatable {
    package enum Command: Codable, Sendable, Equatable {
        case input(text: String, draft: Bool, utterance: Int?)
        case authorization(request: UUID, allowed: Bool)
        /// Final words for a single visible card. This is not a steering input.
        case reply(card: UUID, captureID: String, text: String)
        case stop
    }

    package let address: VoiceTurnAddress
    package let command: Command

    package init(_ address: VoiceTurnAddress, _ command: Command) {
        self.address = address
        self.command = command
    }
}

package struct VoiceResponse: Codable, Sendable, Equatable {
    package enum Event: Codable, Sendable, Equatable {
        case received
        case listen(card: UUID, captureID: String)
        case stopListening(card: UUID)
        case progress(String)
        case waitingForIdle(Bool)
        case plan([VoicePlanStep])
        case authorize(request: UUID, tool: String, connection: UUID, draft: Int?)
        case cancelled
        case completed(String)
        case failed(String)
    }

    package let address: VoiceTurnAddress
    package let event: Event

    package init(_ address: VoiceTurnAddress, _ event: Event) {
        self.address = address
        self.event = event
    }
}
