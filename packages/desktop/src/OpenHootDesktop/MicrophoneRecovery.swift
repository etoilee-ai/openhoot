import Foundation

/// Serial-queue state for route recovery. A running stream can deliver digital silence even when
/// its callbacks arrive on time, so liveness and signal have separate budgets.
package struct MicrophoneRecovery {
    package enum SilenceAction { case none, rebuild, fail }
    package private(set) var generation = 0
    package private(set) var attempts = 0
    package private(set) var deviceID: UInt32?
    package var canRetryStart: Bool { attempts < 3 }
    private var retryPending = false
    private var deliveredFrames = 0
    private var watchdogFrames = 0
    // Both 20 ms and 100 ms frames carry the same 16 kHz mono PCM16 stream.
    private static let oneSecond = Int(Wire.sampleRate) * MemoryLayout<Int16>.size
    private var signalBytes = 0
    private var silentBytes = 0
    private var retriedSilence = false

    package mutating func replaceEngine() -> Int {
        generation += 1
        retryPending = false
        deliveredFrames = 0
        watchdogFrames = 0
        signalBytes = 0
        silentBytes = 0
        return generation
    }

    package mutating func stop() {
        _ = replaceEngine()
        attempts = 0
        retriedSilence = false
        deviceID = nil
    }

    /// Seed with the initial selection, then update only after a successful rebuild.
    /// Replacing a failed engine must not turn a same-device retry into a device switch.
    package mutating func recordDevice(_ id: UInt32) -> Bool {
        let changed = deviceID.map { $0 != id } ?? false
        if changed { retriedSilence = false }
        deviceID = id
        return changed
    }

    package func accepts(_ generation: Int) -> Bool { self.generation == generation }

    package mutating func requestRetry(for generation: Int) -> Bool {
        guard accepts(generation), !retryPending else { return false }
        retryPending = true
        return true
    }

    package mutating func takeRetry(for generation: Int) -> Bool {
        guard accepts(generation), retryPending else { return false }
        retryPending = false
        return true
    }

    /// Both fault types can occur in one capture. Two seconds of silence grant their own single
    /// reopen even when earlier route or no-frame errors used the ordinary retry budget.
    package mutating func beginAttempt(forSilence: Bool = false) -> Bool {
        if forSilence {
            guard retriedSilence, silentBytes >= 2 * Self.oneSecond else { return false }
            silentBytes = 0
            return true
        }
        guard canRetryStart else { return false }
        attempts += 1
        return true
    }

    /// Called with complete PCM16 frames. Even one nonzero sample is signal, including
    /// room tone too faint to move the waveform.
    package mutating func delivered(_ frame: Data, generation: Int) -> SilenceAction {
        guard accepts(generation) else { return .none }
        deliveredFrames += 1
        if frame.contains(where: { $0 != 0 }) {
            silentBytes = 0
            retriedSilence = false
            signalBytes += frame.count
            if signalBytes >= Self.oneSecond { attempts = 0 }
            return .none
        }
        silentBytes += frame.count
        if retriedSilence { return silentBytes >= Self.oneSecond ? .fail : .none }
        guard silentBytes >= 2 * Self.oneSecond else { return .none }
        retriedSilence = true
        return .rebuild
    }

    package mutating func hasProgress(generation: Int) -> Bool {
        guard accepts(generation) else { return false }
        defer { watchdogFrames = deliveredFrames }
        return deliveredFrames > watchdogFrames
    }
}
