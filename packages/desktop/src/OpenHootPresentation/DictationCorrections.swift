import Foundation
import OpenHootContracts

/// A review applies either independent word edits or one complete polished draft
/// to the exact transcript delivered to the editor.
package struct DictationCorrections: Sendable {
    package struct Change: Identifiable, Equatable, Sendable {
        package let id: Int
        package let original: String
        package let replacement: String
        fileprivate let range: Range<String.Index>
    }

    package let original: String
    package private(set) var changes: [Change] = []
    private let polished: String?
    package var isPolish: Bool { polished != nil }

    private var hints: [DictationTranscript.AstraReview.Edit] = []
    private var comparisons: [DictationRevisionWords.Pair] = []
    package var hasComparisons: Bool { !comparisons.isEmpty }

    /// The whole revision remains a single operation even when the strip shows several words.
    package init?(original: String, polished: String, hints: [DictationTranscript.AstraReview.Edit] = []) {
        guard original != polished, original.contains(where: { !$0.isWhitespace }),
            polished.contains(where: { !$0.isWhitespace })
        else { return nil }
        self.original = original
        self.polished = polished
        self.hints = hints
    }

    /// Compare only after writing. Comparisons cannot change the replacement.
    package func forConfirmation() -> Self {
        guard let polished else { return self }
        var result = self
        result.comparisons = DictationRevisionWords.compare(original, polished, hints: hints)
        return result
    }

    package typealias WordPair = (id: Int, original: String, replacement: String)
    package var wordPairs: [WordPair] {
        guard isPolish else { return changes.map { ($0.id, $0.original, $0.replacement) } }
        // Highlight each location, but list the same correction just once.
        var pairs: [WordPair] = []
        for (id, pair) in comparisons.enumerated() {
            guard !pairs.contains(where: { $0.original == pair.before && $0.replacement == pair.after }) else {
                continue
            }
            pairs.append((id, String(pair.before), String(pair.after)))
        }
        return pairs
    }

    package mutating func exclude(_ id: Int) {
        changes.removeAll { $0.id == id }
    }

    /// UTF-16 offsets within the exact inserted or revised draft. Keep IDs stable
    /// across exclusions, repeated words and replacements of different lengths.
    package func wordRanges(applied: Bool) -> [Int: NSRange] {
        if let polished {
            guard applied else { return [:] }
            return Dictionary(
                uniqueKeysWithValues: comparisons.enumerated().map { id, pair in
                    (id, NSRange(pair.after.startIndex..<pair.after.endIndex, in: polished))
                })
        }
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
        if let polished { return polished }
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
        polished = nil
        for (index, edit) in edits.enumerated() {
            guard Self.visible(edit.original), Self.visible(edit.replacement),
                edit.original != edit.replacement,
                let range = edit.range(in: original),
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
