import Foundation
import OpenHootContracts
import OpenHootKit

extension DictationRisk {
    /// The native offsets are relative to untrimmed, independent ASR results.
    /// Walk both texts together to account for leading space, joined paragraphs
    /// and Latin/CJK spacing. Never search for a suspect by spelling.
    init?(windows: [LocalRecognitionRisk], delivered: String) {
        guard let score = windows.map(\.score).max(),
            windows.allSatisfy({ (0...1).contains($0.score) }),
            !delivered.isEmpty, delivered.utf8.count <= 4096
        else { return nil }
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
                    self.init(score: score, suspects: [])
                    return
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
        guard cursor == delivered.endIndex else { return nil }
        suspects.sort { $0.risk == $1.risk ? $0.startUTF8 < $1.startUTF8 : $0.risk > $1.risk }
        let top = Array(suspects.prefix(3))
        let checkTerm = score < Self.reviewThreshold && Self.hasUncertainEnglishTerm(in: delivered, suspects: top)
        self.init(score: score, suspects: top, englishTermReview: checkTerm ? true : nil)
    }

    /// A multiword English phrase can have weaker evidence at each individual
    /// position. Require a stronger local signal for a standalone word or acronym.
    private static func hasUncertainEnglishTerm(in text: String, suspects: [Suspect]) -> Bool {
        guard text.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }) else { return false }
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
