import Foundation
import OpenHootConnectorContracts

extension LocalMCPServer {
    /// Local tools can prepare a write during review. Only the approved closure can commit it.
    package static func respond(
        to data: Data, connector id: ConnectorID, serverName: String, instructions: String,
        tools: [LocalConnectorTool], device: any LocalToolDevice, check: @escaping LocalAccessCheck,
        verifyAccess: @MainActor () async throws -> Void,
        review: (@MainActor (LocalActionReview) async -> LocalActionDecision?)?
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
        review: (@MainActor (LocalActionReview) async -> LocalActionDecision?)?
    ) async -> LocalMCPResult {
        let name = tool.name
        func receipt(_ state: ConnectorActionReceipt.State) -> String {
            ConnectorActionReceipt(connector: id, id: UUID(), state: state).headerValue(isUpdate: false)
        }
        func completedWrite(_ result: LocalToolOutput) -> LocalMCPResult {
            // Keep the receipt after a completed write, withholding private results if access was withdrawn.
            guard (try? check()) != nil else {
                return .init(data: Data(#"{"status":"saved"}"#.utf8), receipt: receipt(.succeeded))
            }
            return .init(
                data: result.data, receipt: receipt(.succeeded), pictures: result.pictures, outcome: result.outcome)
        }
        do {
            let args = try tool.arguments(raw)
            try check()
            try await verifyAccess()
            try check()
            let reviewed = try await tool.policy.authorize {
                let mutation = try await device.prepare(name, args)
                let decision = try await ConnectorActionPolicy.confirm(checkAccess: check) {
                    guard let review else {
                        throw LocalToolError("Confirmation is unavailable in OpenHoot.")
                    }
                    return await review(mutation.review)
                }
                return (mutation, decision)
            }
            try check()
            switch reviewed {
            case (let mutation, .approved)?:
                return completedWrite(try await mutation.reviewedOutput(check))
            case (_, .reply(let text))?:
                let response = ["status": "user_reply", "userReply": text]
                return .init(data: try JSONEncoder().encode(response), outcome: .reply)
            case (_, .declined(let reply))?:
                var response = ["status": "action_declined"]
                response["userReply"] = reply
                return .init(data: try JSONEncoder().encode(response), outcome: .declined)
            case nil:
                let result = try await device.output(name, args, check: check)
                if tool.recordsDirectWrite == true { return completedWrite(.init(data: result.data)) }
                try check()
                return .init(data: result.data, pictures: result.pictures, outcome: result.outcome)
            }
        } catch {
            // Preparation and withdrawal of a review do not dispatch an action. A later corrected
            // call must not inherit a failure receipt for a write that never happened.
            let input = (error as? any LocalInputInterruption)?.userInput == true
            return .init(
                data: Data(error.localizedDescription.utf8), isError: true,
                receipt: error is LocalToolOutcomeUnknown ? receipt(.unconfirmed) : nil,
                outcome: input ? .userInput : .returned)
        }
    }
}
