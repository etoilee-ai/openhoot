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
        guard !original.isEmpty, !edits.isEmpty, edits.count <= DictationTranscript.AstraReview.maximumEdits else {
            return nil
        }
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

    /// Align words first so an unrelated comma, a repeated term or a spelling change
    /// inside an English word can't shift the indices of subsequent suggestions.
    package init?(original: String, polished: String) {
        guard !original.isEmpty, original.utf8.count <= 4096 else { return nil }
        self.original = original
        let before = Self.words(original)
        guard before.count <= 512 else { return nil }
        compare(before, with: polished)
        guard !changes.isEmpty else { return nil }
    }

    private mutating func compare(_ before: [Word], with polished: String) {
        guard !polished.isEmpty, original != polished, polished.utf8.count <= 4096 else { return }
        let after = Self.words(polished)
        guard after.count <= 512 else { return }
        let difference = after.map(\.text).difference(from: before.map(\.text))
        var deleted = Set<Int>()
        var added = Set<Int>()
        for operation in difference {
            switch operation {
            case .remove(let index, _, _): deleted.insert(index)
            case .insert(let index, _, _): added.insert(index)
            }
        }
        var left = 0
        var right = 0
        while left < before.count || right < after.count {
            let start = left
            let next = right
            while deleted.contains(left) { left += 1 }
            while added.contains(right) { right += 1 }
            if start < left, next < right,
                let change = Self.change(
                    original, before, start..<left, polished, after, next..<right,
                    id: start)
            {
                changes.append(change)
            }
            // Pass the next unchanged word, if there is one.
            left += 1
            right += 1
        }
    }

    private struct Word {
        let text: Substring
        let range: Range<String.Index>
        let ideograph: Bool
        var boundary: Bool { text.hasPrefix("#") }
    }

    private static func words(_ string: String) -> [Word] {
        var words: [Word] = []
        var sentence = 0
        var index = string.startIndex
        while index < string.endIndex {
            let start = index
            let char = string[start]
            string.formIndex(after: &index)
            if ".?!。？！".contains(char) {
                // Keep a new sentence separate even if the model changed its terminator.
                sentence += 1
                words.append(Word(text: Substring("#\(sentence)"), range: start..<index, ideograph: false))
                continue
            }
            if ",，、;；:：".contains(char) || char.isNewline {
                // Two unrelated edits on either side of a comma can be reviewed independently.
                words.append(Word(text: "#clause", range: start..<index, ideograph: false))
                continue
            }
            guard char.isLetter || char.isNumber else { continue }
            let single = char.isIdeograph
            if !single {
                while index < string.endIndex {
                    let c = string[index]
                    guard (c.isLetter || c.isNumber) && !c.isIdeograph else { break }
                    string.formIndex(after: &index)
                }
            }
            words.append(Word(text: string[start..<index], range: start..<index, ideograph: single))
        }
        return words
    }

    private static func change(
        _ original: String, _ before: [Word], _ source: Range<Int>,
        _ polished: String, _ after: [Word], _ target: Range<Int>, id: Int
    ) -> Change? {
        // Only short lexical substitutions. Never turn an opaque rewrite into a button.
        let removed = source
        let added = target
        let source = removed.drop(while: { before[$0].boundary }).prefix(while: { !before[$0].boundary })
        let target = added.drop(while: { after[$0].boundary }).prefix(while: { !after[$0].boundary })
        guard !source.isEmpty, !target.isEmpty, source.count <= 4, target.count <= 4 else { return nil }
        var i = source.lowerBound
        var j = target.lowerBound
        if source.count == 1, target.count == 1, i > 0, j > 0,
            before[i].ideograph, after[j].ideograph, before[i - 1].ideograph,
            before[i - 1].text == after[j - 1].text,
            before[i - 1].range.upperBound == before[i].range.lowerBound,
            after[j - 1].range.upperBound == after[j].range.lowerBound
        {
            // A shared first character makes a one-character change recognizable.
            i -= 1
            j -= 1
        }
        let range = before[i].range.lowerBound..<before[source.upperBound - 1].range.upperBound
        let newRange = after[j].range.lowerBound..<after[target.upperBound - 1].range.upperBound
        let old = original[range]
        let new = polished[newRange]
        guard plausibleWordEdit(old, new) else { return nil }
        return Change(id: id, original: String(old), replacement: String(new), range: range)
    }

    private static func pronunciation(_ word: Substring) -> String? {
        String(word).applyingTransform(.mandarinToLatin, reverse: false)?
            .folding(options: .diacriticInsensitive, locale: nil)
    }

    /// Polish can also paraphrase, translate and format numbers. Only offer changes
    /// that still resemble what the user said. This is a filter, not an ASR score.
    private static func plausibleWordEdit(_ old: Substring, _ new: Substring) -> Bool {
        guard old != new, old.count <= 18, new.count <= 18 else { return false }
        if old.allSatisfy(\.isIdeograph), new.allSatisfy(\.isIdeograph) {
            guard old.count == new.count else { return false }
            guard let spoken = pronunciation(old), spoken == pronunciation(new) else { return false }
            // A different writing system for the same word isn't a recognition correction.
            let simplify = StringTransform("Traditional-Simplified")
            return String(old).applyingTransform(simplify, reverse: false)
                != String(new).applyingTransform(simplify, reverse: false)
        }
        guard old.allSatisfy(\.isLetter), new.allSatisfy(\.isLetter),
            !old.contains(where: \.isIdeograph), !new.contains(where: \.isIdeograph)
        else { return false }
        let a = old.lowercased()
        let b = new.lowercased()
        guard a != b else { return false }
        guard min(a.count, b.count) >= 3, a + "s" != b, b + "s" != a else { return false }
        return singleEdit(a, b)
    }

    // A single spelling edit or a transposition of adjacent letters.
    private static func singleEdit(_ a: String, _ b: String) -> Bool {
        let prefix = a.commonPrefix(with: b).count
        let left = a.dropFirst(prefix)
        let right = b.dropFirst(prefix)
        if left.count != right.count { return left.dropFirst() == right || right.dropFirst() == left }
        return left.dropFirst() == right.dropFirst()
            || (left.prefix(2).elementsEqual(right.prefix(2).reversed()) && left.dropFirst(2) == right.dropFirst(2))
    }
}

extension Character {
    fileprivate var isIdeograph: Bool {
        unicodeScalars.first?.properties.isIdeographic == true
    }
}
