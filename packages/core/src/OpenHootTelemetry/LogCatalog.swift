import Foundation

/// One entry of the closed runtime log catalog (docs/design/desktop/logging.md). A record may only
/// carry the attribute keys its event declares; undeclared keys are dropped and counted. The declared
/// types, processes, levels and legacy flags match `tests/telemetry-catalog.json`.
package struct LogEvent: Sendable, Hashable {
    package let name: String
    /// The default level; `levels` lists every level the catalog accepts for this event.
    package let level: LogLevel
    package let levels: Set<LogLevel>
    package let processes: Set<LogProcess>
    /// Legacy catalog flag. Current Mac runtime logs stay local.
    package let anonymous: Bool
    /// Each record is an occurrence of its own (a crash, already deduplicated by fingerprint):
    /// uploads never merge it into another, and when the event's per-minute limit is full it waits
    /// for room instead of being dropped.
    package let distinct: Bool
    package let attributes: [String: TelemetryType]

    init(
        _ name: String, _ level: LogLevel, levels: Set<LogLevel>? = nil, _ process: LogProcess...,
        anonymous: Bool = false, distinct: Bool = false, attributes: [String: TelemetryType]
    ) {
        self.name = name
        self.level = level
        self.levels = levels ?? [level]
        self.processes = Set(process)
        self.anonymous = anonymous
        self.distinct = distinct
        self.attributes = attributes
    }

    package var keys: Set<String> { Set(attributes.keys) }

    /// The `<domain>` part of `<domain>.<event>`, used as the unified logging category.
    package var domain: String { String(name.split(separator: ".").first ?? "openhoot") }

    package static func == (lhs: LogEvent, rhs: LogEvent) -> Bool { lhs.name == rhs.name }
    package func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

private let build: [String: TelemetryType] = [
    "version": .version, "build": .named("build"), "commit": .named("commit"),
    "environment": .named("environment"),
]

extension LogEvent {
    // App and helper lifecycle
    package static let appLaunched = LogEvent(
        "app.launched", .info, .app, anonymous: true,
        attributes: build.merging(["previous_exit": .choice("clean", "unclean", "unknown")]) { a, _ in a })
    package static let appStopped = LogEvent(
        "app.stopped", .info, .app, attributes: ["uptime_ms": .int])
    package static let appUncleanExitDetected = LogEvent(
        "app.unclean_exit_detected", .warn, .app, anonymous: true,
        attributes: [
            "last_state": .choice("idle", "capturing"), "uptime_ms": .int,
            "previous_session": .uuid, "previous_version": .version,
        ])
    /// A crash MetricKit reports at a later launch (docs/design/desktop/logging.md#crashes-and-unclean-exits).
    package static let appCrashReported = LogEvent(
        "app.crash_reported", .error, .app, anonymous: true, distinct: true,
        attributes: [
            "exception_type": .int, "signal": .int,
            "termination_reason": .named("termination_reason"), "call_stack": .named("call_stack"),
        ])
    package static let helperSpawned = LogEvent(
        "helper.spawned", .info, .app, attributes: ["pid": .int, "launch_count": .int])
    package static let helperExited = LogEvent(
        "helper.exited", .warn, levels: [.info, .warn], .app, anonymous: true,
        attributes: [
            "pid": .int, "reason": .choice("exit", "uncaught_signal"), "status": .int,
            "uptime_ms": .int, "expected": .bool,
        ])
    package static let clientDisconnected = LogEvent(
        "client.disconnected", .warn, .app, attributes: ["capturing": .bool])
    package static let clientReconnected = LogEvent(
        "client.reconnected", .info, .app, attributes: ["gap_ms": .int])
    package static let coreStarted = LogEvent(
        "core.started", .info, .core,
        attributes: build.merging(["pid": .int, "recovered_captures": .int]) { a, _ in a })
    package static let coreStopped = LogEvent(
        "core.stopped", .info, .core, attributes: ["uptime_ms": .int])
    // Capture and audio
    package static let captureStarted = LogEvent(
        "capture.started", .info, .core, attributes: ["source": .named("capture_source")])
    package static let captureStopped = LogEvent(
        "capture.stopped", .info, levels: [.info, .error], .core,
        attributes: [
            "source": .named("capture_source"), "reason": .named("capture_reason"),
            "duration_ms": .int, "audio_ms": .int, "silent_audio_ms": .int,
            "billed_ms": .int, "reconnect_count": .int,
            "gap_count": .int, "lost_ms": .int, "backfill_pending": .bool, "estimated": .bool,
        ])
    package static let audioStarted = LogEvent(
        "audio.started", .info, .app,
        attributes: [
            "sample_rate": .int, "channels": .int, "mic_transport": .named("mic_transport"),
            "mic_selection": .named("mic_selection"),
        ])
    package static let audioEngineRebuilt = LogEvent(
        "audio.engine_rebuilt", .warn, levels: [.warn, .error], .app,
        attributes: [
            "outcome": .choice("done", "failed"), "from_rate": .int, "to_rate": .int,
            "from_channels": .int, "to_channels": .int, "mic_transport": .named("mic_transport"),
            "device_changed": .bool,
        ])
    package static let resourceSampled = LogEvent(
        "resource.sampled", .info, .app, .core,
        attributes: [
            "rss_mb": .number, "cpu_pct": .number, "audio_buffer_ms": .int,
            "backfill_pending_ms": .int,
        ])

    // Speech stability
    package static let speechConnected = LogEvent(
        "speech.connected", .info, .core, attributes: ["attempt": .int, "connect_ms": .int])
    package static let speechReconnectScheduled = LogEvent(
        "speech.reconnect_scheduled", .warn, .core,
        attributes: ["attempt": .int, "delay_ms": .int, "offline": .bool])
    package static let speechRetryExhausted = LogEvent(
        "speech.retry_exhausted", .error, .core,
        attributes: ["attempts": .int, "last_error_code": .errorCode])
    package static let speechRejected = LogEvent(
        "speech.rejected", .error, .core, attributes: ["provider_status": .int])
    package static let speechGapDetected = LogEvent(
        "speech.gap_detected", .warn, .core,
        attributes: [
            "kind": .choice("realigned", "backfill_queued", "tail_lost"), "backfill_audio_ms": .int,
        ])
    package static let speechAudioLost = LogEvent(
        "speech.audio_lost", .warn, .core, attributes: ["lost_ms": .int, "lost_ms_total": .int])
    package static let speechBackfillFinished = LogEvent(
        "speech.backfill_finished", .info, levels: [.info, .warn], .core,
        attributes: ["outcome": .choice("done", "failed"), "audio_ms": .int])
    package static let speechHealthSampled = LogEvent(
        "speech.health_sampled", .info, .core,
        attributes: [
            "elapsed_ms": .int, "window_ms": .int, "reconnect_count": .int, "gap_count": .int,
            "lag_p95_ms": .int, "lag_max_ms": .int, "rss_mb": .number, "cpu_pct": .number,
            "audio_buffer_ms": .int, "backfill_pending_ms": .int,
        ])

    // Historical model failures. Each record describes an attempt, with a warning for a retry
    // or environment issue and an error for a final failure.
    package static let modelCallFailed = LogEvent(
        "model.call_failed", .error, levels: [.error, .warn], .core,
        attributes: [
            "purpose": .choice("detect", "route_result", "polish"),
            "phase": .choice("request", "response", "validation"),
            "reason": .choice(
                "max_output_tokens", "content_filter", "provider_error", "incomplete_response",
                "unexpected_status", "unexpected_output", "missing_final_answer",
                "multiple_final_answers", "incomplete_message", "refusal", "invalid_final_answer",
                "invalid_response", "invalid_json", "invalid_schema", "budget_reached",
                "signed_out", "not_connected", "timeout", "offline", "request_failed"),
            "attempt": .int, "will_retry": .bool, "elapsed_ms": .int, "output_tokens": .int,
        ])
    /// A call whose earlier answer was rejected and whose retry was accepted.
    package static let modelCallRecovered = LogEvent(
        "model.call_recovered", .info, .core,
        attributes: [
            "purpose": .choice("detect", "route_result", "polish"), "attempt": .int,
            "elapsed_ms": .int,
        ])

    // Tasks and execution. The error code is the record's `error_code`, as for every event.
    // Written at `error` when the code is alertable and at `warn` for environment causes and
    // expected outcomes such as `task.blocked`.
    package static let taskFailed = LogEvent(
        "task.failed", .error, levels: [.error, .warn], .core,
        attributes: [
            "kind": .named("task_kind"), "executor": .named("executor"),
            "executor_version": .version, "failure_phase": .named("failure_phase"),
            "exit_code": .int, "signal": .int, "elapsed_ms": .int, "timeout_ms": .int,
            "fallback_used": .bool, "alertable": .bool,
        ])

    package static let storageWriteFailed = LogEvent(
        "storage.write_failed", .error, .core, attributes: ["store": .named("storage"), "errno": .int])

    /// Every event this build may write; the catalog test checks each against the shared catalog.
    package static let all: [LogEvent] = [
        .appLaunched, .appStopped, .appUncleanExitDetected, .appCrashReported, .helperSpawned,
        .helperExited,
        .clientDisconnected, .clientReconnected, .coreStarted, .coreStopped,
        .captureStarted, .captureStopped, .audioStarted, .audioEngineRebuilt, .resourceSampled,
        .speechConnected, .speechReconnectScheduled, .speechRetryExhausted, .speechRejected,
        .speechGapDetected, .speechAudioLost, .speechBackfillFinished, .speechHealthSampled,
        .modelCallFailed, .modelCallRecovered, .taskFailed, .storageWriteFailed,
    ]
}

/// Stable `<domain>.<reason>` error codes used by local logs.
package struct TelemetryCode: RawRepresentable, Sendable, Hashable {
    package let rawValue: String
    package init(rawValue: String) { self.rawValue = rawValue }
}

extension TelemetryCode {
    package static let speechBackfillFailed = TelemetryCode(rawValue: "speech.backfill_failed")
    package static let audioEngineStartFailed = TelemetryCode(
        rawValue: "audio.engine_start_failed")

    // Executors (docs/design/desktop/logging.md)
    package static let executorUnavailable = TelemetryCode(rawValue: "executor.unavailable")
    package static let executorNotInstalled = TelemetryCode(rawValue: "executor.not_installed")
    package static let executorNotLoggedIn = TelemetryCode(rawValue: "executor.not_logged_in")
    package static let executorOffline = TelemetryCode(rawValue: "executor.offline")
    package static let executorSpawnFailed = TelemetryCode(rawValue: "executor.spawn_failed")
    package static let executorRefused = TelemetryCode(rawValue: "executor.refused")
    package static let executorExitedEarly = TelemetryCode(rawValue: "executor.exited_early")
    package static let executorResultDirMissing = TelemetryCode(
        rawValue: "executor.result_dir_missing")
    package static let executorTimeout = TelemetryCode(rawValue: "executor.timeout")
    package static let executorNoResult = TelemetryCode(rawValue: "executor.no_result")
    package static let executorUnknown = TelemetryCode(rawValue: "executor.unknown")

    // Task outcomes that are not executor errors
    package static let taskBlocked = TelemetryCode(rawValue: "task.blocked")
    package static let taskInterrupted = TelemetryCode(rawValue: "task.interrupted")
    package static let taskUnknown = TelemetryCode(rawValue: "task.unknown")

    // Legacy codes for archived task dispatches.
    /// The runner never got the claim confirmed in time, so no agent started.
    package static let remoteNotStarted = TelemetryCode(rawValue: "remote.not_started")
    package static let remoteSignatureInvalid = TelemetryCode(
        rawValue: "remote.signature_invalid")
    /// Nothing claimed the attempt in its window, or the runner declined it.
    package static let remoteExpired = TelemetryCode(rawValue: "remote.expired")
    /// The runner restarted and cannot vouch for the attempt.
    package static let remoteLost = TelemetryCode(rawValue: "remote.lost")
    /// The relay refused the dispatch, or it could not be sent.
    package static let remoteRejected = TelemetryCode(rawValue: "remote.rejected")
    package static let remoteUnknown = TelemetryCode(rawValue: "remote.unknown")
    /// The person stopped waiting for a task whose runner went silent.
    package static let remoteDismissed = TelemetryCode(rawValue: "remote.dismissed")

    // Local storage, by SQLite result or errno
    package static let storageSqliteBusy = TelemetryCode(rawValue: "storage.sqlite_busy")
    package static let storageSqliteCorrupt = TelemetryCode(rawValue: "storage.sqlite_corrupt")
    package static let storageDiskFull = TelemetryCode(rawValue: "storage.disk_full")
    package static let storagePermissionDenied = TelemetryCode(
        rawValue: "storage.permission_denied")
    package static let storageIOError = TelemetryCode(rawValue: "storage.io_error")
    package static let storageUnknown = TelemetryCode(rawValue: "storage.unknown")
    package static let storageDeleteFailed = TelemetryCode(rawValue: "storage.delete_failed")

    // Result pages and sign-in (analytics `error_code`)
    package static let pageTimeout = TelemetryCode(rawValue: "page.timeout")
    package static let pageCancelled = TelemetryCode(rawValue: "page.cancelled")
    package static let pageInvalidResponse = TelemetryCode(rawValue: "page.invalid_response")
    package static let pageUnknown = TelemetryCode(rawValue: "page.unknown")
    package static let summaryTimeout = TelemetryCode(rawValue: "summary.timeout")
    package static let summaryCancelled = TelemetryCode(rawValue: "summary.cancelled")
    package static let summaryUnknown = TelemetryCode(rawValue: "summary.unknown")

    /// Every code this build may write. A code must be registered here before it is used.
    package static let registered: Set<TelemetryCode> = [
        .speechBackfillFailed,
        .audioEngineStartFailed,
        .executorUnavailable, .executorNotInstalled, .executorNotLoggedIn, .executorOffline,
        .executorSpawnFailed, .executorRefused, .executorExitedEarly, .executorResultDirMissing,
        .executorTimeout, .executorNoResult, .executorUnknown,
        .taskBlocked, .taskInterrupted, .taskUnknown,
        .remoteNotStarted, .remoteSignatureInvalid, .remoteExpired, .remoteLost, .remoteRejected,
        .remoteUnknown, .remoteDismissed,
        .storageSqliteBusy, .storageSqliteCorrupt, .storageDiskFull, .storagePermissionDenied,
        .storageIOError, .storageUnknown, .storageDeleteFailed,
        .pageTimeout, .pageCancelled, .pageInvalidResponse, .pageUnknown,
        .summaryTimeout, .summaryCancelled, .summaryUnknown,
    ]

    /// The `<domain>` code for an error: a timeout, a cancellation, or `<domain>.unknown`. Its
    /// description is never used.
    package static func classify(_ error: Error, domain: String) -> TelemetryCode {
        let reason: String
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            reason = "cancelled"
        } else if (error as? URLError)?.code == .timedOut {
            reason = "timeout"
        } else {
            reason = "unknown"
        }
        return TelemetryCode(registered: "\(domain).\(reason)")
    }

    /// A stored code read back as a registered one: an unregistered code becomes `<domain>.unknown`
    /// when its domain has one, otherwise `task.unknown`. The original string is never written.
    package init(registered raw: String) {
        let code = TelemetryCode(rawValue: raw)
        if Self.registered.contains(code) {
            self = code
            return
        }
        let unknown = TelemetryCode(rawValue: (raw.split(separator: ".").first ?? "") + ".unknown")
        self = Self.registered.contains(unknown) ? unknown : .taskUnknown
    }

    /// False for causes in the person's environment (not installed, signed out, offline) and for
    /// expected outcomes. They are still logged for trends but never raise an alert, so alerts
    /// stay about defects.
    package var alertable: Bool {
        ![
            TelemetryCode.executorNotInstalled, .executorNotLoggedIn, .executorOffline,
            .taskBlocked, .taskInterrupted,
            // The other device was offline, busy, switched off or restarted.
            .remoteNotStarted, .remoteExpired, .remoteLost, .remoteRejected, .remoteDismissed,
        ].contains(self)
    }
}
