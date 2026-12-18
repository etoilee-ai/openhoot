import Foundation
import OpenHootContracts

/// A speculative read never replaces active references. Only the initial,
/// window-scoped read of a plan can claim it, before any other tool runs.
struct SkydiveOpeningView {
    let surface: SkydiveScreenContext
    let window: SkydiveLiveFrames.Window
    let revision: UInt64
    let started: ContinuousClock.Instant
    let controls: SkydiveMCPControls

    func matches(
        window: SkydiveLiveFrames.Window, surface: SkydiveScreenContext?,
        revision: UInt64, now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard revision == self.revision, window == self.window, now - started < .seconds(4),
            surface?.preservesPreparedTargets(from: self.surface) == true,
            controls.targets?.fresh(in: window, now: now) == true, let page = controls.planPage,
            !page.controls.isEmpty, case .verified = controls.outcome
        else { return false }
        return true
    }
}
