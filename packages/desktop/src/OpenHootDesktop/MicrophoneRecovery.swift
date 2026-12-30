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
    private var signalFrames = 0
    private var silentFrames = 0
    private var retriedSilence = false

    package mutating func replaceEngine() -> Int {
        generation += 1
        retryPending = false
        deliveredFrames = 0
        watchdogFrames = 0
        signalFrames = 0
        silentFrames = 0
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

    /// Both fault types can occur in one capture. Twenty silent frames grant their own single
    /// reopen even when earlier route or no-frame errors used the ordinary retry budget.
    package mutating func beginAttempt(forSilence: Bool = false) -> Bool {
        if forSilence {
            guard retriedSilence, silentFrames == 20 else { return false }
            silentFrames = 0
            return true
        }
        guard canRetryStart else { return false }
        attempts += 1
        return true
    }

    /// Count silent 100 ms frames for short captures. A meeting can be muted for minutes,
    /// but a missing callback still needs the no-progress watchdog.
    package mutating func delivered(_ frame: Data, generation: Int, allowSilence: Bool = false) -> SilenceAction {
        guard accepts(generation) else { return .none }
        deliveredFrames += 1
        if allowSilence || frame.contains(where: { $0 != 0 }) {
            silentFrames = 0
            retriedSilence = false
            signalFrames += 1
            if signalFrames >= 10 { attempts = 0 }
            return .none
        }
        silentFrames += 1
        if retriedSilence { return silentFrames == 10 ? .fail : .none }
        guard silentFrames == 20 else { return .none }
        retriedSilence = true
        return .rebuild
    }

    package mutating func hasProgress(generation: Int) -> Bool {
        guard accepts(generation) else { return false }
        defer { watchdogFrames = deliveredFrames }
        return deliveredFrames > watchdogFrames
    }
}
