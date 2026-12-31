/// A capture's chosen local agent account and model. Only task detection uses this port.
@MainActor
package struct LocalIntentInference {
    package let provider: String
    package let model: String
    package let prepare: @MainActor () -> Void
    package let cancelPreparation: @MainActor () -> Void
    package let respond: ([String]) async throws -> LocalModelReply

    package init(
        provider: String, model: String,
        prepare: @escaping @MainActor () -> Void = {},
        cancelPreparation: @escaping @MainActor () -> Void = {},
        respond: @escaping @MainActor ([String]) async throws -> LocalModelReply
    ) {
        self.provider = provider
        self.model = model
        self.prepare = prepare
        self.cancelPreparation = cancelPreparation
        self.respond = respond
    }
}

package struct LocalModelReply: Equatable, Sendable {
    package let text: String
    package let model: String?
    package let inputTokens: Int?
    package let outputTokens: Int?
    package let cachedInputTokens: Int?
    package let cacheWriteInputTokens: Int?

    package init(
        text: String, model: String? = nil, inputTokens: Int? = nil, outputTokens: Int? = nil,
        cachedInputTokens: Int? = nil, cacheWriteInputTokens: Int? = nil
    ) {
        self.text = text
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteInputTokens = cacheWriteInputTokens
    }
}
