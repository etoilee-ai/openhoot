import Foundation

/// Compare two overlapping hypotheses on the capture's PCM clock. The recognizer
/// can replace the whole window, including the last word and its punctuation.
/// This knows nothing about the person's intent or which tools they need.
struct SpeechProjection {
    struct Cadence {
        let first: Int
        let growth: Int
        let intervalMS: Double

        // The desktop coalesces superseded prefixes. It can act on a short
        // stable clause before the next pause without dispatching every token.
        static let desktop = Self(first: 3, growth: 2, intervalMS: 600)
        static let standard = Self(first: 4, growth: 4, intervalMS: 1_200)
    }

    private var previous: String?
    private var observedThrough: Double?
    private var sentThrough: Double?
    private var sent = ""

    // ASR can add spaces at script boundaries while revising a hypothesis.
    // Normalize only tentative words, keeping English words and domains distinct.
    private static func comparable(_ words: String) -> String {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(" "), !trimmed.utf8.allSatisfy({ $0 < 128 }) else { return trimmed }
        var result = ""
        var spaces = 0
        for character in trimmed {
            if character == " " {
                spaces += 1
                continue
            }
            if spaces > 0, let last = result.last,
                !((last.isHan && character.isWordPart) || (last.isWordPart && character.isHan))
            {
                result += String(repeating: " ", count: spaces)
            }
            spaces = 0
            result.append(character)
        }
        return result
    }

    func matches(_ words: String) -> Bool {
        let next = Self.comparable(words)
        guard !sent.isEmpty, next.hasPrefix(sent) else { return false }
        // A growing identifier may name a different target even if every
        // previous character is still present, e.g. "X" becoming "Xcode".
        return sent.last?.isWordPart != true || next.dropFirst(sent.count).first?.isWordPart != true
    }

    mutating func observe(_ words: String, through endMS: Double, cadence: Cadence = .standard) -> String? {
        guard endMS.isFinite, endMS >= 0, endMS > (observedThrough ?? -1) else { return nil }
        let next = Self.comparable(words)
        defer {
            previous = next
            observedThrough = endMS
        }
        guard let previous, let observedThrough, endMS - observedThrough >= 180 else { return nil }
        // A Character boundary avoids splitting combining marks and emoji. Do not
        // start a word in the middle of a Latin identifier.
        var prefix = String(zip(previous, next).prefix(while: { $0 == $1 }).map(\.0))
        let matched = prefix.count
        if next.dropFirst(matched).first?.isWordPart == true
            || previous.dropFirst(matched).first?.isWordPart == true
        {
            while prefix.last?.isWordPart == true { prefix.removeLast() }
        }
        while let tail = prefix.last, tail.isWhitespace || tail.isPunctuation { prefix.removeLast() }
        guard prefix.count >= cadence.first, prefix != sent else { return nil }
        if let sentThrough {
            if prefix.hasPrefix(sent) {
                guard endMS - sentThrough >= cadence.intervalMS, prefix.count >= sent.count + cadence.growth
                else { return nil }
            } else {
                // A recognizer correction takes precedence over growing the previous text.
                guard endMS - sentThrough >= 480 else { return nil }
            }
        }
        sent = prefix
        sentThrough = endMS
        return prefix
    }
}

extension Character {
    fileprivate var isHan: Bool { unicodeScalars.first?.properties.isIdeographic == true }
    fileprivate var isWordPart: Bool { isASCII && (isLetter || isNumber || self == "_") }
}
