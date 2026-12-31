import AppKit
import Carbon.HIToolbox

/// Locate the insertion point without reading the editor's text or changing its selection.
@MainActor
package final class DictationCaret {
    private let pid: pid_t?
    private let reader: Reader
    private weak var editor: NSTextView?
    private weak var delegate: (any NSTextViewDelegate)?

    package init(origin: CaptureOrigin) {
        pid = origin.pid
        reader = Reader(origin: origin)
        if origin.pid == getpid(), let view = NSApp?.keyWindow?.firstResponder as? NSTextView {
            editor = view
            delegate = view.delegate
        }
    }

    /// Chromium can expose only the page until an assistive app asks it to build its tree.
    package static func prepareFrontmostEditor() {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid > 0, pid != getpid(),
            AXIsProcessTrusted(), !IsSecureEventInputEnabled()
        else { return }
        Task.detached {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, AppElements.messagingTimeout)
            guard await PasteVerification.frontmost(pid) else { return }
            AppElements().expose(app, wait: false)
        }
    }

    package func rect() async -> CGRect? {
        guard let pid, pid > 0, !Task.isCancelled, PasteVerification.frontmost(pid) else { return nil }
        if pid == getpid() {
            guard await reader.stillCurrent(pid), !Task.isCancelled,
                let editor, NSApp.isActive, NSApp.keyWindow?.firstResponder === editor,
                editor.delegate === delegate, !(editor.delegate is NSSecureTextField),
                !editor.isFieldEditor || editor.delegate != nil, editor.isEditable, !editor.hasMarkedText(),
                editor.selectedRanges.count == 1, !IsSecureEventInputEnabled()
            else { return nil }
            let range = editor.selectedRange()
            guard range.length == 0, range.location >= 0, range.location < NSNotFound else { return nil }
            let box = editor.firstRect(forCharacterRange: range, actualRange: nil)
            return Self.visibleRect(box, accessibility: false, screens: NSScreen.screens.map(\.frame))
        }

        guard DictationContextReader.active(pid), let box = await reader.bounds(pid),
            DictationContextReader.active(pid)
        else { return nil }
        return Self.visibleRect(box, accessibility: true, screens: NSScreen.screens.map(\.frame))
    }

    /// Keep slow polling off the capture actor so it can verify saved spellings at release.
    private actor Reader {
        /// Only compare this handle. Query the independently acquired, short-timeout handle.
        private struct Identity: @unchecked Sendable {
            let field: AXUIElement
        }

        private let identity: Task<Identity?, Never>

        init(origin: CaptureOrigin) {
            identity = Task {
                let field = await origin.field.value
                guard field.pid == origin.pid, await field.privacy == .standard else { return nil }
                return await field.readScreen { Identity(field: $0) }
            }
        }

        func stillCurrent(_ pid: pid_t) async -> Bool {
            guard let original = await identity.value else { return false }
            return focused(pid, matching: original) != nil
        }

        func bounds(_ pid: pid_t) async -> CGRect? {
            guard let original = await identity.value, let field = focused(pid, matching: original),
                let box = DictationCaret.externalBounds(field), focused(pid, matching: original) != nil
            else { return nil }
            return box
        }

        private func focused(_ pid: pid_t, matching original: Identity) -> AXUIElement? {
            guard !Task.isCancelled, !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
                let field = TextInsertion.focusedElement(
                    owner: AXUIElementCreateApplication(pid), pid: pid, timeout: 0.03),
                CFEqual(field, original.field), TextInsertion.inspect(field).privacy == .standard
            else { return nil }
            return field
        }
    }

    private nonisolated static func externalBounds(_ field: AXUIElement) -> CGRect? {
        guard !Task.isCancelled, !IsSecureEventInputEnabled(),
            let values = field.attributeValues(
                [
                    kAXRoleAttribute, "AXEditable", kAXEnabledAttribute, kAXSelectedTextRangesAttribute,
                    kAXNumberOfCharactersAttribute, "AXReadOnly",
                ], timeout: 0.04),
            let role = values[0] as? String, values[1] as? Bool != false, values[2] as? Bool != false,
            values[5] as? Bool != true,
            [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"].contains(role)
                || values[1] as? Bool == true,
            let selection = field.selectedTextRange(),
            let box = insertionBounds(
                selection, ranges: (values[3] as? [AnyObject])?.count, count: values[4] as? Int,
                marker: { markerBounds(field) }, emptyLine: { emptyParagraph(field) }, bounds: field.dictationBounds),
            let latest = field.selectedTextRange(), latest.location == selection.location, latest.length == 0
        else { return nil }
        return box
    }

    /// Some rich editors only report the caret through an opaque text marker range.
    private nonisolated static func markerBounds(_ field: AXUIElement) -> CGRect? {
        var result: CFTypeRef?
        var box = CGRect.zero
        guard !Task.isCancelled, !IsSecureEventInputEnabled(),
            let marker = TextInsertion.readFocus(field, "AXSelectedTextMarkerRange", 0.03),
            CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID(),
            AXUIElementCopyParameterizedAttributeValue(
                field, "AXLengthForTextMarkerRange" as CFString, marker, &result) == .success,
            result as? Int == 0, !Task.isCancelled, !IsSecureEventInputEnabled(),
            AXUIElementCopyParameterizedAttributeValue(
                field, "AXBoundsForTextMarkerRange" as CFString, marker, &result) == .success,
            let result, CFGetTypeID(result) == AXValueGetTypeID(),
            AXValueGetValue(result as! AXValue, .cgRect, &box)
        else { return nil }
        return box
    }

    /// An empty rich editor can report a zero-sized caret and a marker covering its
    /// entire field. Its sole empty paragraph still has the bounds of the first line.
    private nonisolated static func emptyParagraph(_ field: AXUIElement) -> (field: CGRect, line: CGRect)? {
        func frame(_ value: AnyObject) -> CGRect? {
            var box = CGRect.zero
            guard CFGetTypeID(value) == AXValueGetTypeID(),
                AXValueGetValue(value as! AXValue, .cgRect, &box)
            else { return nil }
            return box
        }
        guard !Task.isCancelled, !IsSecureEventInputEnabled(),
            let values = field.attributeValues(["AXFrame", kAXChildrenAttribute], timeout: 0.04),
            let editor = frame(values[0]), let children = values[1] as? [AnyObject], children.count == 1,
            CFGetTypeID(children[0]) == AXUIElementGetTypeID(),
            let paragraph = (children[0] as! AXUIElement).attributeValues(
                [kAXRoleAttribute, kAXSubroleAttribute, kAXNumberOfCharactersAttribute, "AXFrame"], timeout: 0.04),
            paragraph[0] as? String == kAXGroupRole, paragraph[1] as? String == "AXEmptyGroup",
            paragraph[2] as? Int == 0, let line = frame(paragraph[3])
        else { return nil }
        return (editor, line)
    }

    nonisolated static func insertionBounds(
        _ selection: CFRange, ranges: Int?, count: Int?, marker: () -> CGRect? = { nil },
        emptyLine: () -> (field: CGRect, line: CGRect)? = { nil }, bounds: (NSRange) -> CGRect?
    ) -> CGRect? {
        guard selection.length == 0, selection.location >= 0, selection.location < NSNotFound,
            ranges == nil || ranges == 1, selection.location <= (count ?? NSNotFound)
        else { return nil }
        if let box = bounds(NSRange(location: selection.location, length: 0)), usable(box) { return box }
        if let box = marker(), usable(box) { return box }
        // An empty rich-text paragraph can expose a single newline but no collapsed range.
        guard selection.location == 0, count == 0 || count == 1 else { return nil }
        if count == 1, let line = bounds(NSRange(location: 0, length: 1)), usable(line), line.width <= 1 {
            return line
        }
        guard let (field, line) = emptyLine(), !field.isInfinite, !line.isEmpty,
            field.contains(line), line.width > 0, line.height > 0
        else { return nil }
        return CGRect(x: line.minX, y: line.minY, width: 1, height: line.height)
    }

    private nonisolated static func usable(_ rect: CGRect) -> Bool {
        !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.height.isFinite
            && rect.size.height > 0 && rect.size.width >= 0 && rect.size.width <= rect.size.height
    }

    nonisolated static func visibleRect(_ box: CGRect, accessibility: Bool, screens: [CGRect]) -> CGRect? {
        guard let primary = screens.first, usable(box) else { return nil }
        // AX starts at the primary display's top left, even for displays above it or to its left.
        let rect = CGRect(
            x: box.minX, y: accessibility ? primary.maxY - box.maxY : box.minY,
            width: max(box.width, 1), height: box.height)
        return screens.contains(where: { $0.intersects(rect) }) ? rect : nil
    }
}
