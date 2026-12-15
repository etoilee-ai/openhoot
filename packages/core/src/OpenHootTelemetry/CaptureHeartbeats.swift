import Darwin
import Foundation

/// Core-owned per-capture heartbeat files (`<home>/telemetry/captures/<captureID>.json`). Created when
/// a capture starts, refreshed periodically and removed once its stop is logged, so a capture whose
/// helper died still leaves an estimate of its duration and counters.
package final class CaptureHeartbeats {
    package struct Beat: Codable, Equatable {
        package var captureID: String
        package var runID: String
        /// Absent for a helper started by hand and for heartbeats of earlier versions.
        package var appSessionID: String?
        package var pid: Int32
        package var source: String
        package var startedAt: Double
        package var updatedAt: Double
        package var audioMS: Double
        package var silentAudioMS: Int?
        package var reconnectCount: Int
        package var gapCount: Int
        /// The upload owner when the capture started and whether usage statistics were allowed
        /// then; a recovered `capture_finished` needs both (absent in earlier heartbeats).
        package var owner: String?
        package var analytics: Bool?
        package var maxRetryAttempt: Int?
        package var offlineMS: Double?
        package var deviceChanges: Int?
        package var engineRebuilds: Int?
        package var tasksCreated: Int?

        package init(
            captureID: String, runID: String, appSessionID: String? = nil, pid: Int32,
            source: String, startedAt: Double, updatedAt: Double, audioMS: Double = 0,
            silentAudioMS: Int? = nil,
            reconnectCount: Int = 0, gapCount: Int = 0, owner: String? = nil,
            analytics: Bool? = nil, maxRetryAttempt: Int? = nil, offlineMS: Double? = nil,
            deviceChanges: Int? = nil, engineRebuilds: Int? = nil, tasksCreated: Int? = nil
        ) {
            self.captureID = captureID
            self.runID = runID
            self.appSessionID = appSessionID
            self.pid = pid
            self.source = source
            self.startedAt = startedAt
            self.updatedAt = updatedAt
            self.audioMS = audioMS
            self.silentAudioMS = silentAudioMS
            self.reconnectCount = reconnectCount
            self.gapCount = gapCount
            self.owner = owner
            self.analytics = analytics
            self.maxRetryAttempt = maxRetryAttempt
            self.offlineMS = offlineMS
            self.deviceChanges = deviceChanges
            self.engineRebuilds = engineRebuilds
            self.tasksCreated = tasksCreated
        }
    }

    package let directory: URL
    /// The App session of this helper run, stored in each heartbeat for its recovery record.
    package let appSessionID: String?
    private let runID: String
    private let isRunningCore: (Int32) -> Bool

    package init(
        home: URL, runID: String, appSessionID: String? = nil,
        isRunningCore: @escaping (Int32) -> Bool = CaptureHeartbeats.isRunningCore
    ) {
        directory = home.appendingPathComponent("telemetry/captures")
        self.runID = runID
        self.appSessionID = appSessionID
        self.isRunningCore = isRunningCore
    }

    package func write(_ beat: Beat) {
        guard LogValue.isToken(beat.captureID), let data = try? JSONEncoder().encode(beat) else {
            return
        }
        let files = FileManager.default
        try? files.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let file = url(beat.captureID)
        try? data.write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    package func remove(captureID: String) {
        guard LogValue.isToken(captureID) else { return }
        try? FileManager.default.removeItem(at: url(captureID))
    }

    /// Heartbeats of earlier helper runs whose process is gone. They are removed once returned, so each
    /// interrupted capture is reported once. A capture still finishing in a live helper is left alone.
    package func takeInterrupted() -> [Beat] {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
        var result: [Beat] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                let beat = try? JSONDecoder().decode(Beat.self, from: data)
            else { continue }
            guard beat.runID != runID, !isRunningCore(beat.pid) else { continue }
            result.append(beat)
            try? FileManager.default.removeItem(at: file)
        }
        return result.sorted { $0.startedAt < $1.startedAt }
    }

    private func url(_ captureID: String) -> URL {
        directory.appendingPathComponent("\(captureID).json")
    }

    /// True only for a live process that is an OpenHoot core helper; a reused pid of another program is not.
    package static func isRunningCore(_ pid: Int32) -> Bool {
        #if os(macOS)
            guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else { return false }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
            let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            let name = URL(fileURLWithPath: path).lastPathComponent
            return name == "OpenHootCore"
        #else
            // The process check requires macOS.
            return false
        #endif
    }
}
