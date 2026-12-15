import AppKit
import CoreGraphics

/// Where the keyboard goes when an OpenHoot window the person was using closes: to the window they
/// now see in front, not to whichever OpenHoot window AppKit would make key next and bring forward.
package enum FocusHandoff {
    /// The app that owns the frontmost ordinary window beneath `window` on the current Space; nil
    /// when that window is OpenHoot's own, so AppKit's next key window is already the one in front.
    @MainActor
    package static func appBeneath(_ window: NSWindow) -> NSRunningApplication? {
        guard window.windowNumber > 0,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenBelowWindow, .excludeDesktopElements],
                CGWindowID(window.windowNumber)) as? [[String: Any]],
            let owner = frontOwner(of: windows),
            owner != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return NSRunningApplication(processIdentifier: owner)
    }

    /// The owner of the first visible window at the ordinary level in a front-to-back window list;
    /// menus, the Dock and floating panels sit at other levels.
    package static func frontOwner(of windows: [[String: Any]]) -> pid_t? {
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                (bounds["Width"] ?? 0) > 1, (bounds["Height"] ?? 0) > 1
            else { continue }
            return window[kCGWindowOwnerPID as String] as? pid_t
        }
        return nil
    }

    /// Hands activation to `app`, which brings forward only its key and main windows.
    @MainActor
    package static func activate(_ app: NSRunningApplication) {
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [])
    }
}
