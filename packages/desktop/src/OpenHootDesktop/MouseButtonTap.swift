import AppKit

/// A global NSEvent monitor cannot prevent the same click from navigating the browser.
/// Only intercept explicitly assigned extra buttons, never key events or primary clicks.
@MainActor
final class MouseButtonTap {
    private var port: CFMachPort?
    private let buttons: DictationButtons
    init(_ buttons: DictationButtons) { self.buttons = buttons }

    func start() -> Bool {
        if let port, CFMachPortIsValid(port) {
            CGEvent.tapEnable(tap: port, enable: true)
            return true
        }
        let mask = [CGEventType.otherMouseDown, .otherMouseUp, .otherMouseDragged].reduce(CGEventMask(0)) {
            $0 | (1 << $1.rawValue)
        }
        guard AXIsProcessTrusted(),
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let listener = Unmanaged<MouseButtonTap>.fromOpaque(context).takeUnretainedValue()
                    let number = event.getIntegerValueField(.mouseEventButtonNumber)
                    let time = TimeInterval(event.timestamp) / 1_000_000_000
                    let handled = MainActor.assumeIsolated { listener.handle(type, number: number, at: time) }
                    return handled ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        else { return false }
        port = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func handle(_ type: CGEventType, number: Int64, at time: TimeInterval) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            buttons.mouseTapDisabled()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard let button = DictationButton.mouse(number: number), buttons.bindings[button] != nil,
            buttons.problems[button] == nil
        else { return false }
        if type != .otherMouseDragged {
            // Keep the event tap responsive even if starting dictation needs a permission prompt.
            let generation = buttons.generation
            let down = type == .otherMouseDown
            DispatchQueue.main.async { [buttons] in
                guard generation == buttons.generation else { return }
                buttons.receive(button, down: down, at: time)
            }
        }
        return true
    }

    func stop() {
        if let port { CFMachPortInvalidate(port) }
        port = nil
    }
}
