import Foundation
import OpenHootModelLibrary

/// The acoustic boundary seals a recognition window. A dangling verb, correction or conjunction
/// can still belong to the next window. Delay only the command endpoint, never the transcript.
struct SkydiveCommandBoundary {
    static let preview = StreamingPreset(firstPreviewMs: 480, minDecodeIntervalMs: 360)
    private var pending: (range: Range<Int>, input: String?)?
    private var hasNewWords = false

    /// A held prefix and its continuation share the original speech onset.
    var awaitingContinuation: Bool { pending != nil }

    /// A long utterance can span multiple decoder windows and audio packets.
    /// A silent last window must not hide words confirmed in an earlier window.
    mutating func record(_ event: LiveSegmentEvent) {
        if case .final(_, let text) = event, !text.isEmpty { hasNewWords = true }
    }

    /// Only an isolated input verb is incomplete. A complete literal ending in a word like
    /// "open" is already ready for dispatch. The recognizer may punctuate each pause.
    private static func inputPrefix(_ text: String) -> String? {
        guard text.utf8.count <= 128, !text.isEmpty else { return nil }
        if text.wholeMatch(
            of: #/(?:[啊嗯呃额唔][\s!！,，。.…、]*|(?:请|帮我|麻烦)\s*)*(?:输\s*入|键\s*入)(?:\s*文\s*字)?(?:一下)?(?:吧|啊|嗯|呃)?/#
        ) != nil {
            return "输入"
        }
        if text.wholeMatch(
            of: #/(?i:(?:(?:um+|uh+|ah+|please)[\s,!.…]+)*(?:type|input|enter +text)(?:[\s,!.…]+(?:please|um+|uh+))?)/#
        ) != nil {
            return "type "
        }
        return nil
    }

    /// Rewrite the final token inside this batch, before LocalSpeechStream publishes it.
    /// A model window within a long utterance can be a literal, so never rewrite that seam.
    mutating func close(_ range: Range<Int>, previousText: inout String, events: inout [LiveSegmentEvent]) {
        // An empty interruption must neither consume the pending prefix nor restart its timer.
        // Without a pending prefix, forward the empty endpoint so the UI can mark it missed.
        guard pending == nil || hasNewWords else { return }
        hasNewWords = false
        if holdIfIncomplete(previousText, range: range) {
            if let prefix = pending?.input, case .final(let samples, _) = events.last,
                samples.lowerBound == range.lowerBound
            {
                events[events.count - 1] = .final(samples: samples, text: prefix)
                previousText = prefix
            }
            return
        }
        previousText = ""
        events.append(.utteranceEnded(samples: range))
    }

    mutating func holdIfIncomplete(_ final: String, range: Range<Int>) -> Bool {
        let text = final.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if pending?.input != nil {
            pending = nil
            return false
        }
        if let prefix = Self.inputPrefix(text) {
            pending = (range, prefix)
            return true
        }
        if text.prefixMatch(of: #/(?:请帮我|帮我|请)?输入(?:文字)?\s*.+|(?i:(?:please +)?type +.+)/#) != nil {
            pending = nil
            return false
        }
        let last = text.split(whereSeparator: \.isWhitespace).last?.lowercased() ?? ""
        let waits =
            [
                "open", "press", "click", "select", "search", "find", "for", "in", "and", "then", "or",
                "the", "to", "send", "message", "actually", "instead", "wait", "um", "uh",
            ].contains(last)
            || [
                "打开", "切到", "点击", "搜索", "查找", "选择", "帮我", "然后", "还有", "或者", "和", "把",
                "发消息", "发消息给", "发给", "请给", "发微信给", "给", "改成", "不是", "不对", "等等", "那个", "嗯", "呃",
            ].contains(where: text.hasSuffix)
        pending = waits ? (range, nil) : nil
        return waits
    }

    mutating func settled(through sample: Int, hearingSpeech: Bool) -> Range<Int>? {
        guard let pending, !hearingSpeech, sample - pending.range.upperBound >= AudioClip.sampleRate else { return nil }
        self.pending = nil
        return pending.range
    }
}
