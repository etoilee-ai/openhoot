import Foundation
import OpenHootContracts
import OpenHootPorts

/// A standalone request to transform one short text. Anything requiring context stays with the detector.
package struct QuickTextRequest: Sendable {
    package let instruction: String
    package let source: String
    package let isTranslation: Bool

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
        if let selection = frame.screen?.selection, !selection.isEmpty {
            // A spoken source plus a selection is ambiguous. Never replace a selection using a cut prefix.
            guard selection.utf8.count <= 2_048, selection.count < TaskScreen.selectionLimit,
                let command = Self.command(words)
            else { return nil }
            edit = command
            source = selection
        } else {
            guard let (command, body) = Self.inline(words), Self.standalone(body) else { return nil }
            edit = command
            source = body
        }
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0.isLetter || $0.isNumber }),
            !trimmed.hasSuffix("…"), !trimmed.hasSuffix("...")
        else { return nil }

        switch edit {
        case .translate(let language):
            isTranslation = true
            instruction =
                language.map { "Translate into \($0)." }
                ?? "Translate Chinese into English and other languages into Chinese."
        case .polish:
            isTranslation = false
            instruction = "Polish the wording in the original language."
        }
    }

    private enum Edit {
        case translate(String?)
        case polish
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
            .replacing(#/^(?:请|麻烦)?(?:帮我|给我)?/#, with: "")
            .replacing(#/^(?:把|将)(?:选中的?)?(?:这段文字|这段话|这句话|这段|文字|文本|内容|选区|它)/#, with: "")
            .replacing(#/(?:这段文字|这段话|这句话|这段|选中的文字|选中文本|选区)$/#, with: "")
        if chinese == "润色" || chinese == "润色一下" { return .polish }
        if let match = chinese.wholeMatch(of: #/(?:翻译(?:一下)?|译|翻(?=[成为]))(?:[成为](.{2,5}))?/#) {
            return translation(match.1)
        }
        if let match = chinese.wholeMatch(of: #/用(.{2,5})(?:写|说)/#) {
            return translation(match.1)
        }
        return nil
    }

    private static func translation(_ target: Substring?) -> Edit? {
        guard let target else { return .translate(nil) }
        switch target.lowercased() {
        case "英文", "英语", "english": return .translate("English")
        case "中文", "汉语", "chinese": return .translate("Chinese")
        case "日文", "日语", "japanese": return .translate("Japanese")
        case "韩文", "韩语", "korean": return .translate("Korean")
        case "法文", "法语", "french": return .translate("French")
        case "德文", "德语", "german": return .translate("German")
        case "西班牙语", "spanish": return .translate("Spanish")
        default: return nil
        }
    }

    private static func inline(_ words: String) -> (Edit, String)? {
        let separators = "，,：:。"
        if let first = words.firstIndex(where: separators.contains),
            let edit = command(String(words[..<first]))
        {
            return (edit, String(words[words.index(after: first)...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let phrase = words.replacing(#/[。.!！]$/#, with: "")
        if let last = phrase.lastIndex(where: separators.contains),
            let edit = command(String(phrase[phrase.index(after: last)...]))
        {
            return (edit, String(phrase[..<last]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Without a separator, require a quoted source or a short, self-contained first-person statement.
        if let match = phrase.wholeMatch(of: #/((?:请|麻烦)?(?:帮我|给我)?翻译?[成为].{2,5}?)(我.+)/#),
            let edit = command(String(match.1)), let body = inlineSource(String(match.2))
        {
            return (edit, body)
        }
        if let match = phrase.wholeMatch(of: #/(我.+?)(帮我翻译?[成为].{2,5})/#),
            let edit = command(String(match.2)), let body = inlineSource(String(match.1))
        {
            return (edit, body)
        }
        if let match = phrase.wholeMatch(
            of: #/(?:请|麻烦)?(?:帮我|给我)?把(.+?)(?:翻译?|译)[成为](.{2,5})/#),
            let edit = translation(match.2), let body = inlineSource(String(match.1))
        {
            return (edit, body)
        }
        if let match = phrase.wholeMatch(of: #/(?i)(?:please )?translate (.+?) (?:in)?to ([a-z]+)/#),
            let edit = translation(match.2), let body = inlineSource(String(match.1))
        {
            return (edit, body)
        }
        return nil
    }

    private static func inlineSource(_ text: String) -> String? {
        if let match = text.wholeMatch(of: #/[“"](.+)[”"]/#) { return String(match.1) }
        return text.starts(with: #/(?i)(?:I(?: |['’])|we |我(?:们)?(?:明天|今天|下周|会|要|想|已经))/#) ? text : nil
    }

    /// Spoken content alone can contain a second instruction or refer to an earlier task.
    /// Selected content is inert data and never goes through these tests.
    private static func standalone(_ text: String) -> Bool {
        let body = text.lowercased()
        guard !body.starts(with: #/(?:这|那|它|我?刚才|上面|下面|选中|当前|屏幕|之前|前面|the |this\b|that\b|it\b|my |your |selected )/#),
            !body.contains(#/翻译|润色|取消|算了|不用了|停止|然后|顺便|并且|帮我|给我|发给|发送|发消息|提醒|创建|打开|搜索|查询|查一下|保存|删除|复制|粘贴|几个版本/#),
            !body.contains(
                #/\b(?:translate|polish|cancel|stop|send|email|open|search|save|delete|copy|paste|create|remind)\b/#),
            !body.contains(#/\b(?:then|also|instead|never mind|look up|follow up|another version)\b/#)
        else { return false }
        return true
    }
}
