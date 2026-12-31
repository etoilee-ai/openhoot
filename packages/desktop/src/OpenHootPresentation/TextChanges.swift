import Foundation

/// What changed between the words as they were spoken and the text that was delivered, for History.
///
/// Both read as tokens: a Han, kana or Hangul letter each, a word each, and every other mark on its own.
/// Whitespace is no token and a mark compares in its half-width form, so spacing alone is no change.
/// Tokens align on their longest common subsequence. An unchanged run of at most `mergeGap` tokens
/// between two changes joins them, so changes read as phrases.
package struct TextChanges: Equatable, Sendable {
    package enum Kind: Sendable {
        /// In both.
        case same
        /// Said, and taken out by the polish.
        case removed
        /// Put in by the polish.
        case inserted
    }

    package struct Segment: Equatable, Sendable {
        package let kind: Kind
        package let text: String

        package init(_ kind: Kind, _ text: String) {
            self.kind = kind
            self.text = text
        }
    }

    /// The text as the polish left it, with what it took out where it was: inline, a removed segment before the inserted
    /// one that took its place.
    package let segments: [Segment]
    /// The changes that touch a letter or a digit (punctuation alone is none): the N of N 处改动.
    package let changes: Int
    /// The share of the transcript's letter tokens the text kept, from 0 to 1; 1 for a transcript without letters.
    package let kept: Double
    /// The two were aligned: false when they were too long for it (`maxCells`), and then `segments`, `changes` and
    /// `kept` say only that what lies between their common start and end changed.
    package let aligned: Bool

    /// An unchanged run this short (in tokens) between two changes, none shorter, joins them.
    package static let mergeGap = 2
    /// Kept less than this, the card shows the two texts whole (原文, 结果) instead of the changes inline.
    package static let heavyBelow = 0.4
    /// The most cells the alignment takes (the tokens either side of the common prefix and suffix, multiplied): beyond,
    /// everything between them is one change.
    static let maxCells = 1_000_000

    package init(transcript: String, text: String) {
        let a = Self.tokens(transcript)
        let b = Self.tokens(text)
        // Compared as numbers, one for each key.
        var ids: [String: Int] = [:]
        func id(_ token: Token) -> Int {
            if let id = ids[token.key] { return id }
            ids[token.key] = ids.count
            return ids.count - 1
        }
        let (pairs, aligned) = Self.align(a.map(id), b.map(id))
        self.aligned = aligned
        let letters = a.filter(\.letter).count
        let keptLetters = pairs.filter { $0.0 != nil && $0.1 != nil && a[$0.0!].letter }.count
        kept = letters == 0 ? 1 : Double(keptLetters) / Double(letters)
        let runs = Self.merged(Self.runs(pairs))
        changes =
            runs.filter { run in
                guard case .change(let removed, let inserted) = run else { return false }
                return removed.contains { a[$0].letter } || inserted.contains { b[$0].letter }
            }.count
        var segments: [Segment] = []
        func add(_ kind: Kind, _ text: String) {
            guard !text.isEmpty else { return }
            if let last = segments.last, last.kind == kind {
                segments[segments.count - 1] = Segment(kind, last.text + text)
            } else {
                segments.append(Segment(kind, text))
            }
        }
        for run in runs {
            switch run {
            case .same(let pairs):
                add(.same, pairs.map { b[$0.j].display }.joined())
            case .change(let removed, let inserted):
                add(.removed, removed.map { a[$0].display }.joined())
                add(.inserted, inserted.map { b[$0].display }.joined())
            }
        }
        self.segments = segments
    }

    /// Anything changed (a mark counts here).
    package var differs: Bool {
        segments.contains { $0.kind != .same }
    }

    /// Too much changed for the changes inline: the card shows both texts whole.
    package var heavy: Bool { aligned && kept < Self.heavyBelow }

    /// The card shows both texts whole (原文, 结果) rather than the changes inline: `heavy`, or not `aligned`.
    package var blocks: Bool { heavy || !aligned }

    // MARK: Tokens

    struct Token {
        /// What is compared: the token in its half-width form.
        let key: String
        /// A letter token: a Han, kana or Hangul letter, or a word.
        let letter: Bool
        /// The token as written, with the whitespace after it.
        var display: String
    }

    static func tokens(_ string: String) -> [Token] {
        var tokens: [Token] = []
        var word = ""
        var wordKey = ""
        func endWord() {
            guard !word.isEmpty else { return }
            tokens.append(Token(key: wordKey, letter: true, display: word))
            (word, wordKey) = ("", "")
        }
        for character in string {
            if character.isWhitespace {
                endWord()
                if !tokens.isEmpty { tokens[tokens.count - 1].display.append(character) }
                continue
            }
            let key = normalized(character)
            guard let scalar = key.unicodeScalars.first else { continue }
            if isCJK(scalar) {
                endWord()
                tokens.append(Token(key: key, letter: true, display: String(character)))
            } else if key.allSatisfy({ $0.isLetter || $0.isNumber }) {
                word.append(character)
                wordKey += key
            } else {
                endWord()
                tokens.append(Token(key: key, letter: false, display: String(character)))
            }
        }
        endWord()
        return tokens
    }

    /// Its compatibility form (full-width letters, digits and marks as half-width ones), and the CJK marks NFKC keeps
    /// as their Latin twins.
    private static func normalized(_ character: Character) -> String {
        let form = String(character).precomposedStringWithCompatibilityMapping
        switch form {
        case "。", "｡": return "."
        case "、", "､": return ","
        case "“", "”", "„", "「", "」", "『", "』", "«", "»": return "\""
        case "‘", "’", "‚": return "'"
        case "—", "–", "―": return "-"
        case "・", "･": return "·"
        case "〜": return "~"
        default: return form
        }
    }

    /// Han, kana and Hangul: a letter each.
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3134F: true  // Han
        case 0x3041...0x309F, 0x30A0...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: true  // kana
        case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: true  // Hangul
        default: false
        }
    }

    // MARK: Alignment

    /// The tokens of `a` and `b` in order as pairs: (i, j) where they are the same, (i, nil) removed, (nil, j) inserted;
    /// within a change, the removed before the inserted. `aligned` false: past `maxCells`, the middle is one change.
    static func align<Key: Equatable>(_ a: [Key], _ b: [Key]) -> (pairs: [(Int?, Int?)], aligned: Bool) {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        let n = a.count - prefix - suffix
        let m = b.count - prefix - suffix
        var pairs: [(Int?, Int?)] = (0..<prefix).map { ($0, $0) }
        let aligned = n * m <= maxCells
        if !aligned {
            pairs += (prefix..<prefix + n).map { ($0, nil) } + (prefix..<prefix + m).map { (nil, $0) }
        } else {
            // lcs[i][j]: the longest common subsequence of a's middle from i and b's from j, a row of m + 1 each.
            let width = m + 1
            var lcs = [UInt16](repeating: 0, count: (n + 1) * width)
            if n > 0, m > 0 {
                for i in stride(from: n - 1, through: 0, by: -1) {
                    for j in stride(from: m - 1, through: 0, by: -1) {
                        lcs[i * width + j] =
                            a[prefix + i] == b[prefix + j]
                            ? lcs[(i + 1) * width + j + 1] &+ 1
                            : max(lcs[(i + 1) * width + j], lcs[i * width + j + 1])
                    }
                }
            }
            var (i, j) = (0, 0)
            var removed: [(Int?, Int?)] = []
            var inserted: [(Int?, Int?)] = []
            func flush() {
                pairs += removed + inserted
                (removed, inserted) = ([], [])
            }
            while i < n || j < m {
                if i < n, j < m, a[prefix + i] == b[prefix + j] {
                    flush()
                    pairs.append((prefix + i, prefix + j))
                    (i, j) = (i + 1, j + 1)
                } else if j == m || (i < n && lcs[(i + 1) * width + j] >= lcs[i * width + j + 1]) {
                    removed.append((prefix + i, nil))
                    i += 1
                } else {
                    inserted.append((nil, prefix + j))
                    j += 1
                }
            }
            flush()
        }
        return (pairs + (0..<suffix).map { (a.count - suffix + $0, b.count - suffix + $0) }, aligned)
    }

    /// A token of the transcript and the same one of the text.
    struct Pair: Equatable {
        let i: Int, j: Int
        init(_ i: Int, _ j: Int) {
            self.i = i
            self.j = j
        }
    }

    enum Run: Equatable {
        /// The tokens in both: the transcript's and the text's, as pairs.
        case same([Pair])
        /// The transcript's tokens removed, the text's inserted.
        case change([Int], [Int])
    }

    /// The pairs as runs, in one pass: each run's tokens are appended in place (no run is copied to grow it).
    static func runs(_ pairs: [(Int?, Int?)]) -> [Run] {
        var runs: [Run] = []
        var same: [Pair] = []
        var removed: [Int] = []
        var inserted: [Int] = []
        func flush() {
            if !same.isEmpty { runs.append(.same(same)) }
            if !removed.isEmpty || !inserted.isEmpty { runs.append(.change(removed, inserted)) }
            same.removeAll()
            removed.removeAll()
            inserted.removeAll()
        }
        for pair in pairs {
            switch pair {
            case (let i?, let j?):
                if !removed.isEmpty || !inserted.isEmpty { flush() }
                same.append(Pair(i, j))
            case (let i, let j):
                if !same.isEmpty { flush() }
                if let i { removed.append(i) }
                if let j { inserted.append(j) }
            }
        }
        flush()
        return runs
    }

    /// An unchanged run of at most `mergeGap` tokens between two changes, each at least as long on one side, goes into
    /// them: removed from the transcript and inserted again; not between two that only insert, or only remove, which
    /// read better as they are. One pass: a merge grows the change before it in place.
    static func merged(_ runs: [Run]) -> [Run] {
        var merged: [Run] = []
        merged.reserveCapacity(runs.count)
        var k = 0
        while k < runs.count {
            if k + 1 < runs.count, case .same(let same) = runs[k], case .change(let r2, let i2) = runs[k + 1],
                case .change(let r1, let i1)? = merged.last, same.count <= mergeGap,
                same.count <= max(r1.count, i1.count), same.count <= max(r2.count, i2.count),
                !(r1.isEmpty && r2.isEmpty), !(i1.isEmpty && i2.isEmpty)
            {
                guard case .change(var removed, var inserted)? = merged.popLast() else { break }
                removed.append(contentsOf: same.lazy.map(\.i))
                removed.append(contentsOf: r2)
                inserted.append(contentsOf: same.lazy.map(\.j))
                inserted.append(contentsOf: i2)
                merged.append(.change(removed, inserted))
                k += 2
            } else {
                merged.append(runs[k])
                k += 1
            }
        }
        return merged
    }
}
