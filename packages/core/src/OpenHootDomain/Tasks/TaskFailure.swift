import Foundation

/// Why a task did not finish, as stable tokens for counting failures. People read the task's summary
/// and detail; these fields never carry text, paths or executor output. See
/// docs/design/desktop/logging.md.
package struct TaskFailure: Codable, Equatable, Sendable {
    /// Where the run stopped. Stored as its raw string, so a value from another build still loads.
    package struct Phase: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String
        package init(rawValue: String) { self.rawValue = rawValue }

        /// The task or its context could not be saved; execution had not started.
        package static let persist = Phase(rawValue: "persist")
        /// No executor could take the task.
        package static let spawn = Phase(rawValue: "spawn")
        /// The executor started but its exchange with OpenHoot broke down.
        package static let `protocol` = Phase(rawValue: "protocol")
        /// The executor had the task and did not return a successful result.
        package static let running = Phase(rawValue: "running")
        /// The executor succeeded but its result could not be saved.
        package static let resultSave = Phase(rawValue: "result_save")
    }

    package var phase: Phase
    /// A `<domain>.<reason>` code registered in OpenHootTelemetry's `TelemetryCode`.
    package var code: String

    package init(_ phase: Phase, code: String) {
        self.phase = phase
        self.code = code
    }

    /// The agent reported missing information (`BLOCKED:`): an expected outcome, not a defect.
    package static let blocked = TaskFailure(.running, code: "task.blocked")
    /// The core exited while the task was running.
    package static let interrupted = TaskFailure(.running, code: "task.interrupted")
}
