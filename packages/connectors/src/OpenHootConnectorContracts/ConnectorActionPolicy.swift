/// Provider-owned MCP action policy. Clients can discover it in tools/list, while the host
/// enforces it before the operation. A tool argument cannot supply the user's decision.
package struct ConnectorActionPolicy: Sendable {
    package static let metadataKey = "ai.adastralab.openhoot/requiresConfirmation"
    package let requiresConfirmation: Bool

    package init(requiresConfirmation: Bool = false) { self.requiresConfirmation = requiresConfirmation }

    package var metadata: [String: Bool] { [Self.metadataKey: requiresConfirmation] }

    @MainActor package func authorize<Approval: Sendable>(_ review: @MainActor () async throws -> Approval) async throws
        -> Approval?
    {
        guard requiresConfirmation else { return nil }
        try Task.checkCancellation()
        let approval = try await review()
        try Task.checkCancellation()
        return approval
    }
}
