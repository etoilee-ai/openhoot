import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation

/// Refresh the shared actions when the menu opens, so capture labels never go stale.
@MainActor
package final class StatusItemController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let makeMenu: () -> NSMenu

    package init(makeMenu: @escaping () -> NSMenu) {
        self.makeMenu = makeMenu
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        item.button?.image = Self.mark
        item.button?.toolTip = "OpenHoot"
        item.button?.setAccessibilityLabel("OpenHoot")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    /// The echo mark at menu-bar size: the centre dot and its inner ring, tinted by the system.
    private static var mark: NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.black.setFill()
            let dot = { (x: Double, y: Double, radius: Double) in
                NSBezierPath(
                    ovalIn: NSRect(
                        x: rect.midX + x - radius, y: rect.midY + y - radius, width: radius * 2,
                        height: radius * 2)
                ).fill()
            }
            dot(0, 0, 2.6)
            for index in 0..<6 {
                let angle = Double(index) * .pi / 3
                dot(cos(angle) * 6.1, sin(angle) * 6.1, 1.9)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "OpenHoot"
        return image
    }

    package func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let source = makeMenu()
        for item in source.items {
            source.removeItem(item)
            menu.addItem(item)
        }
    }
}
