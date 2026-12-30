import Foundation

/// A local lookup index for spellings already saved through accepted corrections.
/// Matching proposes spellings to the reviewer. It never edits the draft.
struct TemporaryTerms: Sendable {
    static let empty = TemporaryTerms(learned: [])

    private struct Spelling: Sendable {
        let text: String
        let key: [UInt8]
    }

    private let names: [UInt8: [Int: [Spelling]]]
    private let ideographs: ProofreadingTermIndex

    private static func index(_ names: [Spelling]) -> [UInt8: [Int: [Spelling]]] {
        Dictionary(grouping: names, by: { $0.key[0] }).mapValues { group in
            Dictionary(grouping: group, by: { $0.key.count })
        }
    }

    /// Reuse the same fuzzy lookup after the source conversation is gone. These are
    /// already individual spellings, so there is no need to tag or truncate them again.
    init(learned: [String]) {
        var names = [Spelling]()
        var labels = [(String, String)]()
        for term in learned {
            if let name = Self.name(term[...]) {
                names.append(name)
            } else {
                labels.append((term, ""))
            }
        }
        self.names = Self.index(names)
        ideographs = ProofreadingTermIndex(labels)
    }

    private static func name(_ word: Substring) -> Spelling? {
        guard (3...32).contains(word.count), word.contains(where: \.isUppercase),
            word.allSatisfy({ $0.isLetter || $0 == " " })
        else { return nil }
        let parts = word.split(separator: " ")
        guard parts.count <= 3, parts.allSatisfy({ $0.contains(where: \.isUppercase) }),
            word.contains(where: \.isLowercase) || word.count <= 8
        else { return nil }
        let key = folded(word).filter { $0 != " " }
        guard key.utf8.count >= 3, key.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        return Spelling(text: String(word), key: Array(key.utf8))
    }

    private static func folded(_ text: some StringProtocol) -> String {
        String(text).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
    }

    func hints(raw: String, draft: String) -> [String] {
        var hints = Array(ideographs.hints(raw: raw, draft: draft).prefix(3))
        guard !names.isEmpty, hints.count < 3 else { return hints }
        var visited = Set<[UInt8]>()
        // Try a short sequence of whole words. ASR often renders one name as two words.
        for source in raw == draft ? [draft] : [draft, raw] {
            let phrases = Self.folded(source).split { !$0.isWhitespace && (!$0.isASCII || !$0.isLetter) }
            for phrase in phrases {
                let words = phrase.split(whereSeparator: \.isWhitespace)
                for start in words.indices {
                    var key = [UInt8]()
                    for word in words[start...].prefix(3) {
                        guard key.count + word.utf8.count <= 32 else { break }
                        key.append(contentsOf: word.utf8)
                        // A spelling already correct in the draft still competes. Otherwise a
                        // less similar name could displace it just because it was filtered out.
                        guard visited.insert(key).inserted, let spelling = nearest(key),
                            !hints.contains(spelling), !draft.contains(spelling),
                            spelling.dropFirst().contains(where: \.isUppercase)
                                || draft.range(of: spelling, options: .caseInsensitive) == nil
                        else { continue }
                        hints.append(spelling)
                        if hints.count == 3 { return hints }
                    }
                }
            }
        }
        return hints
    }

    private func nearest(_ key: [UInt8]) -> String? {
        guard key.count >= 3, let lengths = names[key[0]] else { return nil }
        var best: String?
        var minimum = Int.max
        for length in (key.count - 3)...(key.count + 3) {
            guard let candidates = lengths[length] else { continue }
            let shorter = min(key.count, length)
            let limit = shorter < 5 ? 0 : min(3, (shorter - 1) / 3)
            guard abs(key.count - length) <= min(limit, minimum) else { continue }
            for name in candidates where key[1] == name.key[1] || key.last == name.key.last {
                let distance = Self.editDistance(key, name.key)
                guard distance <= limit, distance <= minimum else { continue }
                // A tie does not identify which name was spoken.
                best = distance == minimum ? nil : name.text
                minimum = distance
            }
        }
        return best
    }

    private static func editDistance(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
        var row = Array(0...rhs.count)
        for (i, left) in lhs.enumerated() {
            var previous = row[0]
            row[0] = i + 1
            for (j, right) in rhs.enumerated() {
                let diagonal = previous + (left == right ? 0 : 1)
                previous = row[j + 1]
                row[j + 1] = min(diagonal, previous + 1, row[j] + 1)
            }
        }
        return row[rhs.count]
    }
}
