import OpenHootConnectorContracts

extension ConnectorActionPolicy {
    /// Confirm each operation on this Mac.
    /// Revalidate the call after the person decides.
    @MainActor package static func confirm(
        checkAccess: () throws -> Void, local: () async throws -> Bool
    ) async throws -> Bool {
        try Task.checkCancellation()
        try checkAccess()
        let approved = try await local()
        try Task.checkCancellation()
        try checkAccess()
        return approved
    }
}
