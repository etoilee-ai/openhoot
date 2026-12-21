import AppKit
import OpenHootContracts

/// A single foreground pointer action, in global Quartz points. An unsupported
/// argument shape can still use MCP. Once perform starts, never replay it there.
@MainActor
struct SkydiveNativePointer {
    private enum Motion {
        case move
        case click(CGMouseButton, Int)
        case wheel(Int32, Int32)
        case drag(CGPoint, Int?)
    }

    let point: CGPoint
    private let window: SkydiveLiveFrames.Window
    private let motion: Motion
    private let flags: CGEventFlags

    init?(_ name: String, fields: [String: Any], in window: SkydiveLiveFrames.Window) {
        let keys = Set(fields.keys)
        guard let flags = Self.modifiers(fields["modifiers"]) else { return nil }
        self.flags = flags
        self.window = window
        switch name {
        case "desktop_mouse_move", "desktop_hover":
            let allowed: Set<String> = name == "desktop_hover" ? ["xy", "duration"] : ["xy"]
            guard keys.isSubset(of: allowed), Self.integer(fields["duration"] ?? 0) == 0,
                let origin = PointerGeometry.xy(fields["xy"])
            else { return nil }
            point = origin
            motion = .move
        case "desktop_mouse_click":
            guard keys.isSubset(of: ["xy", "button", "count", "modifiers"]),
                let origin = PointerGeometry.xy(fields["xy"]),
                let button = (fields["button"] ?? "left") as? String,
                let code = ["left": CGMouseButton.left, "right": .right, "middle": .center][button],
                let count = Self.integer(fields["count"] ?? 1), (1...100).contains(count)
            else { return nil }
            point = origin
            motion = .click(code, count)
        case "desktop_mouse_wheel":
            guard keys.isSubset(of: ["x", "y", "dx", "dy", "modifiers"]),
                let origin = PointerGeometry.point(fields),
                let dx = Self.lines(fields["dx"] ?? 0),
                let dy = Self.lines(fields["dy"] ?? (fields["dx"] == nil ? -3 : 0)),
                dx != 0 || dy != 0
            else { return nil }
            point = origin
            motion = .wheel(dx, dy)
        case "desktop_drag":
            guard keys.isSubset(of: ["from_xy", "to_xy", "duration", "drop_delay"]),
                let origin = PointerGeometry.xy(fields["from_xy"]), let end = PointerGeometry.xy(fields["to_xy"]),
                origin != end, window.bounds.contains(end),
                Self.integer(fields["drop_delay"] ?? 0) == 0
            else { return nil }
            let duration = fields["duration"].flatMap(Self.integer)
            guard fields["duration"] == nil || duration.map({ (1...30_000).contains($0) }) == true else { return nil }
            point = origin
            motion = .drag(end, duration)
        default: return nil
        }
        guard window.bounds.contains(point) else { return nil }
    }

    nonisolated static func integer(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue)
    }

    nonisolated static func lines(_ value: Any) -> Int32? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            abs(number.doubleValue) <= 1_000
        else { return nil }
        let rounded = number.doubleValue.rounded()
        if rounded == 0 && number.doubleValue != 0 { return number.doubleValue < 0 ? -1 : 1 }
        return Int32(rounded)
    }

    private static func modifiers(_ value: Any?) -> CGEventFlags? {
        guard let list = (value ?? [String]()) as? [String] else { return nil }
        var flags = CGEventFlags()
        for key in list {
            switch key {
            case "cmd", "meta": flags.insert(.maskCommand)
            case "ctrl": flags.insert(.maskControl)
            case "alt", "option": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            default: return nil
            }
        }
        return flags
    }

    private static func onDisplay(_ point: CGPoint) -> Bool {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        return CGGetDisplaysWithPoint(point, 1, &display, &count) == .success && count > 0
    }

    private static var buttonsReleased: Bool {
        ![CGMouseButton.left, .right, .center].contains {
            CGEventSource.buttonState(.combinedSessionState, button: $0)
        }
    }

    func perform(
        permit: SkydiveInputPermit, pointer: (@MainActor (SkydivePointerEvent) -> Void)?,
        valid: @MainActor () -> Bool
    ) async -> SkydiveOutcome {
        guard !Task.isCancelled, permit.allowsInput, valid(), Self.onDisplay(point), Self.buttonsReleased
        else { return Self.rejected }
        if case .drag(let end, let duration) = motion {
            guard Self.onDisplay(end), SkydiveGesturePlayer.safeStarts([[[point.x, point.y]]], in: window.bounds)
            else { return Self.rejected }
            let result = await SkydiveGesturePlayer.play(
                [[point, end]], durationMS: duration, window: window, permit: permit, pointer: pointer, valid: valid)
            switch result {
            case .rejected: return Self.rejected
            case .interrupted(let completed, let started):
                // HID mouse-up is asynchronous. If the system still reports a
                // press, allow one frame to settle without posting more input.
                if CGEventSource.buttonState(.combinedSessionState, button: .left) {
                    try? await Task.sleep(for: .milliseconds(16))
                }
                guard !Task.isCancelled, SkydiveLiveFrames.isFront(window), Self.buttonsReleased
                else { return .uncertain("Interrupted drag. Could not verify release in the original window.") }
                return .partialGesture(completed: completed, started: started, total: 1)
            case .delivered: return .delivered("Drag posted. Effect unverified.")
            }
        }

        guard await SkydiveGesturePlayer.canPost(), AXIsProcessTrusted() else { return Self.rejected }
        // HID injection resets the user's physical idle clock asynchronously.
        // Post downstream so a click cannot revoke its own follow-up typing.
        return await dispatch(
            pointer: pointer, valid: { permit.allowsInput && valid() && SkydiveLiveFrames.isFront(window) },
            post: { $0.post(tap: .cgSessionEventTap) })
    }

    private static let rejected = SkydiveOutcome.retryableObservation(
        "Pointer target or access unavailable before dispatch. No input sent.")

    /// Prepare both halves of a click before posting. There is no suspension
    /// between down and up. Subsequent clicks and wheel ticks can be cancelled.
    func dispatch(
        pointer: (@MainActor (SkydivePointerEvent) -> Void)?,
        valid: @MainActor () -> Bool, post: (CGEvent) -> Void
    ) async -> SkydiveOutcome {
        guard !Task.isCancelled, let source = CGEventSource(stateID: .combinedSessionState),
            let move = CGEvent(
                mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        else { return Self.rejected }
        move.flags = flags
        var posted = 0
        func stopped() -> SkydiveOutcome {
            posted == 0
                ? Self.rejected
                : .uncertain("Pointer sequence interrupted after \(posted) steps. Observe before acting.")
        }
        switch motion {
        case .move:
            guard valid() else { return Self.rejected }
            post(move)
            pointer?(.init(.move, at: point))
        case .click(let button, let count):
            let types: (down: CGEventType, up: CGEventType, button: SkydivePointerEvent.Button) =
                switch button {
                case .left: (.leftMouseDown, .leftMouseUp, .left)
                case .right: (.rightMouseDown, .rightMouseUp, .right)
                default: (.otherMouseDown, .otherMouseUp, .middle)
                }
            for index in 1...count {
                if index > 1 { await Task.yield() }
                guard !Task.isCancelled, valid(),
                    let down = CGEvent(
                        mouseEventSource: source, mouseType: types.down, mouseCursorPosition: point, mouseButton: button
                    ),
                    let up = CGEvent(
                        mouseEventSource: source, mouseType: types.up, mouseCursorPosition: point, mouseButton: button)
                else { return stopped() }
                for event in [down, up] {
                    event.flags = flags
                    event.setIntegerValueField(.mouseEventClickState, value: Int64(index))
                }
                if index == 1 { post(move) }
                post(down)
                pointer?(.init(.mouse, mouse: .down(types.button)))
                post(up)
                pointer?(.init(.mouse, mouse: .up(types.button)))
                posted += 1
            }
            pointer?(.init(.click, at: point, clickCount: count, mouse: .click(types.button, count)))
        case .wheel(var dx, var dy):
            while dx != 0 || dy != 0 {
                if posted > 0 { try? await Task.sleep(for: .milliseconds(5)) }
                let x = min(10, max(-10, dx))
                let y = min(10, max(-10, dy))
                guard !Task.isCancelled, valid(),
                    let wheel = CGEvent(
                        scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)
                else { return stopped() }
                wheel.flags = flags
                wheel.location = point
                if posted == 0 { post(move) }
                post(wheel)
                posted += 1
                if posted == 1 {
                    // The tool uses positive-up wheel lines. The strip uses positive-down screen coordinates.
                    pointer?(.init(.scroll, at: point, mouse: .wheel(dx: Int(dx), dy: -Int(dy))))
                }
                dx -= x
                dy -= y
            }
        case .drag: return Self.rejected
        }
        return .delivered("Pointer input posted. Effect unverified.")
    }
}
