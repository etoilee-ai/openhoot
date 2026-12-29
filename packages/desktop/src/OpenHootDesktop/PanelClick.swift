import AppKit

/// While the shortcut is held, any click joins it like an ⌥-click, and the recording it started is
/// dropped. A click on one of OpenHoot's own panels, such as the capsule's ✕ and ✓, is no part of that.
@MainActor
package enum PanelClick {
    /// The shortcut looks for a click every 30 ms, so what it noticed is at most this old.
    static let recent: TimeInterval = 0.5

    package static func joinedShortcut() -> Bool {
        func since(_ type: CGEventType) -> TimeInterval {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
        }
        return joined(overPanel: pointerOverPanel, sinceClick: since(.leftMouseDown), sinceKey: since(.keyDown))
    }

    /// A symbol typed with the pointer resting on the capsule is still a symbol.
    static func joined(overPanel: Bool, sinceClick: TimeInterval, sinceKey: TimeInterval) -> Bool {
        overPanel && sinceClick < min(recent, sinceKey)
    }

    private static var pointerOverPanel: Bool {
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        return NSApp.window(withWindowNumber: number).map { !$0.canBecomeKey } ?? false
    }
}
