import Foundation
import os

/// Local development measurements only. Never include a transcript, response body,
/// window title, URL, arguments, credential or service-generated identifier.
enum VoiceDiagnostics {
    private static let logger = Logger(subsystem: "ai.adastralab.openhoot", category: "voiceTiming")
    private static let events: Set<String> = [
        "codex.rate_limits", "codex.models_etag", "codex.client_metadata", "rate_limits.updated",
        "session.created", "session.updated", "response.created", "response.in_progress", "response.completed",
        "response.failed", "error", "response.incomplete", "response.output_item.done", "ping", "pong",
    ]
    private static let tools: Set<String> = [
        "computer_actions", "open", "act", "press_key", "type_text", "observe", "find_elements",
        "read_content", "write_content", "inspect", "gesture", "confirm", "preview_commands", "computer_commands",
        "wait_for", "voice_reply", "ask", "session_plan", "steer", "visit_homepage",
    ]

    static func event(_ label: String) {
        #if DEBUG
            let name = events.contains(label) ? label : "other"
            logger.notice("event=\(name, privacy: .public)")
        #endif
    }

    static func record(
        _ stage: StaticString, since start: ContinuousClock.Instant = .now,
        tool: String = "", count: Int = 0, bytes: Int = 0
    ) {
        #if DEBUG
            let elapsed = start.duration(to: .now).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            let name = tools.contains(tool) ? tool : "-"
            let point = stage.description
            logger.notice(
                "stage=\(point, privacy: .public) tool=\(name, privacy: .public) ms=\(ms) n=\(count) bytes=\(bytes)")
        #endif
    }
}
