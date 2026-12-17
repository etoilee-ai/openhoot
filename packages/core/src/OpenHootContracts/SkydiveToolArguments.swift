import Foundation

/// One display boundary for live tool calls and saved chat. Never fall back to raw input.
package enum SkydiveToolArguments {
    private static let hidden = "[redacted]"
    private static let omitted = "…"
    private static let excluded: Set<String> = [
        "output", "aggregatedoutput", "stdout", "stderr", "result", "results", "image", "images", "imageurl",
        "inputimage", "imagedata", "screenshot", "screenshotdata", "png", "base64", "bytes", "binary", "data",
    ]

    package static func preview(_ data: Data) -> String? {
        guard data.count <= 65_536, let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if fields.isEmpty { return "{}" }
        // Reduce large batches structurally, never cut a JSON escape or a UTF-8 sequence.
        for limit in [64, 8, 2] {
            let safe = sanitize(fields, depth: 0, limit: limit)
            if let text = formatted(safe) { return text }
        }
        return formatted(["preview": omitted])
    }

    /// Only the selected input field is eligible. Missing fields in completion
    /// notifications must not replace a preview from the start notification.
    package static func preview(_ tool: SkydiveCodexActivity.Tool, value: String) -> String? {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !sensitive(value) else { return nil }
        return formatted([tool == .shell ? "command" : "query": value])
    }

    private static func formatted(_ value: Any) -> String? {
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
            data.count <= 4096
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func sanitize(_ value: Any, depth: Int, limit: Int) -> Any {
        guard depth < 10 else { return omitted }
        if let fields = value as? [String: Any] {
            var safe = [String: Any]()
            // A header or targeted input may name the sensitive field in a sibling property.
            let protectValue = ["name", "key", "label", "role", "field", "attribute"].contains {
                guard let text = fields[$0] as? String, text.utf8.count <= 128 else { return false }
                return secretField(text.lowercased().filter(\.isLetter))
            }
            for key in fields.keys.sorted().prefix(limit) {
                guard key.utf8.count <= 96, key.wholeMatch(of: #/[a-zA-Z0-9_.-]+/#) != nil, let raw = fields[key]
                else { continue }
                let name = key.lowercased().filter(\.isLetter)
                guard !excluded.contains(name) else { continue }
                if secretField(name) || (protectValue && ["text", "value", "content"].contains(name)) {
                    safe[key] = hidden
                } else if key == "commands_json", let text = raw as? String {
                    // agent-desktop encodes batch steps as a JSON string on the wire.
                    if let steps = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any] {
                        safe[key] = sanitize(steps, depth: depth + 1, limit: limit)
                    } else {
                        safe[key] = hidden
                    }
                } else {
                    safe[key] = sanitize(raw, depth: depth + 1, limit: limit)
                }
            }
            if fields.count > limit { safe[omitted] = omitted }
            return safe
        }
        if let items = value as? [Any] {
            var safe = items.prefix(limit).map { sanitize($0, depth: depth + 1, limit: limit) }
            if items.count > limit { safe.append(omitted) }
            return safe
        }
        guard let text = value as? String else { return value }
        return sensitive(text) ? hidden : text
    }

    private static func secretField(_ name: String) -> Bool {
        name == "auth" || name == "key" || name == "pin" || name == "otp"
            || [
                "password", "passwd", "passphrase", "secret", "authorization", "token", "apikey",
                "privatekey", "credential", "cookie", "accesskey", "sessionid", "signature", "securetext",
            ]
            .contains(where: name.contains)
    }

    // Compile once for every batch. Hide whole values; partially masked URLs or
    // quoted arguments can still reveal the remainder of a credential.
    private static let sensitiveText = try? NSRegularExpression(
        pattern: [
            #"authorization|bearer\s+|password|passwd|passphrase|secret|credential|token|cookie|signature"#,
            #"(?:api|access|private)[_ -]?key|session[_-]?id|\b(?:private|confidential)\b|密码|密钥|验证码"#,
            #"\b(?:sk[-_]|gh[pousr]_|github_pat_|glpat-|xox[baprs]-|AKIA|ASIA|AIza)[a-z0-9_-]{6,}"#,
            #"\beyJ[\w-]+\.[\w-]+\.|[a-z0-9+/_-]{80,}|data:|iVBORw0KGgo|/9j/4"#,
            #"://[^/\s]*@|://[^\s]*[?#]|[?&](?:auth|key|sig|code)="#,
        ].joined(separator: "|"), options: .caseInsensitive)

    private static func sensitive(_ text: String) -> Bool {
        guard text.utf8.count <= 1024, let sensitiveText else { return true }
        let decoded = text.removingPercentEncoding ?? text
        return sensitiveText.firstMatch(in: decoded, range: NSRange(decoded.startIndex..., in: decoded)) != nil
    }
}
