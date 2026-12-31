import Foundation
import OpenHootDomain
import OpenHootSupport

extension TaskUpdate {
    /// The longest input text typed; far beyond the 4,000-character selection it may rewrite.
    package static let inputLimit = 20_000
    /// The longest answer kept: a spoken task's quick result is shown instead of typed when nothing
    /// takes text, so it may be as long as an input.
    package static let answerLimit = inputLimit

    /// Expand only the two single-request shapes. The CLI cannot supply an existing task
    /// ID, change the action or rewrite the quoted speech through either of them.
    init(compact row: [String: Any], addressed: String) throws {
        guard let kind = row["kind"] as? String, let title = row["title"] as? String,
            let key = row["key"] as? String
        else { throw DetectionResponseFailure.invalidResponse }
        var fields: [String: Any] = [
            "action": "create", "id": NSNull(), "key": key, "origin": "user", "kind": kind,
            "title": title, "instruction": addressed, "quote": addressed,
        ]
        if kind == Self.inputKind || kind == "answer" {
            guard row.count == 4, let result = row["result"] as? String else {
                throw DetectionResponseFailure.invalidResponse
            }
            fields["dispatchText"] = title
            fields["repo"] = NSNull()
            fields[kind == Self.inputKind ? "text" : "answer"] = result
        } else {
            guard row.count == 6, row["source"] as? String == "addressed",
                let label = row["dispatchText"] as? String,
                !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let repo = row["repo"]
            else { throw DetectionResponseFailure.invalidResponse }
            fields["dispatchText"] = label
            fields["repo"] = repo
        }
        try self.init(fields)
    }

    package init(_ value: [String: Any]) throws {
        guard let action = value["action"] as? String,
            ["create", "amend", "cancel", "resume"].contains(action),
            let kind = value["kind"] as? String,
            TaskRecord.kinds.contains(kind) || kind == Self.inputKind,
            let origin = value["origin"] as? String, ["user", "catch"].contains(origin),
            let key = value["key"] as? String,
            !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let title = value["title"] as? String,
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let dispatchText = value["dispatchText"] as? String,
            let instruction = value["instruction"] as? String,
            let quote = value["quote"] as? String,
            value["id"] is NSNull || value["id"] is String,
            value["repo"] is NSNull || value["repo"] is String,
            value["presentationOnly"] == nil || value["presentationOnly"] is Bool,
            value["answer"] == nil || value["answer"] is NSNull || value["answer"] is String,
            value["text"] == nil || value["text"] is NSNull || value["text"] is String
        else { throw CoreFailure("Invalid detector task update") }
        var input: String?
        if kind == Self.inputKind {
            // Typed as it is: written by the detector for the place the person writes, never a task.
            guard action == "create", origin == "user", value["repo"] is NSNull,
                let text = value["text"] as? String,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                text.count <= Self.inputLimit
            else { throw CoreFailure("Invalid detector input") }
            input = text.trimmingCharacters(in: .newlines)
        }
        let presentation = value["presentationOnly"] as? Bool == true
        var answer: String?
        if kind == "answer" {
            // A finished question put to Catch: no repository and no later revision.
            guard action == "create", origin == "user", value["repo"] is NSNull,
                let text = (value["answer"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                !text.isEmpty
            else { throw CoreFailure("Invalid detector answer") }
            // An overlong answer is shortened rather than failing the other updates beside it.
            answer =
                text.count > Self.answerLimit
                ? String(text.prefix(Self.answerLimit - 1)) + "…" : text
        }
        // Another kind never carries an answer or text; a stray one is dropped, not fatal.
        self.init(
            action: action, id: value["id"] as? String, key: key, origin: origin, kind: kind,
            title: title, dispatchText: dispatchText, instruction: instruction, quote: quote,
            repo: value["repo"] as? String, answer: answer, text: input,
            presentationOnly: presentation ? true : nil)
    }
}
