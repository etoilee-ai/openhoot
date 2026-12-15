import Foundation
import OpenHootContracts
import OpenHootSupport

/// Only an explicit action can replace a transcript. All other replies go to the task.
package struct ReplyJudgePolicy: Sendable {
    /// The most characters of the card's text the model reads: a long confirmation, such as a
    /// message to send, is described well enough by its beginning.
    package static let maximumCardCharacters = 4000

    package let prompt: IntentDetectionPolicy.Prompt

    package static func load() throws -> Self {
        guard let file = CoreResources.url(forResource: "policy", withExtension: "json") else {
            throw CoreFailure("Product policy resource is missing")
        }
        guard let judge = try jsonObject(Data(contentsOf: file))["replyJudge"] as? [String: Any],
            let instructions = judge["instructions"] as? String, !instructions.isEmpty,
            let schema = judge["schema"] as? [String: Any]
        else { throw CoreFailure("Invalid reply judge policy") }
        return Self(
            prompt: .init(
                instructions: instructions, schema: try jsonText(schema),
                name: "openhoot_reply_judgment"))
    }

    /// The one user message: the card and what was heard, as data.
    package static func message(_ card: ReviewSpeechCard, heard: String) throws -> String {
        try jsonText([
            "card": [
                "kind": card.kind.rawValue,
                "text": String(card.text.prefix(maximumCardCharacters)),
                "options": card.options,
            ] as [String: Any],
            "heard": heard,
        ])
    }

    /// A failed or mismatched classification must never grant approval or lose a reply.
    package static func decision(_ output: String, for card: ReviewSpeechCard) -> ReviewSpeechDecision {
        guard card.needsDecision, let value = try? jsonObject(Data(output.utf8)),
            value.count == 2, let decision = value["decision"] as? String
        else { return .answer }
        switch (card.kind, decision) {
        case (.confirmation, "confirm") where value["option"] is NSNull: return .confirm
        case (.confirmation, "cancel") where value["option"] is NSNull: return .cancel
        case (.question, "option"):
            guard let number = value["option"] as? NSNumber,
                CFGetTypeID(number) != CFBooleanGetTypeID(),
                let index = number as? Int, card.options.indices.contains(index)
            else {
                return .answer
            }
            return .option(index)
        default: return .answer
        }
    }
}
