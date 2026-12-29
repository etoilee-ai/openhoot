import Foundation

/// What polish, the dictionary and proofreading changed between the words as spoken and the text
/// that was typed. Spacing never counts as a change, and neither does a mark written in another
/// width or style.
package struct DictationChanges: Equatable, Sendable {
    package enum Kind: Equatable, Sendable { case same, removed, added }

    package struct Part: Equatable, Sendable {
        package let kind: Kind
        package let text: String

        package init(_ kind: Kind, _ text: String) {
            self.kind = kind
            self.text = text
        }
    }

    /// The final text cut where it differs, with the removed words in between.
    package let parts: [Part]
    /// Replacements, removals and insertions that touch a letter or digit.
    package let count: Int
    /// Anything differs, even only punctuation.
    package let changed: Bool
    /// Too little of the spoken text survived for marks inside a line to be readable.
    package let rewritten: Bool

    /// Longer middles are shown as one change instead of being aligned.
    private static let largestAlignment = 4_000_000

    private struct Piece {
        let key: String
        var text: String
        let isWord: Bool
    }

    private struct Group {
        var removed: Range<Int>
        var added: Range<Int>
        var size: Int { max(removed.count, added.count) }
    }

    package init(spoken: String, text: String) {
        let old = Self.pieces(spoken).pieces
        let (newLead, new) = Self.pieces(text)
        var start = 0
        while start < min(old.count, new.count), old[start].key == new[start].key { start += 1 }
        var oldEnd = old.count
        var newEnd = new.count
        while oldEnd > start, newEnd > start, old[oldEnd - 1].key == new[newEnd - 1].key {
            oldEnd -= 1
            newEnd -= 1
        }
        let aligned = (oldEnd - start) * (newEnd - start) <= Self.largestAlignment
        var groups: [Group] = []
        if oldEnd > start || newEnd > start {
            groups =
                aligned
                ? Self.joined(Self.groups(old[start..<oldEnd].map(\.key), new[start..<newEnd].map(\.key), at: start))
                : [Group(removed: start..<oldEnd, added: start..<newEnd)]
        }

        var parts: [Part] = []
        func append(_ kind: Kind, _ text: String) {
            if !text.isEmpty { parts.append(Part(kind, text)) }
        }
        var next = 0
        for group in groups {
            append(.same, new[next..<group.added.lowerBound].map(\.text).joined())
            append(.removed, old[group.removed].map(\.text).joined())
            append(.added, new[group.added].map(\.text).joined())
            next = group.added.upperBound
        }
        append(.same, new[next...].map(\.text).joined())
        if !newLead.isEmpty { parts.insert(Part(.same, newLead), at: 0) }

        self.parts = parts
        changed = !groups.isEmpty
        count =
            groups.filter { old[$0.removed].contains(where: \.isWord) || new[$0.added].contains(where: \.isWord) }.count
        let letters = Self.letters(old[...])
        let lost = groups.reduce(0) { $0 + Self.letters(old[$1.removed]) }
        rewritten = !aligned || (letters > 0 && Double(letters - lost) / Double(letters) < 0.4)
    }

    /// `parts` for the eye. Each removal keeps to the word it was spoken after, as in "to, uh,
    /// Monday": spaces belong to the final text, which would otherwise leave "to , uh, Monday".
    package var drawn: [Part] {
        parts.reduce(into: []) { drawn, part in
            guard part.kind == .removed, let mark = part.text.first, ",.;:!?…".contains(mark),
                part.text.last?.isWhitespace == true, let last = drawn.last, last.text.last?.isWhitespace == true
            else { return drawn.append(part) }
            let word = last.text.trimmedEnd
            drawn.removeLast()
            if !word.isEmpty { drawn.append(Part(last.kind, String(word))) }
            drawn.append(Part(.removed, String(part.text.trimmedEnd)))
            drawn.append(Part(.same, String(last.text[word.endIndex...])))
        }
    }

    private static func letters(_ pieces: ArraySlice<Piece>) -> Int {
        pieces.reduce(0) { $0 + ($1.isWord ? $1.key.count : 0) }
    }

    private static func groups(_ old: [String], _ new: [String], at start: Int) -> [Group] {
        var removed: Set<Int> = []
        var added: Set<Int> = []
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var groups: [Group] = []
        var i = 0
        var j = 0
        while i < old.count || j < new.count {
            let (from, into) = (i, j)
            while i < old.count, removed.contains(i) { i += 1 }
            while j < new.count, added.contains(j) { j += 1 }
            if i > from || j > into {
                groups.append(Group(removed: start + from..<start + i, added: start + into..<start + j))
            } else {
                i += 1
                j += 1
            }
        }
        return groups
    }

    /// One or two unchanged pieces between larger changes join them, so a rewritten phrase reads as
    /// one replacement instead of several.
    private static func joined(_ groups: [Group]) -> [Group] {
        groups.reduce(into: []) { result, group in
            guard let last = result.last else { return result.append(group) }
            let gap = group.added.lowerBound - last.added.upperBound
            let sameSide =
                (last.removed.isEmpty && group.removed.isEmpty) || (last.added.isEmpty && group.added.isEmpty)
            guard gap <= 2, gap <= last.size, gap <= group.size, !sameSide else { return result.append(group) }
            result[result.count - 1] = Group(
                removed: last.removed.lowerBound..<group.removed.upperBound,
                added: last.added.lowerBound..<group.added.upperBound)
        }
    }

    /// Runs of letters and digits, single ideographs and single marks, each with the spaces after it.
    /// An apostrophe inside a word belongs to it, as in “let’s”.
    private static func pieces(_ text: String) -> (lead: String, pieces: [Piece]) {
        var lead = ""
        var pieces: [Piece] = []
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            let key = String(word.map { $0 == "’" ? "'" : $0 }).precomposedStringWithCompatibilityMapping
            pieces.append(Piece(key: key, text: word, isWord: true))
            word = ""
        }
        func inWord(_ index: String.Index) -> Bool {
            let next = text.index(after: index)
            return !word.isEmpty && "'’".contains(text[index]) && next < text.endIndex && text[next].isLetter
                && !text[next].unicodeScalars.contains(where: OpenHootInputTally.ideographic)
        }
        for (index, character) in zip(text.indices, text) {
            if character.isWhitespace {
                flush()
                if pieces.isEmpty { lead.append(character) } else { pieces[pieces.count - 1].text.append(character) }
            } else if character.isLetter || character.isNumber || inWord(index) {
                if character.unicodeScalars.contains(where: OpenHootInputTally.ideographic) {
                    flush()
                    let text = String(character)
                    pieces.append(
                        Piece(key: text.precomposedStringWithCompatibilityMapping, text: text, isWord: true))
                } else {
                    word.append(character)
                }
            } else {
                flush()
                let text = String(character)
                let key = marks[character] ?? text.precomposedStringWithCompatibilityMapping
                pieces.append(Piece(key: key, text: text, isWord: false))
            }
        }
        flush()
        return (lead, pieces)
    }

    private static let marks: [Character: String] = [
        "。": ".", "、": ",", "“": "\"", "”": "\"", "「": "\"", "」": "\"", "『": "\"", "』": "\"", "‘": "'",
        "’": "'", "—": "-", "–": "-", "・": "·", "〜": "~",
    ]
}

extension String {
    fileprivate var trimmedEnd: Substring {
        self[..<(lastIndex { !$0.isWhitespace }.map(index(after:)) ?? startIndex)]
    }
}
