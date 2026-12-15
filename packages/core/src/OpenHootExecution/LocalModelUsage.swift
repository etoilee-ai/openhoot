import OpenHootPorts

extension LocalModelReply {
    init(text: String, claudeResult result: [String: Any]) {
        let usage = result["usage"] as? [String: Any] ?? [:]
        let read = Self.tokens(usage["cache_read_input_tokens"])
        let written = Self.tokens(usage["cache_creation_input_tokens"])
        let models = result["modelUsage"] as? [String: Any] ?? [:]
        self.init(
            text: text, model: models.count == 1 ? models.keys.first : nil,
            inputTokens: Self.tokens(usage["input_tokens"]).map { $0 + (read ?? 0) + (written ?? 0) },
            outputTokens: Self.tokens(usage["output_tokens"]), cachedInputTokens: read,
            cacheWriteInputTokens: written)
    }

    private static func tokens(_ value: Any?) -> Int? {
        guard let count = value as? Int, count >= 0 else { return nil }
        return count
    }
}
