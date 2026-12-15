import Foundation

/// Masks known credential values in diagnostic text, longest first so a shorter match cannot reveal a suffix.
package struct SecretRedactor: Sendable {
    private let values: [String]

    package init(_ values: [String], including other: Self? = nil) {
        self.values = Set(values + (other?.values ?? [])).filter { !$0.isEmpty }
            .sorted { $0.utf8.count > $1.utf8.count }
    }

    package func redacted(_ text: String) -> String {
        values.reduce(text) { result, secret in
            guard result.contains(secret) else { return result }
            if secret.utf8.count > 8 { return result.replacingOccurrences(of: secret, with: "[redacted]") }
            // Short keys and PINs can also occur inside an ordinary identifier or count.
            let literal = NSRegularExpression.escapedPattern(for: secret)
            let token = #"(?<![\p{L}\p{N}_])"# + literal + #"(?![\p{L}\p{N}_])"#
            return result.replacingOccurrences(of: token, with: "[redacted]", options: .regularExpression)
        }
    }
}
