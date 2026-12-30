import AppKit
import Carbon.HIToolbox

/// A short-lived handle to the exact editor that received the dictation.
/// The caller cannot substitute a new destination or request arbitrary document text.
@MainActor
package struct DictationEditor {
    package struct Placement: Sendable {
        package let anchor: CGRect?
        package let canReplace: Bool
        package var targetPID: pid_t? = nil
        package var canUndo: Bool = false
    }

    package enum Result {
        case changed, stale, unsupported, uncertain
        /// The paste shortcut was posted to an editor without readback.
        /// An undo must separately verify the entire revised draft before writing.
        case pasteSent
        /// The draft matches, but a reverse edit would require a verified end caret.
        case changedWithoutEndCaret
    }

    package let locate: @MainActor (_ expected: String, _ revised: String) async -> Placement?
    package let replace: @MainActor (_ expected: String, _ revised: String) async -> Result
    /// Native editors can verify the inserted draft directly.
    package var confirmsDraft: @MainActor (String) async -> Bool = { _ in false }
    /// UTF-16 ranges relative to the current dictation, mapped to AppKit screen coordinates.
    /// An omitted ID means the word could not be located safely.
    package var highlightBounds: @MainActor (_ expected: String, _ ranges: [Int: NSRange]) async -> [Int: CGRect] = {
        _, _ in [:]
    }
    /// Keyboard verification needs input monitoring before the first selection.
    package var usesKeyboardVerification: Bool = false
    /// Check proofreading and the original destination after posting a paste.
    /// This never authorizes replacing an unverified selection.
    package var reviewOwnDraft: (@MainActor () -> Bool)?

    static func local(
        _ view: NSTextView, start: Int, active: @escaping @MainActor (NSTextView) -> Bool
    ) -> Self {
        @MainActor func current(_ expected: String) -> NSTextView? {
            guard active(view), view.isEditable, !(view.delegate is NSSecureTextField),
                !view.isFieldEditor || view.delegate != nil, !IsSecureEventInputEnabled(),
                !view.hasMarkedText(), let storage = view.textStorage,
                let span = Self.span(start: start, text: expected), span.upperBound <= storage.length,
                view.selectedRange() == NSRange(location: span.upperBound, length: 0),
                storage.mutableString.substring(with: span).utf16.elementsEqual(expected.utf16)
            else { return nil }
            return view
        }
        return DictationEditor(
            locate: { expected, _ in
                guard let editor = current(expected) else { return nil }
                let rect = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
                let bounds = editor.window?.convertToScreen(editor.convert(editor.visibleRect, to: nil))
                return Placement(
                    anchor: Self.anchor(field: bounds, text: rect), canReplace: true,
                    targetPID: ProcessInfo.processInfo.processIdentifier, canUndo: true)
            },
            replace: { expected, revised in
                guard !Task.isCancelled, let editor = current(expected),
                    let span = Self.span(start: start, text: expected), !revised.isEmpty
                else { return .stale }
                editor.insertText(revised, replacementRange: span)
                return current(revised) != nil ? .changed : .uncertain
            },
            confirmsDraft: { current($0) != nil },
            highlightBounds: { expected, ranges in
                guard !Task.isCancelled, let editor = current(expected), !editor.isHiddenOrHasHiddenAncestor,
                    let window = editor.window
                else { return [:] }
                let bounds = window.convertToScreen(editor.convert(editor.visibleRect, to: nil))
                let words = Self.highlightRectangles(expected, start: start, ranges: ranges, field: bounds) { range in
                    var actual = NSRange(location: NSNotFound, length: 0)
                    let rect = editor.firstRect(forCharacterRange: range, actualRange: &actual)
                    return actual == range ? rect : nil
                }
                guard !Task.isCancelled, current(expected) != nil, editor.window === window,
                    bounds == window.convertToScreen(editor.convert(editor.visibleRect, to: nil))
                else { return [:] }
                return words
            })
    }

    /// Some accessibility providers report a whole row, a caret or only the first line
    /// for any requested range. Verify both glyph edges before drawing a passive highlight.
    nonisolated static func highlightRectangles(
        _ text: String, start: Int, ranges: [Int: NSRange], field: CGRect, bounds: (NSRange) -> CGRect?
    ) -> [Int: CGRect] {
        guard let span = span(start: start, text: text), !field.isNull, !field.isInfinite,
            field.width.isFinite, field.height.isFinite, !field.isEmpty
        else { return [:] }
        func box(_ range: NSRange) -> CGRect? {
            guard !Task.isCancelled, let rect = bounds(range), !rect.isEmpty, rect.width >= 1, rect.height > 1,
                rect.width < field.width - 1, field.insetBy(dx: -1, dy: -1).contains(rect)
            else { return nil }
            let clipped = field.intersection(rect)
            return clipped.width >= 1 && clipped.height > 1 ? clipped : nil
        }
        var words: [Int: CGRect] = [:]
        for (id, offset) in ranges.sorted(by: { $0.value.location < $1.value.location }) {
            guard !Task.isCancelled else { return [:] }
            guard offset.location >= 0, offset.length > 0, offset.location <= span.length - offset.length,
                let range = Range(offset, in: text), range.lowerBound.samePosition(in: text) != nil,
                range.upperBound.samePosition(in: text) != nil,
                let first = text[range].first, let last = text[range].last,
                !first.isWhitespace, !last.isWhitespace, !text[range].contains(where: \.isNewline)
            else { continue }
            let word = NSRange(location: start + offset.location, length: offset.length)
            guard let rect = box(word) else { continue }
            if word.length == first.utf16.count {
                // A one-point insertion caret is not evidence of a glyph.
                guard rect.width > 1, rect.width <= rect.height * 1.5 else { continue }
            } else {
                let tail = word.upperBound - last.utf16.count
                guard let left = box(NSRange(location: word.location, length: first.utf16.count)),
                    let right = box(NSRange(location: tail, length: last.utf16.count)),
                    left.width <= left.height * 1.5, right.width <= right.height * 1.5,
                    left.midX < right.midX, left.maxX <= right.minX + 1,
                    abs(left.minX - rect.minX) <= 1, abs(right.maxX - rect.maxX) <= 1,
                    [left, right].allSatisfy({ abs($0.minY - rect.minY) <= 1 && abs($0.maxY - rect.maxY) <= 1 })
                else { continue }
            }
            words[id] = rect
        }
        return nonoverlapping(words)
    }

    // If distinct suggestions lead to the same pixels, neither location is reliable.
    nonisolated static func nonoverlapping(_ words: [Int: CGRect]) -> [Int: CGRect] {
        return words.filter { id, rect in
            !words.contains { $0.key != id && rect.intersection($0.value).width > 1 }
        }
    }

    nonisolated static func span(start: Int, text: String) -> NSRange? {
        let length = text.utf16.count
        guard start >= 0, length > 0, start <= Int.max - length else { return nil }
        return NSRange(location: start, length: length)
    }

    nonisolated static func anchor(field: CGRect?, text: CGRect?) -> CGRect? {
        func usable(_ rect: CGRect?) -> CGRect? {
            guard let rect, rect.origin.x.isFinite, rect.origin.y.isFinite, rect.height > 0,
                rect.height.isFinite, rect.width.isFinite, rect.width >= 0
            else { return nil }
            return rect
        }
        let box = usable(field)
        guard let line = usable(text) else { return box }
        // A compact composer stays clear of the strip. In a tall document use the line.
        if let box, box.height <= 180, box.insetBy(dx: -2, dy: -2).contains(line.origin) {
            return CGRect(x: line.minX, y: box.minY, width: line.width, height: box.height)
        }
        return line
    }
}
