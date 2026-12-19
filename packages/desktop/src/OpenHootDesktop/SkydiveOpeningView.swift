import CoreGraphics
import Foundation
import OpenHootContracts

/// The most recent foreground window and its controls form a single-use index.
/// Speculative reads never replace active references or verify an input.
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

    static func equivalent(_ fields: [String: Any], to id: CGWindowID, foreground: Bool) -> Bool {
        guard Set(fields.keys).isSubset(of: ["window_id", "include_bounds", "timeout_ms"]),
            fields["include_bounds"] as? Bool != false
        else { return false }
        return fields["window_id"] as? String == "w-\(id)" || (foreground && fields["window_id"] == nil)
    }

    /// Don't silently serve a filtered tree, a post-action verification or a
    /// different window from an earlier sample. Queries consume the index once.
    func serves(
        _ fields: [String: Any], window: SkydiveLiveFrames.Window, surface: SkydiveScreenContext?,
        revision: UInt64, now: ContinuousClock.Instant = .now,
        keyboard: () -> SkydiveLiveFrames.Window? = { nil }
    ) -> Bool {
        guard now < started + .milliseconds(550), controls.reservation == nil,
            controls.planPage?.complete == true
        else { return false }
        if let editor = controls.keyboardOnlyEditor, editor.windowID != "w-\(window.id)" {
            // A suggestions panel is in front. Its underlying editor can
            // answer an explicit host read, never a generic pointer query.
            guard case .verified = controls.outcome, now < editor.expires,
                currentScene(window: window, surface: surface, revision: revision, now: now),
                let host = keyboard(), host.pid == window.pid, editor.windowID == "w-\(host.id)"
            else { return false }
            return Self.equivalent(fields, to: host.id, foreground: false)
        }
        return Self.equivalent(fields, to: window.id, foreground: true)
            && matches(window: window, surface: surface, revision: revision, now: now)
    }

    private func current(
        window: SkydiveLiveFrames.Window, surface: SkydiveScreenContext?, revision: UInt64, now: ContinuousClock.Instant
    ) -> Bool {
        currentScene(window: window, surface: surface, revision: revision, now: now)
            && controls.targets?.fresh(in: window, now: now) == true
    }

    private func currentScene(
        window: SkydiveLiveFrames.Window, surface: SkydiveScreenContext?,
        revision: UInt64, now: ContinuousClock.Instant
    ) -> Bool {
        let expires = controls.reservation?.expires ?? started + .seconds(4)
        return revision == self.revision && window == self.window && started <= now && now < expires
            && surface?.change?.id == self.surface.change?.id
            && surface?.preservesPreparedTargets(from: self.surface) == true
    }
}
