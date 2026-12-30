import Foundation

/// Retrieve possible spellings on this Mac. The audio reviewer alone decides whether a name was spoken.
struct ProofreadingTermIndex {
    private let terms: [String: [String]]
    private let longest: Int

    init(_ entries: [(String, String)] = []) {
        var terms = [String: [String]]()
        var longest = 0
        for (term, alias) in entries {
            for spelling in [term, alias] where !spelling.isEmpty {
                // Retain syllable boundaries introduced by transliteration (西安 ≠ 险).
                // Native Latin spellings can also be dictated with extra word breaks.
                let key = Self.key(spelling)
                guard key.count > 1 else { continue }
                longest = max(longest, key.utf8.count)
                if terms[key]?.contains(term) != true { terms[key, default: []].append(term) }
            }
        }
        self.terms = terms
        self.longest = longest
    }

    private static func key(_ spelling: String) -> String {
        words(spelling).joined(separator: spelling.utf8.allSatisfy { $0 < 128 } ? "" : " ")
    }

    func containsPronunciation(of spelling: String) -> Bool {
        !terms.isEmpty && terms[Self.key(spelling)] != nil
    }

    /// Word boundaries keep short entries out of longer words. Joining adjacent words
    /// accommodates missing spaces and the syllable breaks produced by transliteration.
    func hints(raw: String, draft: String) -> [String] {
        guard !terms.isEmpty else { return [] }
        var hints = [String]()
        for text in raw == draft ? [draft] : [draft, raw] {
            let words = Self.words(text)
            for start in words.indices {
                var compact = ""
                var separated = ""
                for word in words[start...] {
                    compact += word
                    if compact.utf8.count > longest { break }
                    if !separated.isEmpty { separated += " " }
                    separated += word
                    guard let matches = terms[separated] ?? terms[compact],
                        matches.count == 1, let term = matches.first,
                        !draft.contains(term), !hints.contains(term)
                    else { continue }
                    hints.append(term)
                    if hints.count == 8 { return hints }
                }
            }
        }
        return hints
    }

    private static func words(_ text: String) -> [Substring] {
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        return latin.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
    }
}
