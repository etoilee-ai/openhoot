import Foundation
import OpenHootConnectorContracts

/// A journal payload can contain decoded fields, raw CLI frames and SSE lines with nested JSON arguments.
struct RequestTraceRedactor {
    private let secrets: SecretRedactor

    init?(environment: [String: String], including additional: SecretRedactor? = nil) throws {
        var values: [String] = []
        for (key, value) in environment where !value.isEmpty {
            let name = key.uppercased()
            guard name.contains("API_KEY") || name.hasSuffix("TOKEN") || name.contains("SECRET") else { continue }
            values.append(value)
            // Unstructured messages can also quote a credential in its escaped form.
            values.append(try Self.escapedContents(value))
        }
        guard !values.isEmpty || additional != nil else { return nil }
        secrets = SecretRedactor(values, including: additional)
    }

    func redact(_ payload: [String: Any]) -> [String: Any] {
        var safe: [String: Any] = [:]
        for (key, value) in payload { safe[secrets.redacted(key)] = redactValue(value) }
        return safe
    }

    private func redactValue(_ value: Any) -> Any {
        if let text = value as? String { return redactText(text, depth: 0) }
        if let items = value as? [Any] { return items.map(redactValue) }
        if let object = value as? [String: Any] { return redact(object) }
        return value
    }

    // Match JSON string contents, including the last string in a truncated frame. Foundation
    // interprets the escapes. Editing just the contents preserves the original wire syntax.
    private static let quotedString = try! NSRegularExpression(
        pattern: #""((?:[^"\\]++|\\.)*+)(?:"|\\?\z)"#, options: .dotMatchesLineSeparators)

    private func redactText(_ text: String, depth: Int) -> String {
        var json = text.drop(while: \.isWhitespace)
        if json.hasPrefix("data:") { json = json.dropFirst(5).drop(while: \.isWhitespace) }
        guard let first = json.unicodeScalars.first, first == "{" || first == "[" || first == "\"" else {
            return secrets.redacted(text)
        }
        let plain = secrets.redacted(text)
        if plain == "[redacted]" { return plain }
        guard json.contains("\\") || plain != text else { return text }
        guard depth < 64 else { return "[nested content omitted]" }

        let source = String(json)
        let result = NSMutableString(string: source)
        func replace(_ range: NSRange, transform: (String) -> String) {
            let raw = result.substring(with: range)
            let safe = transform(raw)
            if safe != raw { result.replaceCharacters(in: range, with: safe) }
        }

        // Unquoted content in a valid frame consists of syntax and typed values, such as numeric IDs.
        // A malformed frame can also carry unquoted error text. Work backwards to keep ranges valid.
        let validJSON = (try? JSONSerialization.jsonObject(with: Data(source.utf8), options: .fragmentsAllowed)) != nil
        var end = result.length
        let matches = Self.quotedString.matches(in: source, range: NSRange(location: 0, length: end))
        for match in matches.reversed() {
            let after = NSMaxRange(match.range)
            if !validJSON {
                replace(NSRange(location: after, length: end - after), transform: secrets.redacted)
            }
            replace(match.range(at: 1)) { redactContents($0, depth: depth + 1) }
            end = match.range.location
        }
        if !validJSON { replace(NSRange(location: 0, length: end), transform: secrets.redacted) }
        return text[..<json.startIndex] + (result as String)
    }

    private func redactContents(_ raw: String, depth: Int) -> String {
        let decoded: String
        if raw.contains("\\") {
            guard let value = try? JSONDecoder().decode(String.self, from: Data("\"\(raw)\"".utf8)) else {
                return "[redacted]"
            }
            decoded = value
        } else {
            decoded = raw
        }
        let safe = redactText(decoded, depth: depth)
        guard safe != decoded else { return raw }
        return (try? Self.escapedContents(safe)) ?? "[redacted]"
    }

    private static func escapedContents(_ text: String) throws -> String {
        let encoded = try JSONSerialization.data(
            withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: encoded.dropFirst().dropLast(), as: UTF8.self)
    }
}
