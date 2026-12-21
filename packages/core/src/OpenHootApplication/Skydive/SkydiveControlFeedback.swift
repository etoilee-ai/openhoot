import Foundation
import OpenHootContracts

/// One spoken task may alternate between the planner and a continuous controller.
/// Carry only short-lived evidence across that boundary. Never retain a frame, a
/// coordinate, an executable action or a completion verdict here.
@MainActor
final class SkydiveControlFeedback {
    typealias Frame = SkydiveActionPreview

    private struct Scope: Equatable {
        let context: UUID
        let window: UInt32
        let bounds: [Double]
        let corrections: [String]
    }

    private var scope: Scope?
    private var expires = ContinuousClock.Instant.now
    private(set) var inputs = [String]()
    private(set) var dispatchTimes = [Int]()
    private var lastRelease: Int?
    private(set) var strategy: String?
    private static let inputHistoryLimit = 4

    /// Retire prior inputs on a changed scene. Keep latency only within one surface and request.
    func invalidateView() {
        inputs.removeAll()
        strategy = nil
        lastRelease = nil
    }

    func bind(_ frame: Frame, corrections: [String]) {
        let next = Scope(context: frame.context, window: frame.window, bounds: frame.bounds, corrections: corrections)
        if scope != next || .now >= expires {
            invalidateView()
            dispatchTimes.removeAll()
            scope = next
        }
        expires = .now + .seconds(12)
    }

    func record(_ input: String) {
        lastRelease = nil
        inputs.append(input)
        if inputs.count > Self.inputHistoryLimit { inputs.removeFirst() }
    }

    func record(_ hold: SkydiveKeyHold, timing: SkydiveHoldTiming?, dispatchMS: Int?) {
        let duration = timing.map { "\($0.durationMS)ms" } ?? "requested \(hold.durationMS)ms, duration unknown"
        record(hold.keys.joined(separator: "+") + " " + duration)
        if let timing { lastRelease = timing.startedUptimeMS + timing.durationMS }
        if let dispatchMS {
            dispatchTimes.append(dispatchMS)
            if dispatchTimes.count > 4 { dispatchTimes.removeFirst() }
        }
    }

    func updateStrategy(_ text: String) { strategy = text }

    func motionReceipt(
        before: Frame, after: Frame, hold: SkydiveKeyHold, corrections: [String]
    ) -> String {
        bind(after, corrections: corrections)
        let timing = after.holdTiming
        var dispatchMS: Int?
        if let time = before.capturedUptimeMS, time >= 0, let start = timing?.startedUptimeMS, start >= time {
            dispatchMS = start - time
        }
        record(hold, timing: timing, dispatchMS: dispatchMS)
        var text = "\nRecent movements, oldest first: " + inputs.joined(separator: ", ")
        text += SkydiveVisualControl.motionContext(
            before: before.capturedUptimeMS, current: after.capturedUptimeMS, dispatchTimes: dispatchTimes)
        return text
    }

    func idleMS(now: Int = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)) -> Int? {
        guard let lastRelease, lastRelease <= now else { return nil }
        return now - lastRelease
    }
}
