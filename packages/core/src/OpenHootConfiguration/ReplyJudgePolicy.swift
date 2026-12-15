import Foundation
import OpenHootContracts
import OpenHootSupport

/// How the selected intent model judges a spoken reply to a card waiting for the person
/// (docs/design/core/behavior.md, 任务状态与等你回复; owner 2026-12-04): the prompt from
/// `policy.json` `replyJudge`, the message it reads and the decision it returns. Words are never
/// matched here, so a reply in any language and with recognition errors is judged by its meaning.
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
                "options": card.options, "freeAnswer": card.freeAnswer,
            ] as [String: Any],
            "heard": heard,
        ])
    }

    /// The model's decision, kept to what the card can take: a decision that does not fit the card,
    /// or an option it does not have, is `unclear`. Output that is not a decision is an error.
    package static func decision(_ output: String, for card: ReviewSpeechCard) throws
        -> ReviewSpeechDecision
    {
        struct Output: Decodable {
            let decision: String
            let option: Int?
        }
        guard let value = try? JSONDecoder().decode(Output.self, from: Data(output.utf8)) else {
            throw CoreFailure("Invalid reply judgment")
        }
        switch (card.kind, value.decision) {
        case (.confirmation, "confirm"): return .confirm
        case (.confirmation, "cancel"): return .cancel
        case (.question, "option"):
            guard let index = value.option, card.options.indices.contains(index) else {
                return .unclear
            }
            return .option(index)
        case (.question, "answer") where card.freeAnswer: return .answer
        case (_, "confirm"), (_, "cancel"), (_, "option"), (_, "answer"), (_, "unclear"):
            return .unclear
        default: throw CoreFailure("Invalid reply judgment")
        }
    }
}
