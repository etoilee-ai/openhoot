import Foundation

/// The task keeps an opaque reference and an outcome. The provider owns its private result.
package struct ConnectorActionReceipt: Codable, Equatable, Sendable, Identifiable {
    package enum State: String, Codable, Sendable { case unconfirmed, failed, succeeded }
    package let connector: ConnectorID
    package let id: UUID
    package let state: State
    package let explanation: String?
    package struct Reason: Codable, Equatable, Sendable {
        package let key: String
        package let errorCode: Int64?
        package let source: String?

        package init(_ key: String, errorCode: Int64? = nil, source: String? = nil) {
            self.key = key
            self.errorCode = errorCode
            self.source = source
        }
    }
    package let reason: Reason?
    package let replaces: UUID?
    private struct Metadata: Codable {
        let reason: Reason?
        let replaces: UUID?
    }

    package init(
        connector: ConnectorID, id: UUID, state: State, explanation: String? = nil, reason: Reason? = nil,
        replaces: UUID? = nil
    ) {
        self.connector = connector
        self.id = id
        self.state = state
        self.explanation = explanation
        self.reason = reason
        self.replaces = replaces
    }

    package var problemParameters: [String: String] {
        var values = ["state": state.rawValue]
        values["detail"] = explanation
        values["reason"] = reason?.key
        values["error"] = reason?.errorCode.map(String.init)
        values["source"] = reason?.source
        return values
    }

    /// Only the authenticated local provider's response may set this header. It is consumed by
    /// the task relay and is never forwarded from or to the agent.
    package static let header = "X-OpenHoot-Action-Receipt"

    package func headerValue(isUpdate: Bool) -> String {
        var parts = [isUpdate ? "update" : "action", id.uuidString, state.rawValue]
        if let explanation, !explanation.isEmpty, explanation.utf8.count <= 768 {
            parts.append(Data(explanation.utf8).base64EncodedString())
        }
        if reason != nil || replaces != nil,
            let data = try? JSONEncoder().encode(Metadata(reason: reason, replaces: replaces)), data.count <= 256
        {
            if parts.count == 3 { parts.append("-") }
            parts.append(data.base64EncodedString())
        }
        return parts.joined(separator: " ")
    }

    package static func read(_ value: String, connector: ConnectorID) -> (receipt: Self, isUpdate: Bool)? {
        guard value.utf8.count <= 1536 else { return nil }
        let parts = value.split(separator: " ")
        guard (3...5).contains(parts.count), ["action", "update"].contains(parts[0]),
            let id = UUID(uuidString: String(parts[1])), let state = State(rawValue: String(parts[2]))
        else { return nil }
        let explanation =
            parts.count >= 4 ? Data(base64Encoded: String(parts[3])).flatMap { String(data: $0, encoding: .utf8) } : nil
        let data = parts.count == 5 ? Data(base64Encoded: String(parts[4])) : nil
        let metadata = data.flatMap { try? JSONDecoder().decode(Metadata.self, from: $0) }
        return (
            Self(
                connector: connector, id: id, state: state, explanation: explanation, reason: metadata?.reason,
                replaces: metadata?.replaces), parts[0] == "update"
        )
    }
}
