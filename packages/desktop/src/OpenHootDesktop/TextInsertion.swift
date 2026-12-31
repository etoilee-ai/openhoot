import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OpenHootInterface

/// Voice Assistant stays with the original control. Ordinary dictation follows keyboard focus.
@MainActor
package enum TextInsertion {
    package enum Outcome: Equatable {
        case inserted(app: String, concealed: Bool = false)
        /// The shortcut was posted. The editor decides whether to handle it.
        case pasteSent(concealed: Bool)
        /// The paste may have landed. Never retry or count it as a confirmed delivery.
        case unconfirmedPaste(concealed: Bool)
        case copied
        /// A sensitive, unsupported or unverified destination. Keep this copy out of History.
        case copiedPrivately
        /// The pasteboard did not retain the words. Keep the privacy decision even on failure.
        case copyFailed(concealed: Bool)

        package var countsAsDelivery: Bool {
            switch self {
            case .inserted, .pasteSent, .copied, .copiedPrivately: true
            case .unconfirmedPaste, .copyFailed: false
            }
        }

        package var concealed: Bool {
            switch self {
            case .inserted(_, let concealed), .pasteSent(let concealed), .unconfirmedPaste(let concealed),
                .copyFailed(let concealed):
                concealed
            case .copied: false
            case .copiedPrivately: true
            }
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
        private let read: @Sendable (pid_t) -> AXUIElement?
        private let classify: @Sendable (AXUIElement?) -> Inspection
        private let secure: Bool
        // A child resolved during a browser retry is only a source of screen context.
        private var screenControl: AXUIElement?
        private(set) lazy var inspection = secure ? Inspection(privacy: .sensitive) : classify(original)
        var privacy: FieldPrivacy { inspection.privacy }

        init(
            pid: pid_t?, secure: Bool,
            initial: @Sendable (pid_t) -> AXUIElement? = focusedElement(of:),
            read: @escaping @Sendable (pid_t) -> AXUIElement? = focusedElement(of:),
            classify: @escaping @Sendable (AXUIElement?) -> Inspection = inspect
        ) {
            self.pid = pid
            self.read = read
            self.classify = classify
            self.secure = secure
            original = secure ? nil : pid.flatMap { $0 > 0 ? initial($0) : nil }
        }

        enum FocusCheck { case current, unavailable, rejected }

        func stillCurrent() -> Bool { checkFocus() == .current }

        /// A missing AX reply is never permission to read or paste. A context scan
        /// may discard its results and try to verify the original field again.
        func checkFocus() -> FocusCheck {
            guard privacy == .standard, let original else { return .rejected }
            return matches(original, accepting: { _ in true })
        }

        /// Check the original focus even when no AX child is exposed. This is only an
        /// identity check. The caller must authorize dictionary access and pasting separately.
        func sameWindowFocus(allowUnknown: Bool) -> Bool {
            if privacy == .standard { return !allowUnknown && stillCurrent() }
            guard privacy == .unknown, allowUnknown, let pid, !IsSecureEventInputEnabled() else { return false }
            let current = read(pid)
            return original == current && classify(current).privacy != .sensitive
        }

        private func matches(_ expected: AXUIElement, accepting accepts: (AXUIElement) -> Bool) -> FocusCheck {
            guard let pid else { return .rejected }
            guard let current = read(pid) else { return .unavailable }
            guard CFEqual(expected, current), accepts(current) else { return .rejected }
            let checked = classify(current)
            switch checked.privacy {
            case .sensitive: return .rejected
            case .unknown: return checked.isWebArea ? .rejected : .unavailable
            case .standard: break
            }
            // Reading accessibility attributes can itself be slow.
            guard let latest = read(pid) else { return .unavailable }
            return CFEqual(expected, latest) ? .current : .rejected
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
                    }) == .current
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
        ) -> FieldTyping {
            guard privacy == .standard, let original, allowed() else { return .unsupported }
            // Even if focus moves after the last check the write addresses only the original element.
            return write(text, original) { self.stillCurrent() && allowed() }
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
        let allowed: @Sendable () -> Bool = {
            app.isActive && !app.isTerminated && !IsSecureEventInputEnabled() && AXIsProcessTrusted()
        }
        let result = await deliver(
            text, app: app.localizedName ?? "", board: board, ifStill: previous,
            paste: {
                let check = PasteVerification()
                return await DictationPaste.sendTask(
                    text, board: board, field: field,
                    current: { await check.inspect($0, browser: true, sensitive: false) },
                    post: { pid in allowed() ? await DictationSelectionKeys.paste(pid: pid) : false },
                    confirmed: { await check.confirmed(text) })
            },
            insert: {
                await field.replace(text, allowed: allowed) { text, element, verified in
                    AppElements().insert(text, into: element, when: verified)
                }
            })
        InputDiagnostics.record("type", "app=\(app.bundleIdentifier ?? "-") length=\(text.count) outcome=\(result)")
        return result
    }

    /// Only ordinary dictation follows the current keyboard focus. Privacy affects
    /// storage and reporting, never which application receives the paste shortcut.
    package static func insert(
        _ text: String, sensitive: Bool, review: Bool, ownDraftPID: pid_t? = nil,
        inline: InlineDictation? = nil, stillCurrent: (@MainActor () async -> Bool)? = nil
    ) async -> (outcome: Outcome, editor: DictationEditor?, bundleID: String?) {
        let board = NSPasteboard.general
        if let result = await inline?.finish(text, review: review, board: board) { return result }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            if let stillCurrent, !(await stillCurrent()) {
                return (copy(text, to: board, concealed: true), nil, nil)
            }
            let view = NSApp?.keyWindow?.firstResponder as? NSTextView
            let start = view?.selectedRange().location
            let outcome = insertHere(text, view: view, board: board, sensitive: sensitive)
            guard !outcome.concealed, case .inserted = outcome else { return (outcome, nil, nil) }
            let bundleID = NSRunningApplication.current.bundleIdentifier
            guard review, let view, let start else { return (outcome, nil, bundleID) }
            return (
                outcome,
                .local(view, start: start) { NSApp?.isActive == true && NSApp?.keyWindow?.firstResponder === $0 },
                bundleID
            )
        }
        guard AXIsProcessTrusted() else { return (copy(text, to: board, concealed: true), nil, nil) }
        let check = review && !sensitive ? PasteVerification() : nil
        var ownDraft: DictationKeyboardDraft?
        let (result, bundleID) = await DictationPaste.send(
            text, board: board, sensitive: sensitive, review: check, stillCurrent: stillCurrent
        ) {
            guard let ownDraftPID, AppPreferences.proofreadingEnabled() else { return }
            ownDraft = DictationKeyboardDraft(pid: ownDraftPID)
        }
        if !result.concealed {
            InputDiagnostics.record("dictation", "length=\(text.count) outcome=\(result)")
        }
        guard case .pasteSent = result else { return (result, nil, nil) }
        let editor = result.concealed ? nil : check.map(DictationEditor.external)
        if let ownDraft {
            if !result.concealed, Bundle.main.bundleIdentifier == DesktopLaunch.previewBundleID {
                ownDraft.reportFailure = { InputDiagnostics.record("review", "step=\($0)") }
            }
            let preferred = await check?.pasteVerified == true ? editor : nil
            return (
                result, ownDraft.afterPaste(text, preferred: preferred, check: check, deferReadback: result.concealed),
                bundleID
            )
        }
        return (result, editor, bundleID)
    }

    static func deliver(
        _ text: String, app: String, board: NSPasteboard, ifStill count: Int,
        paste: () async -> Outcome, insert: () async -> FieldTyping
    ) async -> Outcome {
        guard board.changeCount == count else { return .copyFailed(concealed: true) }
        let result = await insert()
        if case .inserted(exact: true) = result { return .inserted(app: app) }
        guard board.changeCount == count else { return .copyFailed(concealed: true) }
        if case .requiresPaste = result { return await paste() }
        // An attempted AX write can take effect late. Never follow it with a second write.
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
    static func insertHere(
        _ text: String, view: NSTextView?, board: NSPasteboard, sensitive: Bool,
        secure: Bool = IsSecureEventInputEnabled()
    ) -> Outcome {
        guard let view, view.isEditable, !(view.delegate is NSSecureTextField),
            !view.isFieldEditor || view.delegate != nil
        else { return copy(text, to: board, concealed: true) }
        view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return .inserted(app: NSRunningApplication.current.localizedName ?? "", concealed: sensitive || secure)
    }

    private nonisolated static func focusedElement(of pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        return focusedElement(owner: AXUIElementCreateApplication(pid), pid: pid)
            ?? focusedElement(owner: AXUIElementCreateSystemWide(), pid: pid)
    }

    nonisolated static func readFocus(_ owner: AXUIElement, _ name: String, _ timeout: Float) -> AnyObject? {
        guard AXUIElementSetMessagingTimeout(owner, timeout) == .success else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(owner, name as CFString, &value) == .success else { return nil }
        return value
    }

    nonisolated static func focusedElement(
        owner: AXUIElement, pid: pid_t, timeout: Float = AppElements.messagingTimeout,
        read: @Sendable (AXUIElement, String, Float) -> AnyObject? = readFocus
    ) -> AXUIElement? {
        guard let value = read(owner, kAXFocusedUIElementAttribute, timeout),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let element = value as! AXUIElement
        var ownerPID: pid_t = 0
        guard AXUIElementGetPid(element, &ownerPID) == .success, ownerPID == pid else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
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
