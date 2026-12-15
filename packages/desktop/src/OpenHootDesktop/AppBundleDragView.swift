import AppKit

/// A transparent view that drags this App's bundle, as Finder would. System Settings' privacy lists
/// take the drop and add the App, which is how OpenHoot gets into the Screen & System Audio Recording
/// list: macOS 26 refuses that request without adding OpenHoot (owner 2026-12-04, as Codex does).
package final class AppBundleDragView: NSView, NSDraggingSource {
    /// Shown under the pointer while dragging.
    package var image: NSImage?
    package var began: () -> Void = {}
    /// Whether something took the drop.
    package var ended: (Bool) -> Void = { _ in }

    // AppKit can still be finishing the previous drop after mouse-up, even across guides.
    private static weak var activeSession: NSDraggingSession?
    package static var sessionInProgress: Bool { activeSession != nil }
    private var mouseDownPoint: NSPoint?

    /// The panel it sits in never becomes active, so the first click already drags.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    package override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    package override func mouseDown(with event: NSEvent) {
        mouseDownPoint = Self.sessionInProgress ? nil : event.locationInWindow
    }

    package override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

    /// Consume each press at most once. A click or a rejected drag must not start a session.
    func takeDrag(at point: NSPoint, sessionInProgress: Bool) -> Bool {
        guard let start = mouseDownPoint, hypot(point.x - start.x, point.y - start.y) >= 3 else { return false }
        mouseDownPoint = nil
        return !sessionInProgress
    }

    static func bundleItem() -> NSPasteboardItem {
        // System Settings can read the URL after the floating panel has gone away.
        let item = NSPasteboardItem()
        item.setData(Bundle.main.bundleURL.dataRepresentation, forType: .fileURL)
        return item
    }

    package override func mouseDragged(with event: NSEvent) {
        guard takeDrag(at: event.locationInWindow, sessionInProgress: Self.sessionInProgress),
            NSEvent.pressedMouseButtons & 1 != 0
        else { return }
        let dragging = NSDraggingItem(pasteboardWriter: Self.bundleItem())
        let size = image?.size ?? CGSize(width: 48, height: 48)
        let point = convert(event.locationInWindow, from: nil)
        dragging.setDraggingFrame(
            CGRect(
                x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width,
                height: size.height),
            contents: image)
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    package func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        Self.activeSession = session
        began()
    }

    package func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    package func draggingSession(
        _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        guard Self.activeSession === session else { return }
        Self.activeSession = nil
        ended(operation != [])
    }
}
