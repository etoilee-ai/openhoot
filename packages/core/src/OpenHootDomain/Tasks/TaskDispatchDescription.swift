import Foundation
import OpenHootSupport

import struct OpenHootContracts.CoreProblem

/// A task card and its one-line dispatch announcement for the same revision.
package struct TaskDispatchDescription: Codable, Equatable, Sendable {
    package let title: String
    package let dispatchText: String

    private static let placeholder = "{answer}"
    package static let progressPrefix = "RESUMED:"

    private init(title: String, dispatchText: String) {
        self.title = title
        self.dispatchText = dispatchText
    }

    /// A separate toast is usable only if it carries the resolved action. Preserve significant
    /// internal punctuation such as decimal points in amounts or versions.
    private init(action: String, proposedDispatch: String? = nil) {
        let phrase = action.trimmingCharacters(in: .init(charactersIn: ".!?。！？"))
        if let proposedDispatch, !phrase.isEmpty,
            proposedDispatch.range(of: phrase, options: [.caseInsensitive, .widthInsensitive]) != nil
        {
            self.init(title: action, dispatchText: proposedDispatch)
        } else {
            self.init(title: action, dispatchText: action)
        }
    }

    private init?(_ fields: [String: Any]?, allowsPlaceholder: Bool = false) {
        guard let title = Self.line(fields?["title"] as? String, allowsPlaceholder: allowsPlaceholder),
            let dispatch = Self.line(fields?["dispatchText"] as? String, allowsPlaceholder: allowsPlaceholder)
        else { return nil }
        self.init(title: title, dispatchText: dispatch)
    }

    private static func line(_ value: String?, allowsPlaceholder: Bool = false) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = allowsPlaceholder ? text.replacingOccurrences(of: placeholder, with: "") : text
        guard !text.isEmpty, text.unicodeScalars.count <= 200, !plain.contains("{"), !plain.contains("}"),
            text.rangeOfCharacter(from: .controlCharacters) == nil,
            TaskSpokenReply.select(text, maximumSentences: 1) == text
        else { return nil }
        return text
    }

    static func template(_ fields: Any?) -> Self? {
        guard let template = Self(fields as? [String: Any], allowsPlaceholder: true),
            [template.title, template.dispatchText].allSatisfy({
                $0.components(separatedBy: placeholder).count == 2
            })
        else { return nil }
        return template
    }

    func filling(option: String) -> Self? {
        Self([
            "title": title.replacingOccurrences(of: Self.placeholder, with: option),
            "dispatchText": dispatchText.replacingOccurrences(of: Self.placeholder, with: option),
        ])
    }

    /// A local executor may describe a free-form reply in its existing progress stream.
    package static func progress(_ line: String) -> Self? {
        guard line.hasPrefix(progressPrefix), line.utf8.count <= 2048,
            !line.contains(where: \.isNewline),
            let fields = try? jsonObject(Data(line.dropFirst(progressPrefix.count).utf8))
        else { return nil }
        if let action = Self.line(fields["action"] as? String) { return Self(action: action) }
        // A session started on the previous build may use its two-field progress format.
        guard let old = Self(fields) else { return nil }
        return Self(action: old.title, proposedDispatch: old.dispatchText)
    }

    /// Prefer compact labels carrying the spoken change. If the detector only resolved the
    /// condition in its instruction, reuse a short action or wait for the executor's description.
    static func spoken(_ update: TaskUpdate, previous: TaskRecord) -> Self? {
        let old = Set([previous.title, previous.dispatchText, previous.instruction].map(TaskLedger.words))
        func fresh(_ value: String, cjkCharacters: Int, words: Int) -> String? {
            guard let line = Self.line(value),
                TaskSpokenReply.fitsLength(
                    line.trimmingCharacters(in: .punctuationCharacters), cjkCharacters: cjkCharacters, words: words),
                !old.contains(TaskLedger.words(line))
            else { return nil }
            return line
        }
        let dispatch = fresh(update.dispatchText, cjkCharacters: 32, words: 15)
        // Allow room for a resolved place or proper name such as the full Athens request.
        let action = fresh(update.instruction, cjkCharacters: 16, words: 8)
        let previousWords = TaskClarificationWords.tokens(
            in: [previous.title, previous.dispatchText, previous.instruction].joined(separator: " "))
        let spokenChange = TaskClarificationWords.answerTerms(update.quote).subtracting(previousWords)
        let confirmed = spokenChange.intersection(TaskClarificationWords.tokens(in: update.instruction))
        if let title = fresh(update.title, cjkCharacters: 12, words: 6) {
            let details = spokenChange.intersection(TaskClarificationWords.tokens(in: title))
            if !details.isEmpty, confirmed.isSubset(of: details) {
                if let dispatch, details.isSubset(of: TaskClarificationWords.tokens(in: dispatch)) {
                    return Self(title: title, dispatchText: dispatch)
                }
                return Self(action: title)
            }
        }
        if let action { return Self(action: action, proposedDispatch: dispatch) }
        guard let dispatch, !confirmed.isEmpty, confirmed.isSubset(of: TaskClarificationWords.tokens(in: dispatch)),
            TaskSpokenReply.fitsLength(dispatch, cjkCharacters: 16, words: 8)
        else { return nil }
        return Self(action: dispatch)
    }
}

extension TaskRecord {
    mutating func recordFollowUp(_ answer: String, description: TaskDispatchDescription?) {
        continuation?.followUpText = String(answer.prefix(200))
        continuation?.dispatchState = description == nil ? .pending : nil
        if let description {
            setDispatch(description)
        } else {
            let receipt = CoreProblem("task.follow_up_received", text: "已收到补充。")
            dispatchText = receipt.legacyText
            dispatchProblem = receipt
        }
    }

    mutating func setDispatch(_ description: TaskDispatchDescription) {
        title = description.title
        dispatchText = description.dispatchText
        dispatchProblem = nil
    }
}
