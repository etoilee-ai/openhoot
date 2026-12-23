import AppKit
import Carbon.HIToolbox

extension AXUIElement {
    func dictationBounds(_ range: NSRange) -> CGRect? {
        var span = CFRange(location: range.location, length: range.length)
        var result: CFTypeRef?
        var rect = CGRect.zero
        guard let value = AXValueCreate(.cfRange, &span),
            AXUIElementCopyParameterizedAttributeValue(
                self, kAXBoundsForRangeParameterizedAttribute as CFString, value, &result) == .success,
            let result, CFGetTypeID(result) == AXValueGetTypeID(),
            AXValueGetValue(result as! AXValue, .cgRect, &rect)
        else { return nil }
        return rect
    }

    /// Some rich editors expose glyph bounds only on their static text children.
    /// Spend one time budget across both passes. Keep completed words, then let
    /// PasteVerification recheck the draft, focus, caret and frame before drawing.
    func dictationHighlights(
        _ text: String, start: Int, ranges: [Int: NSRange], frame: CGRect
    ) -> [Int: CGRect] {
        let deadline = ContinuousClock.now + .milliseconds(150)
        func allowed() -> Bool {
            !Task.isCancelled && ContinuousClock.now < deadline && !IsSecureEventInputEnabled()
        }
        let direct = DictationEditor.highlightRectangles(text, start: start, ranges: ranges, field: frame) {
            allowed() ? self.dictationBounds($0) : nil
        }
        let missing = ranges.filter { direct[$0.key] == nil }
        guard !missing.isEmpty, let draft = DictationEditor.span(start: start, text: text),
            let runs = textRuns(containing: draft, allowed: allowed)
        else { return direct }
        let source = text as NSString
        // A renderer can fail a single AX read while the rest of the batch is
        // valid. Allow one retry in this budget, never on a mismatched value.
        var retried = false
        func readLeaf<Value>(_ read: () -> Value?) -> Value? {
            guard allowed() else { return nil }
            if let value = read() { return value }
            guard !retried, allowed() else { return nil }
            retried = true
            return read()
        }
        let child = DictationEditor.highlightRectangles(text, start: start, ranges: missing, field: frame) { word in
            guard allowed(), let (leaf, local) = runs.locate(word) else { return nil }
            let relative = NSRange(location: word.location - start, length: word.length)
            let range = CFRange(location: local.location, length: local.length)
            guard let read = readLeaf({ leaf.string(in: range) }),
                read.utf16.elementsEqual(source.substring(with: relative).utf16)
            else { return nil }
            return readLeaf { leaf.dictationBounds(local) }
        }
        return DictationEditor.nonoverlapping(direct.merging(child) { first, _ in first })
    }

    /// Markers provide offsets without reading a field value. In Chromium the
    /// number of characters on a static text leaf can be zero even for a long run.
    private func textRuns(containing draft: NSRange, allowed: () -> Bool) -> DictationTextRuns<AXUIElement>? {
        var pid: pid_t = 0
        guard allowed(), AXUIElementGetPid(self, &pid) == .success, pid > 0,
            let count = attributeValues([kAXNumberOfCharactersAttribute], timeout: 0.03)?.first as? Int,
            draft.upperBound <= count, allowed(), let whole = textMarkers(),
            allowed(), let length = markerLength(whole), length == count
        else { return nil }
        let first = AXTextMarkerRangeCopyStartMarker(whole)
        var runs = [(AXUIElement, NSRange)]()
        var remaining = 24
        func visit(_ parent: AXUIElement, depth: Int) -> Bool {
            var children: CFArray?
            guard depth < 5, remaining > 0, allowed(),
                AXUIElementCopyAttributeValues(
                    parent, kAXChildrenAttribute as CFString, 0, remaining + 1, &children) == .success,
                let values = children as? [AnyObject], !values.isEmpty, values.count <= remaining
            else { return false }
            remaining -= values.count
            for item in values {
                guard allowed(), CFGetTypeID(item) == AXUIElementGetTypeID() else { return false }
                let node = item as! AXUIElement
                var owner: pid_t = 0
                // A renderer may stall for a frame or two. Only the temporary leaf
                // handles get extra time. Keep the editor's write timeout unchanged.
                guard AXUIElementGetPid(node, &owner) == .success, owner == pid,
                    let role = node.attributeValues([kAXRoleAttribute], timeout: 0.06)?.first as? String
                else { return false }
                if role == kAXGroupRole {
                    guard visit(node, depth: depth + 1) else { return false }
                    continue
                }
                guard role == kAXStaticTextRole, allowed(), let part = node.textMarkers() else { return false }
                let origin = AXTextMarkerRangeCopyStartMarker(part)
                let prefix = AXTextMarkerRangeCreate(nil, first, origin)
                guard allowed(), let offset = self.markerLength(prefix),
                    allowed(), let size = node.markerLength(part)
                else { return false }
                runs.append((node, NSRange(location: offset, length: size)))
            }
            return true
        }
        guard visit(self, depth: 0) else { return nil }
        return DictationTextRuns(length: count, runs: runs)
    }

    private func textMarkers() -> AXTextMarkerRange? {
        var result: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                self, kAXTextMarkerRangeForUIElementParameterizedAttribute as CFString, self, &result) == .success,
            let result, CFGetTypeID(result) == AXTextMarkerRangeGetTypeID()
        else { return nil }
        return (result as! AXTextMarkerRange)
    }

    private func markerLength(_ range: AXTextMarkerRange) -> Int? {
        var result: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                self, kAXLengthForTextMarkerRangeParameterizedAttribute as CFString, range, &result) == .success
        else { return nil }
        return result as? Int
    }
}

/// Require an exact partition of the field's UTF-16 offsets. A missing paragraph
/// separator, overlapping leaf or word split between leaves is ambiguous.
struct DictationTextRuns<Element> {
    private let runs: [(Element, NSRange)]

    init?(length: Int, runs: [(Element, NSRange)]) {
        var end = 0
        for (_, span) in runs {
            guard span.location == end, span.length > 0, span.length <= length - end else { return nil }
            end += span.length
        }
        guard end == length, end > 0 else { return nil }
        self.runs = runs
    }

    func locate(_ word: NSRange) -> (Element, NSRange)? {
        guard word.location >= 0, word.length > 0,
            let (element, span) = runs.first(where: {
                $0.1.location <= word.location && word.length <= $0.1.upperBound - word.location
            })
        else { return nil }
        return (element, NSRange(location: word.location - span.location, length: word.length))
    }
}
