import Foundation
import OpenHootContracts
import OpenHootKit

extension DictationRisk {
    init?(windows: [LocalRecognitionRisk], delivered: String, threshold: Double? = nil) {
        guard !delivered.isEmpty,
            let score = windows.lazy.map(\.score).max(), windows.allSatisfy({ (0...1).contains($0.score) })
        else { return nil }
        let mapped = Self.aligned(windows, in: delivered)
        guard mapped != nil || windows.count > 1 else { return nil }
        var suspects = mapped ?? []
        // A merge can remove a duplicated boundary or rewrite a word. In that
        // case validate local offsets without assigning them to the final text.
        let checkTerms =
            threshold == nil && score < Self.reviewThreshold
            && delivered.unicodeScalars.contains {
                (0x3400...0x9FFF).contains($0.value)
            }
        let local =
            checkTerms && suspects.isEmpty && windows.count > 1
            && windows.contains { window in
                guard !window.positions.isEmpty, let positions = Self.aligned([window], in: window.text)
                else { return false }
                return Self.hasUncertainEnglishTerm(in: window.text, suspects: positions)
            }
        // The three positions are for display only. Check every position
        // before ranking so that a later term can still trigger review.
        let term = local || (checkTerms && Self.hasUncertainEnglishTerm(in: delivered, suspects: suspects))
        suspects.sort { $0.risk == $1.risk ? $0.startUTF8 < $1.startUTF8 : $0.risk > $1.risk }
        self.init(
            score: score, suspects: Array(suspects.prefix(3)), englishTermReview: term ? true : nil,
            localWindowEvidence: local ? true : nil, threshold: threshold)
    }

    /// The native offsets are relative to untrimmed, independent ASR results.
    /// Walk both texts together to account for leading space, joined paragraphs
    /// and Latin/CJK spacing. Never search for a suspect by spelling.
    private static func aligned(_ windows: [LocalRecognitionRisk], in delivered: String) -> [Suspect]? {
        var suspects: [Suspect] = []
        var cursor = delivered.startIndex
        func skipSpaces() {
            while cursor < delivered.endIndex, delivered[cursor].isWhitespace {
                delivered.formIndex(after: &cursor)
            }
        }
        for window in windows {
            var starts: [Int: Int] = [:]
            var ends: [Int: Int] = [:]
            var source = 0
            for character in window.text {
                let size = character.utf8.count
                defer { source += size }
                if character.isWhitespace { continue }
                skipSpaces()
                guard cursor < delivered.endIndex,
                    delivered[cursor].utf8.elementsEqual(character.utf8)
                else {
                    // A hard overlap can replace the end of an earlier window.
                    // Keep the clip decision, but never point into a different word.
                    return []
                }
                let start = delivered.utf8.distance(from: delivered.startIndex, to: cursor)
                starts[source] = start
                ends[source + size] = start + size
                delivered.formIndex(after: &cursor)
            }
            for position in window.positions {
                guard let start = starts[position.bytes.lowerBound], let end = ends[position.bytes.upperBound],
                    start < end, end - start == position.bytes.count, (0...1).contains(position.risk)
                else { continue }
                suspects.append(.init(startUTF8: start, endUTF8: end, risk: position.risk))
            }
        }
        skipSpaces()
        return cursor == delivered.endIndex ? suspects : nil
    }

    /// A multiword English phrase can have weaker evidence at each individual
    /// position. Require a stronger local signal for a standalone word or acronym.
    private static func hasUncertainEnglishTerm(in text: String, suspects: [Suspect]) -> Bool {
        for suspect in suspects where suspect.risk >= 0.20 {
            // Both byte offsets were checked against character boundaries above.
            let start = text.utf8.index(text.startIndex, offsetBy: suspect.startUTF8)
            let end = text.utf8.index(text.startIndex, offsetBy: suspect.endUTF8)
            let word = text[start..<end]
            guard word.utf8.count >= 2, word.allSatisfy({ $0.isASCII && $0.isLetter }) else { continue }
            if suspect.risk >= 0.30 && (word.utf8.count >= 4 || word.contains(where: \.isUppercase)) {
                return true
            }
            let before = text[..<start].last { !$0.isWhitespace || $0.isNewline }
            let after = text[end...].first { !$0.isWhitespace || $0.isNewline }
            if [before, after].contains(where: { $0?.isASCII == true && $0?.isLetter == true }) {
                return true
            }
        }
        return false
    }
}
