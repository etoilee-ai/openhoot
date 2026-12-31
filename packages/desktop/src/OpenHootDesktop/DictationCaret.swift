import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Where the caret of the focused text field is, so the words being spoken can show beside it.
/// Only positions and the length of the text are read, never the text.
package struct DictationCaret: Equatable, Sendable {
    /// In AppKit's coordinates.
    package let frame: CGRect
    /// The whole text field, when it tells.
    package let field: CGRect?
    /// Nothing follows the caret.
    package let atEnd: Bool

    package init(frame: CGRect, field: CGRect?, atEnd: Bool) {
        self.frame = frame
        self.field = field
        self.atEnd = atEnd
    }

    /// The caret of the field with the keyboard now. Nil for password fields, fields OpenHoot cannot
    /// identify, a selection, and apps that do not tell where their caret is.
    @MainActor
    package static func read() async -> DictationCaret? {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        guard app.processIdentifier != getpid() else { return read(NSApp?.keyWindow?.firstResponder as? NSTextView) }
        guard AXIsProcessTrusted(), let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let caret = await reader.caret(pid: app.processIdentifier, top: top)
        guard NSWorkspace.shared.frontmostApplication == app, !IsSecureEventInputEnabled() else { return nil }
        return caret
    }

    /// A field in OpenHoot's own windows.
    @MainActor
    static func read(_ view: NSTextView?) -> DictationCaret? {
        guard let view, view.isEditable, !(view.delegate is NSSecureTextField), let window = view.window,
            let length = view.textStorage?.length
        else { return nil }
        let selection = view.selectedRange()
        guard selection.length == 0,
            let frame = frame(
                at: selection.location, bounds: { view.firstRect(forCharacterRange: $0, actualRange: nil) })
        else { return nil }
        let field = window.convertToScreen(view.convert(view.visibleRect, to: nil))
        return caret(frame, in: field, atEnd: selection.location == length)
    }

    private static let reader = Reader()

    /// Other apps can answer slowly, so they are asked away from the main thread.
    private actor Reader {
        private static let timeout: Float = 0.03
        private static let roles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

        func caret(pid: pid_t, top: CGFloat) -> DictationCaret? {
            guard
                let field = TextInsertion.focusedElement(
                    owner: AXUIElementCreateApplication(pid), pid: pid, timeout: Self.timeout)
                    ?? TextInsertion.focusedElement(
                        owner: AXUIElementCreateSystemWide(), pid: pid, timeout: Self.timeout),
                TextInsertion.inspect(field).privacy == .standard,
                let values = field.attributeValues(
                    [kAXRoleAttribute, kAXNumberOfCharactersAttribute, kAXPositionAttribute, kAXSizeAttribute],
                    timeout: Self.timeout),
                let role = values[0] as? String, Self.roles.contains(role),
                let selection = field.selectedTextRange(), selection.length == 0,
                let frame = DictationCaret.frame(at: selection.location, bounds: field.dictationBounds)
            else { return nil }
            func flipped(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
            }
            return DictationCaret.caret(
                flipped(frame), in: Self.frame(values[2], values[3]).map(flipped),
                atEnd: values[1] as? Int == selection.location)
        }

        private static func frame(_ position: AnyObject, _ size: AnyObject) -> CGRect? {
            var frame = CGRect.zero
            guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
                AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
                AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
            else { return nil }
            return frame
        }
    }

    /// The caret's place from the bounds a field gives for a range. Many fields answer an empty range
    /// with nothing, a whole row or a corner of the screen; the right edge of the letter before the
    /// caret then says the same.
    static func frame(at location: Int, bounds: (NSRange) -> CGRect?) -> CGRect? {
        guard location >= 0, location != NSNotFound else { return nil }
        func usable(_ rect: CGRect) -> Bool {
            rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && (6...100).contains(rect.height)
        }
        if let caret = bounds(NSRange(location: location, length: 0)), usable(caret), (0...4).contains(caret.width) {
            return caret
        }
        guard location > 0, let letter = bounds(NSRange(location: location - 1, length: 1)), usable(letter),
            letter.width >= 1, letter.width <= letter.height * 2
        else { return nil }
        return CGRect(x: letter.maxX, y: letter.minY, width: 1, height: letter.height)
    }

    /// A caret scrolled out of its field is not on screen.
    static func caret(_ frame: CGRect, in field: CGRect?, atEnd: Bool) -> DictationCaret? {
        if let field, !field.insetBy(dx: -4, dy: -4).contains(CGPoint(x: frame.midX, y: frame.midY)) { return nil }
        return DictationCaret(frame: frame, field: field, atEnd: atEnd)
    }
}
