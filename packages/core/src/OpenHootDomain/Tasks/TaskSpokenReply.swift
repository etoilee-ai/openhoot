import Foundation

package enum TaskSpokenReply {
    static func explicitSummary(_ firstLine: Substring) -> String? {
        let marker = firstLine.prefix(8).uppercased()
        guard marker == "SUMMARY:" || marker == "SUMMARY：" else { return nil }
        return String(firstLine.dropFirst(8)).trimmingCharacters(in: .whitespaces)
    }

    static func fitsLength(_ text: String, cjkCharacters: Int, words: Int) -> Bool {
        if containsCJK(text) { return text.count <= cjkCharacters }
        return text.split(whereSeparator: \.isWhitespace).count <= words
    }

    static func containsCJK(_ text: String) -> Bool {
        text.range(of: #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]"#, options: .regularExpression) != nil
    }

    /// The display summary can be the first line of any report. Select speech from the complete reply.
    package static func select(_ reply: String, maximumSentences: Int = 2) -> String? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = text.prefix { !$0.isNewline }
        let summary = explicitSummary(first)
        var line = summary ?? text
        if summary != nil {
            // Summaries may link a source inline. Speak the label and preserve the original in the result.
            line = line.replacingOccurrences(
                of: #"\[([^\]]+)\]\(https?://[^\s)]+\)"#, with: "$1", options: .regularExpression
            )
            .replacingOccurrences(of: #"(?i)https?://[^\s，。；！？）]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        }
        line = line.replacingOccurrences(of: #"(\*\*|__)([^\n]+?)\1"#, with: "$2", options: .regularExpression)
        guard !line.isEmpty, line.count <= 200, !line.contains(where: \.isNewline),
            line.range(
                of:
                    #"(?i)(?:https?://|www\.|\b[\w-]+\.(?:com|org|net|io|ai|dev|cn|edu|gov|co|uk)\b|[\x60|<>]|\]\(|^\s*(?:[-*+#>•–—]|\d+[.)]\s+|\d+、)|^(?:BLOCKED|WAIT|ASK|SUMMARY)\s*[:：])"#,
                options: .regularExpression) == nil
        else { return nil }
        if summary != nil { return line }
        guard fitsLength(line, cjkCharacters: 64, words: 30) else { return nil }
        // Keep dots inside names and initialisms out of the sentence count. Only the counting
        // copy changes; the spoken string retains the original spelling and punctuation.
        let forCounting = line.replacingOccurrences(
            of: #"\b((?i:st|mt|ft|mr|mrs|ms|dr|prof)|(?:[A-Za-z]\.)+[A-Za-z])\.(?=\h+\p{L})"#,
            with: "$1", options: .regularExpression)
        let sentences = forCounting.split(whereSeparator: { "。！？!?".contains($0) })
            .flatMap { $0.components(separatedBy: ". ") }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return sentences.count <= maximumSentences ? line : nil
    }
}
