extension LocalRecognitionRisk {
    /// Read token confidence from the just-finished decode. Spaces and punctuation
    /// alone carry no lexical evidence. Never retain token strings or alternatives.
    static func fromTokens(
        _ part: DictationRecognition, count: Int,
        read: (Int) -> (text: String, word: Int, confidence: Double)?
    ) -> Self? {
        guard count > 0, !part.text.isEmpty else { return nil }
        var risks: [Int: Double] = [:]
        var lowest = Double.infinity
        var second = Double.infinity
        for index in 0..<count {
            guard let token = read(index) else { return nil }
            guard token.text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            guard (0...1).contains(token.confidence) else { return nil }
            second = min(second, max(lowest, token.confidence))
            lowest = min(lowest, token.confidence)
            risks[token.word] = max(risks[token.word] ?? 0, 1 - token.confidence)
        }
        // The two least confident pieces reduce false alarms from a single
        // outlier. Keep per-word risks independent for locating suspect words.
        guard lowest.isFinite else { return nil }
        let score = 1 - (second.isFinite ? (lowest + second) / 2 : lowest)

        // Never search for a repeated word. If the native word clock and text
        // disagree, the clip score is still valid but there are no safe spans.
        var positions: [Position] = []
        let words = part.words
        if risks.keys.allSatisfy(words.indices.contains),
            words.map(\.text).joined(separator: " ").utf8.elementsEqual(part.text.utf8)
        {
            var start = 0
            for (index, word) in words.enumerated() {
                let end = start + word.text.utf8.count
                if let risk = risks[index], start < end {
                    positions.append(Position(bytes: start..<end, risk: risk))
                }
                start = end + 1
            }
        }
        positions.sort { $0.risk > $1.risk }
        return Self(text: part.text, score: score, positions: Array(positions.prefix(3)))
    }
}
