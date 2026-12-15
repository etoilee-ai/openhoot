import Foundation
import OpenHootSupport

import struct OpenHootContracts.CoreProblem

/// The executor conversation a task's later turns continue.
package struct TaskSession: Codable, Equatable, Sendable {
    /// The executor that holds the conversation: `codex` or `claude`.
    package var executor: String
    /// Claude Code's session ID or Codex's thread ID.
    package var id: String

    package init(executor: String, id: String) {
        self.executor = executor
        self.id = id
    }
}

/// A question for the person, with optional suggested answers.
package struct TaskQuestion: Codable, Equatable, Sendable {
    package var text: String
    package var options: [String]
    package var replyDispatch: TaskDispatchDescription?

    package init(text: String, options: [String], replyDispatch: TaskDispatchDescription? = nil) {
        self.text = text
        self.options = options
        self.replyDispatch = replyDispatch
    }
}

/// What a waiting task waits for, as its agent reported it with `WAIT:`. OpenHoot never judges the
/// condition: these only say when to wake the agent and what to tell it.
package struct TaskWait: Codable, Equatable, Sendable {
    /// The agent's words after `WAIT:`, shown on the task card.
    package var note: String
    /// The agent's own timer, epoch ms.
    package var wakeAt: Double?
    /// A later spoken request about the same subject wakes it.
    package var listen: Bool
    /// Asked when the person is next back at this Mac (launch, wake from sleep, capture start).
    package var checkpointQuestion: TaskQuestion?
    /// What the agent arranged in another service; a cancel asks it to undo this.
    package var external: String?
    /// When the checkpoint question was last put to the person.
    package var askedAt: Double?

    package init(
        note: String, wakeAt: Double? = nil, listen: Bool = false,
        checkpointQuestion: TaskQuestion? = nil, external: String? = nil, askedAt: Double? = nil
    ) {
        self.note = note
        self.wakeAt = wakeAt
        self.listen = listen
        self.checkpointQuestion = checkpointQuestion
        self.external = external
        self.askedAt = askedAt
    }
}

/// A question an asking task puts to the person.
package struct TaskAsk: Codable, Equatable, Sendable {
    package enum Asker: String, Codable, Sendable {
        /// The agent asked; any answer continues it.
        case agent
        /// OpenHoot handles the two waiting options locally. Other replies continue the agent.
        case openhoot
    }
    /// The options of OpenHoot's own question; clients show them in their language.
    package static let keepWaiting = "keep-waiting"
    package static let stopWaiting = "stop-waiting"

    package var question: String
    package var options: [String]
    /// Generated once per occurrence. Older stored questions have no ID.
    package var id: UUID? = UUID()
    package var by: Asker
    package var at: Double
    package var replyDispatch: TaskDispatchDescription?

    package init(
        question: String, options: [String], by: Asker, at: Double, replyDispatch: TaskDispatchDescription? = nil
    ) {
        self.question = question
        self.options = options
        self.by = by
        self.at = at
        self.replyDispatch = replyDispatch
    }

    func dispatch(for answer: String) -> TaskDispatchDescription? {
        options.contains(answer) ? replyDispatch?.filling(option: answer) : nil
    }
}

/// What the next turn of a woken task is told, and why it was woken.
package struct TaskContinuation: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case reason, text, at, previous, dispatchState, forPresentation
        case followUpText = "answer"  // Existing Dev task records.
    }
    package enum Reason: String, Codable, Sendable {
        case timer
        /// Kept only to decode saved task continuations.
        case legacyMeetingEnded = "meeting.ended"
        case speech, reply, amend, run, cancel
    }
    package var reason: Reason
    /// The supplementary context for the agent, in English.
    package var text: String
    package var at: Double
    /// The agent's report that ended the previous turn, for a run that cannot continue the
    /// conversation and starts afresh.
    package var previous: String?
    /// The person's latest input, from a task reply or the speech that continued this revision.
    package var followUpText: String?
    // Older Dev builds may have acknowledged a turn while its description was still pending.
    package enum DispatchState: String, Codable, Sendable { case pending, acknowledged }
    /// Nil for a turn with its dispatch description ready, or a wake without a user reply.
    package var dispatchState: DispatchState?
    /// Keep the completed report readable if this formatting turn cannot deliver.
    package var forPresentation: Bool?
    package var presentationReport: String? { forPresentation == true ? previous : nil }

    package static func presenting(_ report: String, at now: Double) -> Self {
        var continuation = Self(
            reason: .amend,
            text:
                "The underlying work is complete. Use its result (saved in result.md) to fulfill the latest presentation request without repeating the original actions.",
            at: now, previous: report)
        continuation.forPresentation = true
        return continuation
    }

    package init(reason: Reason, text: String, at: Double, previous: String? = nil) {
        self.reason = reason
        self.text = text
        self.at = at
        self.previous = previous
    }
}

/// Times as agents read and write them: this Mac's wall-clock time with its offset, the clock the
/// detector's frames and the App's task cards use, so "6 点" means the same hour to all three.
package enum AgentClock {
    package static func local(_ epochMS: Double, in zone: TimeZone = .current) -> String {
        let format = ISO8601DateFormatter()
        format.timeZone = zone
        format.formatOptions = [.withInternetDateTime]
        return format.string(from: Date(timeIntervalSince1970: epochMS / 1000))
    }

    /// The `Now:` an agent is told: local time with its offset and the zone's name.
    package static func now(_ date: Date = Date(), in zone: TimeZone = .current) -> String {
        "\(local(date.timeIntervalSince1970 * 1000, in: zone)) (\(zone.identifier))"
    }
}

/// The `WAIT:` and `ASK:` replies an agent may end a turn with, besides `SUMMARY:` and `BLOCKED:`.
/// `detail` is what the agent prepared, after its `WAIT:`/`ASK:` line and `openhoot` block; it is
/// what the person reads, and empty when the agent wrote nothing more.
package enum TaskReport: Equatable {
    case wait(TaskWait, detail: String)
    case ask(TaskQuestion, detail: String)
    /// A `WAIT:` or `ASK:` reply OpenHoot cannot act on; the turn fails with this problem.
    case invalid(CoreProblem)

    package static let maximumOptions = 4
    package static let optionLength = 24

    /// Nil when the reply is not a `WAIT:` or `ASK:` reply. A time without an offset is read in
    /// `zone`, the Mac's own unless a test says otherwise.
    package static func parse(_ text: String, zone: TimeZone = .current) -> TaskReport? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        let first = lines.first ?? ""
        if first.uppercased().hasPrefix("WAIT:") {
            let note = first.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard !note.isEmpty else {
                return .invalid(CoreProblem("task.invalid_report", ["reason": "no_note"], text: "等待的回报没有说明在等什么"))
            }
            let (fields, detail) = body(lines.dropFirst().joined(separator: "\n"), asking: false)
            return wait(note: note, fields: fields, detail: detail, zone: zone)
        }
        guard
            let marker = first.range(
                of: #"^(?:\*\*)?ASK(?:\*\*)?[ \t]*[:：](?:\*\*)?[ \t]*"#,
                options: [.regularExpression, .caseInsensitive])
        else { return nil }
        var question = first[marker.upperBound...].trimmingCharacters(in: .whitespaces)
        var remainder = lines.dropFirst().joined(separator: "\n")
        if question.hasPrefix("{") || question.hasPrefix("```") {
            remainder = question + "\n" + remainder
            question = ""
        }
        var (fields, detail) = body(remainder, asking: true)
        if question.isEmpty {
            question = (fields["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        if question.isEmpty {
            let parts = detail.split(separator: "\n", maxSplits: 1)
            if let line = parts.first, !line.hasPrefix("{"), !line.hasPrefix("```") {
                question = line.trimmingCharacters(in: .whitespaces)
                detail = parts.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !question.isEmpty else {
            return .invalid(CoreProblem("task.invalid_report", ["reason": "no_question"], text: "提问的回报没有写问题"))
        }
        let options = suggestedAnswers(fields["options"])
        let template = options.isEmpty ? nil : TaskDispatchDescription.template(fields["replyDispatch"])
        return .ask(
            TaskQuestion(text: String(question.prefix(200)), options: options, replyDispatch: template), detail: detail)
    }

    private static func wait(note: String, fields: [String: Any], detail: String, zone: TimeZone) -> TaskReport {
        var wait = TaskWait(note: String(note.prefix(200)))
        if let value = fields["wakeAt"] as? String, !value.isEmpty {
            guard let at = date(value, zone) else {
                return .invalid(
                    CoreProblem(
                        "task.invalid_report", ["reason": "bad_time"],
                        text: "等待的回报里时间格式无法识别：\(value)"))
            }
            wait.wakeAt = at
        }
        wait.listen = fields["listen"] as? Bool ?? false
        if let question = fields["checkpointQuestion"] as? [String: Any] {
            wait.checkpointQuestion = Self.question(question)
        }
        if let external = fields["external"] as? String,
            !external.trimmingCharacters(in: .whitespaces).isEmpty
        {
            wait.external = String(external.prefix(500))
        }
        guard
            wait.wakeAt != nil || wait.listen
                || wait.checkpointQuestion != nil
        else {
            return .invalid(
                CoreProblem(
                    "task.invalid_report", ["reason": "no_wake"],
                    text: "agent 回报了等待，但没有说明什么时候叫醒它"))
        }
        return .wait(wait, detail: detail)
    }

    /// Keep the agent's explanation separate from its optional machine-readable suggestions.
    private static func body(_ text: String, asking: Bool) -> (fields: [String: Any], detail: String) {
        let detail = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if asking, detail.hasPrefix("{") {
            if let object = try? jsonObject(Data(detail.utf8)), object["options"] != nil || object["question"] != nil {
                return (object, "")
            }
            let parts = detail.split(separator: "\n", maxSplits: 1)
            if let line = parts.first, let fields = suggestionFields(line) {
                return (fields, parts.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        for match in fences.matches(in: detail, range: NSRange(detail.startIndex..., in: detail)) {
            guard let block = Range(match.range, in: detail), let tagRange = Range(match.range(at: 1), in: detail),
                let content = Range(match.range(at: 2), in: detail)
            else { continue }
            let tag = detail[tagRange].trimmingCharacters(in: .whitespaces).lowercased()
            guard tag.isEmpty || tag == "json" || tag == "openhoot" else { continue }
            let fields: [String: Any]
            if asking && tag != "openhoot" {
                guard let suggestions = suggestionFields(detail[content]) else { continue }
                fields = suggestions
            } else {
                guard asking || match.range(at: 3).length > 0 else { continue }
                fields = (try? jsonObject(Data(detail[content].utf8))) ?? [:]
            }
            let note = detail.replacingCharacters(in: block, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (fields, note)
        }
        return ([:], detail)
    }

    /// Capture the tag, contents and closing fence. ASK can recover missing closing fences.
    private static let fences = try! NSRegularExpression(
        pattern: #"(?s)```([^`\n]*)\n(.*?)(\n[ \t]*```|\z)"#)

    /// Generic JSON can be part of the explanation. Only protocol fields identify suggestions.
    private static func suggestionFields(_ text: Substring) -> [String: Any]? {
        if let object = try? jsonObject(Data(text.utf8)) {
            return object["options"] != nil || object["question"] != nil ? object : nil
        }
        let key = text.range(of: #"^\s*\{\s*"(?:options|question)"\s*:"#, options: .regularExpression)
        return key == nil ? nil : [:]
    }

    private static func question(_ fields: [String: Any]) -> TaskQuestion? {
        guard let text = (fields["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        let labels = labels(fields["options"])
        guard !labels.isEmpty else { return nil }
        let complete = suggestedAnswers(fields["options"])
        return TaskQuestion(
            text: String(text.prefix(200)), options: labels,
            replyDispatch: complete == labels ? TaskDispatchDescription.template(fields["replyDispatch"]) : nil)
    }

    /// Buttons represent the entire choice. Dropping one would offer a misleading partial list.
    private static func suggestedAnswers(_ options: Any?) -> [String] {
        guard let values = options as? [String], values.count <= maximumOptions else { return [] }
        let trimmed = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard trimmed.allSatisfy({ !$0.isEmpty && $0.count <= optionLength && !$0.contains(where: \.isNewline) })
        else { return [] }
        return labels(trimmed)
    }

    private static func labels(_ options: Any?) -> [String] {
        var labels: [String] = []
        for case let option as String in (options as? [Any]) ?? [] {
            let label = String(
                option.trimmingCharacters(in: .whitespacesAndNewlines).prefix(optionLength))
            if !label.isEmpty, !labels.contains(label) { labels.append(label) }
        }
        return Array(labels.prefix(maximumOptions))
    }

    /// ISO 8601 with an offset; a time without one is read in `zone`.
    private static func date(_ value: String, _ zone: TimeZone) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: trimmed) ?? fractional.date(from: trimmed) {
            return date.timeIntervalSince1970 * 1000
        }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = zone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] {
            local.dateFormat = format
            if let date = local.date(from: trimmed) { return date.timeIntervalSince1970 * 1000 }
        }
        return nil
    }
}
