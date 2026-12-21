import Foundation

/// Each lane has independent server state. Only the main lane can request side effects.
package enum SkydiveLane: String, Codable, CaseIterable, Sendable {
    case main, control, reflection
}

/// Credentials, sockets and subprocesses stay in the Mac app. A connection ID
/// binds incremental input to the exact socket which owns the previous response.
package enum SkydiveWireCommand: Codable, Sendable {
    case open
    case send(UUID, Data)
    case read(UUID)
    case close(UUID?)
    case cancel(UUID)
    case shell(String)
}

package enum SkydiveWireReply: Codable, Sendable {
    case opened(UUID)
    case done
    case chunk(Data, last: Bool)
    case failed(SkydiveCodexIssue)
}

/// Shared wire values for the separate Responses sockets.
package enum SkydiveResponsesAPI {
    /// A standalone, public observation. No tools, images or conversation history.
    package static var reflectionFormat: [String: Any] {
        let fields = ["question", "answer", "evidence"]
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": fields,
            "properties": Dictionary(uniqueKeysWithValues: fields.map { ($0, ["type": "string"]) }),
        ]
        return ["type": "json_schema", "name": "reflection", "strict": true, "schema": schema]
    }

    // Subscription sockets can reject the newer "fast" spelling without a parameter or code.
    package static let fastTier = "priority"
    package static let usageLimit = "subscription_sharing_usage_limit_exceeded"

    package static func rejectedTier(_ issue: [String: Any]) -> Bool {
        if issue["param"] as? String == "service_tier", let code = issue["code"] as? String {
            return ["unsupported_parameter", "unsupported_value", "subscription_sharing_unsupported_capability"]
                .contains(code)
        }
        return issue["type"] as? String == "invalid_request_error"
            && issue["message"] as? String == "Unsupported service_tier: " + fastTier
    }
}
