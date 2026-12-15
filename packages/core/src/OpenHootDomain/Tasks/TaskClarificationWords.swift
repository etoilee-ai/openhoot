import Foundation

/// Input vocabulary used to check which parts of a spoken clarification reached the task labels.
enum TaskClarificationWords {
    static func tokens(in text: String) -> [String] {
        let folded = text.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
        var result: [String] = []
        folded.enumerateSubstrings(in: folded.startIndex..<folded.endIndex, options: .byWords) { word, _, _, _ in
            if let word { result.append(word) }
        }
        return result
    }

    private static let conversationalPadding: Set<String> = [
        "please", "kindly", "thanks", "um", "uh", "嗯", "呃", "啊", "请", "麻烦", "谢谢", "吧", "呀", "呢",
    ]

    static func answerTerms(_ quote: String) -> Set<String> {
        var answer = tokens(in: quote)[...]
        while let first = answer.first, conversationalPadding.contains(first) { answer = answer.dropFirst() }
        while let last = answer.last, conversationalPadding.contains(last) { answer = answer.dropLast() }
        // "In Seoul, please" and "在首尔吧" name Seoul. Keep the preposition in "opt in".
        if answer.count > 1, let first = answer.first, first == "in" || first == "在" {
            answer = answer.dropFirst()
        }
        return Set(answer)
    }
}
