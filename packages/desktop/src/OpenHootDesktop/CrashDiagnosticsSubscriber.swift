import Foundation
import MetricKit
import OpenHootTelemetry

/// Hands MetricKit's diagnostic payloads (macOS 12+) to `CrashRecorder`, which records each crash
/// once as `app.crash_reported` (docs/design/desktop/logging.md#crashes-and-unclean-exits). The system
/// delivers a crash at a later launch of this App; payloads it delivered while no subscriber was
/// listening are read from `pastDiagnosticPayloads`, and the recorder's ledger drops repeats.
/// No signal handler, no third-party SDK and no symbolication.
package final class CrashDiagnosticsSubscriber: NSObject, MXMetricManagerSubscriber, Sendable {
    private let recorder: CrashRecorder
    private let onCrash: @Sendable (Date) -> Void

    package init(home: URL, log: any RuntimeLogging, onCrash: @escaping @Sendable (Date) -> Void) {
        self.onCrash = onCrash
        recorder = CrashRecorder(ledger: CrashLedger(home: home), log: log)
        super.init()
    }

    /// Subscribes for later deliveries, then reads the ones already delivered off the main thread,
    /// so parsing and the ledger's file I/O never delay launch.
    package func start() {
        MXMetricManager.shared.add(self)
        DispatchQueue.global(qos: .utility).async { [self] in
            receive(MXMetricManager.shared.pastDiagnosticPayloads)
        }
    }

    /// Called by MetricKit on a queue of its own.
    package func didReceive(_ payloads: [MXDiagnosticPayload]) { receive(payloads) }

    private func receive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads where !(payload.crashDiagnostics ?? []).isEmpty {
            let start = payload.timeStampBegin
            recorder.receive(payload: payload.jsonRepresentation()) { _ in onCrash(start) }
        }
    }
}
