import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootSupport

/// A fallback is local to one request. Only a refusal of the model itself permits another attempt.
struct CodexModelFallback {
    struct Rejection: LocalizedError {
        let model: String
        var errorDescription: String? { "Codex could not use model \(model) with this account." }
    }

    private var remaining: [IntentModelOption]?

    static func rejectedModel(in message: String) -> String? {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some app-server versions forward the JSON error body as the entire message.
        if text.hasPrefix("{"), let body = try? jsonObject(Data(text.utf8)) {
            let error = body["error"] as? [String: Any] ?? body
            text = error["message"] as? String ?? error["detail"] as? String ?? ""
        }
        let prefix = #/(?i)^(?:the )?(model )?['"`]([^'"`]+)['"`]( model)? /#
        guard let match = text.firstMatch(of: prefix), match.1 != nil || match.3 != nil,
            text[match.range.upperBound...].starts(with: #/(?i)(?:is not supported|is unsupported|does not exist)\b/#)
        else { return nil }
        let id = String(match.2)
        return IntentModelSettings.validModel(id) ? id : nil
    }

    /// Read the catalog only on the first refusal. If the CLI cannot list models, preserve that refusal.
    @MainActor
    mutating func next(
        after rejected: String,
        catalog: @MainActor () async throws -> (options: [IntentModelOption], defaultModel: String?)
    ) async throws -> IntentModelOption? {
        try Task.checkCancellation()
        if remaining == nil {
            let choices = try? await catalog()
            try Task.checkCancellation()
            // Prefer the CLI's advertised default, then its visible order. Never guess version numbers.
            guard let choices else { return nil }
            var options = choices.options.filter { $0.id != "default" && $0.id != rejected }
            if let index = options.firstIndex(where: { $0.id == choices.defaultModel }) {
                let preferred = options.remove(at: index)
                options.insert(preferred, at: 0)
            }
            remaining = Array(options.prefix(2))
        }
        guard let next = remaining?.first else { return nil }
        remaining?.removeFirst()
        return next
    }

    static func effort(_ requested: String?, for option: IntentModelOption) -> String? {
        guard let requested, requested != "default" else { return nil }
        guard let efforts = option.efforts, !efforts.contains(requested) else { return requested }
        return option.defaultEffort.flatMap { efforts.contains($0) ? $0 : nil } ?? efforts.first
    }
}
