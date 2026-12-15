import CoreGraphics

/// The open result tabs, in the order they opened, and the one shown. A page opens as the last tab
/// and is shown; closing the shown tab shows its right neighbour, or the left one at the end.
package struct ResultTabs<ID: Hashable>: Equatable {
    package private(set) var order: [ID] = []
    package private(set) var active: ID?

    package init() {}

    package mutating func open(_ id: ID) {
        if !order.contains(id) { order.append(id) }
        active = id
    }

    /// Adds a tab without showing it, unless there is no tab to show yet.
    package mutating func append(_ id: ID) {
        if !order.contains(id) { order.append(id) }
        if active == nil { active = id }
    }

    package mutating func select(_ id: ID) {
        guard order.contains(id) else { return }
        active = id
    }

    package mutating func close(_ id: ID) {
        guard let index = order.firstIndex(of: id) else { return }
        order.remove(at: index)
        guard active == id else { return }
        active = order.isEmpty ? nil : order[min(index, order.count - 1)]
    }

    package mutating func closeAll() {
        order.removeAll()
        active = nil
    }

    /// Moves to the next tab (positive) or the previous one (negative), wrapping around.
    package mutating func cycle(by offset: Int) {
        guard let active, let index = order.firstIndex(of: active) else { return }
        let count = order.count
        self.active = order[((index + offset) % count + count) % count]
    }
}

/// Where a new result's page goes. It shows as soon as it has content, unless the person is typing
/// in another app: then it waits, out of sight, until it is complete. If they are still typing by
/// then it stays out of the way; otherwise it shows. A page the person opens always shows.
package enum ResultPageStep: Equatable {
    /// The page's tab opens and is shown, unfolding the window if needed.
    case show
    /// A tab in the open window, not shown, with its generating dot.
    case addBackground
    /// Nothing on screen; the task completes without its page.
    case holdBack
    /// The page's tab waits in the open window with a new-result dot.
    case markUnseen
    /// The island says the page is ready.
    case notify

    /// A new result's page has its first content.
    package static func arriving(windowOpen: Bool, typing: Bool) -> Self {
        guard typing else { return .show }
        return windowOpen ? .addBackground : .holdBack
    }

    /// A page that waited is complete.
    package static func completed(windowOpen: Bool, typing: Bool) -> Self {
        guard typing else { return .show }
        return windowOpen ? .markUnseen : .notify
    }
}

/// The result window's top bar: content-sized tabs with a fixed upper bound.
package enum ResultTabMetrics {
    package static let barHeight: CGFloat = 40
    package static let tabSpacing: CGFloat = 2
    package static let maximumTabWidth: CGFloat = 180
    package static let titleFontSize: CGFloat = 12
    package static let leadingPadding: CGFloat = 10
    package static let titleCloseSpacing: CGFloat = 8
    package static let closeSize: CGFloat = 16
    package static let trailingPadding: CGFloat = 6
    package static let indicatorSize: CGFloat = 6
    package static let iconSize: CGFloat = 12
    package static let indicatorSpacing: CGFloat = 6

    /// Reserve the close target and padding even when a long title must truncate.
    package static func tabWidth(
        titleWidth: CGFloat, availableWidth: CGFloat = maximumTabWidth
    ) -> CGFloat {
        // Keep the status slot when generation finishes or a new-result dot is cleared.
        let indicator = iconSize + indicatorSpacing
        return min(
            min(maximumTabWidth, max(0, availableWidth)),
            ceil(max(0, titleWidth)) + indicator + leadingPadding + titleCloseSpacing
                + closeSize + trailingPadding)
    }

    package static func stripWidth(tabWidths: [CGFloat]) -> CGFloat {
        tabWidths.reduce(0, +) + tabSpacing * CGFloat(max(0, tabWidths.count - 1))
    }
}
