import Foundation

/// One explicitly opened conversation. The microphone can close without ending the conversation.
/// No audio, draft text, pictures or executor credentials belong in a state snapshot.
package struct VoiceSessionState: Codable, Equatable, Sendable {
    package enum Notice: String, Codable, Sendable {
        case inputTooLong, queueFull, deliveryUnknown, deliveryRejected, conversationLost, taskLimit
    }

    package struct ControlRequest: Equatable, Codable, Sendable {
        package let id: UUID
        package let tool: String

        package init(id: UUID, tool: String) {
            self.id = id
            self.tool = tool
        }
    }

    package let id: String
    /// Each unmute opens a fresh capture. Delayed frames from the old one cannot cross this boundary.
    package var captureID: String?
    package var taskID: String?
    package var revision = 0
    package var pending = 0
    /// Local acknowledgement, distinct from an executor accepting a steer.
    package var receivedTextID: UUID?
    package var controlRequest: ControlRequest?
    package var controlAllowed: Bool?
    /// The visible card taking the next complete utterance from this capture.
    package var replyCardID: UUID?
    /// Latest speculative input accepted for observation and limited navigation.
    package var preparingRevision: Int?
    package var speaking = false
    package var working = false
    package var notice: Notice?
    /// Model-authored steps for this particular user revision. A step never owns a process.
    package var plan: [VoicePlanStep]?
    package var planRevision: Int?
    package var muted: Bool { captureID == nil }

    package init(id: String, captureID: String?) {
        self.id = id
        self.captureID = captureID
    }
}

package struct VoicePlanStep: Equatable, Codable, Sendable {
    package enum Status: String, Codable, Sendable { case pending, inProgress, completed }

    package let step: String
    package let status: Status
    package init(step: String, status: Status) {
        self.step = step
        self.status = status
    }
}
