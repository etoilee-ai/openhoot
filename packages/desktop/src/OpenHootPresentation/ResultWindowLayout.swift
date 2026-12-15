import Foundation
import OpenHootContracts
import OpenHootInterface

/// The window edges a resize drag moves; a corner moves two.
package struct ResultResizeEdges: OptionSet, Hashable, Sendable {
    package let rawValue: Int
    package init(rawValue: Int) { self.rawValue = rawValue }
    package static let left = Self(rawValue: 1 << 0)
    package static let right = Self(rawValue: 1 << 1)
    package static let bottom = Self(rawValue: 1 << 2)
    package static let top = Self(rawValue: 1 << 3)
    package var changesWidth: Bool { !isDisjoint(with: [.left, .right]) }
    package var changesHeight: Bool { !isDisjoint(with: [.bottom, .top]) }
}

/// Native window sizing is independent of the model's suggested page dimensions.
package struct ResultWindowLayout {
    package init(visibleFrame: CGRect) { self.visibleFrame = visibleFrame }
    package let visibleFrame: CGRect
    /// The smallest size a user drag leaves; a window already smaller is never enlarged by a drag.
    package static let minimumResize = CGSize(width: 360, height: 160)
    package var maximumHeight: CGFloat { max(0, visibleFrame.height * 0.6) }
    package var width: CGFloat { min(800, max(0, visibleFrame.width - 40)) }

    /// Fits the content until the user sizes a dimension; a user size may use the whole visible frame.
    package func frame(
        contentHeight: CGFloat, centeredAt center: CGPoint, userWidth: CGFloat? = nil,
        userHeight: CGFloat? = nil
    ) -> CGRect {
        let width = userWidth.map { min(max(0, $0), visibleFrame.width) } ?? width
        let height =
            userHeight.map { min(max(0, $0), visibleFrame.height) }
            ?? min(max(0, contentHeight.isFinite ? contentHeight : 0), maximumHeight)
        return CGRect(
            x: min(max(visibleFrame.minX, center.x - width / 2), visibleFrame.maxX - width),
            y: min(max(visibleFrame.minY, center.y - height / 2), visibleFrame.maxY - height),
            width: width,
            height: height
        )
    }

    /// Moves only the dragged edges of `start`; the opposite edges stay put and the frame stays on screen.
    package func resized(_ start: CGRect, edges: ResultResizeEdges, by delta: CGVector) -> CGRect {
        let minimumWidth = min(Self.minimumResize.width, start.width)
        let minimumHeight = min(Self.minimumResize.height, start.height)
        var minX = start.minX
        var maxX = start.maxX
        var minY = start.minY
        var maxY = start.maxY
        if edges.contains(.left) {
            minX = clamp(start.minX + delta.dx, visibleFrame.minX, maxX - minimumWidth)
        }
        if edges.contains(.right) {
            maxX = clamp(start.maxX + delta.dx, minX + minimumWidth, visibleFrame.maxX)
        }
        if edges.contains(.bottom) {
            minY = clamp(start.minY + delta.dy, visibleFrame.minY, maxY - minimumHeight)
        }
        if edges.contains(.top) {
            maxY = clamp(start.maxY + delta.dy, minY + minimumHeight, visibleFrame.maxY)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Bounds cross only for a start frame already outside the visible frame; the lower bound wins.
    private func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        guard value.isFinite else { return lower }
        return max(lower, min(value, upper))
    }
}
