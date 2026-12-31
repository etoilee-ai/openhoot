import Foundation
import OpenHootContracts
import OpenHootPorts

/// A standalone request to transform one short text. Anything requiring context stays with the detector.
package struct QuickTextRequest: Sendable {
    package let instruction: String
    package let source: String
    package let isTranslation: Bool
    let hasClosingTarget: Bool

    /// Identify what the person authorized independently of model availability and focus.
    /// Even a missing or cut selection cannot turn "translate this" into an action.
    static func intent(for finalSpeech: String) -> SpokenRequestIntent {
        let words = finalSpeech.trimmingCharacters(in: .whitespacesAndNewlines)
        if spokenParagraph(words) != nil || command(words) != nil { return .textOnly }
        guard let inline = splitInstruction(words) else { return .general }
        // A recognized edit can still need context. Only the detector may authorize a
        // subsequent action, regardless of which end of the utterance held the command.
        return inline.source == nil ? .editWithContext : .textOnly
    }

    package init?(_ frame: DetectionFrame) {
        guard frame.openHootTask == true, frame.judgeFrom == 1, !frame.hasMoreSpeech, frame.recovered == nil,
            frame.unconfirmed?.isEmpty != false, frame.paused != false,
            let focused = frame.screen?.focused, let spoken = frame.addressed,
            spoken.utf8.count <= 2_048
        else { return nil }
        let states = TaskScreen.words(of: focused)
        guard states.contains("editable"), !states.contains("password_field"), !states.contains("disabled"),
            !states.contains("secure"), !states.contains("webarea")
        else { return nil }

        let words = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let edit: Edit
        let closing: Bool
        if let selection = frame.screen?.selection, !selection.isEmpty {
            // A spoken source plus a selection is ambiguous. Never replace a selection using a cut prefix.
            guard selection.utf8.count <= 2_048, selection.count < TaskScreen.selectionLimit,
                let command = Self.command(words)
            else { return nil }
            edit = command
            source = selection
            closing = false
        } else if let (command, body) = Self.spokenParagraph(words) {
            // The last command explicitly refers to the speech before it. Quoted questions,
            // imperatives and even mentions of translation are part of that source.
            edit = command
            source = body
            closing = true
        } else {
            guard let inline = Self.splitInstruction(words), let body = inline.source else { return nil }
            edit = inline.edit
            source = body
            closing = false
        }
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0.isLetter || $0.isNumber }),
            !trimmed.hasSuffix("…"), !trimmed.hasSuffix("...")
        else { return nil }

        switch edit {
        case .translate(let language):
            isTranslation = true
            hasClosingTarget = closing && language != nil
            instruction =
                language.map { "Translate into \($0)." }
                ?? "Translate Chinese into English and other languages into Chinese."
        case .polish:
            isTranslation = false
            hasClosingTarget = false
            instruction = "Polish the wording in the original language."
        }
    }

    private enum Edit {
        case translate(String?)
        case polish
    }

    /// Recognize a directive at the very end, with or without punctuation at the ASR boundary.
    /// Keep sentence-ending punctuation on the source and drop only a separating comma or colon.
    private static func spokenParagraph(_ words: String) -> (Edit, String)? {
        guard let marker = words.ranges(of: #/[把将]/#).last else { return nil }
        let directive = words[marker.upperBound...].replacing(#/\s+/#, with: "")
        guard
            let match = directive.prefixMatch(
                of: #/(?:(?:我?刚(?:才|刚)|上面|前面|我)(?:说的)?)?这(?:一?段(?:话|文字|内容|文本)?|一?句话|些话)/#),
            let edit = command(String(directive[match.range.upperBound...]))
        else { return nil }
        let body = words[..<marker.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/(?:帮我|给我)$/#, with: "")
            .replacing(#/(?:请|麻烦)$/#, with: "")
            .replacing(#/(?:然后|接着|之后|再)[\s，,]*$/#, with: "")
            .replacing(#/[\s，,：:]+$/#, with: "")
        guard !body.isEmpty, !body.contains(#/(?:别|不要|不用|不能|没有|怎么|请问|是否|不想|不是让你)$/#) else { return nil }
        return (edit, body)
    }

    /// Only a complete command can consume a selection. Keep labels and app names out of the instruction.
    private static func command(_ text: String) -> Edit? {
        let phrase = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/[。.!！]$/#, with: "")
        let english = phrase.replacing(#/^please\s+/#, with: "")
        if english.wholeMatch(of: #/polish(?: (?:this(?: text)?|the (?:selection|selected text)))?/#) != nil {
            return .polish
        }
        if let match = english.wholeMatch(
            of: #/translate(?: (?:this(?: text)?|the (?:selection|selected text)))?(?: (?:in)?to ([a-z]+))?/#)
        {
            return translation(match.1)
        }

        let chinese = phrase.replacing(#/\s+/#, with: "")
            .replacing(#/^然后[，,]?/#, with: "")
            .replacing(#/^(?:请|麻烦)?(?:帮我|给我)?/#, with: "")
            .replacing(#/^(?:把|将)(?:选中的?|下面|接下来)?(?:这一?段(?:文字|话|内容|文本)?|这一?句话|文字|文本|内容|选区|它)/#, with: "")
            .replacing(#/(?:这段文字|这段话|这句话|这段|选中的文字|选中文本|选区)$/#, with: "")
        if chinese.wholeMatch(of: #/润色(?:一下)?/#) != nil { return .polish }
        if let match = chinese.wholeMatch(of: #/(?:翻译(?:一下)?|译|翻(?=[成为]))(?:[成为](.{2,5}))?/#) {
            return translation(match.1)
        }
        if let match = chinese.wholeMatch(of: #/用(.{2,5})(?:写|说)/#) {
            return translation(match.1)
        }
        return nil
    }

    private static func translation(_ target: Substring?) -> Edit? {
        guard let target = target?.lowercased() else { return .translate(nil) }
        if target.wholeMatch(of: #/英[文语]|english/#) != nil { return .translate("English") }
        if target.wholeMatch(of: #/中文|汉语|chinese/#) != nil { return .translate("Chinese") }
        if target.wholeMatch(of: #/日[文语]|japanese/#) != nil { return .translate("Japanese") }
        if target.wholeMatch(of: #/韩[文语]|korean/#) != nil { return .translate("Korean") }
        if target.wholeMatch(of: #/法[文语]|french/#) != nil { return .translate("French") }
        if target.wholeMatch(of: #/德[文语]|german/#) != nil { return .translate("German") }
        if target.wholeMatch(of: #/西班牙语|spanish/#) != nil { return .translate("Spanish") }
        return nil
    }

    private struct InlineEdit {
        let edit: Edit
        let body: String
        var openingSeparator: Character?

        var source: String? {
            if let quoted = body.wholeMatch(of: #/“([^”]+)”[.!?。！？]?/#) { return String(quoted.1) }
            if let quoted = body.wholeMatch(of: #/"([^"]+)"[.!?。！？]?/#) { return String(quoted.1) }
            guard standalone(body) else { return nil }
            // A closing directive fixes the end of the source. Only speech following
            // an opening command can append a separate delivery instruction.
            if let openingSeparator {
                if ",，".contains(openingSeparator), requestsDelivery(body[...]) { return nil }
                for boundary in body.ranges(of: #/(?i)\band\s+|[,，]\s*/#) {
                    if requestsDelivery(body[boundary.upperBound...], after: body[..<boundary.lowerBound]) {
                        return nil
                    }
                }
            }
            return body
        }
    }

    private static func splitInstruction(_ words: String) -> InlineEdit? {
        let separators = "，,：:。"
        if let first = words.firstIndex(where: separators.contains),
            let edit = command(String(words[..<first]))
        {
            let body = words[words.index(after: first)...].trimmingCharacters(in: .whitespacesAndNewlines)
            return InlineEdit(edit: edit, body: body, openingSeparator: words[first])
        }
        let phrase = words.replacing(#/[。.!！]$/#, with: "")
        if let last = phrase.lastIndex(where: separators.contains),
            let edit = command(String(phrase[phrase.index(after: last)...]))
        {
            return InlineEdit(edit: edit, body: phrase[..<last].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Without a separator, require a quoted source or a short, self-contained first-person statement.
        if let match = phrase.wholeMatch(of: #/((?:请|麻烦)?(?:帮我|给我)?翻译?[成为].{2,5}?)(我.+)/#),
            let edit = command(String(match.1)), let body = inlineSource(String(match.2))
        {
            return InlineEdit(edit: edit, body: body)
        }
        if let match = phrase.wholeMatch(of: #/(我.+?)(帮我翻译?[成为].{2,5})/#),
            let edit = command(String(match.2)), let body = inlineSource(String(match.1))
        {
            return InlineEdit(edit: edit, body: body)
        }
        if let match = phrase.wholeMatch(
            of: #/(?:请|麻烦)?(?:帮我|给我)?把(.+?)(?:翻译?|译)[成为](.{2,5})/#),
            let edit = translation(match.2), let body = inlineSource(String(match.1))
        {
            return InlineEdit(edit: edit, body: body)
        }
        if let match = phrase.wholeMatch(of: #/(?i)(?:please )?translate (.+?) (?:in)?to ([a-z]+)/#),
            let edit = translation(match.2), let body = inlineSource(String(match.1))
        {
            return InlineEdit(edit: edit, body: body)
        }
        return nil
    }

    private static func inlineSource(_ text: String) -> String? {
        if text.wholeMatch(of: #/“[^”]+”|"[^"]+"/#) != nil { return text }
        return text.starts(with: #/(?i)(?:I(?: |['’])|we |我(?:们)?(?:明天|今天|下周|会|要|想|已经))/#) ? text : nil
    }

    /// A destination directly after the verb can imply the edited text ("post to Slack").
    /// A different object ("share data with partners") belongs to the source.
    private static func requestsDelivery(_ clause: Substring, after source: Substring = "") -> Bool {
        if clause.starts(with: #/请?(?:发到|转发到|分享到|发布到|上传到)/#) { return true }
        guard
            let verb = clause.prefixMatch(
                of: #/(?i)(?:please\s+)?(?:post|share|publish|forward|upload|submit)\s+/#)
        else { return false }
        let object = clause[verb.range.upperBound...]
        if object.starts(with: #/(?i)(?:to|on|in|with|via)\s+\S/#) { return true }
        if object.starts(
            with:
                #/(?i)(?:(?:the|this|that|my|our|a)\s+)?(?:translation|result|output|rewrite|translated|polished|edited|(?:\w+\s+)?version)\b/#
        ) {
            return true
        }
        let separate =
            source.isEmpty || source.hasSuffix("”") || source.hasSuffix("\"")
            || clause.starts(with: #/(?i)please\s+/#)
        if separate { return object.starts(with: #/(?i)(?:it|this|that|them|the text)\b/#) }
        guard let reference = object.prefixMatch(of: #/(?i)(?:it|this|that|the text)\b\s*/#) else { return false }
        let remainder = object[reference.range.upperBound...]
        // “Share it with partners” can describe the source. A named or definite recipient
        // distinguishes “share it with Alex” or “share it with the team”.
        if let with = remainder.prefixMatch(of: #/(?i)with\s+/#) {
            return remainder[with.range.upperBound...].starts(
                with: #/(?:[\p{Lu}@#]|(?i:the|my|our|your|me|us|him|her|them)\b)/#)
        }
        return remainder.isEmpty || remainder.starts(with: #/(?i)(?:[.!?。！？]|(?:to|on|in|via)\s+)/#)
    }

    /// Spoken content alone can contain a second instruction or refer to an earlier task.
    /// Selected content is inert data and never goes through these tests.
    private static func standalone(_ text: String) -> Bool {
        let body = text.lowercased()
        guard !body.isEmpty, !body.starts(with: #/(?:and\b|并|再把|再将|接着|之后)/#),
            !body.starts(with: #/(?:这|那|它|我?刚才|上面|下面|选中|当前|屏幕|之前|前面|the |this\b|that\b|it\b|my |your |selected )/#),
            !body.contains(#/翻译|润色|取消|算了|不用了|停止|然后|顺便|并且|帮我|给我|发给|发送|发消息|提醒|创建|打开|搜索|查询|查一下|保存|删除|复制|粘贴|几个版本/#),
            !body.contains(
                #/\b(?:translate|polish|cancel|stop|send|email|open|search|save|delete|copy|paste|create|remind)\b/#),
            !body.contains(#/\b(?:then|also|instead|never mind|look up|follow up|another version)\b/#)
        else { return false }
        return true
    }
}
