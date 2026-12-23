import AppKit

/// A global NSEvent monitor cannot prevent the same click from navigating the browser.
/// Only intercept explicitly assigned extra buttons, never key events or primary clicks.
@MainActor
class MouseButtonTap {
    var onPress: ((ShortcutPress, Int) -> Void)?
    // Keep teardown independent of actor isolation on Swift 6.2.
    private final class Registration {
        let port: CFMachPort
        let center: NotificationCenter
        let observer: NSObjectProtocol

        init(port: CFMachPort, center: NotificationCenter, observer: NSObjectProtocol) {
            self.port = port
            self.center = center
            self.observer = observer
        }

        deinit {
            CFMachPortInvalidate(port)
            center.removeObserver(observer)
        }
    }
    private var registration: Registration?
    private var buttons: Set<Int> = []
    private(set) var generation = 0
    private var held: (button: Int, at: TimeInterval, observedDown: Bool, missing: Bool)?
    private var lastUp: [Int: TimeInterval] = [:]
    private var lastTap: [Int: TimeInterval] = [:]
    private var holdCheck: Task<Void, Never>?
    var isPressed: Bool { held != nil }

    // Both NSEvent and CGEvent count from zero, including primary, secondary and middle.
    static func button(for index: Int) -> Int? {
        let range = CaptureShortcut.mouseButtonRange
        guard (range.lowerBound - 1..<range.upperBound).contains(index) else { return nil }
        return index + 1
    }

    func register(_ button: Int) -> Bool {
        guard !buttons.isEmpty || start() else { return false }
        buttons.insert(button)
        return true
    }

    func start() -> Bool {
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
        let center = NSWorkspace.shared.notificationCenter
        let observer = center.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.interrupt() } }
        registration = Registration(port: tap, center: center, observer: observer)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func handle(_ type: CGEventType, number: Int64, at time: TimeInterval) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            interrupt()
            if let port = registration?.port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard let button = Self.button(for: Int(number)), buttons.contains(button) else { return false }
        if type == .otherMouseDragged { return true }
        guard type == .otherMouseDown || type == .otherMouseUp else { return false }
        // Never block the event tap on a microphone prompt or replay a click after rebinding.
        DispatchQueue.main.async { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            self.receive(button, down: type == .otherMouseDown, at: time)
        }
        return true
    }

    private func receive(_ button: Int, down: Bool, at time: TimeInterval) {
        if down {
            if let held {
                // Some remappers don't expose physical button state. A fresh down after a lost
                // release must not allow the next up to submit an old recording.
                if held.button == button, time - held.at >= ShortcutTiming.longPress { interrupt() }
                return
            }
            guard time - (lastUp[button] ?? -.infinity) >= ShortcutTiming.bounce else { return }
            held = (button, time, physicallyDown(button), false)
            let second = lastTap.removeValue(forKey: button).map { time - $0 <= ShortcutTiming.doubleTap } ?? false
            holdCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ShortcutTiming.longPress))
                guard !Task.isCancelled else { return }
                self?.onPress?(.held, button)
                while !Task.isCancelled, self != nil {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    self?.checkForLostRelease()
                }
            }
            onPress?(.down(second: second), button)
        } else {
            guard let held, held.button == button, time >= held.at else { return }
            self.held = nil
            holdCheck?.cancel()
            lastUp[button] = time
            let long = time - held.at >= ShortcutTiming.longPress
            if !long { lastTap[button] = time }
            onPress?(.up(long: long, alone: true), button)
        }
    }

    func physicallyDown(_ button: Int) -> Bool {
        guard let code = CGMouseButton(rawValue: UInt32(button - 1)) else { return false }
        return CGEventSource.buttonState(.hidSystemState, button: code)
    }

    // A long hold has no time limit. Only trust HID after observing the button down,
    // and give a queued up event time to arrive before discarding an interrupted press.
    func checkForLostRelease() {
        guard let held else { return }
        if physicallyDown(held.button) {
            self.held?.observedDown = true
            self.held?.missing = false
        } else if held.missing {
            interrupt()
        } else if held.observedDown {
            self.held?.missing = true
        }
    }

    // Esc, a capture failure or the helper can end a press before the button comes up.
    // Do not send another cancellation or erase a tap that has already been released.
    func captureEnded() {
        guard held != nil else { return }
        held = nil
        interrupt()
    }

    private func interrupt() {
        generation += 1
        holdCheck?.cancel()
        lastTap.removeAll()
        lastUp.removeAll()
        if let held {
            self.held = nil
            onPress?(.joined, held.button)
        }
    }

    func stop() {
        interrupt()
        buttons.removeAll()
        registration = nil
    }
}
