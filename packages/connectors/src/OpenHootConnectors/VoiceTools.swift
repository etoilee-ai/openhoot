import Foundation
import OpenHootComputerUse
import OpenHootConnectorContracts
import OpenHootMCP

/// The voice model only sees declarations from the embedded Computer Use manifest.
extension ConnectorLibrary {
    package var voiceGeneration: UUID? { computerUse?.activeGeneration }
    nonisolated package static var voiceTools: [LocalConnectorTool] { ComputerUse.definition.tools.declarations }

    package func callVoiceTool(
        _ name: String, arguments: [String: Any], connection: UUID, continuous: Bool = false
    ) async throws -> LocalToolOutput {
        guard let computerUse else { throw LocalToolError("Computer Use unavailable.") }
        return try await computerUse.invoke(
            name, arguments: arguments, generation: connection, continuousVoice: continuous)
    }

    package func dismissVoiceReview() { computerUse?.dismiss?() }
}
