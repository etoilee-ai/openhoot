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

    /// Idle reads have no command reservation and must never cross a turn boundary.
    func reserved(
        for command: UUID, surface: SkydiveScreenContext?, revision: UInt64,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        controls.reservation?.matches(command, focus: surface?.id, now: now) == true
            && current(window: window, surface: surface, revision: revision, now: now)
    }

    func matches(
        window: SkydiveLiveFrames.Window, surface: SkydiveScreenContext?,
        revision: UInt64, now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard current(window: window, surface: surface, revision: revision, now: now), let page = controls.planPage,
            !page.controls.isEmpty, case .verified = controls.outcome
        else { return false }
        return true
    }

    private func current(
        window: SkydiveLiveFrames.Window, surface: SkydiveScreenContext?,
        revision: UInt64, now: ContinuousClock.Instant
    ) -> Bool {
        let expires = controls.reservation?.expires ?? started + .seconds(4)
        return revision == self.revision && window == self.window && started <= now && now < expires
            && surface?.change?.id == self.surface.change?.id
            && surface?.preservesPreparedTargets(from: self.surface) == true
            && controls.targets?.fresh(in: window, now: now) == true
    }
}
