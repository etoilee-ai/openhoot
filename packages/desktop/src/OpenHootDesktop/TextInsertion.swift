import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Voice Assistant writes directly to the original control. Ordinary dictation uses
/// the receiving app's paste support for browser and Electron editors.
@MainActor
package enum TextInsertion {
    package enum Outcome: Equatable {
        case inserted(app: String)
        /// The paste may have landed. Never retry or count it as a confirmed delivery.
        case unconfirmedPaste(concealed: Bool)
        case copied
        /// A sensitive, unsupported or unverified destination. Keep this copy out of History.
        case copiedPrivately
        /// The pasteboard did not retain the words. Keep the privacy decision even on failure.
        case copyFailed(concealed: Bool)

        package var deliveryConfirmed: Bool {
            switch self {
            case .inserted, .copied, .copiedPrivately: true
            case .unconfirmedPaste, .copyFailed: false
            }
        }

        package var concealed: Bool {
            self == .copiedPrivately || self == .copyFailed(concealed: true)
                || self == .unconfirmedPaste(concealed: true)
        }
    }

    struct Inspection: Sendable {
        let privacy: FieldPrivacy
        var isWebArea = false
    }

    /// Bind the element synchronously. Slow role checks and delivery run on this actor.
    actor FocusedField {
        nonisolated let pid: pid_t?
        private let original: AXUIElement?
        private let windowPaste: Task<WindowPasteTarget?, Never>?
        private let read: @Sendable (pid_t) -> AXUIElement?
        private let classify: @Sendable (AXUIElement?) -> Inspection
        private let secure: Bool
        // A child resolved during a browser retry is only a source of screen context.
        private var screenControl: AXUIElement?
        private(set) lazy var inspection = secure ? Inspection(privacy: .sensitive) : classify(original)
        var privacy: FieldPrivacy { inspection.privacy }

        init(
            pid: pid_t?, secure: Bool, capture: WindowPasteTarget.Read? = nil,
            initial: @Sendable (pid_t) -> AXUIElement? = focusedElement(of:),
            read: @escaping @Sendable (pid_t) -> AXUIElement? = focusedElement(of:),
            classify: @escaping @Sendable (AXUIElement?) -> Inspection = inspect
        ) {
            self.pid = pid
            self.read = read
            self.classify = classify
            self.secure = secure
            guard !secure, let pid, pid > 0 else {
                original = nil
                windowPaste = nil
                return
            }
            guard let capture else {
                original = initial(pid)
                windowPaste = nil
                return
            }
            switch WindowPasteTarget.focus(pid, timeout: 0.03, read: capture) {
            case .control(let element):
                AXUIElementSetMessagingTimeout(element, AppElements.messagingTimeout)
                original = element
                windowPaste = nil
            case .window(let window) where pid != getpid():
                // Keep the field unknown. The menu scan must not delay microphone startup.
                original = nil
                let target = WindowPasteTarget(pid: pid, window: window, read: capture)
                windowPaste = Task.detached { await target.stillCurrent() ? target : nil }
            default:
                original = nil
                windowPaste = nil
            }
        }

        func windowPasteStillCurrent(for check: DictationPaste.Check = .destination) async -> Bool {
            guard privacy == .unknown, let target = await windowPaste?.value else { return false }
            return await target.stillCurrent(for: check)
        }

        func stillCurrent(accepting accepts: @Sendable (AXUIElement) -> Bool = { _ in true }) -> Bool {
            guard privacy == .standard, let original else { return false }
            return matches(original, accepting: accepts)
        }

        private func matches(_ expected: AXUIElement, accepting accepts: (AXUIElement) -> Bool) -> Bool {
            guard let pid, let current = read(pid), CFEqual(expected, current), accepts(current),
                classify(current).privacy == .standard,
                // Reading accessibility attributes can itself be slow.
                let latest = read(pid)
            else { return false }
            return CFEqual(expected, latest)
        }

        /// Only a descendant of the original page can settle a browser read. Recheck its
        /// parent page before each send, even when the browser reuses the focused control.
        func screenStillCurrent(webArea: @Sendable (AXUIElement, AXUIElement) -> AXUIElement?) -> Bool {
            guard inspection.isWebArea else { return stillCurrent() }
            guard let pid, let original, let candidate = screenControl ?? read(pid),
                !CFEqual(candidate, original),
                matches(
                    candidate,
                    accepting: { element in
                        guard let page = webArea(element, original) else { return false }
                        return CFEqual(original, page)
                    })
            else { return false }
            screenControl = candidate
            return true
        }

        func readScreen<T: Sendable>(_ body: @Sendable (AXUIElement) -> T?) -> T? {
            guard let source = privacy == .standard ? original : screenControl else { return nil }
            return body(source)
        }

        func replace(
            _ text: String, allowed: @escaping @Sendable () -> Bool,
            write: @Sendable (String, AXUIElement, () -> Bool) -> FieldTyping
        ) -> Bool {
            guard privacy == .standard, let original, allowed() else { return false }
            // Even if focus moves after the last check the write addresses only the original element.
            let result = write(text, original) { self.stillCurrent() && allowed() }
            if case .inserted(exact: true) = result { return true }
            return false
        }
    }

    package static func deliverTask(
        _ text: String, to target: TaskInputTargets.Target, board: NSPasteboard = .general
    ) async -> Outcome? {
        guard target != .cancelled else { return nil }
        guard case .capture(let origin) = target else { return copy(text, to: board, concealed: true) }
        let previous = board.changeCount
        let field = await origin.field.value
        guard board.changeCount == previous else { return .copyFailed(concealed: true) }
        guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
            let pid = origin.pid, field.pid == pid, let app = NSWorkspace.shared.frontmostApplication,
            app.processIdentifier == pid
        else { return copy(text, to: board, concealed: true) }
        let result = await deliver(text, app: app.localizedName ?? "", board: board, ifStill: previous) {
            await field.replace(
                text,
                allowed: {
                    app.isActive && !app.isTerminated && !IsSecureEventInputEnabled() && AXIsProcessTrusted()
                }
            ) { text, element, verified in
                AppElements().insert(text, into: element, when: verified)
            }
        }
        InputDiagnostics.record("type", "app=\(app.bundleIdentifier ?? "-") length=\(text.count) outcome=\(result)")
        return result
    }

    package static func insert(
        _ text: String, privateOrigin: CaptureOrigin?, board: NSPasteboard = .general
    ) async -> Outcome {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication else {
            return copy(text, to: board, concealed: true)
        }
        if app.processIdentifier == getpid() {
            guard privateOrigin == nil else { return copy(text, to: board, concealed: true) }
            return insertHere(text, view: NSApp?.keyWindow?.firstResponder as? NSTextView, board: board)
        }
        guard AXIsProcessTrusted() else { return copy(text, to: board, concealed: true) }
        let count = board.changeCount
        let pid = app.processIdentifier
        let verified: (DictationPaste.Check) async -> Bool
        if let privateOrigin {
            guard privateOrigin.pid == pid else { return copy(text, to: board, concealed: true) }
            let field = await privateOrigin.field.value
            verified = { check in
                guard field.pid == pid else { return false }
                return await field.windowPasteStillCurrent(for: check)
            }
        } else {
            // Dictation targets the editor at delivery. Allow time for slow Electron apps to answer.
            let field = await Task.detached { FocusedField(pid: pid, secure: false) }.value
            verified = { _ in await field.stillCurrent(accepting: DictationPaste.acceptsText) }
        }
        let result = await DictationPaste.send(
            text, to: pid, app: app.localizedName ?? "", board: board, ifStill: count,
            privateOrigin: privateOrigin != nil,
            active: {
                !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
            },
            verified: verified)
        if privateOrigin != nil { return result }
        InputDiagnostics.record(
            "dictation", "app=\(app.bundleIdentifier ?? "-") length=\(text.count) outcome=\(result)")
        return result
    }

    static func deliver(
        _ text: String, app: String, board: NSPasteboard, ifStill count: Int, insert: () async -> Bool
    ) async -> Outcome {
        guard board.changeCount == count else { return .copyFailed(concealed: true) }
        if await insert() { return .inserted(app: app) }
        // A failed or ambiguous write is never retried. Preserve a newer copy made during the check.
        guard board.changeCount == count else { return .copyFailed(concealed: true) }
        return copy(text, to: board, concealed: true)
    }

    package static func copy(
        _ text: String, to board: NSPasteboard = .general, concealed: Bool = false
    ) -> Outcome {
        guard TextPasteboard.copy(text, to: board, concealed: concealed) else {
            return .copyFailed(concealed: concealed)
        }
        return concealed ? .copiedPrivately : .copied
    }

    /// Ordinary dictation can edit our own responder synchronously.
    static func insertHere(_ text: String, view: NSTextView?, board: NSPasteboard) -> Outcome {
        guard let view, view.isEditable, !(view.delegate is NSSecureTextField),
            !view.isFieldEditor || view.delegate != nil
        else { return copy(text, to: board, concealed: true) }
        view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return .inserted(app: NSRunningApplication.current.localizedName ?? "")
    }

    private nonisolated static func focusedElement(of pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        return focusedElement(owner: AXUIElementCreateApplication(pid), pid: pid)
            ?? focusedElement(owner: AXUIElementCreateSystemWide(), pid: pid)
    }

    private nonisolated static func focusedElement(
        owner: AXUIElement, pid: pid_t
    ) -> AXUIElement? {
        guard AXUIElementSetMessagingTimeout(owner, AppElements.messagingTimeout) == .success else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(owner, kAXFocusedUIElementAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let element = value as! AXUIElement
        var ownerPID: pid_t = 0
        guard AXUIElementGetPid(element, &ownerPID) == .success, ownerPID == pid else { return nil }
        AXUIElementSetMessagingTimeout(element, AppElements.messagingTimeout)
        return element
    }

    nonisolated static func inspect(_ element: AXUIElement?) -> Inspection {
        if IsSecureEventInputEnabled() { return Inspection(privacy: .sensitive) }
        guard let element else { return Inspection(privacy: .unknown) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value)
        return inspection(role: string(element, kAXRoleAttribute), subrole: value as? String, status: status)
    }

    nonisolated static func inspection(role: String?, subrole: String?, status: AXError) -> Inspection {
        if subrole == kAXSecureTextFieldSubrole { return Inspection(privacy: .sensitive) }
        // Subrole is optional. An unsupported attribute is distinct from a failed request.
        guard let role, !role.isEmpty, role != kAXUnknownRole,
            status == .noValue || status == .attributeUnsupported || (status == .success && subrole?.isEmpty == false)
        else { return Inspection(privacy: .unknown) }
        if role == "AXWebArea" { return Inspection(privacy: .unknown, isWebArea: true) }
        return Inspection(privacy: .standard)
    }

    private nonisolated static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }
}
