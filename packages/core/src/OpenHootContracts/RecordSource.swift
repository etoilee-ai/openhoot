import Foundation

/// Source metadata preserved in locally saved records from earlier versions.
package struct TaskRemoteSnapshot: Codable, Equatable, Sendable {
    package struct Late: Codable, Equatable, Sendable {
        package let status: String
        package let summary: String
        package let at: Double

        package init(status: String, summary: String, at: Double) {
            self.status = status
            self.summary = summary
            self.at = at
        }
    }

    package let deviceId: String
    package let deviceName: String
    /// `sending`, `running`, `unknown`, `cancelling`; open for later values.
    package let phase: String?
    package var reason: String?
    /// Local epoch milliseconds.
    package var since: Double?
    package var attemptId: String?
    package var late: Late?
    /// The person stopped waiting for this task (`task.dismiss`); a later result is `late`.
    package var dismissed: Bool?

    package init(
        deviceId: String, deviceName: String, phase: String?, reason: String? = nil, since: Double? = nil,
        attemptId: String? = nil, late: Late? = nil, dismissed: Bool? = nil
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.phase = phase
        self.reason = reason
        self.since = since
        self.attemptId = attemptId
        self.late = late
        self.dismissed = dismissed
    }
}

/// The device that captured a task this device holds a replica of.
package struct RecordSource: Codable, Equatable, Sendable {
    package let deviceId: String
    package let deviceName: String
    package var replica = true

    package init(deviceId: String, deviceName: String) {
        self.deviceId = deviceId
        self.deviceName = deviceName
    }
}
