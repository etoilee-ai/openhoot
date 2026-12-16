import AppKit
import Carbon.HIToolbox
import OpenHootConnectorContracts
import OpenHootInterface

/// The device derives the destination from a reviewed view. The agent never supplies
/// global coordinates, a process ID or a keyboard modifier.
struct DesktopGesture: Sendable {
    enum Kind: Equatable, Sendable {
        case click
        case drag(CGPoint)
        case scroll(Int32)
    }

    let start: CGPoint
    let kind: Kind
    let description: String
    var marker: CGRect { CGRect(x: start.x - 1, y: start.y - 1, width: 2, height: 2) }
    var endpoints: [CGPoint] {
        if case .drag(let end) = kind { return [start, end] }
        return [start]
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
        switch try args.text("action") {
        case "click":
            guard endX == nil, endY == nil, lines == nil else { throw invalid }
            kind = .click
            description = L10n.text("点击 \(position)", "Click \(position)")
        case "drag":
            guard let endX, let endY, lines == nil, x != endX || y != endY else { throw invalid }
            kind = .drag(try view.point(x: endX, y: endY))
            description = L10n.text(
                "从 \(position) 拖至 (\(endX), \(endY))", "Drag from \(position) to (\(endX), \(endY))")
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

    /// Front-to-back order. A different window of the same app also counts as an obstruction.
    static func visible(_ point: CGPoint, in view: DesktopView, windows: [[String: Any]]) -> Bool {
        for row in windows {
            guard (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds), rect.contains(point)
            else { continue }
            return row[kCGWindowNumber as String] as? CGWindowID == view.window
                && row[kCGWindowOwnerPID as String] as? pid_t == view.app.pid && rect == view.frame
        }
        return false
    }

    @MainActor
    func perform(in view: DesktopView, presence: ComputerUsePresence?, check: LocalAccessCheck) async throws {
        let hidden = presence?.pointerAside(true) == true
        defer { if hidden { presence?.pointerAside(false) } }
        if hidden { try await Task.sleep(for: .milliseconds(20)) }
        func verify(_ points: [CGPoint]) throws {
            try check()
            guard RunningApps.isFrontmost(view.app.pid), AXIsProcessTrusted(), WindowPictures.allowed,
                !IsSecureEventInputEnabled(),
                let windows = CGWindowListCopyWindowInfo(
                    [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
                points.allSatisfy({ Self.visible($0, in: view, windows: windows) })
            else { throw DesktopView.stale }
            try check()
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        let unavailable = LocalToolError("macOS could not prepare the gesture.")
        guard
            CGEventSource.flagsState(.hidSystemState).intersection([
                .maskCommand, .maskControl, .maskAlternate, .maskShift,
            ]).isEmpty
        else { throw ActInterruption.takeover }
        try verify(endpoints)
        presence?.postingInput()
        defer { presence?.postedInput() }
        if case .scroll(let lines) = kind {
            guard
                let event = CGEvent(
                    scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)
            else { throw unavailable }
            event.location = start
            event.flags = []
            try check()
            event.post(tap: .cghidEventTap)
            return
        }
        guard
            let down = CGEvent(
                mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left),
            let up = CGEvent(
                mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: start, mouseButton: .left)
        else { throw unavailable }
        down.flags = []
        up.flags = []
        try check()
        down.post(tap: .cghidEventTap)
        // Always balance a posted down, including cancellation midway through a drag.
        defer { up.post(tap: .cghidEventTap) }
        if case .drag(let end) = kind {
            do {
                for step in 1...12 {
                    try await Task.sleep(for: .milliseconds(12))
                    let fraction = CGFloat(step) / 12
                    let point = CGPoint(
                        x: start.x + (end.x - start.x) * fraction,
                        y: start.y + (end.y - start.y) * fraction)
                    try verify([point])
                    guard
                        let event = CGEvent(
                            mouseEventSource: source, mouseType: .leftMouseDragged,
                            mouseCursorPosition: point, mouseButton: .left)
                    else { throw unavailable }
                    event.flags = []
                    up.location = point
                    event.post(tap: .cghidEventTap)
                }
            } catch {
                throw LocalToolOutcomeUnknown("The drag was interrupted after it began. Inspect the current window.")
            }
        }
    }
}
