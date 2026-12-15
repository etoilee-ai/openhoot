import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport
import OpenHootTelemetry

/// Local runtime logs and capture recovery markers for this helper.
package struct CoreTelemetry {
    package let log: any RuntimeLogging
    package let heartbeats: CaptureHeartbeats?
    package let status: () -> [String: Any]?
    package let flush: () -> Void

    package init(
        log: any RuntimeLogging, heartbeats: CaptureHeartbeats?,
        status: @escaping () -> [String: Any]? = { nil }, flush: @escaping () -> Void = {}
    ) {
        self.log = log
        self.heartbeats = heartbeats
        self.status = status
        self.flush = flush
    }

    package static var disabled: CoreTelemetry {
        CoreTelemetry(log: DisabledRuntimeLog(), heartbeats: nil)
    }

    /// Logs `core.started` and reports captures whose helper ended without logging their stop. Each
    /// report keeps the run and App session of the helper that recorded the capture.
    package func started(runtimeInfo: RuntimeInfo?, runID: String) {
        let interrupted = heartbeats?.takeInterrupted() ?? []
        var attributes: [String: LogValue] = [
            "pid": .int(Int(ProcessInfo.processInfo.processIdentifier)),
            "recovered_captures": .int(interrupted.count),
        ]
        attributes.merge(Self.build(runtimeInfo)) { _, new in new }
        log.record(.coreStarted, attributes)
        for beat in interrupted {
            let origin = LogOrigin(runID: beat.runID, appSessionID: beat.appSessionID)
            // The crash itself is `helper.exited`; the catalog accepts this record at info or error.
            var stopped: [String: LogValue] = [
                "source": .token(beat.source), "reason": "interrupted",
                "duration_ms": .int(Int(max(0, beat.updatedAt - beat.startedAt))),
                "audio_ms": .int(Int(beat.audioMS)),
                "reconnect_count": .int(beat.reconnectCount), "gap_count": .int(beat.gapCount),
                "estimated": true,
            ]
            if let silent = beat.silentAudioMS { stopped["silent_audio_ms"] = .int(silent) }
            log.record(.captureStopped, context: LogContext(captureID: beat.captureID, origin: origin), stopped)
        }
    }

    /// One `task.failed` for a task the ledger finished as failed, blocked or interrupted. Only its
    /// IDs, closed tokens and numbers are written: never task text, executor output or paths.
    /// Alertable causes are errors; environment causes and expected outcomes are warnings.
    func taskFailed(_ task: TaskRecord, result: ExecutionResult? = nil, elapsedMS: Int? = nil) {
        guard task.status == "failed", let failure = task.failure else { return }
        let code = TelemetryCode(registered: failure.code)
        var attributes: [String: LogValue] = [
            "kind": .token(task.kind), "failure_phase": .token(failure.phase.rawValue),
            "alertable": .bool(code.alertable),
        ]
        if let result {
            attributes["fallback_used"] = .bool(result.fallbackUsed)
            if let executor = result.executor { attributes["executor"] = .token(executor.rawValue) }
            if let version = result.executorVersion {
                attributes["executor_version"] = .token(version)
            }
            if let timeout = result.timeoutMS { attributes["timeout_ms"] = .int(timeout) }
            if let exit = result.processExit?.code { attributes["exit_code"] = .int(exit) }
            if let signal = result.processExit?.signal { attributes["signal"] = .int(signal) }
        }
        if let elapsedMS { attributes["elapsed_ms"] = .int(elapsedMS) }
        log.record(
            .taskFailed, level: code.alertable ? .error : .warn, code: code,
            context: LogContext(taskID: task.id, revision: task.revision), attributes)
    }

    package static func build(_ info: RuntimeInfo?) -> [String: LogValue] {
        var values: [String: LogValue] = [:]
        if let environment = info?.environment.rawValue { values["environment"] = .token(environment) }
        if let version = info?.build?.version { values["version"] = .token(version) }
        if let number = info?.build?.buildNumber { values["build"] = .token(number) }
        if let commit = info?.build?.commitSha { values["commit"] = .token(commit) }
        return values
    }
}

/// Runtime log bookkeeping for one capture: start/stop records, resource samples every minute, a
/// speech-health window every five minutes and a heartbeat with each sample. Each capture run owns
/// one, so a capture still finishing keeps its own counters while the next one records. Counters are
/// facts the engine observed; nothing here changes capture behavior.
@MainActor
final class CaptureTelemetry {
    static let resourceIntervalMS = 60_000.0
    static let healthIntervalMS = 300_000.0

    let log: any RuntimeLogging
    /// Why the capture was asked to stop; its record is written once the stream has finished.
    var stopReason: String?
    private let heartbeats: CaptureHeartbeats?
    private let runID: String
    private var sampler = ResourceSampler()
    private var active: Active?

    private struct Active {
        let captureID: String
        let source: String
        let startedAt: Double
        var lastResource: Double
        var lastHealth: Double
        var audioBytes = 0
        var silentAudioBytes = 0
        var deviceChanges = 0
        var engineRebuilds = 0
        var tasksCreated = 0

        var audioMS: Double { Double(audioBytes) / 32 }
    }

    init(_ telemetry: CoreTelemetry, runID: String) {
        log = telemetry.log
        heartbeats = telemetry.heartbeats
        self.runID = runID
    }

    /// True from the start record until the stop record.
    var capturing: Bool { active != nil }

    func started(captureID: String, source: String = "microphone", at: Double = nowMS()) {
        active = Active(
            captureID: captureID, source: source, startedAt: at, lastResource: at, lastHealth: at)
        _ = sampler.sample()
        log.record(
            .captureStarted, context: LogContext(captureID: captureID), ["source": .token(source)])
        beat(at: at)
    }

    /// Count sample frames so the optional second channel does not double the duration.
    func audio(_ pcm: Data, channels: Int = 1) {
        guard active != nil else { return }
        active?.audioBytes += pcm.count / channels
        if pcm.withUnsafeBytes({ !$0.contains(where: { $0 != 0 }) }) {
            active?.silentAudioBytes += pcm.count / channels
        }
    }

    /// A microphone device change or engine rebuild the App reported for this capture.
    func audioEvent(_ event: CaptureAudioEvent) {
        switch event {
        case .deviceChanged: active?.deviceChanges += 1
        case .engineRebuilt: active?.engineRebuilds += 1
        }
    }

    func taskCreated() { active?.tasksCreated += 1 }

    /// Read the local audio buffer only when a sample is due.
    func tick(at: Double = nowMS(), bufferedMS: () -> Double) {
        guard var state = active,
            at - state.lastResource >= Self.resourceIntervalMS
                || at - state.lastHealth >= Self.healthIntervalMS
        else { return }
        let bufferedMS = bufferedMS()
        if at - state.lastHealth >= Self.healthIntervalMS {
            logHealth(&state, at: at, bufferedMS: bufferedMS)
        } else {
            state.lastResource = at
            log.record(
                .resourceSampled, context: LogContext(captureID: state.captureID),
                resources(sampler.sample()).merging([
                    "audio_buffer_ms": .int(Int(bufferedMS))
                ]) { _, new in new })
        }
        active = state
        // The heartbeat follows the minute samples, so an interrupted capture loses at most a minute.
        beat(at: at)
    }

    /// A quit racing a finishing stop must only log the capture once.
    func stopped(reason: String, bufferedMS: Double = 0, at: Double = nowMS()) {
        guard var state = active else { return }
        if at - state.lastHealth >= 1000 {
            logHealth(&state, at: at, bufferedMS: bufferedMS)
        }
        active = nil
        log.record(
            .captureStopped, level: reason == "failure" ? .error : .info,
            context: LogContext(captureID: state.captureID),
            [
                "source": .token(state.source), "reason": .token(reason),
                "duration_ms": .int(Int(max(0, at - state.startedAt))),
                "audio_ms": .int(Int(state.audioMS)), "silent_audio_ms": .int(state.silentAudioBytes / 32),
                "estimated": false,
            ])
        heartbeats?.remove(captureID: state.captureID)
    }

    private func logHealth(_ state: inout Active, at: Double, bufferedMS: Double) {
        var values = resources(sampler.sample())
        values["elapsed_ms"] = .int(Int(at - state.startedAt))
        values["window_ms"] = .int(Int(at - state.lastHealth))
        values["audio_buffer_ms"] = .int(Int(bufferedMS))
        log.record(.speechHealthSampled, context: LogContext(captureID: state.captureID), values)
        state.lastHealth = at
        state.lastResource = at
    }

    private func resources(_ sample: ResourceSampler.Sample) -> [String: LogValue] {
        var values: [String: LogValue] = ["rss_mb": .double(sample.rssMB)]
        if let cpu = sample.cpuPercent { values["cpu_pct"] = .double(cpu) }
        return values
    }

    private func beat(at: Double) {
        guard let state = active, let heartbeats else { return }
        heartbeats.write(
            .init(
                captureID: state.captureID, runID: runID, appSessionID: heartbeats.appSessionID,
                pid: ProcessInfo.processInfo.processIdentifier, source: state.source,
                startedAt: state.startedAt, updatedAt: at, audioMS: state.audioMS,
                silentAudioMS: state.silentAudioBytes / 32,
                deviceChanges: state.deviceChanges,
                engineRebuilds: state.engineRebuilds, tasksCreated: state.tasksCreated))
    }
}
