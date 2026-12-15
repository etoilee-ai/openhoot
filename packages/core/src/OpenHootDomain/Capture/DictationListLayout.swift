import Foundation

extension DictationText {
    /// Pick the text to deliver while both the ASR transcript and the model's answer are available.
    /// An empty finished answer still means there is nothing to type.
    package static func acceptedPolish(_ polish: String?, for transcript: String) -> String {
        guard let polish else { return transcript }
        guard polish.contains(where: { !$0.isWhitespace }) else { return "" }
        guard polish != transcript else { return polish }
        let edited = DictationListItem.read(polish)
        let heard = DictationListItem.read(transcript)
        guard
            edited.count > 1 || heard.count > 1
                || edited.contains(where: \.hasExplicitMarker) || heard.contains(where: \.hasExplicitMarker)
        else { return polish }
        guard heard.count == edited.count,
            zip(heard, edited).allSatisfy({ $0.permits($1) })
        else { return transcript }
        return polish
    }
}

private struct DictationListItem {
    enum Label: Equatable {
        case bullet
        case number(Int)
    }
    enum Form { case printed, inline, spoken, bareOrdinal }
    let label: Label
    let form: Form
    let opening: String
    // One “一是” or “First,” can also be introduced or dropped. A lone “first release” is ambiguous.
    var hasExplicitMarker: Bool { form == .printed || form == .spoken }

    func permits(_ edit: Self) -> Bool {
        guard label == edit.label else { return false }
        // "第一版", "first release" and a sentence ending in a digit are ambiguous. They
        // support a list label only when its opening word (or ideograph) survives the edit.
        if (form == .bareOrdinal || form == .inline) && (edit.form == .printed || edit.form == .inline) {
            return !opening.isEmpty && opening == edit.opening
        }
        return true
    }

    private static let numeral = #"(?:[0-9]+|[零〇一二三四五六七八九十百千万两兩]+)"#
    // Spoken labels start a clause. A period in a version and the colon in a time do not
    // introduce an item. Read inline "1. … 2. …" as well as labels on separate lines.
    private static let markers = try! NSRegularExpression(
        pattern: #"""
            (?xm)
            ^\h* (?<bullet> [-*+](?=\h) | [•●▪◦‣] )
            |
            (?: ^ | (?<=[,;:!?。！？、]) | (?<=\.) (?=\h) ) \h*
            (?:
                \( (?<parenthesized>\#(numeral)) \)
              | (?<circled>[①-⑳])
              | (?<written>\#(numeral)) (?: [、)] | \.(?=\h|\p{Script=Han}|$) )
              | 第\h* (?<chinese>\#(numeral)) (?:[点點项項条條步])?
              | (?<point>\#(numeral)) 是
              | (?<english> (?:[a-z]+-)*(?:first|second|third|[a-z]+th)\b | [a-z]+(?=\h*[,:]) )
              | (?<count>\#(numeral)) (?=[,:](?![0-9]))
            )
            | (?<=\h) (?<inline>[0-9]+) (?:[、)]|\.(?=\h|\p{Script=Han}))
            """#)

    private static func spellOut(_ locale: String) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.numberStyle = .spellOut
        return formatter
    }
    private static let chinese = spellOut("zh_CN")
    private static let english = spellOut("en_US")

    static func read(_ text: String) -> [Self] {
        let text = text.folding(
            options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let matches = markers.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            if match.range(withName: "bullet").location != NSNotFound {
                return Self(label: .bullet, form: .printed, opening: "")
            }
            guard let markerRange = Range(match.range, in: text) else { return nil }
            for group in ["parenthesized", "circled", "written", "inline", "chinese", "point", "english", "count"] {
                guard let range = Range(match.range(withName: group), in: text) else { continue }
                let token = String(text[range])
                let formatter = group == "english" ? english : chinese
                let singleDigit = token.count == 1 ? token.first?.wholeNumberValue : nil
                guard let number = Int(token) ?? singleDigit ?? formatter.number(from: token)?.intValue else {
                    continue
                }
                let tail = text[markerRange.upperBound...].drop(while: \.isWhitespace)
                let form: Form
                switch group {
                case "written", "parenthesized", "circled": form = .printed
                case "inline": form = .inline
                case "point": form = .spoken
                default: form = tail.first?.isPunctuation == false ? .bareOrdinal : .spoken
                }
                // Han text has no word spaces; do not anchor the entire clause to the label.
                let opening =
                    tail.unicodeScalars.first?.properties.isIdeographic == true
                    ? String(tail.prefix(1)) : String(tail.prefix { $0.isLetter || $0.isNumber })
                return Self(label: .number(number), form: form, opening: opening)
            }
            return nil
        }
    }
}
