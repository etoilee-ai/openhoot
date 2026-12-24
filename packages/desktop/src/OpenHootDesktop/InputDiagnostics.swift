import os

/// Local diagnostics for text OpenHoot types (docs/design/core/behavior.md, 输入任务): what the focused
/// element said about itself when a spoken task read the screen and when text was typed. Metadata
/// and lengths only, never the text. Read them with
/// `/usr/bin/log show --last 10m --predicate 'subsystem == "ai.adastralab.openhoot" AND category == "input"'`.
package enum InputDiagnostics {
    private static let log = Logger(subsystem: "ai.adastralab.openhoot", category: "input")
    package static func record(_ stage: String, _ fields: String) {
        log.notice("\(stage, privacy: .public) \(fields, privacy: .public)")
    }

    /// Development-only live events. Pass fixed stage codes, never a destination,
    /// transcript, clipboard value, audio, length, identifier or score.
    package static func traceReview(_ code: String) {
        #if DEBUG
            log.debug("review-step=\(code, privacy: .public)")
        #endif
    }
}
