import Foundation
import OpenHootDomain
import OpenHootSupport

@MainActor
package final class RuntimeDiagnostics {
    package struct DetectionTiming {
        let requestID: UUID
        let transcriptAt: Double
        let requestedAt: Double
        var providerRequestID: UUID? = nil
    }
    package private(set) var audioBytes = 0
    package private(set) var tokenFrames = 0
    package private(set) var lastTokenAt: Double?
    package private(set) var executions: [[String: Any]] = []
    package var onExecution: ([String: Any]) -> Void = { _ in }

    package func resetCapture() {
        audioBytes = 0
        tokenFrames = 0
        lastTokenAt = nil
    }
    package func audio(_ bytes: Int) { audioBytes += bytes }
    package func tokens() {
        tokenFrames += 1
        lastTokenAt = nowMS()
    }

    package func queued(_ task: TaskRecord, timing: DetectionTiming?) {
        let at = nowMS()
        var row: [String: Any] = [
            "taskId": task.id, "revision": task.revision, "kind": task.kind,
            "state": "queued", "queuedAt": at,
            "captureIDs": task.contexts?.map(\.meetingID) ?? [],
        ]
        if let timing {
            row["detectionId"] = timing.requestID.uuidString
            row["requestId"] = timing.providerRequestID?.uuidString as Any? ?? NSNull()
            row["detectorMs"] = max(0, at - timing.requestedAt)
            if timing.transcriptAt > 0 {
                row["transcriptToDispatchMs"] = max(0, at - timing.transcriptAt)
                row["waitForDetectionMs"] = max(0, timing.requestedAt - timing.transcriptAt)
            }
        }
        executions.append(row)
        onExecution(row)
        executions = Array(executions.suffix(100))
    }

    package func started(_ task: TaskRecord) {
        update(task, state: "running", timeKey: "startedAt")
    }
    package func finished(_ task: TaskRecord, state: String) {
        update(task, state: state, timeKey: "finishedAt")
    }
    private func update(_ task: TaskRecord, state: String, timeKey: String) {
        guard
            let index = executions.firstIndex(where: {
                $0["taskId"] as? String == task.id && $0["revision"] as? Int == task.revision
            })
        else { return }
        executions[index]["state"] = state
        executions[index][timeKey] = nowMS()
        onExecution(executions[index])
    }

    package static func median(_ values: [Double]) -> Double? {
        let sorted = values.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    package func metrics(attempts: [[String: Any]]) -> [String: Any] {
        let sent = attempts.filter { $0["sentAt"] != nil }
        let cacheSamples = sent.filter {
            ($0["inputTokens"] as? Double ?? 0) > 0 && $0["cachedInputTokens"] is Double
        }
        let input = cacheSamples.reduce(0.0) { $0 + ($1["inputTokens"] as? Double ?? 0) }
        let cached = cacheSamples.reduce(0.0) { $0 + ($1["cachedInputTokens"] as? Double ?? 0) }
        let costs = sent.compactMap { $0["costUsd"] as? Double }
        let latencies = sent.compactMap { $0["responseMs"] as? Double }
        let dispatch = executions.compactMap { $0["transcriptToDispatchMs"] as? Double }
        return [
            "cacheHitRatio": input > 0 ? cached / input : NSNull(),
            "cacheSamples": cacheSamples.count, "cacheUnknown": sent.count - cacheSamples.count,
            "responseMedianMs": Self.median(latencies) as Any? ?? NSNull(),
            "responseSamples": latencies.count,
            "dispatchMedianMs": Self.median(dispatch) as Any? ?? NSNull(),
            "dispatchSamples": dispatch.count,
            "knownCostUsd": costs.isEmpty ? NSNull() : costs.reduce(0, +),
            "unknownCostAttempts": sent.count - costs.count, "sentAttempts": sent.count,
            "skippedAttempts": attempts.filter { $0["state"] as? String == "skipped" }.count,
            "unsentAttempts": attempts.count - sent.count,
        ]
    }
}
