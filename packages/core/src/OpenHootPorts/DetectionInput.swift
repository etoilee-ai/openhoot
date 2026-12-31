import Foundation
import OpenHootDomain

/// A stable speech or conversation event, or the replaceable request boundary. No provider envelope crosses the port.
package struct DetectionFrame: Codable, Equatable, Sendable {
    package struct Sentence: Codable, Equatable, Sendable {
        package let n: Int
        package let speaker: String?
        package let text: String
        /// When the sentence was confirmed, as `DetectionFrame.time` writes it.
        package let at: String?
        package init(n: Int, speech: Speech, at: Double? = nil) {
            self.n = n
            speaker = speech.speaker
            text = speech.text
            self.at = at.map(DetectionFrame.time)
        }
    }
    // Capture-local order survives task deletion and a partially visible speech batch.
    // The provider only receives the event itself.
    package var sequence: Int?
    /// Local coverage only. A partial batch cannot authorize direct text delivery.
    package var hasMoreSpeech = false
    private enum CodingKeys: String, CodingKey {
        case speech, taskCall, taskState, toolResult, assistant, answerID, judgeFrom
        case openHootTask, screen, tasks, unconfirmed, paused, meetingID, recovered, addressed, now
    }
    /// What was in front on the Mac when the spoken task started, as text only: the app, its window,
    /// the focused element (`editable` where the person writes) and the selected text. The detector
    /// writes an input task's text from it (docs/design/core/behavior.md, 输入任务); the picture of
    /// the window goes to the agent only.
    package struct Screen: Codable, Equatable, Sendable {
        package let app: String
        package let window: String?
        package let focused: String?
        package let selection: String?
        package let selectionTruncated: Bool?
        package init(
            app: String, window: String?, focused: String?, selection: String?, selectionTruncated: Bool? = nil
        ) {
            self.app = app
            self.window = window
            self.focused = focused
            self.selection = selection
            self.selectionTruncated = selectionTruncated
        }
    }
    package var speech: [Sentence]?
    // Events preceding the transient decision boundary, in observation order.
    package var taskCall: TaskContext?
    package var taskState: TaskContext?
    package var toolResult: Result?
    package var assistant: String?
    package var answerID: String?
    package var judgeFrom: Int?
    /// The person started a spoken task: everything said is their request to OpenHoot, and the detector
    /// decides only where it goes, never whether (docs/design/core/behavior.md).
    package var openHootTask: Bool?
    /// On a spoken task's newest frame only, once the App has read the screen.
    package var screen: Screen?
    package struct Result: Codable, Equatable, Sendable {
        package let id: String
        package let revision: Int
        package let status: String
        package let summary: String?
        package private(set) var detail: String?

        package var abbreviated: Self {
            var copy = self
            copy.detail = detail.map { String($0.prefix(TaskContext.resultNoteLimit)) }
            return copy
        }

        package init(row: TaskContext, detail: String?) {
            id = row.id
            revision = row.revision
            status = row.status
            summary = row.resultSummary
            self.detail = detail.map { String($0.prefix(8_000)) } ?? row.resultNote
        }
    }
    package let tasks: [TaskContext]?
    package let unconfirmed: [Speech]?
    package let paused: Bool?
    package let meetingID: String?
    package let recovered: RecoveredSpeech?
    /// While Catch listens after being called: everything said since the call, across sentences.
    package let addressed: String?
    /// The time of the request, on the newest frame only. Never part of a request's identity.
    package private(set) var now: String?

    /// Local time to the second with its offset, such as `2026-11-16T01:12:05+08:00`. Absolute, so
    /// frames already sent never change and keep their place in the provider's prompt cache. A format
    /// style is a plain value, so writing every sentence and task time costs no formatter setup.
    package static func time(_ milliseconds: Double) -> String {
        Date(timeIntervalSince1970: milliseconds / 1000).formatted(
            Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current))
    }

    /// This frame as sent at `milliseconds`.
    package func at(_ milliseconds: Double) -> DetectionFrame {
        var frame = self
        frame.now = Self.time(milliseconds)
        return frame
    }
    package init(
        speech: [Sentence]? = nil, tasks: [TaskContext]? = nil, unconfirmed: [Speech]? = nil,
        paused: Bool? = nil, meetingID: String? = nil, recovered: RecoveredSpeech? = nil,
        addressed: String? = nil
    ) {
        self.speech = speech
        self.tasks = tasks?.map { $0.forDetection }
        self.unconfirmed = unconfirmed
        self.paused = paused
        self.meetingID = meetingID
        self.recovered = recovered
        self.addressed = addressed
    }
}

package struct TaskContext: Codable, Equatable, Sendable {
    package let id: String
    package let key: String
    package let origin: String
    package let kind: String
    package let title: String
    package let request: String
    package let repo: String?
    package let status: String
    package let revision: Int
    package let blocker: String?
    package let resultSummary: String?
    /// A done task's result detail up to its first blank line, at most `resultNoteLimit` characters.
    /// It usually says how the executor read the request, so the detector can tell when people
    /// correct that reading although the request already names the right thing (#189).
    package private(set) var resultNote: String?
    package static let resultNoteLimit = 300
    package private(set) var resultRef: String?
    package let meetingIDs: [String]?
    /// Which capture the reply belongs to when a task spans multiple captures.
    package let replyMeetingID: String?
    package let sourceSentences: [Int]?
    package let recoverySource: String?
    package let runsRemotely: Bool?
    package let presentationState: TaskResultDecision.Mode?
    /// When the task was dispatched or last changed, and when it finished, as `DetectionFrame.time`
    /// writes them.
    package let dispatchedAt: String?
    package let finishedAt: String?
    /// A waiting task's own words for what it waits for.
    package let waitingFor: String?
    /// An asking task's question to the person.
    package let question: String?
    package let askedAt: String?
    package var forDetection: TaskContext {
        var row = self
        // Absolute paths are useful to local executors, not to the remote detector.
        row.resultRef = nil
        return row
    }
    package var withoutResultNote: TaskContext {
        var row = self
        row.resultNote = nil
        return row
    }
    package init(_ task: TaskRecord, resultRef: String? = nil) {
        id = task.id
        key = task.key
        origin = task.origin
        kind = task.kind
        title = task.title
        request = task.instruction
        repo = task.repo
        status = task.blocker == nil ? task.status : "blocked"
        revision = task.revision
        blocker = task.blocker
        resultSummary = task.summary
        resultNote = status == "done" ? task.detail.flatMap(Self.note) : nil
        self.resultRef = task.status == "done" ? resultRef : nil
        meetingIDs = task.contexts.map { Array(Set($0.map(\.meetingID))).sorted() }
        replyMeetingID =
            (meetingIDs?.count ?? 0) > 1 && (status == "done" || status == TaskRecord.asking)
            ? task.contexts?.last?.meetingID : nil
        sourceSentences = task.contexts?.last?.sourceSentences
        recoverySource = task.contexts?.last?.recoverySource
        runsRemotely = task.remote == nil ? nil : true
        presentationState = task.resultMode
        dispatchedAt = DetectionFrame.time(task.startedAt)
        finishedAt = task.finishedAt.map(DetectionFrame.time)
        waitingFor = task.deferred ? task.wait?.note : nil
        let ask = task.status == TaskRecord.asking ? task.ask : nil
        question = ask?.question
        askedAt = ask.map { DetectionFrame.time($0.at) }
    }

    private static func note(_ detail: String) -> String? {
        var lines: [Substring] = []
        for line in detail.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.allSatisfy(\.isWhitespace) {
                if lines.isEmpty { continue }
                break
            }
            lines.append(line)
        }
        let paragraph = lines.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
        guard !paragraph.isEmpty else { return nil }
        guard paragraph.count > resultNoteLimit else { return paragraph }
        return String(paragraph.prefix(resultNoteLimit - 1)) + "…"
    }
}
