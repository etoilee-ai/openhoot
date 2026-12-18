import Foundation

/// Speech boundaries and search hints. The planner receives the original spoken words.
enum SkydiveUtterance {
    /// A search suggestion only. Transliteration cannot establish a person's identity.
    static func phoneticQuery(_ query: String) -> String? {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.wholeMatch(of: #/\p{Han}{2,4}/#) != nil,
            let reading = name.applyingTransform(.mandarinToLatin, reverse: false)
        else { return nil }
        // Remove the four tone marks while preserving the distinction between ü and u.
        let plain = reading.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            ![0x0304, 0x0301, 0x030C, 0x0300].contains($0.value)
        }
        let words = String(plain).precomposedStringWithCanonicalMapping.lowercased().split(separator: " ")
        guard words.count == name.count, words.allSatisfy({ $0.wholeMatch(of: #/[a-zü]+/#) != nil }) else { return nil }
        let split = words.count > 2 && compoundSurnames.contains(String(name.prefix(2))) ? 2 : 1
        return words.prefix(split).joined().capitalized + " " + words.dropFirst(split).joined().capitalized
    }

    private static let compoundSurnames: Set<String> = [
        "欧阳", "歐陽", "司马", "司馬", "上官", "诸葛", "諸葛", "夏侯", "皇甫", "慕容", "司徒", "司空", "令狐", "宇文", "东方", "東方",
    ]

    static func instruction(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func withoutFillers(_ text: String) -> String {
        instruction(text).replacing(
            #/^(?:(?:嗯+|呃+|唔+|额+|啊+|唉+|(?i:um+|uh+|ah+|hm+))(?:[\s,，.。!！、…?？;；:：]+|$))+/#, with: "")
    }

    /// A model can mistake a narrative about an action for permission to take that action.
    /// Reject first-person statements and negated requests before any tool becomes available.
    static func acceptsRequest(_ text: String, followUp: Bool = false) -> Bool {
        let phrase = request(text).trimmingCharacters(
            in: .whitespacesAndNewlines.union(.punctuationCharacters)
        )
        .lowercased().replacingOccurrences(of: "’", with: "'")
        guard !phrase.isEmpty, phrase.utf8.count <= 4096 else { return false }
        let words = phrase.split { $0.isWhitespace || $0 == "," }.prefix(3)
        if !followUp, let subject = words.first,
            ["i", "i'm", "i've", "we", "we're", "they", "he", "she", "it"].contains(subject)
        {
            return false
        }
        let negatives = ["don't ", "do not ", "please don't ", "please do not ", "never ", "stop ", "cancel "]
        if negatives.contains(where: phrase.hasPrefix) { return false }
        if ["不要", "不用", "请不要", "请别", "别", "禁止", "不许"].contains(where: phrase.hasPrefix) { return false }
        return followUp
            || ![
                "刚才", "之前", "我在", "我刚", "我已经", "我平时",
                "他说", "她说", "我说", "他们",
            ].contains(where: phrase.hasPrefix)
    }

    static func isCorrection(_ text: String) -> Bool {
        let words = withoutFillers(text)
        return words.contains(
            #/^(?:(?:不[，,、\s]*){2,}|(?:不是|不对|改成|说错了|换成|我刚才说|我是说)|(?i:actually|correction|instead|i meant|no)[\s,!.]+)/#)
    }

    /// The framing can be ignored when testing for a missing verb or argument.
    /// Never use this normalized text as the user's instruction or dictated text.
    static func request(_ raw: String) -> String {
        withoutFillers(raw).replacing(
            #/^(?:我\s*(?:想要?|要|希望|需要)[\s，,。]*[你您]?\s*)?(?:(?:麻烦|请)\s*[你您]?\s*|(?i:please +))?(?:(?:帮我|替我|代我)\s*)?/#,
            with: "")
    }

    static func needsText(_ instruction: String) -> Bool {
        let words = request(instruction).trimmingCharacters(in: CharacterSet(charactersIn: "，,。.!！；;：:、… "))
        return words.wholeMatch(
            of: #/(?:输入|键入)(?:文字)?(?:一下)?|就?说|内容[是为]|发\s*送|(?i:type|input|enter +text|say|send)/#
        ) != nil
    }

    static func isNoise(_ text: String) -> Bool {
        withoutFillers(text).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
    }

    /// Quoted speech and attribution are not new desktop instructions.
    /// A directive containing quoted text still starts with the directive.
    static func isReportedSpeech(_ text: String) -> Bool {
        let words = withoutFillers(text)
        return words.contains(
            #/^(?:(?:他|她|他们|她们|有人)(?:刚才|刚刚)?(?:说|问)|(?i:(?:he|she|they|someone)\s+(?:said|asked)\b))/#)
    }

    /// Only a whole, unquoted interruption clears the conversation. A stop
    /// word inside a longer utterance is part of that utterance.
    static func isCancellation(_ text: String) -> Bool {
        let separators = CharacterSet(charactersIn: "，,。.!！、… ")
        var words = withoutFillers(text).trimmingCharacters(in: separators)
        let parts = words.components(separatedBy: separators).filter { !$0.isEmpty }
        if parts.count > 1, let first = parts.first, parts.allSatisfy({ $0.lowercased() == first.lowercased() }) {
            words = first
        }
        return words.wholeMatch(
            of:
                #/(?:请|先)?(?:停(?:止|下|一下)?|暂停|结束|取消|算了|不用了|别发了?|不要发(?:送)?了?)(?:当前任务|这个任务|这次操作|操作|吧)?|(?i:(?:please +)?(?:stop|pause|cancel|never mind|don['’]t send|do not send)(?: +(?:it|(?:this|the) task))?)/#
        ) != nil
    }
}
