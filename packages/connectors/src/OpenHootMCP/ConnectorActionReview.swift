import OpenHootConnectorContracts

extension ConnectorActionPolicy {
    /// Confirm each operation on this Mac.
    /// Revalidate the call after the person decides.
    @MainActor package static func confirm(
        checkAccess: () throws -> Void, local: () async throws -> LocalActionDecision?
    ) async throws -> LocalActionDecision {
        try Task.checkCancellation()
        try checkAccess()
        let decision = try await local()
        try Task.checkCancellation()
        try checkAccess()
        // Only withdrawal of the review interrupts the tool call.
        guard let decision else { throw LocalToolError("Cancelled in OpenHoot. No changes were made.") }
        return decision
    }
}
