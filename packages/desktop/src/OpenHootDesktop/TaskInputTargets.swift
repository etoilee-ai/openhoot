import AppKit
import Carbon.HIToolbox

/// Only a confirmed ordinary field permits retaining dictation.
package enum FieldPrivacy: Sendable {
    case standard, sensitive, unknown

    package var requiresPrivateDictation: Bool { self != .standard }
}

/// Bind focus before a permission prompt or delayed shortcut can move it.
package struct CaptureOrigin: Sendable, Equatable {
    package let pid: pid_t?
    let field: Task<TextInsertion.FocusedField, Never>

    package var privacy: FieldPrivacy {
        get async { await field.value.privacy }
    }

    @MainActor
    package static func current(
        pid: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        secure: Bool = IsSecureEventInputEnabled()
    ) -> Self {
        let trusted = AXIsProcessTrusted()
        return capture(pid: pid, secure: secure) { element, names, timeout in
            trusted ? element.attributeValues(names, timeout: timeout) : nil
        }
    }

    @MainActor
    static func capture(
        pid: pid_t?, secure: Bool, read: @Sendable (AXUIElement, [String], Float) -> [AnyObject]?
    ) -> Self {
        // Keep the original shortcut-time query for Voice Assistant. A missing control
        // remains unknown even if an editor gains focus during recognition.
        let field = TextInsertion.FocusedField(
            pid: pid, secure: secure,
            initial: { pid in
                let app = AXUIElementCreateApplication(pid)
                guard let value = read(app, [kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute], 0.03)?.first,
                    CFGetTypeID(value) == AXUIElementGetTypeID()
                else { return nil }
                let element = value as! AXUIElement
                var owner: pid_t = 0
                guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
                AXUIElementSetMessagingTimeout(element, AppElements.messagingTimeout)
                return element
            })
        return Self(
            pid: pid,
            field: Task.detached {
                _ = await field.inspection
                return field
            })
    }
}

/// Bind the local foreground process to the helper's request ID. Another client's wake
/// or a late acknowledgment must never inherit the newest capture's destination.
package struct TaskInputTargets {
    package enum Target: Equatable {
        case capture(CaptureOrigin)
        case privateCopy
        case cancelled
    }

    // An app can begin another capture before the helper acknowledges the first.
    private var starting: [(id: String, target: Target)] = []
    private var requests: [String: Target] = [:]

    package init() {}

    package mutating func begin(captureID: String, origin: CaptureOrigin) {
        starting.append((captureID, .capture(origin)))
        // A refused start has no wake. Bound the outstanding list just like the recent wakes.
        if starting.count > 16 { starting.removeFirst() }
    }

    package mutating func acknowledge(captureID: String?, wakeID: String, pending: [String]) {
        let active = Set(pending)
        requests = requests.filter { $0.key == wakeID || active.contains($0.key) }
        guard let index = starting.firstIndex(where: { $0.id == captureID }) else { return }
        requests[wakeID] = starting.remove(at: index).target
    }

    package mutating func cancel(captureID: String, wakeID: String?) {
        if let index = starting.firstIndex(where: { $0.id == captureID }) {
            starting[index].target = .cancelled
        }
        if let wakeID { requests[wakeID] = .cancelled }
    }

    package mutating func take(_ wakeID: String) -> Target {
        requests.removeValue(forKey: wakeID) ?? .privateCopy
    }

    package mutating func finish(_ wakeID: String) {
        requests.removeValue(forKey: wakeID)
    }
}
