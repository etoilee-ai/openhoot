import Foundation
import Observation
import OpenHootConnectorContracts
import Synchronization

/// Serves built-in tools to local tasks over a loopback MCP endpoint.
/// The device checks its permissions before performing each action.
@MainActor @Observable
package final class LocalToolProvider {
    private let definition: ConnectorDefinition
    package var id: ConnectorID { definition.id }
    private let device: any LocalToolDevice
    private let account: () -> ConnectorAccount?
    private let generation = Mutex(UUID())
    private var endpoint: LocalMCPEndpoint?
    private var localOwner: ConnectorAccount?
    @ObservationIgnored private var activation: Task<Void, Never>?
    package var connected: Bool { endpoint != nil }
    package var onChange: (() -> Void)?
    @ObservationIgnored package var review: (@MainActor (LocalActionReview) async -> LocalActionDecision?)?
    @ObservationIgnored package var dismiss: (@MainActor () -> Void)?

    package init(
        definition: ConnectorDefinition, device: any LocalToolDevice,
        account: @escaping () -> ConnectorAccount?
    ) {
        self.definition = definition
        self.device = device
        self.account = account
    }

    /// The endpoint a task's agent reaches, while one is open.
    package var servers: [MCPServerBinding] {
        guard let endpoint else { return [] }
        return [
            MCPServerBinding(
                name: definition.serverName, displayName: definition.name, connectorID: id,
                connectionID: generation.withLock { $0 },
                transport: .http(
                    url: endpoint.url, headers: ["Authorization": "Bearer " + endpoint.bearer]))
        ]
    }

    package func reset() {
        localOwner = nil
        generation.withLock { $0 = UUID() }
        activation?.cancel()
        activation = nil
        dismiss?()
        endpoint?.close()
        endpoint = nil
    }

    /// Open the endpoint for the current local owner.
    package func start() {
        guard let owner = account() else { return }
        reset()
        localOwner = owner
        let current = generation.withLock { $0 }
        activation = Task { [self] in
            defer { if current == generation.withLock({ $0 }) { activation = nil } }
            let opened = try? await LocalMCPEndpoint.open { [weak self] data in
                guard let self, connected, account() == owner,
                    generation.withLock({ $0 == current })
                else {
                    return .init(status: 403, data: Data())
                }
                return await respond(to: data, generation: current)
            }
            guard let listener = opened else { return }
            guard !Task.isCancelled, account() == owner, generation.withLock({ $0 == current })
            else {
                listener.close()
                return
            }
            endpoint = listener
            onChange?()
        }
    }

    private func respond(to data: Data, generation current: UUID) async -> LocalMCPResponse {
        let check: LocalAccessCheck = { [self] in
            try Task.checkCancellation()
            guard generation.withLock({ $0 == current }) else {
                throw LocalToolError("Access to these tools was withdrawn.")
            }
        }
        return await LocalMCPServer.respond(
            to: data, connector: id, serverName: definition.serverName,
            instructions: definition.instructions, tools: definition.tools.declarations, device: device, check: check,
            verifyAccess: { try await self.device.checkAccess() }, review: review)
    }

    /// In-process calls use the same declarations, argument checks and device
    /// as local MCP. No agent process, bearer token or loopback HTTP round trip is involved.
    package var activeGeneration: UUID? {
        // In-app control has its own owner lifetime. It does not wait for the loopback
        // listener used by clients of the older task API.
        guard let localOwner, account() == localOwner else { return nil }
        return generation.withLock { $0 }
    }

    package func invoke(
        _ name: String, arguments: [String: Any], generation current: UUID, continuousVoice: Bool = false
    ) async throws -> LocalToolOutput {
        guard current == activeGeneration, let tool = definition.tools.declarations.first(where: { $0.name == name })
        else { throw LocalToolError("Computer Use unavailable.") }
        let check: LocalAccessCheck = { [self] in
            try Task.checkCancellation()
            guard generation.withLock({ $0 == current }) else { throw LocalToolError("Computer Use disconnected.") }
        }
        // Only the in-process voice caller can select this mode. The HTTP
        // endpoint and the shared review callback never observe it.
        if continuousVoice {
            guard id == .official("computer-use"), name != "confirm",
                arguments["approval"] == nil, arguments["draft"] == nil,
                !tool.policy.requiresConfirmation || name == "gesture" || name == "computer_commands"
            else { throw LocalToolError("Unsupported direct voice command.") }
            if ["act", "press_key", "gesture", "computer_commands"].contains(name) {
                var args = try tool.arguments(arguments)
                args.continuousVoice = true
                try check()
                try await device.checkAccess()
                try check()
                let result: LocalToolOutput
                switch name {
                case "gesture":
                    guard let device = device as? any VoiceGestureDevice,
                        let gesture = try await device.voiceGesture(args, check: check)
                    else { throw LocalToolError("Cannot verify the gesture target.") }
                    result = gesture
                case "computer_commands":
                    let batch = try await device.prepare(name, args)
                    try check()
                    result = try await batch.reviewedOutput(check)
                default:
                    result = try await device.output(name, args, check: check)
                }
                try check()
                return result
            }
        }
        // A routine gesture can also qualify for direct input in a reviewed session.
        if name == "gesture", id == .official("computer-use"), let device = device as? any VoiceGestureDevice {
            let args = try tool.arguments(arguments)
            try check()
            try await device.checkAccess()
            try check()
            if let result = try await device.voiceGesture(args, check: check) {
                try check()
                return result
            }
        }
        let result = await LocalMCPServer.call(
            tool, raw: arguments, connector: id, device: device, check: check,
            verifyAccess: { try await self.device.checkAccess() }, review: review)
        try check()
        if result.isError && result.outcome != .userInput {
            let detail = String(decoding: result.data, as: UTF8.self)
            if result.receipt != nil { throw LocalToolOutcomeUnknown(detail) }
            throw LocalToolError(detail)
        }
        return LocalToolOutput(data: result.data, pictures: result.pictures, outcome: result.outcome)
    }
}
