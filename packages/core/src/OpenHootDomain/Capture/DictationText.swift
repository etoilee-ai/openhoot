import Foundation

/// The text dictation types (docs/design/core/behavior.md, 语音输入): the polish's reply made
/// plain, and one deterministic layout for every text typed, polished or not.
package enum DictationText {
    /// Han and kana. Not Hangul: Korean separates words with spaces.
    private static let cjk = #"\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}"#
    /// Full-width punctuation only CJK text uses: CJK Symbols and Punctuation (without U+3000) and
    /// the full-width forms.
    private static let cjkPunctuation = #"、-〿！-／：-＠［-｀｛-･"#
    /// Marks English uses too (curly quotes, ellipsis, em dash, middle dot): CJK only when CJK is on
    /// the other side.
    private static let shared = #"‘’“”…—·"#

    private static let rules: [(NSRegularExpression, String)] = [
        // No spaces between two CJK characters ("就是 那个" → "就是那个").
        (#"([\#(cjk)])[ \t]+(?=[\#(cjk)])"#, "$1"),
        // None next to full-width punctuation ("？ 好" → "？好").
        (#"[ \t]+(?=[\#(cjkPunctuation)])"#, ""),
        (#"([\#(cjkPunctuation)])[ \t]+"#, "$1"),
        // None next to curly quotes, "…", "—" or "·" when CJK is on the other side.
        (#"([\#(cjk)\#(cjkPunctuation)\#(shared)])[ \t]+(?=[\#(shared)])"#, "$1"),
        (#"([\#(shared)])[ \t]+(?=[\#(cjk)\#(cjkPunctuation)\#(shared)])"#, "$1"),
        // One space between CJK and Latin letters or digits ("用Mac的" → "用 Mac 的"), also after
        // 100%, C++ or C# before CJK.
        (#"([\#(cjk)])(?=[A-Za-z0-9])"#, "$1 "),
        (#"([A-Za-z0-9][%+#]*)(?=[\#(cjk)])"#, "$1 "),
        // Runs of spaces become one; each line's trailing spaces go. Leading indentation stays.
        (#"(\S)[ \t]+"#, "$1 "),
        (#"[ \t]+$"#, ""),
    ].map { pattern, template in
        (try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]), template)
    }

    /// Spacing for every text dictation types, polished or not (pangu style): no spaces between
    /// CJK characters nor next to full-width punctuation, one space between CJK and Latin letters
    /// or digits, runs of spaces collapsed, lines' ends and the whole text trimmed. Newlines and
    /// indentation stay; apart from spaces, text without CJK (C++, TCP/IP, v1.2, URLs, emails) is
    /// left alone.
    package static func format(_ text: String) -> String {
        var value = text
        for (rule, template) in rules {
            value = rule.stringByReplacingMatches(
                in: value, range: NSRange(value.startIndex..., in: value), withTemplate: template)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let thinking = try! NSRegularExpression(
        pattern: #"<think>[\s\S]*?</think>"#)
    private static let tags = try! NSRegularExpression(
        pattern: #"^\s*</?transcript>\s*|\s*</?transcript>\s*$"#)

    /// The polish's reply as text to type: without thinking blocks or the transcript's tags a model
    /// may echo, and with the `&lt;` and `&gt;` the request wrote for `<` and `>` turned back.
    package static func polishReply(_ reply: String) -> String {
        var value = reply
        for rule in [thinking, tags] {
            value = rule.stringByReplacingMatches(
                in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "")
        }
        return value.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
