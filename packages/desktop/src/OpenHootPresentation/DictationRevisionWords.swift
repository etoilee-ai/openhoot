import Foundation
import OpenHootContracts

/// Word comparisons between the delivered dictation and its complete revision.
/// Substrings retain the exact indices in each draft even when earlier paragraphs moved.
enum DictationRevisionWords {
    struct Pair: Sendable {
        let before: Substring
        let after: Substring
    }

    static func compare(
        _ original: String, _ revised: String, hints: [DictationTranscript.AstraReview.Edit]
    ) -> [Pair] {
        let source = words(in: original)
        let target = words(in: revised)
        var pairs = [Pair]()

        func include(_ before: Substring, _ after: Substring) {
            // Keep the short-lived strip and editor geometry work small. Explicit
            // hints get first choice, even if the entire message was restructured.
            guard pairs.count < 12, before != after,
                !pairs.contains(where: { overlaps(before, $0.before) || overlaps(after, $0.after) })
            else { return }
            pairs.append(Pair(before: before, after: after))
        }

        // Preserve complete names, including unchanged syllables and multi-word spellings.
        // A suggestion alone is not evidence that this spelling was adopted.
        for hint in hints {
            guard let from = hint.range(in: original),
                let to = revised.range(of: hint.replacement, options: .literal),
                to == revised.range(of: hint.replacement, options: [.literal, .backwards]),
                target.contains(where: { $0.startIndex == to.lowerBound }),
                target.contains(where: { $0.endIndex == to.upperBound }),
                !original.contains(hint.replacement),
                !revised.contains(hint.original)
            else { continue }
            include(original[from], revised[to])
        }

        // Match unchanged words across punctuation, spacing, paragraph and list changes.
        let common = zip(source, target).prefix(while: ==).count
        var end = source.count
        var newEnd = target.count
        while end > common, newEnd > common, source[end - 1] == target[newEnd - 1] {
            end -= 1
            newEnd -= 1
        }
        // Bound the quadratic work for unrelated drafts. Keep both ends on long
        // dictations and never compare a phrase clipped by a window boundary.
        let old = source[common..<end]
        let new = target[common..<newEnd]
        let window = 512
        let long = old.count > window || new.count > window
        align(Array(old.prefix(window)), Array(new.prefix(window)), clippedEnd: long, include: include)
        if long {
            align(Array(old.suffix(window)), Array(new.suffix(window)), clippedStart: true, include: include)
        }
        return pairs.sorted { $0.after.startIndex < $1.after.startIndex }
    }

    private static func align(
        _ old: [Substring], _ new: [Substring], clippedStart: Bool = false, clippedEnd: Bool = false,
        include: (Substring, Substring) -> Void
    ) {
        guard !old.isEmpty, !new.isEmpty else { return }
        var removed = IndexSet()
        var added = IndexSet()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): added.insert(i)
            }
        }
        // A word moved to the beginning is not a replacement for a hesitation.
        // This also handles a word moved more than once in a long dictation.
        let moved = Set(removed.map { old[$0] }).intersection(added.map { new[$0] })
        var i = 0
        var j = 0
        while i < old.count, j < new.count {
            let start = i
            let newStart = j
            while removed.contains(i) { i += 1 }
            while added.contains(j) { j += 1 }
            if clippedEnd && (i == old.count || j == new.count) { break }
            if !clippedStart || start > 0,
                let before = phrase(old[start..<i]), let after = phrase(new[newStart..<j]),
                moved.isDisjoint(with: old[start..<i]), moved.isDisjoint(with: new[newStart..<j])
            {
                include(before, after)
            }
            i += 1
            j += 1
        }
    }

    private static func overlaps(_ a: Substring, _ b: Substring) -> Bool {
        a.startIndex < b.endIndex && b.startIndex < a.endIndex
    }

    private static func words(in text: String) -> [Substring] {
        var words = [Substring]()
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) {
            _, range, _, _ in
            let word = text[range]
            if word.contains(where: { $0.isLetter || $0.isNumber }) { words.append(word) }
        }
        return words
    }

    /// Omit insertions, deletions and sentence rewrites from the one-line strip.
    private static func phrase(_ words: ArraySlice<Substring>) -> Substring? {
        guard let first = words.first, let last = words.last, words.count <= 4 else { return nil }
        let phrase = first.base[first.startIndex..<last.endIndex]
        guard phrase.count <= 40, phrase.contains(where: \.isLetter),
            !phrase.contains(where: { $0.isNewline || "，。！？；、,!?;".contains($0) })
        else { return nil }
        return phrase
    }
}
