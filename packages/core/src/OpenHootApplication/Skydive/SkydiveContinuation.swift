import Foundation
import NaturalLanguage

/// Hold an endpoint only when speech still lacks a clause or argument.
/// Joining fragments never selects an app, tool or action.
enum SkydiveContinuation {
    private static let pauses = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。.!！?？；;：:、…"))

    // A new clause may begin with an object or a preposition instead of an action.
    private static func boundary(_ text: String) -> Regex<(Substring, Substring, Substring)>.Match? {
        text.firstMatch(
            of:
                #/^(.*)(然后|接着|之后|并且|或者|→|->|(?i:\b(?:and|then|or)\b)|[，,。；;、])\s*(?=(?:请|帮我|打开|启动|点|按|选择|选中|搜索|查找|给|向|把|将|在|用|输入|键入|就说|内容[是为]|(?i:\b(?:please|type|input|say|send|message|click|press|open|search)\b)))/#
        )
    }

    private static func lastClause(_ text: String) -> String {
        let tail = boundary(text).map { String(text[$0.range.upperBound...]) } ?? text
        return SkydiveUtterance.request(tail).replacing(
            #/^(?:(?:请|麻烦|能不能|可不可以|可以|能否|能|帮我|替我|你|您|先|再|(?i:(?:(?:can|could|would|will) +you|please|help +me(?: +to)?|first)\b))[\s,，、]*)+/#,
            with: "")
    }

    /// A final endpoint can already name the destination before the body
    /// arrives. Pass the whole utterance to the planner, never execute a prefix.
    static func preparationCue(_ instruction: String) -> String? {
        let text = instruction.trimmingCharacters(in: pauses)
        guard let split = boundary(text), !["或者", "or"].contains(split.2.lowercased()) else { return nil }
        let cue = lastClause(String(text[split.range.upperBound...]))
        guard SkydiveUtterance.needsText(cue) else { return nil }
        let prefix = String(split.1).trimmingCharacters(in: pauses)
        guard SkydiveUtterance.acceptsRequest(prefix), !SkydiveUtterance.isNoise(prefix), !incomplete(prefix)
        else { return nil }
        return cue
    }

    static func incomplete(_ instruction: String, canReferBack: Bool = false) -> Bool {
        let text = instruction.trimmingCharacters(in: pauses)
        guard !text.isEmpty, text.utf8.count <= 4096, !SkydiveUtterance.isNoise(text) else { return false }
        // An omitted object can refer to the active task. Only the planner can
        // resolve it against current evidence. Never infer literal text here.
        if canReferBack,
            SkydiveUtterance.request(text).wholeMatch(
                of: #/(?:点(?:击)?|打开|选[择中]|发送)(?:一下)?|(?i:click|open|select|send)/#
            ) != nil
        {
            return false
        }
        // A verb in a literal is data, even if it occurs right at the endpoint.
        if SkydiveUtterance.needsText(text) { return true }
        if text.contains(
            #/(?:输入|键入|就说|内容[是为]|(?i:\b(?:type|input|enter +text|say|saying)\b))[\s，,：:。]*[^\s，,：:。]/#)
        {
            return false
        }
        if text.contains(#/(?:然后|接着|之后|并且|或者|再|→|->|(?i:\b(?:and|then|or|and then|after that)))$/#) {
            return true
        }
        let clause = lastClause(text)
        if clause.isEmpty || SkydiveUtterance.needsText(clause) { return true }
        // A speech endpoint can land between a determiner and the noun it introduces.
        // Don't treat an isolated letter used as a key or label as an article.
        if clause.contains(#/(?i:\s+(?:a|an|the))$/#) {
            return !clause.contains(#/(?i:\b(?:press|click|select|key|letter|option|search for) a)$/#)
        }
        if clause.wholeMatch(
            of:
                #/(?i:(?:(?:open|launch|click(?: +on)?|press|select|find|search(?: +for)?|switch(?: +to)?|go +to)(?: +(?:a|an|the))?|message|send +(?:a +)?(?:message|text)(?: +to)?|send +to|(?:in|on|using|to)))/#
        ) != nil {
            return true
        }
        if clause.contains(#/^(?i:in|on|using|via) +\S/#) {
            if clause.contains(#/(?i: +(?:open|click|press|select|search|find|type|send|message) +\S)/#) {
                return false
            }
            return lacksPredicate(clause, language: .english)
        }
        let phrase = clause.filter { !$0.isWhitespace }
        if let quantity = phrase.firstMatch(of: #/[一二两三四五六七八九十百千万几\d]{1,8}[个件份封张本幅台条段支篇套页项首间座家部组册款副位名种场对类枚束片卷节门]$/#) {
            let prefix = phrase[..<quantity.range.lowerBound]
            // Ordinals, relative navigation and copies of an existing object
            // can end in a quantity without an omitted noun.
            if !prefix.isEmpty,
                !prefix.contains(#/(?:第|上|下|前|后|这|那|另(?:外)?|最后|倒数|分别|各|复制|复印|打印|备份|保存|保留|再来|换|选|选中|删除|移除|增加|减少)$/#)
            {
                return true
            }
        }
        if phrase.wholeMatch(
            of:
                #/(?:打开|启动|切换到?|切到|唤起|点击|点|按下|按|选择|选中|搜索|搜|查找)(?:一下)?|(?:发(?:送)?(?:一?[个条])?(?:消息|信息)?给|发(?:送)?(?:一?[个条])?(?:消息|信息))|把|将|给|向|在|用|通过/#
        ) != nil {
            return true
        }
        if phrase.contains(#/^(?:打开|启动|切换到|在|用|通过).+?发(?:送)?(?:一?[个条])?(?:消息|信息)?给$/#) { return true }
        if phrase.contains(#/^(?:打开|启动|切换到|在|用|通过).+?(?:给|向)/#),
            !phrase.contains(#/发(?:送)?(?:一?[个条])?(?:消息|信息)?给./#),
            let start = phrase.lastIndex(where: { $0 == "给" || $0 == "向" })
        {
            return unfinishedPhrase(String(phrase[start...]))
        }
        guard phrase.contains(#/^(?:把|将|给|向|用|在|通过)/#) else { return false }
        return unfinishedPhrase(phrase)
    }

    private static func unfinishedPhrase(_ text: String) -> Bool {
        if text.contains(#/(?:移动?到|复制到|切换到|保存到|放到|存为|改为|改成|换成|翻译成|发给|发送给|发(?:送)?(?:一?[条个])?)$/#) { return true }
        if text.contains(#/(?:发(?:送)?(?:一?[条个])?(?:消息|信息)|发给.|(?:移|放|复制|保存)到.|切换到.)/#) { return false }
        if text.contains(#/^(?:在|用|通过).+(?:里|中|上)(?:搜索|点击|选择|查找|打开)(?:一下)?$/#) { return true }
        return lacksPredicate(text, language: .simplifiedChinese)
    }

    /// Only prepositional phrases need the local tagger. A verb inside a Chinese
    /// relative clause modifies the noun and cannot complete the command.
    private static func lacksPredicate(_ text: String, language: NLLanguage) -> Bool {
        let range = text.startIndex..<text.endIndex
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.setLanguage(language, range: range)
        var object = false
        var predicate = false
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace]) { tag, token in
            guard token.lowerBound != range.lowerBound else { return true }
            // A relative clause can qualify a noun in a later clause without
            // erasing an earlier complete action. Missing trailing arguments
            // and standalone conjunctions have already been handled above.
            if predicate, tag == .punctuation || tag == .conjunction { return false }
            if text[token] == "的" {
                object = false
                predicate = false
            } else {
                if object, tag == .verb, text[token] != "应用" { predicate = true }
                object = true
            }
            return true
        }
        return !predicate
    }

    /// A second complete imperative can replace a false start. Keep the
    /// boundary for literal text, a location, or the second half of a sequence.
    static func restarts(_ prefix: String, with fragment: String) -> Bool {
        let first = SkydiveUtterance.request(prefix).trimmingCharacters(in: pauses)
        let next = SkydiveUtterance.request(fragment).trimmingCharacters(in: pauses)
        guard !first.isEmpty, !next.isEmpty, !SkydiveUtterance.needsText(lastClause(first)),
            !first.contains(#/(?:然后|接着|之后|并且|或者|再|→|->|(?i:\b(?:and|then|or|after that)))$/#),
            !first.contains(#/[，,。；;、]/#), !incomplete(fragment)
        else { return false }
        func startsWithVerb(_ text: String) -> Bool {
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = text
            tagger.setLanguage(
                text.first?.isASCII == true ? .english : .simplifiedChinese,
                range: text.startIndex..<text.endIndex)
            return tagger.tag(at: text.startIndex, unit: .word, scheme: .lexicalClass).0 == .verb
        }
        return startsWithVerb(first) && startsWithVerb(next)
    }

    /// A literal occupies its own speech segment. Keep it intact even when its
    /// first words repeat the instruction, and quote it before any overlap check.
    static func join(_ prefix: String, _ fragment: String) -> String {
        let start = prefix.trimmingCharacters(in: pauses)
        let end = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !start.isEmpty, SkydiveUtterance.isNoise(end) { return prefix }
        guard !start.isEmpty, !end.isEmpty else { return start + end }
        if SkydiveUtterance.needsText(lastClause(start)) {
            guard let literal = try? JSONEncoder().encode(end) else { return prefix }
            return start + " " + String(decoding: literal, as: UTF8.self)
        }
        // For a command continuation, require a repeated phrase or whole word.
        // A single matching character may just be the start of a different word.
        let token = #/\p{Han}|[\p{Latin}\p{N}]+|[^\s，,。.!！?？；;：:、…]/#
        let old = Array(start.matches(of: token).suffix(128))
        let new = Array(end.matches(of: token).prefix(128))
        for count in stride(from: min(old.count, new.count), through: 1, by: -1) {
            let suffix = old.suffix(count)
            if let first = suffix.first, count > 1 || first.output.count > 1,
                suffix.elementsEqual(new.prefix(count), by: { $0.output.lowercased() == $1.output.lowercased() })
            {
                return start[..<first.range.lowerBound] + end
            }
        }
        let space = start.last?.isASCII == true || end.first?.isASCII == true
        return start + (space ? " " : "") + end
    }
}
