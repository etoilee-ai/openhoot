import Foundation
import OpenHootContracts

/// The review is relative to one immutable, already delivered transcript. Punctuation,
/// deletions and other edits outside the displayed replacements never enter the result.
package struct DictationCorrections: Sendable {
    package struct Change: Identifiable, Equatable, Sendable {
        package let id: Int
        package let original: String
        package let replacement: String
        fileprivate let range: Range<String.Index>
    }

    package let original: String
    package private(set) var changes: [Change] = []

    package mutating func exclude(_ id: Int) {
        changes.removeAll { $0.id == id }
    }

    /// UTF-16 offsets within the exact inserted or revised draft. Keep IDs stable
    /// across exclusions, repeated words and replacements of different lengths.
    package func wordRanges(applied: Bool) -> [Int: NSRange] {
        var ranges: [Int: NSRange] = [:]
        var offset = 0
        for change in changes {
            let source = NSRange(change.range, in: original)
            if applied {
                let length = change.replacement.utf16.count
                ranges[change.id] = NSRange(location: source.location + offset, length: length)
                offset += length - source.length
            } else {
                ranges[change.id] = source
            }
        }
        return ranges
    }

    package var revised: String {
        var result = ""
        var start = original.startIndex
        for change in changes {
            result += original[start..<change.range.lowerBound]
            result += change.replacement
            start = change.range.upperBound
        }
        return result + original[start...]
    }

    /// Accept only precise, non-overlapping replacements in the single delivered draft.
    /// Never treat a model's full answer as editable text or as a command.
    package init?(original: String, edits: [DictationTranscript.AstraReview.Edit]) {
        guard !original.isEmpty, !edits.isEmpty else { return nil }
        self.original = original
        for (index, edit) in edits.enumerated() {
            guard Self.visible(edit.original), Self.visible(edit.replacement),
                edit.original != edit.replacement,
                let range = original.range(of: edit.original, options: .literal),
                original.range(of: edit.original, options: [.literal, .backwards]) == range,
                !changes.contains(where: { $0.range.overlaps(range) })
            else { return nil }
            changes.append(Change(id: index, original: edit.original, replacement: edit.replacement, range: range))
        }
        changes.sort { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func visible(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 80, text.contains(where: { !$0.isWhitespace }) else { return false }
        return !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                || $0.properties.isDefaultIgnorableCodePoint
        }
    }
}
