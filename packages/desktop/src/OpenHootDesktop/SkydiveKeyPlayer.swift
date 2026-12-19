import AppKit
import OpenHootContracts

/// One timed input on the observed foreground window. Key-up always goes to
/// the original process, even if another window has since become active.
@MainActor
enum SkydiveKeyPlayer {
    enum Result: Equatable { case rejected, busy, interrupted, releasedForSpeech, delivered }
    typealias Sample = @MainActor (_ pressedAt: ContinuousClock.Instant) async -> Void

    /// Learn the useful look-ahead for this surface from actual release
    /// comparisons. A stale sample shortens the horizon faster than one good
    /// match extends it. A short hold cannot prove a longer lead works.
    struct LookAhead {
        private var surface: UUID?
        private static let initial = 520
        private var milliseconds = initial

        func lead(on id: UUID?) -> Int { id == surface ? milliseconds : Self.initial }

        // Leave time to see the effect of key-down on the live stream.
        static func overlap(_ duration: Int, lead: Int) -> Int {
            max(0, min(lead, duration - 200, duration * 3 / 4))
        }

        mutating func record(on id: UUID, duration: Int, matched: Bool) {
            let lead = lead(on: id)
            surface = id
            if matched {
                milliseconds = Self.overlap(duration, lead: lead) == lead ? min(900, lead + 60) : lead
            } else {
                milliseconds = max(320, lead - 80)
            }
        }
    }

    // The key-down was posted and its paired key-up has already run. A
    // focus change inside this window ends the movement, not the whole task.
    static func interruption(sameTurn: Bool, sameWindow: Bool) -> SkydiveOutcome {
        guard sameTurn, sameWindow else {
            return .uncertain("Key hold interrupted. Keys released. Check the current view.")
        }
        return .delivered("Keys released early. Inspect the new state before choosing another action.")
    }

    // A global key bit can outlive its source, even across processes. Only
    // yield to a recent physical press or auto-repeat. Our own holds use a
    // private event source and an exclusive release slot on the input permit.
    static func competingInput(down: Bool, secondsSinceKeyDown: Double) -> Bool {
        down && secondsSinceKeyDown < 1
    }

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
        valid: () -> Bool, pointer: (@MainActor (SkydivePointerEvent) -> Void)?,
        sample: Sample? = nil, leadMS: Int = 400,
        timing: (SkydiveHoldTiming) -> Void = { _ in }
    ) async -> Result {
        guard valid(), AXIsProcessTrusted(), CGPreflightPostEventAccess(),
            SkydiveLiveFrames.focusedWindowBounds(pid: window.pid) == window.bounds,
            let source = CGEventSource(stateID: .privateState)
        else { return .rejected }
        // Allocate every release before the first key-down. No fallible
        // allocation, focus lookup or permission check can prevent key-up.
        var events = [(down: CGEvent, up: CGEvent)]()
        for key in hold.keys {
            guard let code = try? KeyChord(key).code else { return .rejected }
            if competingInput(
                down: CGEventSource.keyState(.hidSystemState, key: code),
                secondsSinceKeyDown: CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown))
            {
                return .busy
            }
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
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
            }, pointer: pointer, sample: sample, leadMS: leadMS, timing: timing)
    }

    static func play(
        _ hold: SkydiveKeyHold, permit: SkydiveInputPermit, ready: () -> Bool,
        post: @escaping @MainActor (Int, Bool) -> Void,
        pointer: (@MainActor (SkydivePointerEvent) -> Void)? = nil,
        sample: Sample? = nil, leadMS: Int = 400,
        timing: (SkydiveHoldTiming) -> Void = { _ in },
        uptimeMS: @escaping @MainActor () -> Int = { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
        now: () -> ContinuousClock.Instant = { .now },
        wait: @MainActor (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0, tolerance: .milliseconds(1), clock: .continuous)
        }
    ) async -> Result {
        guard permit.allowsInput, ready(), !Task.isCancelled else { return .rejected }
        var pressed = 0
        var released: Int?
        var sampling: Task<Void, Never>?
        var interruption = Result.interrupted
        guard
            permit.armKeyRelease({ speechBegan in
                // Speech can release the chord synchronously, before this task resumes.
                if speechBegan { interruption = .releasedForSpeech }
                released = uptimeMS()
                while pressed > 0 {
                    pressed -= 1
                    post(pressed, false)
                }
                sampling?.cancel()
                pointer?(.init(.key, held: true))
            })
        else { return .rejected }
        var interrupted = true
        let deadline = now() + .milliseconds(hold.durationMS)
        let started = uptimeMS()
        defer {
            if pressed > 0 { permit.releaseKeys() }
            if let released {
                timing(
                    .init(startedUptimeMS: started, durationMS: max(0, released - started), interrupted: interrupted))
            }
        }
        for index in hold.keys.indices {
            pressed += 1
            post(index, true)
            if pressed == 0 { return interruption }
        }
        pointer?(.init(.key, keys: hold.keys, held: true))
        let pressedAt = now()
        let sampleAt = deadline - .milliseconds(LookAhead.overlap(hold.durationMS, lead: leadMS))
        while now() < deadline {
            // Never await observation on the key-up path. Speech can release
            // and cancel the sample synchronously, even between timer ticks.
            if let sample, hold.durationMS >= 450, sampling == nil, now() >= sampleAt {
                sampling = Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    await sample(pressedAt)
                }
            }
            do {
                try await wait(min(deadline, now() + .milliseconds(16)))
            } catch {
                return .interrupted
            }
            guard pressed > 0, !Task.isCancelled, permit.allowsInput, ready() else { return interruption }
        }
        guard pressed > 0 else { return interruption }
        interrupted = false
        return .delivered
    }
}
