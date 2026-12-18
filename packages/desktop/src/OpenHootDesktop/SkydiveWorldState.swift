import AppKit
import Carbon.HIToolbox
import OpenHootContracts

/// One live event source per foreground application. A condition is scoped to
/// one window. Only the subsequent MCP snapshot can resolve a selector.
@MainActor
final class SkydiveWorldState {
    let pid: pid_t
    private let signal = Signal()
    private var installation: Task<Void, Never>?
    private var subscription: Subscription?

    init(pid: pid_t, changed: @escaping () -> Void) {
        self.pid = pid
        signal.changed = changed
        installation = Task { [weak self, signal] in
            let job = Task.detached(priority: .userInitiated) { Subscription(pid: pid, signal: signal) }
            let subscription = await withTaskCancellationHandler {
                await job.value
            } onCancel: {
                job.cancel()
            }
            guard let self, !Task.isCancelled, let subscription else { return }
            self.subscription = subscription
            CFRunLoopAddSource(CFRunLoopGetMain(), subscription.source, .commonModes)
        }
    }

    func stop() {
        installation?.cancel()
        if let subscription { CFRunLoopSourceInvalidate(subscription.source) }
        subscription = nil
        signal.changed = nil
        signal.wake()
    }

    func wait(
        _ condition: SkydivePlanWait, in window: SkydiveLiveFrames.Window, focus: SkydiveFocusContext.Info?,
        isCurrent: SkydiveDesktop.CurrentTurn
    ) async -> Int? {
        guard let focus, focus.pid == pid, pid == window.pid, !focus.secure, focus.anchor != nil,
            condition.waitsForEditor || Self.supported.contains(condition.role)
        else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(condition.timeoutMilliseconds)
        return await signal.wait(until: deadline, subscribed: subscription != nil) {
            guard isCurrent(), AXIsProcessTrusted(), SkydiveLiveFrames.isFront(window) else { return .unavailable }
            let reader = SkydiveFocusContext.Reader(app: focus, deadline: min(deadline, .now + .milliseconds(35)))
            let job = Task.detached(priority: .userInitiated) { reader.probe(condition) }
            return await withTaskCancellationHandler {
                await job.value
            } onCancel: {
                job.cancel()
            }
        }
    }

    private static let supported: Set<String> = [
        "button", "menubutton", "popupbutton", "checkbox", "radiobutton", "textfield", "textarea", "combobox",
        "searchfield", "menuitem", "slider", "disclosuretriangle",
    ]

    enum Probe { case ready, pending, unavailable }

    /// Keep a revision so that notifications arriving during a probe do not
    /// disappear between checking the condition and sleeping.
    @MainActor final class Signal {
        var changed: (() -> Void)?
        private var revision: UInt64 = 0
        private var pause: Task<Void, Never>?

        func wake() {
            revision &+= 1
            pause?.cancel()
            changed?()
        }

        func wait(
            until deadline: ContinuousClock.Instant, subscribed: Bool, probe: () async -> Probe
        ) async -> Int? {
            let start = ContinuousClock.now
            var first = true
            while !Task.isCancelled, .now < deadline {
                let before = revision
                let state = await probe()
                guard !Task.isCancelled, .now <= deadline else { return nil }
                switch state {
                case .unavailable: return nil
                case .ready: return first ? 0 : Int((ContinuousClock.now - start) / .milliseconds(1))
                case .pending: break
                }
                // A subscription can still be installing after a focus change.
                // Keep the same deadline even when the app never notifies.
                let delay: Duration = first ? .milliseconds(32) : .milliseconds(subscribed ? 85 : 60)
                first = false
                if before != revision {
                    // Coalesce layout bursts while allowing a queued change
                    // to beat the ordinary no-notification interval.
                    try? await Task.sleep(until: min(deadline, .now + .milliseconds(8)), clock: .continuous)
                    continue
                }
                let resume = min(deadline, .now + delay)
                let task = Task<Void, Never> { try? await Task.sleep(until: resume, clock: .continuous) }
                pause = task
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
                pause = nil
            }
            return nil
        }
    }

    /// Register off the main thread. The notification bridge avoids a raw
    /// pointer back to the listener when an application exits mid-callback.
    private final class Subscription: @unchecked Sendable {
        let observer: AXObserver
        private static let change = Notification.Name("SkydiveAXChange")
        private let listener: NSObjectProtocol
        var source: CFRunLoopSource { AXObserverGetRunLoopSource(observer) }

        init?(pid: pid_t, signal: Signal) {
            var result: AXObserver?
            guard
                AXObserverCreate(
                    pid,
                    { observer, _, _, _ in
                        NotificationCenter.default.post(name: Subscription.change, object: observer)
                    }, &result) == .success, let result
            else { return nil }
            let root = AXUIElementCreateApplication(pid)
            guard AXUIElementSetMessagingTimeout(root, 0.01) == .success else { return nil }
            var active = false
            for name in [
                kAXFocusedUIElementChangedNotification, kAXLayoutChangedNotification,
                kAXValueChangedNotification, kAXSelectedChildrenChangedNotification, kAXTitleChangedNotification,
                kAXCreatedNotification, kAXFocusedWindowChangedNotification, kAXUIElementDestroyedNotification,
            ] {
                guard !Task.isCancelled else { return nil }
                let status = AXObserverAddNotification(result, root, name as CFString, nil)
                if status == .success { active = true }
                if status == .cannotComplete { break }
            }
            guard active else { return nil }
            observer = result
            listener = NotificationCenter.default.addObserver(
                forName: Self.change, object: result, queue: .main
            ) { _ in
                MainActor.assumeIsolated { signal.wake() }
            }
        }

        deinit {
            CFRunLoopSourceInvalidate(source)
            NotificationCenter.default.removeObserver(listener)
        }
    }
}

extension SkydiveFocusContext.Reader {
    /// Search only the current focus, its siblings and a bounded set of nearby
    /// controls. Never read editable text, row contents or protected fields.
    fileprivate func probe(_ condition: SkydivePlanWait) -> SkydiveWorldState.Probe {
        let origin = AXUIElementCreateApplication(app.pid)
        guard !IsSecureEventInputEnabled(), let anchor = app.anchor,
            let start = attributes(origin, [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]),
            let window = element(start[0]), CFEqual(window, anchor.window)
        else { return .unavailable }
        guard let focused = SkydiveFocusContext.focusedElement(in: origin, batched: start[1]) else {
            // A window can briefly have no field while focus transfers.
            return condition.waitsForEditor ? .pending : .unavailable
        }
        guard let current = role(focused), !current.secure else { return .unavailable }
        if condition.waitsForEditor {
            guard !current.hidden, SkydivePlanPage.Control.editorRoles.contains(current.nativeName) else {
                return .pending
            }
            // The notification may have arrived before this probe. Compare with
            // the pre-click snapshot, not the observer's current focus anchor.
            let name = label(focused, role: current) ?? ""
            return condition.matchesEditor(role: current.nativeName, label: name) ? .ready : .pending
        }

        var nodes = [focused]
        let focusOnly = condition.state == "focused"
        if !focusOnly {
            if let parent = attributes(focused, [kAXParentAttribute]).flatMap({ element($0[0]) }),
                !CFEqual(parent, window), role(parent)?.container == true
            {
                nodes += children(parent)
            }
            nodes += children(window, limit: 32)
        }
        var seen = Set<AXUIElement>()
        var match: AXUIElement?
        var index = 0
        while index < min(nodes.count, 40) {
            let node = nodes[index]
            index += 1
            guard !Task.isCancelled, .now < deadline else { return .unavailable }
            guard seen.insert(node).inserted, let semantic = role(node), !semantic.secure, !semantic.hidden else {
                continue
            }
            if !focusOnly, semantic.container, nodes.count < 40 { nodes += children(node) }
            guard semantic.nativeName == condition.role, let fields = attributes(node, semantic.attributes),
                fields.contains(where: { $0 as? String == condition.label })
            else { continue }
            guard match == nil else { return .pending }
            match = node
        }
        guard let match else { return index < nodes.count ? .unavailable : .pending }
        switch condition.state {
        case nil, "focused": return .ready
        case "empty":
            guard let count = attributes(match, [kAXNumberOfCharactersAttribute])?.first as? Int else {
                return .unavailable
            }
            return count == 0 ? .ready : .pending
        case "selected":
            guard let value = attributes(match, [kAXSelectedAttribute])?.first as? Bool else { return .unavailable }
            return value ? .ready : .pending
        case "checked":
            guard ["checkbox", "radiobutton"].contains(condition.role),
                let value = attributes(match, [kAXValueAttribute])?.first as? Int
            else { return .unavailable }
            return value == 1 ? .ready : .pending
        case "expanded", "collapsed":
            guard let value = attributes(match, [kAXExpandedAttribute])?.first as? Bool else { return .unavailable }
            return value == (condition.state == "expanded") ? .ready : .pending
        default: return .unavailable
        }
    }
}

extension SkydivePlanPage {
    /// Only learn timing from a prediction independently confirmed by MCP.
    func verifiedWait(_ condition: SkydivePlanWait?, elapsed: Int?) -> Int? {
        guard let condition, satisfies(condition) else { return nil }
        return elapsed
    }
}
