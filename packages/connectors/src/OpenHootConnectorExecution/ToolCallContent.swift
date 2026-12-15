import Foundation
import OpenHootConnectorContracts

/// Render tool data before it reaches either local store. MCP content may itself contain serialized JSON.
@MainActor
struct ToolCallContent {
    let access: AgentConnectorAccess?
    private let redactor: SecretRedactor

    init(access: AgentConnectorAccess?, environment: [String: String]) {
        self.access = access
        let secrets = environment.compactMap { key, value in Self.sensitive(key) ? value : nil }
        redactor = SecretRedactor(secrets, including: access?.redactor)
    }

    private static func sensitive(_ key: String) -> Bool {
        let name = key.lowercased().filter(\.isLetter)
        return ["authorization", "cookie", "password", "passwd", "secret", "apikey", "privatekey", "credential"]
            .contains(where: name.contains)
            || name.hasSuffix("token") || name == "headers" || name == "httpheaders" || name == "env"
            || name == "environment"
    }

    private static let patterns = [
        #"(?i)\b(?:Bearer|Basic)\s+[A-Za-z0-9_~+./=:-]+"#,
        #"\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+)\b"#,
        #"(?i)\b(?:[\w-]*(?:TOKEN|SECRET|PASSWORD|API[_-]?KEY)|Authorization|Cookie)\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,;]+)"#,
        #"(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    func redacted(_ value: String) -> String {
        var text = redactor.redacted(value)
        for pattern in Self.patterns {
            text = pattern.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "[redacted]")
        }
        return text
    }

    func render(_ value: Any?) -> String? {
        guard let value else { return nil }
        let safe = sanitized(value, depth: 0)
        if let text = safe as? String { return text.isEmpty ? "\"\"" : text }
        return json(safe)
    }

    private func json(_ value: Any) -> String? {
        let options: JSONSerialization.WritingOptions = [
            .fragmentsAllowed, .prettyPrinted, .sortedKeys, .withoutEscapingSlashes,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: options) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func sanitized(_ value: Any, depth: Int) -> Any {
        guard depth < 64 else { return "[nested content omitted]" }
        if let object = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, field) in object {
                let binary =
                    (key == "data" || key == "blob")
                    && (object["mimeType"] != nil || object["type"] as? String == "base64")
                result[redacted(key)] =
                    Self.sensitive(key)
                    ? "[redacted]" : binary ? "[binary content omitted]" : sanitized(field, depth: depth + 1)
            }
            return result
        }
        if let array = value as? [Any] { return array.map { sanitized($0, depth: depth + 1) } }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("data:"), trimmed.contains(";base64,") { return "[binary content omitted]" }
            if trimmed.first == "{" || trimmed.first == "[",
                let nested = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)),
                let encoded = json(sanitized(nested, depth: depth + 1))
            {
                return encoded
            }
            return redacted(text)
        }
        return value
    }
}
