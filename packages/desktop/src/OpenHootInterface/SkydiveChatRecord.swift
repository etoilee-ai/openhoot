import Foundation

/// Display data for one listening session. Rows contain no executable requests or attachments.
package struct SkydiveChatRecord: Codable, Sendable, Equatable, Identifiable {
    package enum Provider: String, Codable, Sendable {
        case codex = "Codex"
        case openRouter = "OpenRouter"
    }

    package struct Row: Codable, Sendable, Equatable, Identifiable {
        package let id: UUID
        package let kind: String
        package let text: String
        package let detail: String?
        package let state: String
        package let activity: String?
        package let status: String?
        package let diagnostic: String?
        /// Display-only JSON. Older records have no argument preview.
        package let arguments: String?
        /// Numeric screen points supplied to MCP. No execution or hit is implied.
        package let requestedScreenPoints: String?
        /// Generated receipt metadata only. Never the live output preview.
        package let outputSummary: String?
        package let taskFailed: Bool
        package let milliseconds: Int?
        /// Monotonic offsets since listening started. Nested calls can overlap.
        package let startOffsetMS: Int?
        package let endOffsetMS: Int?
        /// When the app linked a finalized phrase to a command. Older or
        /// unassigned rows have no value. This is not a tool execution time.
        package let associatedOffsetMS: Int?
        package let commandID: UUID?
        /// New images in this model request. Historical images are not counted.
        package let inputImages: Int?

        package init(
            id: UUID, kind: String, text: String, detail: String?, state: String, activity: String?,
            status: String?, diagnostic: String?, taskFailed: Bool, milliseconds: Int?,
            startOffsetMS: Int? = nil, endOffsetMS: Int? = nil, associatedOffsetMS: Int? = nil, commandID: UUID? = nil,
            arguments: String? = nil, outputSummary: String? = nil, requestedScreenPoints: String? = nil,
            inputImages: Int? = nil
        ) {
            self.id = id
            self.kind = kind
            self.text = text
            self.detail = detail
            self.state = state
            self.activity = activity
            self.status = status
            self.diagnostic = diagnostic
            self.arguments = arguments
            self.requestedScreenPoints = requestedScreenPoints
            self.outputSummary = outputSummary
            self.taskFailed = taskFailed
            self.milliseconds = milliseconds
            self.startOffsetMS = startOffsetMS
            self.endOffsetMS = endOffsetMS
            self.associatedOffsetMS = associatedOffsetMS
            self.commandID = commandID
            self.inputImages = inputImages
        }
    }

    package let id: UUID
    package let startedAt: Date
    package let endedAt: Date
    /// Older sessions did not record a provider. The same model can use either route.
    package let provider: Provider?
    package let model: String
    package let effort: String
    package let fast: Bool
    package let entries: [Row]

    package init(
        id: UUID, startedAt: Date, endedAt: Date, provider: Provider? = nil, model: String, effort: String,
        fast: Bool, entries: [Row]
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.provider = provider
        self.model = model
        self.effort = effort
        self.fast = fast
        self.entries = entries
    }
}
