import Foundation

/// Compare two overlapping hypotheses on the capture's PCM clock. The recognizer
/// can replace the whole window, including the last word and its punctuation.
/// This knows nothing about the person's intent or which tools they need.
struct SpeechProjection {
    private var previous: String?
    private var observedThrough: Double?
    private var sentThrough: Double?
    private var sent = ""

    func matches(_ words: String) -> Bool {
        !sent.isEmpty && words.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(sent)
    }

    mutating func observe(_ words: String, through endMS: Double) -> String? {
        guard endMS.isFinite, endMS >= 0, endMS > (observedThrough ?? -1) else { return nil }
        let next = words.trimmingCharacters(in: .whitespacesAndNewlines)
        defer {
            previous = next
            observedThrough = endMS
        }
        guard let previous, let observedThrough, endMS - observedThrough >= 180 else { return nil }
        // A Character boundary avoids splitting combining marks and emoji. Do not
        // start a word in the middle of a Latin identifier.
        var prefix = String(zip(previous, next).prefix(while: { $0 == $1 }).map(\.0))
        if prefix.count < next.count, next.dropFirst(prefix.count).first?.isWordPart == true {
            while prefix.last?.isWordPart == true { prefix.removeLast() }
        }
        while let tail = prefix.last, tail.isWhitespace || tail.isPunctuation { prefix.removeLast() }
        guard prefix.count >= 4, prefix != sent else { return nil }
        if let sentThrough {
            if prefix.hasPrefix(sent) {
                guard endMS - sentThrough >= 1_200, prefix.count >= sent.count + 4 else { return nil }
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
    fileprivate var isWordPart: Bool { isASCII && (isLetter || isNumber || self == "_") }
}
