import Foundation

/// Spoken units with offsets into the original spelling. A Han character is
/// one unit even when there are no spaces between it and the next word.
enum DictationTrackText {
    struct Unit {
        let key: String
        let start: String.Index
    }

    static func units(_ text: String) -> [Unit] {
        var result: [Unit] = []
        var i = text.startIndex
        while i < text.endIndex {
            let start = i
            let character = text[i]
            text.formIndex(after: &i)
            guard character.isLetter || character.isNumber else { continue }
            if !character.isCJK {
                while i < text.endIndex {
                    let next = text[i]
                    guard (next.isLetter || next.isNumber) && !next.isCJK else { break }
                    text.formIndex(after: &i)
                }
            }
            result.append(Unit(key: text[start..<i].lowercased(), start: start))
        }
        return result
    }

    /// Locate the start of shared speech in the older hypothesis. The next
    /// decode has right context for the syllable clipped by a hard cut.
    static func overlapStart(in previous: String, continuingWith text: String) -> String.Index? {
        let old = Array(units(previous).suffix(24))
        let new = Array(units(text).prefix(24))
        for length in stride(from: min(old.count, new.count), through: 2, by: -1) {
            // Replacing a clipped ending needs a longer exact anchor and new speech beyond it.
            let maxClipped = length >= 4 && new.count > length ? min(2, old.count - length) : 0
            for clipped in 0...maxClipped {
                let start = old.count - clipped - length
                if old[start..<(start + length)].elementsEqual(new.prefix(length), by: { $0.key == $1.key }) {
                    return old[start].start
                }
            }
        }
        return nil
    }
}

extension Character {
    fileprivate var isCJK: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        return scalar.properties.isIdeographic || (0x3040...0x30ff).contains(scalar.value)
            || (0xac00...0xd7a3).contains(scalar.value)
    }
}
