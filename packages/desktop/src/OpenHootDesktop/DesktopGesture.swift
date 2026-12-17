import AppKit
import Carbon.HIToolbox
import OpenHootConnectorContracts
import OpenHootInterface

/// The island draws into a tall, transparent window. Only its own controller
/// can attest to an unused strip below the visible content, in screen points.
@MainActor
package protocol GestureIslandPanel: AnyObject {
    var gestureOccupiedHeight: CGFloat? { get }
}

/// The device derives the destination from a reviewed view. The agent never supplies
/// global coordinates, a process ID or a keyboard modifier.
struct DesktopGesture: Sendable {
    enum Kind: Equatable, Sendable {
        case click
        case drag(CGPoint)
        case scroll(Int32)

        func stage(_ click: StaticString, _ drag: StaticString, _ scroll: StaticString) -> StaticString {
            switch self {
            case .click: click
            case .drag: drag
            case .scroll: scroll
            }
        }
    }

    let start: CGPoint
    let kind: Kind
    private let intermediate: [CGPoint]
    let description: String
    var marker: CGRect { CGRect(x: start.x - 1, y: start.y - 1, width: 2, height: 2) }
    var endpoints: [CGPoint] {
        if case .drag(let end) = kind { return [start, end] }
        return [start]
    }

    /// Preflight the exact points that will be posted, including both ends.
    /// A clear start and destination alone cannot authorize crossing a floating window.
    var inputPath: [CGPoint] {
        guard case .drag(let end) = kind else { return [start] }
        if !intermediate.isEmpty { return Self.stroke([start] + intermediate + [end]) }
        let distance = hypot(end.x - start.x, end.y - start.y)
        let steps = Int(min(108, max(12, ceil(distance / 12))))
        var points = [start]
        for step in 1..<steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            points.append(
                CGPoint(
                    x: start.x + (end.x - start.x) * fraction,
                    y: start.y + (end.y - start.y) * fraction))
        }
        points.append(end)
        return points
    }

    /// A shape-preserving cubic through each supplied point. A zero slope at a
    /// reversal keeps the stroke inside the bounds of each adjacent pair. Never
    /// extend a segment past the edge of the reviewed canvas.
    private static func stroke(_ knots: [CGPoint]) -> [CGPoint] {
        func slope(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            a * b > 0 ? 2 * a * b / (a + b) : 0
        }
        func interpolate(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ t: CGFloat) -> CGFloat {
            let t2 = t * t
            let u = 1 - t
            let p = b + (c - b) * t2 * (3 - 2 * t)
            let q = slope(b - a, c - b) * t * u * u - slope(c - b, d - c) * t2 * u
            return min(max(p + q, min(b, c)), max(b, c))
        }
        let lengths = zip(knots, knots.dropFirst()).map { a, b in hypot(b.x - a.x, b.y - a.y) }
        // Distribute samples by distance. Dense paths should not incur a
        // separate straight-drag delay at every knot.
        let spacing = max(CGFloat(8), lengths.reduce(0, +) / 108)
        var path = [knots[0]]
        for (i, length) in lengths.enumerated() {
            let a = knots[max(i - 1, 0)]
            let b = knots[i]
            let c = knots[i + 1]
            let d = knots[min(i + 2, knots.count - 1)]
            // Dense pen traces already contain samples closer than one stride.
            // Preserve each knot without inserting a near-duplicate beside it.
            let count = max(1, Int(ceil(length / spacing)))
            for j in 1..<count {
                let t = CGFloat(j) / CGFloat(count)
                path.append(CGPoint(x: interpolate(a.x, b.x, c.x, d.x, t), y: interpolate(a.y, b.y, c.y, d.y, t)))
            }
            path.append(c)
        }
        return path
    }

    private static func waypoints(_ path: String, in view: DesktopView) throws -> [CGPoint] {
        let pairs = path.split(separator: " ", omittingEmptySubsequences: false)
        let invalid = LocalToolError(
            "Use 1 to 64 intermediate image pixels separated by spaces, for example 20,35 40,60.")
        guard (1...64).contains(pairs.count) else { throw invalid }
        func coordinate(_ text: Substring) throws -> Int {
            guard (1...4).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
                let value = Int(text), value < 1600
            else { throw invalid }
            return value
        }
        return try pairs.map { pair in
            let fields = pair.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 2 else { throw invalid }
            return try view.point(x: coordinate(fields[0]), y: coordinate(fields[1]))
        }
    }

    init(_ args: LocalToolArguments, view: DesktopView) throws {
        let invalid = LocalToolError(
            "Give just x and y for a click, add end_x and end_y for a drag or nonzero lines for a scroll.")
        guard let x = args.integers["x"], let y = args.integers["y"] else { throw invalid }
        start = try view.point(x: x, y: y)
        let endX = args.integers["end_x"]
        let endY = args.integers["end_y"]
        let lines = args.integers["lines"]
        let position = "(\(x), \(y))"
        let action = try args.text("action")
        let path = args.strings["path"]
        guard path == nil || action == "drag" else { throw invalid }
        intermediate = try path.map { try Self.waypoints($0, in: view) } ?? []
        switch action {
        case "click":
            guard endX == nil, endY == nil, lines == nil else { throw invalid }
            kind = .click
            description = L10n.text("点击 \(position)", "Click \(position)")
        case "drag":
            guard let endX, let endY, lines == nil else { throw invalid }
            let end = try view.point(x: endX, y: endY)
            let points = [start] + intermediate + [end]
            guard !zip(points, points.dropFirst()).contains(where: { $0 == $1 }) else {
                throw LocalToolError("Adjacent drag points must be distinct.")
            }
            kind = .drag(end)
            description =
                L10n.text(
                    "从 \(position) 拖至 (\(endX), \(endY))", "Drag from \(position) to (\(endX), \(endY))")
                + (path.map { "\n" + L10n.text("经过 \($0)", "Via \($0)") } ?? "")
        case "scroll":
            guard let lines, lines != 0, (-12...12).contains(lines), endX == nil, endY == nil else { throw invalid }
            kind = .scroll(Int32(lines))
            description =
                lines > 0
                ? L10n.text("从 \(position) 向上滚动 \(lines) 行", "Scroll up \(lines) lines at \(position)")
                : L10n.text("从 \(position) 向下滚动 \(-lines) 行", "Scroll down \(-lines) lines at \(position)")
        default: throw invalid
        }
    }

    /// A wheel does not activate the element under it. For a press or drag,
    /// require a real native target at each end and check its enclosing control.
    func allowsDirectVoiceInput(targets: [[AppElement]], summary: String) -> Bool {
        guard targets.count == endpoints.count else { return false }
        if case .scroll = kind { return true }
        guard
            summary.range(of: DesktopComputerUse.irreversiblePattern, options: [.regularExpression, .caseInsensitive])
                == nil
        else { return false }
        return targets.allSatisfy { path in
            guard !path.contains(where: DesktopComputerUse.irreversible),
                !path.contains(where: { $0.kind == "password_field" }), let control = path.last
            else { return false }
            if ["tab", "radio", "text_field", "slider"].contains(control.kind) { return true }
            guard AppElement.controls.contains(control.kind) || ["row", "cell"].contains(control.kind) else {
                return false
            }
            return path.contains { $0.label?.isEmpty == false || $0.value?.isEmpty == false }
        }
    }

    enum Obstruction: Equatable {
        case outside, missing, frame, identity, ownOverlay, sibling, other, hitMismatch

        func event(for kind: Kind) -> StaticString {
            switch self {
            case .outside: kind.stage("click_outside", "drag_outside", "scroll_outside")
            case .missing: kind.stage("click_window_missing", "drag_window_missing", "scroll_window_missing")
            case .frame: kind.stage("click_window_geometry", "drag_window_geometry", "scroll_window_geometry")
            case .identity: kind.stage("click_window_identity", "drag_window_identity", "scroll_window_identity")
            case .ownOverlay: kind.stage("click_own_overlay", "drag_own_overlay", "scroll_own_overlay")
            case .sibling: kind.stage("click_sibling_window", "drag_sibling_window", "scroll_sibling_window")
            case .other: kind.stage("click_other_window", "drag_other_window", "scroll_other_window")
            case .hitMismatch: kind.stage("click_hit_mismatch", "drag_hit_mismatch", "scroll_hit_mismatch")
            }
        }
    }

    /// AX and ScreenCaptureKit have already agreed on the exact frame.
    /// WindowServer may round a fractional edge to an integral screen point.
    /// A displacement of one point or a different window is never accepted.
    private static func sameBounds(_ expected: CGRect, _ actual: CGRect) -> Bool {
        func same(_ a: CGFloat, _ b: CGFloat) -> Bool {
            a == b || (abs(a - b) <= 0.5 && (a.rounded() == a || b.rounded() == b))
        }
        return same(expected.minX, actual.minX) && same(expected.maxX, actual.maxX)
            && same(expected.minY, actual.minY) && same(expected.maxY, actual.maxY)
            && abs(expected.width - actual.width) <= 0.5 && abs(expected.height - actual.height) <= 0.5
    }

    /// Clip the segment against both axes. A thin popover can fall entirely
    /// between two samples even when the sampled pixels themselves are clear.
    private static func intersects(_ a: CGPoint, _ b: CGPoint, _ box: CGRect) -> Bool {
        var lo: CGFloat = 0
        var hi: CGFloat = 1
        func clip(_ x: CGFloat, _ y: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> Bool {
            if x == y { return x >= lower && x <= upper }
            let p = (lower - x) / (y - x)
            let q = (upper - x) / (y - x)
            lo = max(lo, min(p, q))
            hi = min(hi, max(p, q))
            return lo <= hi
        }
        return clip(a.x, b.x, box.minX, box.maxX) && clip(a.y, b.y, box.minY, box.maxY)
    }

    /// On some desktops WindowServer lists a display-sized Dock surface above
    /// every normal window. Never exempt the Dock bar or a foreign overlay.
    struct DockBackdrop {
        let pid: pid_t
        let displays: [(full: CGRect, work: CGRect)]

        @MainActor static func current() -> Self? {
            guard
                let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                    .first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/Dock.app" }),
                let height = NSScreen.screens.first?.frame.height
            else { return nil }
            func screenRect(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
            }
            return Self(
                pid: dock.processIdentifier,
                displays: NSScreen.screens.map {
                    (screenRect($0.frame), screenRect($0.visibleFrame))
                })
        }

        func permits(_ points: [CGPoint], rect: CGRect) -> Bool {
            displays.contains { area in
                area.full == rect && points.allSatisfy { area.work.contains($0) }
            }
        }
    }

    /// Reacquire this proof at each preflight and drag segment. The island may
    /// have expanded, moved to a different display or begun receiving clicks.
    struct Island {
        let id: CGWindowID
        let frame: CGRect
        let occupiedHeight: CGFloat

        init?(number: Int, frame: CGRect, ignoresMouseEvents: Bool, occupiedHeight: CGFloat?) {
            guard ignoresMouseEvents, let id = CGWindowID(exactly: number), id != 0,
                !frame.isEmpty, let occupiedHeight, occupiedHeight > 0, occupiedHeight < frame.height
            else { return nil }
            self.id = id
            self.frame = frame
            self.occupiedHeight = occupiedHeight
        }

        @MainActor static func current() -> Self? {
            guard let panel = NSApp?.windows.first(where: { $0 is any GestureIslandPanel }) as? NSPanel,
                panel.isVisible, let island = panel as? any GestureIslandPanel,
                let top = NSScreen.screens.first?.frame.maxY
            else { return nil }
            let bounds = panel.frame
            let frame = CGRect(x: bounds.minX, y: top - bounds.maxY, width: bounds.width, height: bounds.height)
            return Self(
                number: panel.windowNumber, frame: frame, ignoresMouseEvents: panel.ignoresMouseEvents,
                occupiedHeight: island.gestureOccupiedHeight)
        }

        func permits(_ points: [CGPoint], window: CGWindowID?, rect: CGRect) -> Bool {
            // Every point and every intervening straight segment must stay
            // below the protected strip, including where a stroke enters it.
            window == id && rect == frame && points.allSatisfy { $0.y > rect.minY + occupiedHeight }
        }
    }

    /// Front-to-back order. A different window of the same app also counts as an obstruction.
    static func obstruction(
        _ points: [CGPoint], in view: DesktopView, windows: [[String: Any]], continuous: Bool = true,
        dock: DockBackdrop? = nil, island: Island? = nil, pointerWindow: CGWindowID? = nil,
        mouseHit: ((CGPoint) -> CGWindowID?)? = nil
    ) -> Obstruction? {
        guard !points.isEmpty, points.allSatisfy({ view.frame.contains($0) }) else { return .outside }
        for row in windows {
            guard (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty
            else { continue }
            let pid = row[kCGWindowOwnerPID as String] as? pid_t
            if row[kCGWindowNumber as String] as? CGWindowID == view.window {
                guard pid == view.app.pid else { return .identity }
                guard sameBounds(view.frame, rect) else { return .frame }
                guard points.allSatisfy({ rect.contains($0) }) else { return .outside }
                if let mouseHit, !points.allSatisfy({ mouseHit($0) == view.window }) { return .hitMismatch }
                return nil
            }
            guard
                points.contains(where: { rect.contains($0) })
                    || (continuous && zip(points, points.dropFirst()).contains(where: { intersects($0, $1, rect) }))
            else { continue }
            if let dock, pid == dock.pid, view.app.pid != pid,
                row[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.dockWindow)),
                dock.permits(points, rect: rect)
            {
                continue
            }
            if pid == view.app.pid {
                // Full-screen Chrome's toolbar may extend an input-transparent
                // shadow over the page. Only the focused content may receive
                // the down event. A real toolbar or popup still blocks it.
                guard mouseHit != nil, view.browser != nil, rect.minY < view.frame.minY,
                    rect.minX == view.frame.minX, rect.width == view.frame.width,
                    row[kCGWindowLayer as String] as? Int == 0,
                    WindowPictures.frontWindow(in: windows, pid: view.app.pid, focusedFrame: view.frame) == view.window
                else { return .sibling }
                continue
            }
            if pid == ProcessInfo.processInfo.processIdentifier {
                let window = row[kCGWindowNumber as String] as? CGWindowID
                if let pointerWindow, pointerWindow == window, mouseHit != nil { continue }
                if let island, island.permits(points, window: window, rect: rect) { continue }
                return .ownOverlay
            }
            // An elevated click-through surface can span the display. Require
            // an independent mouse hit on the reviewed window at every point.
            // Never cross the edge of an unknown overlay between drag samples.
            if mouseHit != nil, let pid, pid > 0, pid != dock?.pid,
                let id = row[kCGWindowNumber as String] as? CGWindowID,
                id != 0, let level = row[kCGWindowLayer as String] as? Int,
                level >= Int(CGWindowLevelForKey(.floatingWindow)), points.allSatisfy({ rect.contains($0) })
            {
                continue
            }
            return .other
        }
        return .missing
    }

    /// AppKit hit testing uses the primary display's lower-left origin. Query
    /// from the top of the stack, including other apps and all of our panels.
    @MainActor
    func liveObstruction(
        _ points: [CGPoint], in view: DesktopView, windows: [[String: Any]], dock: DockBackdrop?,
        pointerWindow: CGWindowID? = nil
    ) -> Obstruction? {
        let island = Island.current()
        guard let top = NSScreen.screens.first?.frame.maxY else { return .missing }
        return Self.obstruction(
            points, in: view, windows: windows, dock: dock, island: island, pointerWindow: pointerWindow
        ) { point in
            let location = CGPoint(x: point.x, y: top - point.y)
            let front = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
            if let pointerWindow, front == Int(pointerWindow) {
                return CGWindowID(exactly: NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: front))
            }
            return CGWindowID(exactly: front)
        }
    }

    static func visible(_ point: CGPoint, in view: DesktopView, windows: [[String: Any]]) -> Bool {
        obstruction([point], in: view, windows: windows) == nil
    }

    static func visible(path: [CGPoint], in view: DesktopView, windows: [[String: Any]]) -> Bool {
        obstruction(path, in: view, windows: windows, continuous: false) == nil
    }

    @MainActor
    func perform(in view: DesktopView, presence: ComputerUsePresence?, pointerHidden: Bool, check: LocalAccessCheck)
        async throws
    {
        var postedSteps = 0
        func record(_ stage: StaticString) {
            VoiceDiagnostics.record(stage, tool: "gesture", count: postedSteps)
        }
        func authorized() throws {
            do {
                try check()
            } catch {
                if let interruption = error as? ActInterruption {
                    record(
                        interruption.userInput
                            ? kind.stage("click_input", "drag_input", "scroll_input")
                            : kind.stage("click_guidance", "drag_guidance", "scroll_guidance"))
                } else {
                    record(
                        error is CancellationError
                            ? kind.stage("click_cancelled", "drag_cancelled", "scroll_cancelled")
                            : kind.stage("click_access", "drag_access", "scroll_access"))
                }
                throw error
            }
        }
        func wait(_ delay: Duration) async throws {
            do {
                try await Task.sleep(for: delay)
            } catch {
                record(kind.stage("click_cancelled", "drag_cancelled", "scroll_cancelled"))
                throw error
            }
        }
        let dock = DockBackdrop.current()
        func obstruction(_ points: [CGPoint]) throws -> Obstruction? {
            try authorized()
            guard RunningApps.isFrontmost(view.app.pid) else {
                record(kind.stage("click_foreground", "drag_foreground", "scroll_foreground"))
                throw DesktopView.stale
            }
            guard AXIsProcessTrusted(), WindowPictures.allowed, !IsSecureEventInputEnabled() else {
                record(kind.stage("click_access", "drag_access", "scroll_access"))
                throw DesktopView.stale
            }
            guard
                let windows = CGWindowListCopyWindowInfo(
                    [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
            else {
                record(kind.stage("click_windows", "drag_windows", "scroll_windows"))
                throw DesktopView.stale
            }
            let obstruction = liveObstruction(
                points, in: view, windows: windows, dock: dock, pointerWindow: presence?.voicePointerWindow)
            try authorized()
            return obstruction
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        let unavailable = LocalToolError("macOS could not prepare the gesture.")
        guard
            CGEventSource.flagsState(.hidSystemState).intersection([
                .maskCommand, .maskControl, .maskAlternate, .maskShift,
            ]).isEmpty
        else {
            record(kind.stage("click_input", "drag_input", "scroll_input"))
            throw ActInterruption.takeover
        }
        let path = inputPath
        // orderOut may not be reflected in the compositor's next window list.
        // Wait only for our own just-hidden panel, and only before mouse-down.
        var attempts = 0
        while let reason = try obstruction(path) {
            guard reason == .ownOverlay, pointerHidden, attempts < 3 else {
                record(reason.event(for: kind))
                throw DesktopView.stale
            }
            attempts += 1
            try await wait(.milliseconds(16))
        }
        if attempts > 0 {
            record(kind.stage("click_overlay_cleared", "drag_overlay_cleared", "scroll_overlay_cleared"))
        }
        presence?.postingInput()
        defer { presence?.postedInput() }
        if case .scroll(let lines) = kind {
            guard
                let event = CGEvent(
                    scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)
            else {
                record("scroll_event")
                throw unavailable
            }
            event.location = start
            event.flags = []
            try authorized()
            event.post(tap: .cgSessionEventTap)
            return
        }
        guard
            let down = CGEvent(
                mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left),
            let up = CGEvent(
                mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: start, mouseButton: .left)
        else {
            record(kind.stage("click_event", "drag_event", "scroll_event"))
            throw unavailable
        }
        let number = down.getIntegerValueField(.mouseEventNumber)
        let shortDrag = intermediate.isEmpty && path.count <= 13
        try await Self.postPath(
            path,
            down: {
                try authorized()
                Self.prepareMouseEvent(down, number: number)
                down.post(tap: .cgSessionEventTap)
                if case .drag = kind { presence?.followStroke(start) }
            },
            drag: { previous, point in
                // Give the canvas time to begin the stroke before moving.
                try await wait(.milliseconds(postedSteps == 0 || shortDrag ? 12 : 6))
                if let reason = try obstruction([previous, point]) {
                    record(reason.event(for: kind))
                    throw DesktopView.stale
                }
                guard
                    let event = CGEvent(
                        mouseEventSource: source, mouseType: .leftMouseDragged,
                        mouseCursorPosition: point, mouseButton: .left)
                else {
                    record("drag_event")
                    throw unavailable
                }
                try authorized()
                Self.prepareMouseEvent(event, number: number, from: previous)
                event.post(tap: .cgSessionEventTap)
                presence?.followStroke(point)
                postedSteps += 1
            },
            up: { last in
                up.location = last
                Self.prepareMouseEvent(up, number: number)
                up.post(tap: .cgSessionEventTap)
            })
    }

    /// The release is allocated before pressing to guarantee cleanup. Stamp
    /// it at posting time so a canvas never sees time run backwards.
    static func prepareMouseEvent(_ event: CGEvent, number: Int64, from previous: CGPoint? = nil) {
        event.flags = event.type == .leftMouseDragged ? .maskNonCoalesced : []
        event.setIntegerValueField(.mouseEventNumber, value: number)
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        if let previous {
            // Keep relative motion consistent with the absolute pointer even
            // at fractional Retina positions. Rounded steps telescope.
            event.setIntegerValueField(
                .mouseEventDeltaX, value: Int64(event.location.x.rounded() - previous.x.rounded()))
            event.setIntegerValueField(
                .mouseEventDeltaY, value: Int64(event.location.y.rounded() - previous.y.rounded()))
        }
        event.setDoubleValueField(.mouseEventPressure, value: event.type == .leftMouseUp ? 0 : 1)
        event.timestamp = DispatchTime.now().uptimeNanoseconds
    }

    /// The release point advances only after a successful post. A failed or
    /// cancelled move cannot release over the next, unverified destination.
    @MainActor
    static func postPath(
        _ path: [CGPoint], down: @MainActor () throws -> Void,
        drag: @MainActor (CGPoint, CGPoint) async throws -> Void, up: @MainActor (CGPoint) -> Void
    ) async throws {
        guard var last = path.first else { throw DesktopView.stale }
        try Task.checkCancellation()
        try down()
        defer { up(last) }
        do {
            for point in path.dropFirst() {
                try Task.checkCancellation()
                try await drag(last, point)
                last = point
            }
            try Task.checkCancellation()
        } catch {
            throw LocalToolOutcomeUnknown(
                "The drag was interrupted after it began. Inspect the current window.",
                userInput: (error as? ActInterruption)?.userInput == true)
        }
    }
}
