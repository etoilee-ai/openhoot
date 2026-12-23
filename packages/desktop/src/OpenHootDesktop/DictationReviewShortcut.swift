import AppKit
import Carbon.HIToolbox

/// A single Tab belongs to the visible Replace action in one verified application.
/// Do not reserve Tab globally, ask for a new permission or read any typed characters.
@MainActor
package final class DictationReviewShortcut {
    private var target: NSRunningApplication?
    private var approve: (@MainActor () -> Void)?
    private var unavailable: (@MainActor () -> Void)?
    private var monitor: Any?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var press = Press()
    private var releaseCheck: Task<Void, Never>?

    package init() {}

    // The AppKit review window creates, owns and releases this on the main thread.
    deinit {
        MainActor.assumeIsolated { remove() }
    }

    package func start(
        targetPID: pid_t?, unavailable: (@MainActor () -> Void)? = nil,
        approve: @escaping @MainActor () -> Void
    ) -> Bool {
        stop()
        guard !press.held, let targetPID, targetPID > 0,
            let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == targetPID,
            app.isActive, !app.isTerminated, !IsSecureEventInputEnabled(),
            !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Tab))
        else { return false }
        if targetPID == getpid() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard event.keyCode == kVK_Tab else { return event }
                let consume = MainActor.assumeIsolated {
                    self?.handle(
                        down: event.type == .keyDown, flags: event.modifierFlags,
                        repeated: event.type == .keyDown && event.isARepeat) == true
                }
                return consume ? nil : event
            }
            guard monitor != nil else { return false }
        } else {
            guard AXIsProcessTrusted(), installTap(pid: targetPID) else { return false }
        }
        self.target = app
        self.approve = approve
        self.unavailable = unavailable
        return true
    }

    /// The strip's ordinary key-down dismissal monitor can run before its local shortcut.
    package func owns(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == kVK_Tab else { return false }
        return press.held || (armed && !event.isARepeat && Press.bare(event.modifierFlags))
    }

    package func stop() {
        approve = nil
        unavailable = nil
        // The action can remove its own strip immediately on key-down. Finish swallowing
        // that physical press, including auto-repeat, without claiming a second press.
        if !press.held || target?.isActive != true { remove() }
    }

    private var armed: Bool {
        approve != nil && target?.isActive == true && target?.isTerminated == false && !IsSecureEventInputEnabled()
    }

    private func installTap(pid: pid_t) -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        guard
            let tap = CGEvent.tapCreateForPid(
                pid: pid, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, info in
                    guard let info else { return Unmanaged.passUnretained(event) }
                    let shortcut = Unmanaged<DictationReviewShortcut>.fromOpaque(info).takeUnretainedValue()
                    let consume = MainActor.assumeIsolated { shortcut.receive(type, event) }
                    return consume ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.source = source
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            remove()
            return false
        }
        return true
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let dismiss = unavailable
            remove()
            dismiss?()
            return false
        }
        guard type == .keyDown || type == .keyUp,
            event.getIntegerValueField(.keyboardEventKeycode) == kVK_Tab
        else { return false }
        return handle(
            down: type == .keyDown, flags: .init(rawValue: UInt(event.flags.rawValue)),
            repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
    }

    private func handle(down: Bool, flags: NSEvent.ModifierFlags, repeated: Bool) -> Bool {
        switch press.route(down: down, flags: flags, repeated: repeated, armed: armed) {
        case .pass: return false
        case .consume: return true
        case .release:
            remove()
            return true
        case .approve:
            let action = approve
            approve = nil
            unavailable = nil
            // An app switch may route key-up elsewhere. Never leave a tap waiting for it.
            releaseCheck = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self else { return }
                    if self.target?.isActive != true
                        || !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Tab))
                    {
                        self.remove()
                        return
                    }
                }
            }
            action?()
            return true
        }
    }

    private func remove() {
        releaseCheck?.cancel()
        releaseCheck = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        monitor = nil
        source = nil
        tap = nil
        target = nil
        approve = nil
        unavailable = nil
        press = Press()
    }

    struct Press {
        enum Action { case pass, approve, consume, release }
        private(set) var held = false

        static func bare(_ flags: NSEvent.ModifierFlags) -> Bool {
            flags.intersection([.shift, .command, .control, .option, .function, .help, .numericPad]).isEmpty
        }

        mutating func route(down: Bool, flags: NSEvent.ModifierFlags, repeated: Bool, armed: Bool) -> Action {
            if held {
                if down { return repeated ? .consume : .pass }
                held = false
                return .release
            }
            guard armed, down, !repeated, Self.bare(flags) else { return .pass }
            held = true
            return .approve
        }
    }
}
