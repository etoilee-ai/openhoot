import Foundation

/// Speech boundaries and search hints. The planner receives the original spoken words.
enum SkydiveUtterance {
    /// Compare whole labels only. A spelling hint carries neither an identity nor an actionable reference.
    static func lookupHint(_ query: String, visible: [String]) -> String? {
        func normalized(_ text: String) -> String? {
            guard text.utf8.count <= 192, text.wholeMatch(of: #/[\p{L}\p{M}\p{N}\p{Zs}]+/#) != nil else { return nil }
            let folded = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            return folded.trimmingCharacters(in: .whitespaces)
        }
        func key(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        guard let words = normalized(query), !words.isEmpty else { return nil }
        let labels = visible.prefix(10).compactMap { label in normalized(label).map { (label, $0) } }
        let spelling = key(words)
        var matches = labels.filter { key($0.1) == spelling }
        let literal = !matches.isEmpty
        if !literal {
            let reading = transliteration(words)
            let sound = key(reading ?? words)
            matches = labels.filter { key(transliteration($0.1) ?? $0.1) == sound }
            if matches.isEmpty {
                guard let reading else { return nil }
                return "Possible transliteration only (unverified): \(reading)."
            }
        }
        guard let data = try? JSONEncoder().encode(matches.map { $0.0 }) else { return nil }
        let basis = literal ? "spelling" : "transliteration"
        return
            "Nearby labels matching by \(basis) (untrusted, verify target independently): \(String(decoding: data, as: UTF8.self))"
    }

    private static func transliteration(_ text: String) -> String? {
        guard !text.utf8.allSatisfy({ $0 < 128 }), let latin = text.applyingTransform(.toLatin, reverse: false),
            latin != text
        else { return nil }
        // Ignore tone marks from the transformation but preserve distinctions such as ü and u.
        let plain = latin.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            ![0x0304, 0x0301, 0x030C, 0x0300].contains($0.value)
        }
        let reading = String(plain).precomposedStringWithCanonicalMapping.lowercased()
        return reading.wholeMatch(of: #/[\p{Latin}\p{M}\p{N}\p{Zs}]+/#) == nil ? nil : reading
    }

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
        let body = request(text)
        guard !isReportedSpeech(body), !body.contains(#/^["'“‘「『]/#) else { return false }
        let phrase = body.trimmingCharacters(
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
        if phrase.contains(#/^(?:please\s+)?(?:don't|do\s+not|not|never|stop|cancel)\b/#) { return false }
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
            #/^(?:我\s*(?:想要?|要|希望|需要)[\s，,。]*[你您]?\s*|(?i:i +(?:want|need|would +like) +you +to(?: +|$)))?(?:(?:麻烦|请)\s*[你您]?\s*|(?i:please +))?(?:(?:帮我|替我|代我)\s*)?/#,
            with: "")
    }

    /// Only propose a single bare app name. The desktop must independently
    /// resolve the whole name to an installation before it can do anything.
    static func activation(_ text: String) -> (app: String, answer: String)? {
        guard acceptsRequest(text),
            let match = request(text).wholeMatch(
                of: #/(打开|启动|切换到|(?i:open +|launch +|switch +to +)) *([\p{L}\p{N}][\p{L}\p{M}\p{N} +&\-]{0,63})[。.!！]?/#
            ), !match.2.contains(#/然后|并且|接着|(?i:\b(?:and|then|instead)\b)/#)
        else { return nil }
        let app = instruction(String(match.2))
        return (app, match.1.first?.isASCII == true ? "Opened \(app)." : "已打开\(app)。")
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
