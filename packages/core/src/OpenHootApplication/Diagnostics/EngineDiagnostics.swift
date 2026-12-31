import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootSupport
import OpenHootTelemetry

/// Serves the helper’s read-only health, trace and history endpoints.
extension CoreEngine {

    package func healthSnapshot() -> Data {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let result: [String: Any] = [
            "ok": true, "backend": "swift", "runId": runID, "capture": capture,
            "source": "microphone",
            "runtimeInfo": RuntimeMetadata.json(runtimeInfo),
            "strategy": config.strategy,
            "detector": liveDetector.configured ? liveDetector.routes() : NSNull(),
            "quickTextReady": quickTextReady(),
            "pid": ProcessInfo.processInfo.processIdentifier,
            "uptimeS": Date().timeIntervalSince(startedAt),
            "rssMb": Double(usage.ru_maxrss) / 1024 / 1024,
            "requestTracing": RequestTrace.status(
                home: config.home, environment: config.environment),
            "runtimeLog": telemetry.status() as Any? ?? NSNull(),
        ]
        return (try? jsonData(result)) ?? Data()
    }

    private var diagnosticCursor: String {
        "\(runID).\(diagnosticVersion).\(RequestTrace.changeVersion(home: config.home))"
    }

    /// Read-only long polling, independent of App connections. No journal scans or full snapshot
    /// encoding while idle. The heartbeat also refreshes counters that do not emit App messages.
    package func traceUpdate(after cursor: String?) async throws -> Data {
        for _ in 0..<20 {
            if cursor != diagnosticCursor || closing { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return traceSnapshot()
    }

    package func taskCalls(id: String, callID: String?) throws -> Data? {
        let encoder = JSONEncoder()
        if let callID {
            guard let call = try taskRepository.call(taskID: id, id: callID) else { return nil }
            return try encoder.encode(call)
        }
        return try encoder.encode(taskRepository.callSummaries(taskID: id))
    }

    /// One saved revision of a task, for the App's change history; nil when that revision was
    /// never saved. A record that cannot be read throws rather than reading as missing.
    package func taskRevision(id: String, revision: Int) throws -> Data? {
        guard let task = try taskRepository.find(id: id, revision: revision) else { return nil }
        // Only an unfinished revision needs the next one, and an unreadable next record leaves how
        // it ended unknown instead of hiding this one.
        var endedBy: TaskRevisionResult.Ending?
        if task.status == "running" {
            do {
                endedBy = WireMapping.ending(
                    of: task, next: try taskRepository.find(id: id, revision: revision + 1))
            } catch {
                endedBy = nil
            }
        }
        return try JSONEncoder().encode(WireMapping.revision(task, endedBy: endedBy))
    }

    package func traceSnapshot() -> Data {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        var executorConfig: [String: Any] = ["maxConcurrent": config.maxExecutors]
        if let report = executorSetup?.report {
            executorConfig["executor"] = report.preferred.rawValue
            if let model = report.executors.first(where: { $0.id == report.preferred })?.taskModel {
                executorConfig["model"] = model.effective
                executorConfig["effort"] = model.effort
                executorConfig["fast"] = model.fast
                executorConfig["serviceTier"] = model.serviceTier
            }
        }
        let detector = liveDetector.routes()
        let result: [String: Any] = [
            "updateCursor": diagnosticCursor,
            "snapshotAt": nowMS(), "captureID": active?.captureID as Any? ?? NSNull(),
            "captureStartedAt": active?.startedAt as Any? ?? NSNull(),
            "captures": runs.map {
                ["id": $0.captureID, "startedAt": $0.startedAt, "phase": $0.phase.rawValue]
                    as [String: Any]
            },
            "backend": "swift", "state": (try? jsonObject(JSONEncoder().encode(state))) ?? [:],
            "runtimeInfo": RuntimeMetadata.json(runtimeInfo),
            "strategy": config.strategy,
            "detectorRoute": detector["configured"] ?? "unavailable",
            "detector": detector, "detectorEvents": liveDetector.events,
            "requestTracing": RequestTrace.status(
                home: config.home, environment: config.environment),
            "runtimeLog": telemetry.status() as Any? ?? NSNull(),
            "sentences": (active?.transcript.record ?? []).map(\.json),
            "tail": (active?.transcript.tail ?? []).map(\.json),
            "tasks": ledger.tasks.map {
                (try? jsonObject(JSONEncoder().encode(WireMapping.task($0)))) ?? [:]
            },
            "rejectedCancellations": active?.detection.rejectedCancellations ?? [],
            "activeExecutors": executions.runningJobs, "scheduledTasks": executions.pendingCount,
            "metrics": diagnostics.metrics(attempts: liveDetector.events),
            "spend": liveDetector.spendSnapshot(),
            "executions": diagnostics.executions,
            "runtime": [
                "runId": runID, "uptimeS": Date().timeIntervalSince(startedAt),
                "peakRssMb": Double(usage.ru_maxrss) / 1024 / 1024, "clients": clients.count,
            ],
            "captureDiagnostics": [
                "audioBytes": diagnostics.audioBytes,
                "audioSeconds": Double(diagnostics.audioBytes) / 32_000,
                "tokenFrames": diagnostics.tokenFrames,
                "lastTokenAt": diagnostics.lastTokenAt as Any? ?? NSNull(),
                "stream": active?.stream?.diagnostics as Any? ?? NSNull(),
            ],
            "detectionDiagnostics": active?.detection.diagnostics
                ?? DetectionWorkflow.idleDiagnostics(config),
            "executorConfig": executorConfig,
            "limitations": [
                "Replay and acoustic speech-end timing pending",
                "Running task updates restart the agent",
            ],
        ]
        return (try? jsonData(result)) ?? Data()
    }

    func journalCapture(
        _ run: CaptureRun, event: String, error: String? = nil, transcript: Bool = false
    ) {
        run.lastDiagnosticAt = nowMS()
        var payload: [String: Any] = [
            "captureID": run.captureID, "startedAt": run.startedAt, "phase": run.phase.rawValue,
            "stream": run.stream?.diagnostics as Any? ?? NSNull(),
            "detection": run.detection.diagnostics, "error": error as Any? ?? NSNull(),
        ]
        if transcript, run.openHootTask, !run.sensitive, !run.discarded {
            payload["sentences"] = run.transcript.sentences.map(\.json)
        }
        RequestTrace.record(
            home: config.home, environment: config.environment, name: event, payload: payload)
    }
}
