import Foundation
import NaturalLanguage
import OpenHootSupport

/// Product prompts for Codex, Claude Code and the cloud dictation polisher. The local models have
/// their own recipes in OpenHootModelLibrary.
package struct DictationPolishPolicy: Decodable, Sendable {
    package struct Prompt: Decodable, Equatable, Sendable {
        /// The system message.
        package let instructions: String
        /// The user message around each transcript; `{text}` stands for it.
        package let user: String

        package func userMessage(_ transcript: String) -> String {
            let escaped = transcript.replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            return user.replacingOccurrences(of: "{text}", with: escaped)
        }
    }

    package let zh: Prompt
    package let en: Prompt

    package func prompt(language: String) -> Prompt { language.hasPrefix("zh") ? zh : en }

    /// The prompt for a dictation language code; nil is decided from the transcript itself.
    package func prompt(language: String?, transcript: String) -> Prompt {
        prompt(language: language ?? NLLanguageRecognizer.dominantLanguage(for: transcript)?.rawValue ?? "")
    }

    package static func load() throws -> Self {
        struct Resource: Decodable { let dictationPolish: DictationPolishPolicy }
        guard let file = CoreResources.url(forResource: "policy", withExtension: "json") else {
            throw CoreFailure("Product policy resource is missing")
        }
        let policy = try JSONDecoder().decode(Resource.self, from: Data(contentsOf: file))
            .dictationPolish
        guard [policy.zh, policy.en].allSatisfy({ !$0.instructions.isEmpty && $0.user.contains("{text}") })
        else {
            throw CoreFailure("Dictation polish policy is invalid")
        }
        return policy
    }
}
