import AppKit

/// One physical press per path. All coordinates are global Quartz points.
@MainActor
enum SkydiveGesturePlayer {
    /// An edge press can resize the window and displace every subsequent
    /// point. Check the whole group before pressing. Endpoints may reach an edge.
    static func safeStarts(_ paths: [[[Double]]], in bounds: CGRect) -> Bool {
        let interior = bounds.insetBy(dx: 5, dy: 5)
        return !interior.isEmpty && !paths.isEmpty
            && paths.allSatisfy { path in
                guard let start = path.first, start.count == 2 else { return false }
                return interior.contains(CGPoint(x: start[0], y: start[1]))
            }
    }

    enum Result: Equatable {
        case delivered(Int)
        case rejected
        case interrupted(completed: Int, started: Int)
    }

    struct Driver {
        let origin: CGPoint
        let ready: @MainActor (CGEventType) async -> Bool
        let post: @MainActor (CGEventType, CGPoint) -> Bool
        let release: @MainActor (CGPoint) -> Void
        let wait: @MainActor (ContinuousClock.Instant) async throws -> Void
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
    }

    /// The system preflight can cost most of a display frame. Within a single
    /// gesture, reuse a positive result for movement only, at most 16 ms. Every
    /// press still requires a new check. Never share results between calls.
    @MainActor
    final class PostAccess {
        private var checked: ContinuousClock.Instant?

        func allows(
            _ type: CGEventType, now: ContinuousClock.Instant = .now,
            check: @MainActor () async -> Bool
        ) async -> Bool {
            if type != .leftMouseDown, let checked, now - checked < .milliseconds(16) {
                return !Task.isCancelled
            }
            checked = nil
            guard !Task.isCancelled, await check(), !Task.isCancelled else { return false }
            checked = now
            return true
        }
    }

    @concurrent static func canPost() async -> Bool {
        !Task.isCancelled && CGPreflightPostEventAccess()
    }

    static func play(
        _ paths: [[CGPoint]], durationMS: Int?, adaptive: Bool = false, window: SkydiveLiveFrames.Window,
        permit: SkydiveInputPermit? = nil,
        pointer: (@MainActor (SkydivePointerEvent) -> Void)?, valid: @MainActor () -> Bool = { true }
    ) async -> Result {
        guard !Task.isCancelled, AXIsProcessTrusted(),
            !CGEventSource.buttonState(.combinedSessionState, button: .left),
            let source = CGEventSource(stateID: .combinedSessionState),
            let origin = CGEvent(source: nil)?.location,
            let up = CGEvent(
                mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: origin, mouseButton: .left)
        else { return .rejected }

        // Prepare the release before posting any input. Even if another allocation fails,
        // the mouse can still be released synchronously at its last delivered position.
        up.flags = []
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        let access = PostAccess()
        let driver = Driver(
            origin: origin,
            ready: { type in
                guard await access.allows(type, check: { await canPost() }), !Task.isCancelled, AXIsProcessTrusted()
                else { return false }
                if let permit, !permit.allowsInput {
                    // Release a held button immediately. Between paths a filler
                    // may settle without invalidating the next press.
                    guard type != .leftMouseDragged, await permit.wait() else { return false }
                }
                return SkydiveLiveFrames.isFront(window)
            },
            post: { type, point in
                guard
                    let event = CGEvent(
                        mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                else { return false }
                event.flags = []
                if type == .leftMouseDown { event.setIntegerValueField(.mouseEventClickState, value: 1) }
                event.post(tap: .cghidEventTap)
                return true
            },
            release: { point in
                up.location = point
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                up.post(tap: .cghidEventTap)
            },
            wait: { try await Task.sleep(until: $0, tolerance: .milliseconds(1), clock: .continuous) })
        return await play(
            paths, durationMS: durationMS, adaptive: adaptive, bounds: window.bounds, pointer: pointer, driver: driver,
            valid: valid)
    }

    static func play(
        _ paths: [[CGPoint]], durationMS: Int?, adaptive: Bool = false, bounds: CGRect,
        pointer: (@MainActor (SkydivePointerEvent) -> Void)? = nil, driver: Driver,
        valid: @MainActor () -> Bool = { true }
    ) async -> Result {
        guard !paths.isEmpty, !bounds.isEmpty, durationMS.map({ (0...30_000).contains($0) }) ?? true,
            driver.origin.x.isFinite, driver.origin.y.isFinite
        else { return .rejected }
        var cursor = driver.origin
        var schedule = [(approach: Double, travel: Double, length: Double)]()
        var total = 0.0
        // Keep the pace of a single drag. Amortize travel across a group without
        // letting extra vertices change the speed of the same physical stroke.
        let speed = adaptive || durationMS == nil ? min(3, sqrt(Double(paths.count))) : 1
        for path in paths {
            guard path.count >= 2, let first = path.first, let last = path.last,
                path.allSatisfy({ $0.x.isFinite && $0.y.isFinite && bounds.contains($0) })
            else { return .rejected }
            let length = zip(path, path.dropFirst()).reduce(0.0) { $0 + distance($1.0, $1.1) }
            guard length.isFinite, length > 0 else { return .rejected }
            let approach = min(0.085, distance(cursor, first) / 6_000) / speed
            let travel = max(0.018, max(0.024, length / 2_800) / speed)
            total += approach + travel
            schedule.append((approach, travel, length))
            cursor = last
        }

        // One duration covers the entire operation. Scale both the approach and
        // the held motion so adding paths does not multiply the requested time.
        let requested = durationMS.map { Double($0) / 1_000 }
        let budget = adaptive ? min(total, requested ?? 30) : (requested ?? min(30, total))
        let scale = budget / total
        let start = driver.now()
        let deadline = start + .seconds(32)
        var offset = 0.0
        cursor = driver.origin
        var started = 0
        var completed = 0
        var dragging = false
        func send(_ type: CGEventType, position: (ContinuousClock.Instant) -> CGPoint) async throws {
            guard !Task.isCancelled, driver.now() < deadline, await driver.ready(type)
            else { throw CancellationError() }
            let now = driver.now()
            let point = position(now)
            guard !Task.isCancelled, now < deadline, valid(), driver.post(type, point)
            else { throw CancellationError() }
            cursor = point
            if type == .leftMouseDown {
                started += 1
                dragging = false
                pointer?(.init(.mouse, mouse: .down(.left)))
            } else {
                let firstMotion = type == .leftMouseDragged && !dragging
                if firstMotion { dragging = true }
                pointer?(.init(.move, at: point, mouse: firstMotion ? .dragging(.left) : nil))
            }
        }

        // Schedule against the motion's start to avoid adding dispatch time to every
        // segment. Always visit each supplied vertex, even on sub-frame segments.
        func move(to end: CGPoint, duration: Double, held: Bool) async throws {
            let from = cursor
            let samples = max(1, Int(ceil(duration * 100)))
            func due(_ index: Int) -> ContinuousClock.Instant {
                start + .seconds(offset + duration * Double(index) / Double(samples))
            }
            var index = 1
            while index <= samples {
                let scheduled = due(index)
                if scheduled > driver.now() {
                    try await driver.wait(scheduled)
                } else if index == samples {
                    // A long queue of overdue vertices must still allow cancellation.
                    await Task.yield()
                }
                try await send(held ? .leftMouseDragged : .mouseMoved) { now in
                    // Coalesce after the last suspension. Even a slow permission check
                    // cannot drop the exact endpoint or advance into another segment.
                    while index < samples, now >= due(index + 1) { index += 1 }
                    if index == samples { return end }
                    let t = Double(index) / Double(samples)
                    let fraction = held ? t : t * t * (3 - 2 * t)
                    return CGPoint(
                        x: from.x + (end.x - from.x) * fraction, y: from.y + (end.y - from.y) * fraction)
                }
                index += 1
            }
        }

        do {
            for (path, timing) in zip(paths, schedule) {
                let approach = timing.approach * scale
                try await move(to: path[0], duration: approach, held: false)
                offset += approach
                try await send(.leftMouseDown) { _ in path[0] }
                defer {
                    driver.release(cursor)
                    pointer?(.init(.mouse, mouse: .up(.left)))
                }
                for vertex in path.dropFirst() {
                    let seconds = timing.travel * scale * (distance(cursor, vertex) / timing.length)
                    try await move(to: vertex, duration: seconds, held: true)
                    offset += seconds
                }
                completed += 1
            }
            return .delivered(completed)
        } catch {
            // The path's defer has already posted mouse-up. Approaching the
            // next path without pressing must not mark that path as started.
            return started > 0 ? .interrupted(completed: completed, started: started) : .rejected
        }
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }
}
