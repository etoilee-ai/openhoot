import AppKit

/// A transparent view that drags this App's bundle, as Finder would. System Settings' privacy lists
/// take the drop and add the App, which is how OpenHoot gets into the Screen & System Audio Recording
/// list: macOS 26 refuses that request without adding OpenHoot (owner 2026-12-04, as Codex does).
package final class AppBundleDragView: NSView, NSDraggingSource, NSPasteboardItemDataProvider {
    /// Shown under the pointer while dragging.
    package var image: NSImage?
    package var began: () -> Void = {}
    /// Whether something took the drop.
    package var ended: (Bool) -> Void = { _ in }

    /// The panel it sits in never becomes active, so the first click already drags.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    package override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    package override func mouseDown(with event: NSEvent) {
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.fileURL])
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let size = image?.size ?? CGSize(width: 48, height: 48)
        let point = convert(event.locationInWindow, from: nil)
        dragging.setDraggingFrame(
            CGRect(
                x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width,
                height: size.height),
            contents: image)
        let session = beginDraggingSession(with: [dragging], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        began()
    }

    package nonisolated func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
    ) {
        guard type == .fileURL else { return }
        item.setData(Bundle.main.bundleURL.dataRepresentation, forType: .fileURL)
    }

    package func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    package func draggingSession(
        _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        ended(operation != [])
    }
}
