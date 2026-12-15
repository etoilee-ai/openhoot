import AppKit
import OpenHootPresentation

package enum ResultResizePhase {
    case began
    /// Pointer travel in screen points since the drag began.
    case changed(CGVector)
    case ended
}

/// The borderless result panel's content: the current page or status view, with invisible strips
/// along every edge and corner above it. Dragging a strip resizes the panel; the strips sit above
/// the page so a drag at the border never reaches the HTML or the window drag region.
@MainActor
package final class ResultPanelContentView: NSView {
    package var onResize: ((ResultResizeEdges, ResultResizePhase) -> Void)?
    package private(set) var content: NSView?
    private static let edge: CGFloat = 5
    private static let corner: CGFloat = 12
    private var handles: [ResizeHandle] = []

    package override init(frame: NSRect) {
        super.init(frame: frame)
        let all: [ResultResizeEdges] = [
            .top, .bottom, .left, .right, [.top, .left], [.top, .right], [.bottom, .left],
            [.bottom, .right],
        ]
        handles = all.map { edges in
            let handle = ResizeHandle(edges: edges)
            handle.onResize = { [weak self] edges, phase in self?.onResize?(edges, phase) }
            addSubview(handle)
            return handle
        }
        placeHandles()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Replaces the page or status view; the resize strips stay above it.
    package func setContent(_ view: NSView) {
        content?.removeFromSuperview()
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: handles.first)
        content = view
    }

    package override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        placeHandles()
    }

    private func placeHandles() {
        let width = bounds.width
        let height = bounds.height
        let edge = Self.edge
        let corner = min(Self.corner, width / 2, height / 2)
        let spanX = max(0, width - corner * 2)
        let spanY = max(0, height - corner * 2)
        for handle in handles {
            let edges = handle.edges
            let x: CGFloat =
                edges.contains(.left)
                ? 0 : edges.contains(.right) ? width - edgeWidth(edges) : corner
            let y: CGFloat =
                edges.contains(.bottom)
                ? 0 : edges.contains(.top) ? height - edgeHeight(edges) : corner
            handle.frame = CGRect(
                x: x, y: y,
                width: edges.changesWidth ? edgeWidth(edges) : spanX,
                height: edges.changesHeight ? edgeHeight(edges) : spanY)
            window?.invalidateCursorRects(for: handle)
        }
        func edgeWidth(_ edges: ResultResizeEdges) -> CGFloat {
            edges.changesHeight ? corner : edge
        }
        func edgeHeight(_ edges: ResultResizeEdges) -> CGFloat {
            edges.changesWidth ? corner : edge
        }
    }
}

/// One edge or corner. Cursor rects take precedence over the cursor WebKit sets for the page beneath.
private final class ResizeHandle: NSView {
    let edges: ResultResizeEdges
    var onResize: ((ResultResizeEdges, ResultResizePhase) -> Void)?
    private var origin: NSPoint?

    init(edges: ResultResizeEdges) {
        self.edges = edges
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition =
            switch (edges.contains(.top), edges.contains(.bottom), edges.contains(.left)) {
            case (true, _, true): .topLeft
            case (true, _, false): edges.contains(.right) ? .topRight : .top
            case (_, true, true): .bottomLeft
            case (_, true, false): edges.contains(.right) ? .bottomRight : .bottom
            case (_, _, true): .left
            default: .right
            }
        return .frameResize(position: position, directions: .all)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        origin = NSEvent.mouseLocation
        onResize?(edges, .began)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        let point = NSEvent.mouseLocation
        onResize?(edges, .changed(CGVector(dx: point.x - origin.x, dy: point.y - origin.y)))
    }
    override func mouseUp(with event: NSEvent) {
        guard origin != nil else { return }
        origin = nil
        onResize?(edges, .ended)
    }
}
