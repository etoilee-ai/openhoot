import AppKit
import CoreGraphics

/// The System Settings window, for the card that floats beside it (`AppBundleDragView`). Window
/// bounds come from the window list, which needs no permission; only window pictures need screen
/// recording.
package enum SystemSettingsWindow {
    package static let bundleIdentifier = "com.apple.systempreferences"

    package static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    /// Its main window, in AppKit screen coordinates, while System Settings is the app in front;
    /// nil otherwise, or before it has a window.
    @MainActor
    package static func frameInFront() -> CGRect? {
        guard let app = NSWorkspace.shared.frontmostApplication,
            app.bundleIdentifier == bundleIdentifier,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]],
            let frame = mainWindow(of: app.processIdentifier, in: windows)
        else { return nil }
        return appKitFrame(frame, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    /// The largest ordinary window `pid` owns in a window list: sheets, popovers and the menu bar
    /// are smaller or at other levels.
    package static func mainWindow(of pid: pid_t, in windows: [[String: Any]]) -> CGRect? {
        windows.compactMap { window -> CGRect? in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                window[kCGWindowLayer as String] as? Int == 0,
                let bounds = window[kCGWindowBounds as String] as? [String: CGFloat]
            else { return nil }
            let frame = CGRect(
                x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0,
                height: bounds["Height"] ?? 0)
            return frame.width > 320 && frame.height > 240 ? frame : nil
        }
        .max { $0.width * $0.height < $1.width * $1.height }
    }

    /// Window-list frames start at the top left of the primary display, y downwards; AppKit's at
    /// its bottom left, y upwards.
    package static func appKitFrame(_ frame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}
