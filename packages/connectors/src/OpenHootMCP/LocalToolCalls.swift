import Foundation
import OpenHootConnectorContracts

extension LocalMCPServer {
    /// Local tools can prepare a write during review. Only the approved closure can commit it.
    package static func respond(
        to data: Data, connector id: ConnectorID, serverName: String, instructions: String,
        tools: [LocalConnectorTool], device: any LocalToolDevice, check: @escaping LocalAccessCheck,
        verifyAccess: @MainActor () async throws -> Void,
        review: (@MainActor (LocalActionReview) async -> Bool)?
    ) async -> LocalMCPResponse {
        await LocalMCPServer.respond(
            to: data, name: serverName, instructions: instructions, tools: tools.map(\.schema)
        ) { name, raw in
            guard let tool = tools.first(where: { $0.name == name }) else {
                return .error("Unknown tool.")
            }
            return await call(
                tool, raw: raw, connector: id, device: device, check: check,
                verifyAccess: verifyAccess, review: review)
        }
    }

    package static func call(
        _ tool: LocalConnectorTool, raw: [String: Any], connector id: ConnectorID,
        device: any LocalToolDevice, check: @escaping LocalAccessCheck,
        verifyAccess: @MainActor () async throws -> Void,
        review: (@MainActor (LocalActionReview) async -> Bool)?
    ) async -> LocalMCPResult {
        let name = tool.name
        func receipt(_ state: ConnectorActionReceipt.State) -> String {
            ConnectorActionReceipt(connector: id, id: UUID(), state: state).headerValue(isUpdate: false)
        }
        func completedWrite(_ result: Data) -> LocalMCPResult {
            // Keep the receipt after a completed write, withholding private results if access was withdrawn.
            .init(
                data: (try? check()) != nil ? result : Data(#"{"status":"saved"}"#.utf8), receipt: receipt(.succeeded))
        }
        do {
            let args = try tool.arguments(raw)
            try check()
            try await verifyAccess()
            try check()
            let decision = try await tool.policy.authorize { () -> LocalToolMutation in
                let mutation = try await device.prepare(name, args)
                let approved = try await ConnectorActionPolicy.confirm(
                    checkAccess: check
                ) {
                    guard let review else {
                        throw LocalToolError("Confirmation is unavailable in OpenHoot.")
                    }
                    return await review(mutation.review)
                }
                guard approved else { throw LocalToolError("Cancelled in OpenHoot. No changes were made.") }
                return mutation
            }
            try check()
            switch decision {
            case .some(let approved):
                let result = try await approved.commit(check)
                return completedWrite(result)
            case nil:
                let result = try await device.output(name, args, check: check)
                if tool.recordsDirectWrite == true { return completedWrite(result.data) }
                try check()
                return .init(data: result.data, pictures: result.pictures)
            }
        } catch {
            // Preparation and a declined review did not dispatch an action. A later corrected
            // call must not inherit a failure receipt for a write that never happened.
            return .error(
                error.localizedDescription, receipt: error is LocalToolOutcomeUnknown ? receipt(.unconfirmed) : nil)
        }
    }
}
