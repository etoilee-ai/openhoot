import AppKit
import Observation

/// Where the island hangs: the hardware notch, or a stand-in pill on a display without one.
package struct NotchGeometry: Equatable {
    package var hasNotch: Bool
    /// Width of the notch (or of the idle pill), which is also the idle body width.
    package var notchWidth: CGFloat
    package var rowHeight: CGFloat
    /// Gap between the screen's top edge and the island; the pill floats, the notch island does not.
    package var topInset: CGFloat
    /// Screen coordinates of the notch centre and the screen's top edge.
    package var centerX: CGFloat
    package var topY: CGFloat
    package var screenWidth: CGFloat

    /// Room beside the notch for the waveform or the ring: 13 pt to the edge, 33 pt of bars, 8 pt to the camera.
    package static let wing: CGFloat = 54
    package static let shoulder: CGFloat = 8
    package static let firstLine: CGFloat = 36
    package static let nextLine: CGFloat = 28
    /// The closed island's line under the notch while a task is in progress.
    package static let glanceLine: CGFloat = 24
    package static let sheet: CGFloat = 296
    /// A Computer Use confirmation: its action, the answers and the reply strip (owner 2026-12-04),
    /// with no title line above the action (owner 2026-12-06).
    package static let confirmation: CGFloat = 212
    package static let messageConversation: CGFloat = 364
    private static let shadowMargin: CGFloat = 36

    package static func of(_ screen: NSScreen, forcePill: Bool) -> NotchGeometry {
        if !forcePill, let left = screen.auxiliaryTopLeftArea,
            let right = screen.auxiliaryTopRightArea
        {
            return NotchGeometry(
                hasNotch: true, notchWidth: right.minX - left.maxX,
                rowHeight: max(24, screen.safeAreaInsets.top),
                topInset: 0, centerX: (right.minX + left.maxX) / 2, topY: screen.frame.maxY,
                screenWidth: screen.frame.width)
        }
        return NotchGeometry(
            hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
            centerX: screen.frame.midX,
            topY: screen.frame.maxY,
            screenWidth: screen.frame.width)
    }

    /// The display the island hangs from: the one under the pointer, like the capsule at the bottom,
    /// also while the island is open (owner 2026-12-08). A pointer at the very top of a display, where
    /// the island is, reads as its top edge, so that edge is on the display and the bottom one is not.
    /// Off every display it stays where it is.
    package static func display(under pointer: CGPoint, among displays: [CGRect], current: CGRect?)
        -> CGRect?
    {
        if let under = displays.first(where: { NSMouseInRect(pointer, $0, false) }) { return under }
        if let current, displays.contains(current) { return current }
        return displays.first
    }

    /// Capturing or holding tasks, closed: the notch plus a wing on each side.
    package var compactWidth: CGFloat { notchWidth + 2 * Self.wing }

    private var widest: CGFloat { screenWidth - 2 * (Self.shadowMargin + Self.shoulder) }

    /// Hover overview and toasts: one line of about twenty Han characters beside its icon and chip. One
    /// width whatever the line says, so the island does not change width as sentences and toasts come and go.
    package var hoverWidth: CGFloat { max(compactWidth, min(368, widest)) }

    /// The detail sheet: wide enough for a result table.
    package var detailWidth: CGFloat { max(hoverWidth, min(500, widest)) }

    package var canvasSize: CGSize {
        CGSize(
            width: detailWidth + 2 * (Self.shoulder + Self.shadowMargin),
            height: topInset + rowHeight + max(Self.sheet, Self.messageConversation) + 48)
    }
}

/// The island's outline. It is one shape with one width: the row level with the notch is as wide as
/// whatever hangs under it, so the island never looks like a small head on a wide body.
package struct ActivityOverlayLayout: Equatable {
    package var width: CGFloat
    package var height: CGFloat
    package var bottomRadius: CGFloat
    package var topRadius: CGFloat
    package var shoulder: CGFloat
    package var shadow: Double
}
