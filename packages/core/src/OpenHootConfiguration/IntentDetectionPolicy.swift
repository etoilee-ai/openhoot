import Foundation
import OpenHootSupport

/// Builds the instructions and response schema for intent detection by the selected agent.
package struct IntentDetectionPolicy: Sendable {
    package struct Prompt: Sendable {
        package let instructions: String
        package let schema: String
        /// The structured output's name where a provider asks for one.
        package let name: String

        package init(instructions: String, schema: String, name: String = "openhoot_task_detection") {
            self.instructions = instructions
            self.schema = schema
            self.name = name
        }
    }

    package let prompt: Prompt
    package let rewriteInstructions: String

    package static func load() throws -> Self {
        guard let file = CoreResources.url(forResource: "policy", withExtension: "json") else {
            throw CoreFailure("Product policy resource is missing")
        }
        let policy = try jsonObject(Data(contentsOf: file))
        guard let spoken = policy["openHootTask"] as? [String: Any],
            let instructions = spoken["instructions"] as? String, !instructions.isEmpty,
            let rewrite = spoken["rewriteInstructions"] as? String, !rewrite.isEmpty,
            let schema = spoken["schema"] as? [String: Any]
        else { throw CoreFailure("Invalid spoken task policy") }
        return try Self(
            prompt: Prompt(instructions: instructions, schema: jsonText(schema)), rewriteInstructions: rewrite)
    }
}
