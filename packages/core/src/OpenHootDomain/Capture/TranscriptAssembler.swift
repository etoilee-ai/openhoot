import Foundation
import OpenHootContracts
import OpenHootSupport

package struct Speech: Codable, Equatable, Sendable {
    package var speaker: String?
    package var text: String
    package init(speaker: String? = nil, text: String) {
        self.speaker = speaker
        self.text = text
    }

    package var isSystemSpeech: Bool { DictationSourceLabel.isSystemSpeech(speaker: speaker, text: text) }
    fileprivate func dictationLine(includesSystemSpeech: Bool) -> String {
        guard let label = DictationSourceLabel.visible(speaker, includesSystemSpeech: includesSystemSpeech) else {
            return text
        }
        return "\(label): \(text)"
    }
    package static func dictationText(_ paragraphs: [Speech], includesSystemSpeech: Bool) -> String {
        paragraphs.map { $0.dictationLine(includesSystemSpeech: includesSystemSpeech) }.joined(separator: "\n\n")
    }
    package var json: [String: Any] { ["speaker": speaker as Any? ?? NSNull(), "text": text] }
}

extension TranscriptSentence {
    var speech: Speech { Speech(speaker: speaker, text: text) }
    package var json: [String: Any] {
        var value = speech.json
        if let n { value["n"] = n }
        return value
    }
}

/// Stable final sentences and a replaceable provisional tail. Decimal periods stay inside sentences.
package struct TranscriptAssembler {
    private let keepsVerbatimText: Bool

    package init(keepsVerbatimText: Bool = false) {
        self.keepsVerbatimText = keepsVerbatimText
    }
    package private(set) var sentences: [Speech] = []
    /// The same one-based sentence numbers used by task sources.
    package var record: [TranscriptSentence] {
        sentences.enumerated().map {
            TranscriptSentence(speaker: $1.speaker, text: $1.text, n: $0 + 1)
        }
    }
    /// When each sentence was confirmed, in epoch milliseconds, parallel to `sentences`.
    package private(set) var sentenceTimes: [Double] = []
    package private(set) var hasDictationParagraphs = false
    private var hasConfirmedSystemSpeech = false
    private var includesSystemSpeech: Bool { hasConfirmedSystemSpeech || provisional.contains(where: \.isSystemSpeech) }
    /// Dictation and spoken tasks also need the recognizer's original separators between sentences.
    private var confirmedText = ""
    package var verbatimConfirmed: String {
        // A first system draft can still disappear. Keep the confirmed copy plain until it settles.
        if keepsVerbatimText && hasDictationParagraphs && !hasConfirmedSystemSpeech && includesSystemSpeech {
            return Speech.dictationText(sentences, includesSystemSpeech: true)
        }
        return confirmedText
    }
    package var verbatimTail: String {
        if hasDictationParagraphs {
            guard !provisional.isEmpty else { return "" }
            let separator = sentences.isEmpty ? "" : "\n\n"
            return separator + Speech.dictationText(provisional, includesSystemSpeech: includesSystemSpeech)
        }
        return provisional.reduce(into: open.text) { $0 += $1.text }
    }
    private var open = Speech(text: "")
    private var provisional: [Speech] = []
    private var softStopPending = false
    package var tail: [Speech] {
        if hasDictationParagraphs { return provisional }
        var runs = open.text.isEmpty ? [] : [open]
        for speech in provisional { Self.append(&runs, speech) }
        return runs.compactMap(Self.trimmed)
    }
    package var latest: Speech? { tail.last ?? sentences.last }

    /// Where `quote` was last said: offsets among the letters and digits of everything heard, the
    /// provisional tail included. Final speech only grows, so a span keeps naming the same words.
    package func spoken(_ quote: String) -> Range<Int>? {
        let wanted = TaskLedger.words(quote)
        let heard = TaskLedger.words((sentences + tail).map(\.text).joined())
        guard !wanted.isEmpty, let found = heard.range(of: wanted, options: .backwards) else {
            return nil
        }
        return heard.distance(
            from: heard.startIndex, to: found.lowerBound)..<heard.distance(
                from: heard.startIndex, to: found.upperBound)
    }

    package mutating func accept(_ tokens: [SpeechToken]) {
        provisional = []
        for token in tokens {
            let text = token.text
            guard !text.isEmpty else { continue }
            if token.isDictationParagraph {
                guard text.contains(where: { !$0.isWhitespace }) else { continue }
                let paragraph = Speech(speaker: token.speaker, text: text)
                hasDictationParagraphs = true
                if token.isFinal {
                    confirm(paragraph)
                } else {
                    provisional.append(paragraph)
                }
                continue
            }
            let final = token.isFinal
            if text == "<end>" || text == "<fin>" {
                if final { close() }
                continue
            }
            if text.hasPrefix("<") { continue }
            let speaker = token.speaker
            if !final {
                Self.append(&provisional, Speech(speaker: speaker, text: text))
                continue
            }
            let speakerChanged =
                !open.text.isEmpty && speaker != nil && open.speaker != nil
                && open.speaker != speaker
            if speakerChanged
                || (softStopPending
                    && text.range(of: "^[\\s\\p{Han}]", options: .regularExpression) != nil)
            {
                close()
            }
            open.speaker = speaker ?? open.speaker
            open.text += text
            softStopPending = false
            if open.text.range(
                of: "[。！？!?…][\"”’」』）)]*\\s*$|\\.[\"”’)]*\\s+$", options: .regularExpression)
                != nil || open.text.count > 400
            {
                close()
            } else if open.text.range(of: "\\.[\"”’)]*$", options: .regularExpression) != nil {
                softStopPending = true
            }
        }
    }

    package mutating func flush() {
        provisional = []
        close()
    }
    private mutating func confirm(_ paragraph: Speech) {
        sentences.append(paragraph)
        sentenceTimes.append(nowMS())
        if !hasConfirmedSystemSpeech && paragraph.isSystemSpeech {
            hasConfirmedSystemSpeech = true
            if keepsVerbatimText { confirmedText = Speech.dictationText(sentences, includesSystemSpeech: true) }
        } else if keepsVerbatimText {
            if !confirmedText.isEmpty { confirmedText += "\n\n" }
            confirmedText += paragraph.dictationLine(includesSystemSpeech: hasConfirmedSystemSpeech)
        }
    }
    private mutating func close() {
        if keepsVerbatimText { confirmedText += open.text }
        if let sentence = Self.trimmed(open) {
            sentences.append(sentence)
            sentenceTimes.append(nowMS())
        }
        open = Speech(speaker: open.speaker, text: "")
        softStopPending = false
    }
    private static func trimmed(_ speech: Speech) -> Speech? {
        let text = speech.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return Speech(speaker: speech.speaker, text: text)
    }
    private static func append(_ runs: inout [Speech], _ speech: Speech) {
        if !runs.isEmpty, runs.last?.speaker == speech.speaker || speech.speaker == nil {
            runs[runs.count - 1].text += speech.text
        } else {
            runs.append(speech)
        }
    }
}
