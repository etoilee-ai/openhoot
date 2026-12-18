import AppKit
import OpenHootContracts

/// One timed input on the observed foreground window. Key-up always goes to
/// the original process, even if another window has since become active.
@MainActor
enum SkydiveKeyPlayer {
    enum Result: Equatable { case rejected, interrupted, delivered }

    static func binding(
        _ action: SkydiveAction, surface: SkydiveScreenContext?, target: SkydiveFrameTarget?,
        front: SkydiveLiveFrames.Window?, now: ContinuousClock.Instant = .now
    ) -> SkydiveKeyHold? {
        guard action.target == SkydiveKeyHold.name, action.prefersWorkspace == true,
            action.frameID == nil, action.focusID == nil, action.planID == nil, action.continuousID == nil,
            let surface, action.expectedSurface == surface.id, let target,
            target.current(target.id, front: front, context: surface.id, now: now),
            let data = action.arguments
        else { return nil }
        // A canvas need not have an AX label of its own. The caller verifies
        // the actual focus anchor, independently of this display hint.
        if let role = surface.focus?.split(separator: " ").first,
            ["text_field", "password_field", "search_field"].contains(String(role))
        {
            return nil
        }
        return SkydiveKeyHold(data: data)
    }

    static func play(
        _ hold: SkydiveKeyHold, window: SkydiveLiveFrames.Window, permit: SkydiveInputPermit,
        valid: () -> Bool, pointer: (@MainActor (SkydivePointerEvent) -> Void)?
    ) async -> Result {
        guard valid(), AXIsProcessTrusted(), CGPreflightPostEventAccess(),
            SkydiveLiveFrames.focusedWindowBounds(pid: window.pid) == window.bounds,
            let source = CGEventSource(stateID: .privateState)
        else { return .rejected }
        // Allocate every release before the first key-down. No fallible
        // allocation, focus lookup or permission check can prevent key-up.
        var events = [(down: CGEvent, up: CGEvent)]()
        for key in hold.keys {
            guard let code = try? KeyChord(key).code,
                !CGEventSource.keyState(.combinedSessionState, key: code),
                let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            else { return .rejected }
            down.flags = []
            up.flags = []
            events.append((down, up))
        }
        return await play(
            hold, permit: permit,
            ready: {
                valid() && AXIsProcessTrusted() && SkydiveLiveFrames.isFront(window)
                    && CGEventSource.flagsState(.combinedSessionState)
                        .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
            },
            post: { index, down in
                let event = down ? events[index].down : events[index].up
                event.timestamp = DispatchTime.now().uptimeNanoseconds
                event.postToPid(window.pid)
                if down && index == 0 { pointer?(.init(.key)) }
            })
    }

    static func play(
        _ hold: SkydiveKeyHold, permit: SkydiveInputPermit, ready: () -> Bool,
        post: @escaping @MainActor (Int, Bool) -> Void,
        now: () -> ContinuousClock.Instant = { .now },
        wait: @MainActor (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0, tolerance: .milliseconds(1), clock: .continuous)
        }
    ) async -> Result {
        guard permit.allowsInput, ready(), !Task.isCancelled else { return .rejected }
        var pressed = 0
        guard
            permit.armKeyRelease({
                while pressed > 0 {
                    pressed -= 1
                    post(pressed, false)
                }
            })
        else { return .rejected }
        defer { if pressed > 0 { permit.releaseKeys() } }
        let deadline = now() + .milliseconds(hold.durationMS)
        for index in hold.keys.indices {
            pressed += 1
            post(index, true)
            if pressed == 0 { return .interrupted }
        }
        while now() < deadline {
            do {
                try await wait(min(deadline, now() + .milliseconds(16)))
            } catch {
                return .interrupted
            }
            guard pressed > 0, !Task.isCancelled, permit.allowsInput, ready() else { return .interrupted }
        }
        return .delivered
    }
}
