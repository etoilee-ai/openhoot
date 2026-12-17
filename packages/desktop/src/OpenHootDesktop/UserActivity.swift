import AppKit
import CoreGraphics
import Foundation

/// Whether the person is typing in another app, so a new window must not take the screen.
/// Only the keyboard counts: a pointer moving or resting says nothing about being interrupted.
package enum UserActivity {
    /// True when a key was pressed in any app within the last `seconds`, unless OpenHoot has the
    /// keyboard: it is active or one of its windows is key. Then the keys were pressed in OpenHoot,
    /// by a person looking at it.
    @MainActor
    package static func isTypingElsewhere(within seconds: TimeInterval = 5) -> Bool {
        let app = NSApp
        return isTypingElsewhere(
            openHootHasKeyboard: app?.isActive == true || app?.keyWindow != nil,
            secondsSinceKey: CGEventSource.secondsSinceLastEventType(
                .combinedSessionState, eventType: .keyDown),
            within: seconds)
    }

    package static func isTypingElsewhere(
        openHootHasKeyboard: Bool, secondsSinceKey: TimeInterval, within seconds: TimeInterval
    ) -> Bool {
        !openHootHasKeyboard && secondsSinceKey < seconds
    }

    /// Keyboard and mouse input that means the person is using the computer, for Computer Use to
    /// wait before it acts in front (owner 2026-12-03). The pointer moving counts here: a click
    /// OpenHoot posts lands wherever the pointer is pulled to.
    private static let using: [CGEventType] = [
        .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved,
        .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .scrollWheel,
    ]

    /// OpenHoot's last keys and clicks, in seconds ago: posted from `start` to `end`, when the person
    /// had left the keyboard and mouse alone for `idleBefore` seconds.
    package struct OwnInput: Equatable, Sendable {
        package var start: TimeInterval
        package var end: TimeInterval
        package var idleBefore: TimeInterval

        package init(start: TimeInterval, end: TimeInterval, idleBefore: TimeInterval) {
            self.start = start
            self.end = end
            self.idleBefore = idleBefore
        }
    }

    /// Seconds since the person last used the keyboard or mouse. OpenHoot's own keys and clicks are not
    /// the person's.
    @MainActor
    package static func secondsIdle(own: OwnInput?) -> TimeInterval {
        // An unmoving drag or held shortcut is still in use. Session-level
        // events posted by OpenHoot do not update the physical device state.
        guard !CGEventSource.buttonState(.hidSystemState, button: .left),
            !CGEventSource.buttonState(.hidSystemState, button: .right),
            !CGEventSource.buttonState(.hidSystemState, button: .center),
            CGEventSource.flagsState(.hidSystemState).intersection([
                .maskCommand, .maskControl, .maskAlternate, .maskShift,
            ]).isEmpty
        else { return 0 }
        let last =
            using.map {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
            }
            .min() ?? .infinity
        let idle = personIdle(sinceInput: last, own: own)
        // A physical event during our own post must never be hidden by its grace period.
        guard idle > last else { return idle }
        return using.reduce(idle) {
            min($0, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $1))
        }
    }

    /// The system keeps only the latest input. Input from when OpenHoot began posting until a quarter
    /// second after it finished was OpenHoot's own and hides the person's, who last used the computer
    /// `idleBefore` seconds before OpenHoot began.
    package static func personIdle(sinceInput: TimeInterval, own: OwnInput?) -> TimeInterval {
        guard let own, sinceInput <= own.start, sinceInput >= own.end - 0.25 else {
            return sinceInput
        }
        return own.start + own.idleBefore
    }
}
