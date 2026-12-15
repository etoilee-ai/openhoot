import Foundation

/// A single presentation choice for one completed execution. It never creates another task.
package enum TaskResultDecision {
    package enum Mode: String, Codable, Sendable {
        case pending
        /// The executor's own text result is the whole presentation.
        case text
        /// An earlier version saved a separate HTML page alongside the text result.
        case generativeUI = "generative_ui"
        case failed

        /// Records saved before 2026-11-15 named the text choice `summary`; they show the text.
        package init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            guard let mode = value == "summary" ? .text : Mode(rawValue: value) else {
                throw DecodingError.dataCorrupted(
                    .init(
                        codingPath: decoder.codingPath,
                        debugDescription: "Unknown result mode \(value)"))
            }
            self = mode
        }
    }
}
