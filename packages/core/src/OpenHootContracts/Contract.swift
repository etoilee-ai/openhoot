import Foundation

import struct OpenHootConnectorContracts.ConnectorActionReceipt
import struct OpenHootConnectorContracts.RemoteConnectorCall

// Wire types of docs/contracts/app-helper.md, "App <-> core".

package struct CoreState: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case capture, network, lagMs, error, problems, source, protocolVersion, wakeID,
            requestHeard, supportsSystemAudioDictation, voicePending, voiceSession, supportsVoiceSession,
            supportsDesktopVoice
    }
    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        capture = try box.decode(Capture.self, forKey: .capture)
        network = try box.decode(Network.self, forKey: .network)
        lagMs = try box.decode(Double.self, forKey: .lagMs)
        error = try box.decodeIfPresent(String.self, forKey: .error)
        problems = try box.decodeIfPresent([CoreProblem].self, forKey: .problems) ?? []
        source = try box.decode(Source.self, forKey: .source)
        protocolVersion = try box.decodeIfPresent(Int.self, forKey: .protocolVersion)
        wakeID = try box.decodeIfPresent(String.self, forKey: .wakeID)
        requestHeard = try box.decodeIfPresent(Bool.self, forKey: .requestHeard)
        voiceSession = try box.decodeIfPresent(VoiceSessionState.self, forKey: .voiceSession)
        supportsVoiceSession = try box.decodeIfPresent(Bool.self, forKey: .supportsVoiceSession)
        supportsDesktopVoice = try box.decodeIfPresent(Bool.self, forKey: .supportsDesktopVoice)
        voicePending = try box.decodeIfPresent(Bool.self, forKey: .voicePending)
        supportsSystemAudioDictation = try box.decodeIfPresent(Bool.self, forKey: .supportsSystemAudioDictation)
    }
    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(capture, forKey: .capture)
        try box.encode(network, forKey: .network)
        try box.encode(lagMs, forKey: .lagMs)
        try box.encode(error, forKey: .error)
        if !problems.isEmpty { try box.encode(problems, forKey: .problems) }
        try box.encode(source, forKey: .source)
        try box.encodeIfPresent(protocolVersion, forKey: .protocolVersion)
        try box.encodeIfPresent(wakeID, forKey: .wakeID)
        try box.encodeIfPresent(requestHeard, forKey: .requestHeard)
        try box.encodeIfPresent(voiceSession, forKey: .voiceSession)
        try box.encodeIfPresent(supportsVoiceSession, forKey: .supportsVoiceSession)
        try box.encodeIfPresent(supportsDesktopVoice, forKey: .supportsDesktopVoice)
        try box.encodeIfPresent(voicePending, forKey: .voicePending)
        try box.encodeIfPresent(supportsSystemAudioDictation, forKey: .supportsSystemAudioDictation)
    }
    package init(
        capture: Capture, network: Network, lagMs: Double, error: String?, source: Source,
        wakeID: String? = nil
    ) {
        self.capture = capture
        self.network = network
        self.lagMs = lagMs
        self.error = error
        self.source = source
        self.wakeID = wakeID
    }

    package enum Capture: String, Codable, Sendable { case off, starting, on, stopping }
    package enum Network: String, Codable, Sendable { case good, weak }

    /// Version 2 added core-owned result pages, version 3 added recovered-task approval (since retired),
    /// version 4 added executor setup, and version 6 added local record deletion. Absent on older helpers.
    package var protocolVersion: Int? = 6
    package var capture: Capture
    package var network: Network
    package var lagMs: Double
    package var error: String?
    /// The coded form of `error`: one problem per `；`-joined segment, in the same order. Empty
    /// from cores older than error codes.
    package var problems: [CoreProblem] = []
    /// Who feeds the current capture.
    package var source: Source
    /// Current pre-dispatch listening state. Restoring it never replays the wake sound.
    package var wakeID: String?
    /// True while the spoken task's person has finished their request at an endpoint and said
    /// nothing since; absent otherwise.
    package var requestHeard: Bool?
    /// At least one voice request still owns the desktop, including during final recognition.
    package var voicePending: Bool?
    package var voiceSession: VoiceSessionState?
    package var supportsVoiceSession: Bool?
    package var supportsDesktopVoice: Bool?
    /// The helper accepts interleaved microphone and system audio for local dictation.
    package var supportsSystemAudioDictation: Bool?

    package enum Source: String, Codable, Sendable { case microphone, replay }

    package static let initial = CoreState(
        capture: .off, network: .good, lagMs: 0, error: nil, source: .microphone)

    package var isCapturing: Bool { capture == .starting || capture == .on }

    package func newErrorNotice(comparedTo previous: CoreState) -> String? {
        // Cores join independent notices with this separator. A removed notice means recovery.
        var seen = Set((previous.error ?? "").components(separatedBy: "；"))
        let added = (error ?? "").components(separatedBy: "；").filter {
            !$0.isEmpty && seen.insert($0).inserted
        }
        return added.isEmpty ? nil : added.joined(separator: "；")
    }
}

package struct Transcript: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey { case text, speaker, final, at }
    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(text, forKey: .text)
        try box.encode(speaker, forKey: .speaker)
        try box.encode(final, forKey: .final)
        try box.encode(at, forKey: .at)
    }

    package init(text: String, speaker: String?, final: Bool, at: Double) {
        self.text = text
        self.speaker = speaker
        self.final = final
        self.at = at
    }

    package var text: String
    package var speaker: String?
    package var final: Bool
    package var at: Double
}

package struct TaskSnapshot: Codable, Equatable, Identifiable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id, revision, seq, origin, kind, title, dispatchText, status, progress, summary, spokenResult,
            detail, resultMode, resultError,
            startedAt, finishedAt, sources, remote, source, summaryProblem, resultProblem,
            dispatchProblem, progressProblem, feedback, wait, ask, clarificationAnswer, spokenFollowUp, session,
            actionReceipts, remoteConnectorCalls, steeringID
    }
    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(revision, forKey: .revision)
        try box.encode(seq, forKey: .seq)
        try box.encode(origin, forKey: .origin)
        try box.encode(kind, forKey: .kind)
        try box.encode(title, forKey: .title)
        try box.encode(dispatchText, forKey: .dispatchText)
        try box.encode(status, forKey: .status)
        try box.encode(progress, forKey: .progress)
        try box.encode(summary, forKey: .summary)
        try box.encodeIfPresent(spokenResult, forKey: .spokenResult)
        try box.encode(detail, forKey: .detail)
        try box.encodeIfPresent(resultMode, forKey: .resultMode)
        try box.encodeIfPresent(resultError, forKey: .resultError)
        try box.encode(startedAt, forKey: .startedAt)
        try box.encode(finishedAt, forKey: .finishedAt)
        try box.encodeIfPresent(sources, forKey: .sources)
        try box.encodeIfPresent(remote, forKey: .remote)
        try box.encodeIfPresent(source, forKey: .source)
        try box.encodeIfPresent(summaryProblem, forKey: .summaryProblem)
        try box.encodeIfPresent(resultProblem, forKey: .resultProblem)
        try box.encodeIfPresent(dispatchProblem, forKey: .dispatchProblem)
        try box.encodeIfPresent(progressProblem, forKey: .progressProblem)
        try box.encodeIfPresent(feedback, forKey: .feedback)
        try box.encodeIfPresent(wait, forKey: .wait)
        try box.encodeIfPresent(ask, forKey: .ask)
        try box.encodeIfPresent(clarificationAnswer, forKey: .clarificationAnswer)
        try box.encodeIfPresent(spokenFollowUp, forKey: .spokenFollowUp)
        try box.encodeIfPresent(session, forKey: .session)
        try box.encodeIfPresent(steeringID, forKey: .steeringID)
        try box.encodeIfPresent(remoteConnectorCalls, forKey: .remoteConnectorCalls)
        try box.encodeIfPresent(actionReceipts, forKey: .actionReceipts)
    }

    package init(
        id: String, seq: Int, origin: Origin, kind: Kind, title: String, dispatchText: String,
        status: Status, progress: String? = nil, summary: String? = nil, detail: String? = nil,
        startedAt: Double, finishedAt: Double? = nil, revision: Int? = nil,
        resultMode: ResultMode? = nil, resultError: String? = nil, sources: [Source]? = nil,
        feedback: TaskFeedbackChoice? = nil
    ) {
        self.id = id
        self.seq = seq
        self.origin = origin
        self.kind = kind
        self.title = title
        self.dispatchText = dispatchText
        self.status = status
        self.progress = progress
        self.summary = summary
        self.detail = detail
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.revision = revision
        self.resultMode = resultMode
        self.resultError = resultError
        self.sources = sources.flatMap { $0.isEmpty ? nil : $0 }
        self.feedback = feedback
    }

    /// The words that dispatched the task or one later change, oldest first.
    package struct Source: Codable, Equatable, Sendable {
        package init(
            meetingID: String?, quote: String?, sentences: [Int], at: Double?, revision: Int? = nil
        ) {
            self.meetingID = meetingID
            self.quote = quote
            self.sentences = sentences
            self.at = at
            self.revision = revision
        }
        /// Null only on tasks saved before capture IDs were stored.
        package var meetingID: String?
        /// Null when an older record cannot say which words this change quoted.
        package var quote: String?
        /// Live sentence numbers (`TranscriptSentence.n`) of that capture, empty when unplaced.
        package var sentences: [Int]
        package var at: Double?
        /// The task revision this change created (`GET /api/tasks/<id>/revisions/<n>`).
        /// Absent on changes saved before 2026-11-17.
        package var revision: Int?
    }

    package enum Origin: String, Codable, Sendable { case user, `catch` }
    package enum Kind: String, Codable, Sendable {
        case code, metric, research, note, action, answer
    }
    /// `waiting` and `asking` are not finished: the task's agent continues later, or waits for the
    /// person's answer.
    package enum Status: String, Codable, Sendable {
        case running, done, failed, cancelled, waiting, asking, proposed
    }

    package var id: String
    package enum ResultMode: String, Codable, Sendable {
        case pending, text
        case generativeUI = "generative_ui"
        case failed
    }
    package var resultMode: ResultMode?
    package var remoteConnectorCalls: [RemoteConnectorCall]?
    package var actionReceipts: [ConnectorActionReceipt]?
    package var resultError: String?
    package var revision: Int?
    package var seq: Int
    package var origin: Origin
    package var kind: Kind
    package var title: String
    package var dispatchText: String
    package var status: Status
    package var progress: String?
    package var summary: String?
    package var spokenResult: String?
    package var detail: String?
    package var startedAt: Double
    package var finishedAt: Double?
    /// Where the task was dispatched and changed; absent on older helpers.
    package var sources: [Source]?
    /// Dispatch details preserved on older task revisions.
    package var remote: TaskRemoteSnapshot?
    /// Source device of a saved replica task (`id` is its `taskUid`).
    package var source: RecordSource?
    /// Coded forms of `summary`, `resultError`, `dispatchText` and `progress` when the core wrote
    /// them.
    package var summaryProblem: CoreProblem?
    package var resultProblem: CoreProblem?
    package var dispatchProblem: CoreProblem?
    package var progressProblem: CoreProblem?
    /// The person's saved rating of this revision's result; absent before one and on older helpers.
    package var feedback: TaskFeedbackChoice?
    /// What a waiting task waits for; also while it asks a question OpenHoot put on its behalf.
    package var wait: TaskWaitSnapshot?
    /// The question an asking task puts to the person.
    package var ask: TaskAskSnapshot?
    /// An explicit task.reply answer while the corresponding turn is running.
    package var clarificationAnswer: String?
    /// Speech that continued a question or amended the task. The executor interprets it.
    package var spokenFollowUp: String?
    package var hasFollowUp: Bool { clarificationAnswer != nil || spokenFollowUp != nil }
    /// The agent conversation the task's latest run saved on this Mac, which the person can continue
    /// in that agent’s own app (`task.openSession`).
    package var session: TaskSessionSnapshot?
    /// Identifies a single live turn. Never saved with a task or reused for another turn.
    package var steeringID: String?
}

/// Acknowledges delivery of guidance. Acceptance does not imply the requested action succeeded.
package enum TaskSteerOutcome: String, Codable, Sendable {
    case accepted, unavailable, rejected, unconfirmed
}

/// A task's agent conversation: Claude Code's session ID or Codex's thread ID.
package struct TaskSessionSnapshot: Codable, Equatable, Sendable {
    /// `claude` or `codex`.
    package var executor: String
    package var id: String

    package init(executor: String, id: String) {
        self.executor = executor
        self.id = id
    }
}

/// The core's answer to `task.openSession`, only to the App that asked. `opened` means the core
/// already handed the conversation to the agent's app; otherwise the App opens `url` when an
/// installed app handles it, or else runs `command` (an argument vector) in Terminal from `cwd`.
package struct TaskSessionHandoff: Codable, Equatable, Sendable {
    package var taskID: String
    package var executor: String?
    package var opened: Bool
    package var url: String?
    package var command: [String]?
    package var cwd: String?
    package var problem: CoreProblem?

    package init(
        taskID: String, executor: String? = nil, opened: Bool = false, url: String? = nil,
        command: [String]? = nil, cwd: String? = nil, problem: CoreProblem? = nil
    ) {
        self.taskID = taskID
        self.executor = executor
        self.opened = opened
        self.url = url
        self.command = command
        self.cwd = cwd
        self.problem = problem
    }

    /// The local conversation is missing or still running.
    package static func unavailable(_ taskID: String, running: Bool = false) -> Self {
        .init(
            taskID: taskID,
            problem: running
                ? CoreProblem("task.session_running", text: "任务还在执行，结束后才能在 agent 里继续。")
                : CoreProblem("task.session_unavailable", text: "这个任务没有可以继续的 agent 会话。"))
    }
}

/// What a waiting task's agent waits for and when OpenHoot wakes it.
package struct TaskWaitSnapshot: Codable, Equatable, Sendable {
    /// The agent's own words for what it waits for.
    package var note: String
    /// The agent's timer, epoch ms.
    package var wakeAt: Double?
    /// Later speech about what it waits for wakes it.
    package var listens: Bool?
    /// Asked when the person is next back at this Mac.
    package var checkpointQuestion: String?

    package init(
        note: String, wakeAt: Double? = nil, listens: Bool? = nil,
        checkpointQuestion: String? = nil
    ) {
        self.note = note
        self.wakeAt = wakeAt
        self.listens = listens
        self.checkpointQuestion = checkpointQuestion
    }
}

/// A visible reply card. Only confirmations and built-in waiting controls need intent detection.
package struct ReviewSpeechCard: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable {
        /// OpenHoot Computer Use asks before an action that cannot be taken back.
        case confirmation
        /// A task's question.
        case question
    }

    package let kind: Kind
    /// The action awaiting confirmation, or the question.
    package let text: String
    /// The question's options as its buttons show them, in order.
    package let options: [String]
    /// True for agent questions. Their suggested options never constrain or replace a reply.
    package let freeAnswer: Bool

    package var needsDecision: Bool {
        kind == .confirmation || (!freeAnswer && !options.isEmpty)
    }

    package init(kind: Kind, text: String, options: [String] = [], freeAnswer: Bool = false) {
        self.kind = kind
        self.text = text
        self.options = options
        self.freeAnswer = freeAnswer
    }
}

/// A reply can select a card action or carry the complete transcript back to the task.
package enum ReviewSpeechDecision: Equatable, Sendable {
    case confirm, cancel
    /// One of OpenHoot's built-in waiting controls.
    case option(Int)
    /// Continue with the person's words without authorizing a pending action.
    case answer
}

/// A waiting task can ask multiple questions without advancing its execution revision.
package struct TaskQuestionReference: Hashable, Sendable {
    package let taskID: String
    package let revision: Int
    package let questionID: UUID?

    package init(taskID: String, revision: Int, questionID: UUID? = nil) {
        self.taskID = taskID
        self.revision = revision
        self.questionID = questionID
    }
}

extension TaskSnapshot {
    package var questionReference: TaskQuestionReference? {
        guard status == .asking, let revision, let ask else { return nil }
        return TaskQuestionReference(taskID: id, revision: revision, questionID: ask.id)
    }
}

package enum TaskReplyKind: String, Codable, Sendable {
    case text, option
}

/// Questions support free text alongside the offered actions.
package struct TaskAskSnapshot: Codable, Equatable, Sendable {
    package var question: String
    package var options: [String]
    package var by: String

    /// Absent on snapshots from older helpers.
    package var id: UUID?

    package init(question: String, options: [String], by: String, id: UUID? = nil) {
        self.id = id
        self.question = question
        self.options = options
        self.by = by
    }

    package static func acceptedAnswer(_ value: String?, by asker: String) -> String? {
        guard asker == "agent" || asker == "openhoot", let value else { return nil }
        let answer = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty ? nil : answer
    }
}

/// "Useful" / "Not useful" with an optional reason, for one completed task revision.
package struct TaskFeedbackChoice: Codable, Equatable, Sendable {
    package enum Rating: String, Codable, Sendable {
        case useful
        case notUseful = "not_useful"
    }
    package enum Reason: String, Codable, Sendable, CaseIterable {
        case wrongResult = "wrong_result"
        case incomplete
        case notRequested = "not_requested"
        case tooSlow = "too_slow"
        case other
    }

    package var rating: Rating
    package var reason: Reason?

    package init(rating: Rating, reason: Reason? = nil) {
        self.rating = rating
        self.reason = rating == .notUseful ? reason : nil
    }
}

/// A microphone event the App reports while capturing, counted in the capture summary.
package enum CaptureAudioEvent: String, Codable, Sendable {
    case deviceChanged = "device_changed"
    case engineRebuilt = "engine_rebuilt"
}

/// `waiting` and `asking`: a task's agent will continue later, or asks the person a question.
package enum Cue: String, Codable, Sendable { case dispatch, done, failed, waiting, asking }

package enum CoreMessage: Codable, Sendable {
    case snapshot(state: CoreState, transcript: Transcript?, tasks: [TaskSnapshot])
    case state(CoreState)
    case transcript(Transcript)
    /// Only to the desktop owner of this review: what was heard. A retry needs a newly spoken idle
    /// utterance. A nil text ends listening to the card.
    case reviewSpeechResult(id: UUID, text: String?, retryable: Bool = false)
    /// What the model made of a heard reply, after its `reviewSpeechResult`.
    case reviewSpeechDecision(id: UUID, text: String, decision: ReviewSpeechDecision)
    /// Only to the desktop owner of this review: the words of a reply still being spoken. `text`
    /// is settled; `tentative` may still change. A model that hears only whole utterances sends none.
    case reviewSpeechPartial(id: UUID, text: String, tentative: String)
    case task(TaskSnapshot)
    /// Earlier wakes still awaiting detection or a deferred dispatch can finish after this wake.
    case wake(id: String, pendingWakeIDs: [String] = [], captureID: String? = nil)
    /// A spoken task capture (`capture.start` with `kind: task`) finished its final detection; false
    /// when nothing was dispatched from what was said.
    case openHootTaskEnded(wakeID: String, dispatched: Bool)
    /// Only the speaking desktop receives this receipt. It does not create a task or a cue.
    case openHootTaskGuided(wakeID: String, taskID: String)
    /// Only to the App that started the spoken task: text its detector wrote for the place the
    /// person writes (an input task), to be typed there as dictation is. No task was created.
    case openHootTaskInput(wakeID: String, text: String)
    /// Dictation sends its words here through the final `ended` event. A spoken task started
    /// with an id uses this event only for live drafts to its owner.
    case dictation(DictationTranscript)
    case cue(Cue, taskId: String, wakeID: String? = nil)
    case recordRemoved(id: String)
    case tasksCleared(ids: [String])
    /// A task that left the island and stays on the tasks page.
    case taskArchived(TaskSnapshot)
    case page(ResultPage)
    case executors(ExecutorsSnapshot)
    /// Only to the App that sent `task.openSession`.
    case taskSessionOpened(TaskSessionHandoff)
    case voiceRequest(VoiceRequest)
    case taskSteered(requestID: String, outcome: TaskSteerOutcome)

    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        switch self {
        case .snapshot(let state, let transcript, let tasks):
            try box.encode("snapshot", forKey: .type)
            try box.encode(state, forKey: .state)
            try box.encode(transcript, forKey: .transcript)
            try box.encode(tasks, forKey: .tasks)
        case .state(let value):
            try box.encode("state", forKey: .type)
            try box.encode(value, forKey: .state)
        case .transcript(let value):
            try box.encode("transcript", forKey: .type)
            try box.encode(value, forKey: .transcript)
        case .reviewSpeechResult(let id, let text, let retryable):
            try box.encode("review.speech.result", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encodeIfPresent(text, forKey: .text)
            if retryable { try box.encode(true, forKey: .retryable) }
        case .reviewSpeechDecision(let id, let text, let decision):
            try box.encode("review.speech.decision", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(text, forKey: .text)
            switch decision {
            case .confirm: try box.encode("confirm", forKey: .decision)
            case .cancel: try box.encode("cancel", forKey: .decision)
            case .option(let index):
                try box.encode("option", forKey: .decision)
                try box.encode(index, forKey: .option)
            case .answer: try box.encode("answer", forKey: .decision)
            }
        case .reviewSpeechPartial(let id, let text, let tentative):
            try box.encode("review.speech.partial", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(text, forKey: .text)
            try box.encode(tentative, forKey: .tentative)
        case .task(let value):
            try box.encode("task", forKey: .type)
            try box.encode(value, forKey: .task)
        case .wake(let id, let pending, let captureID):
            try box.encode("wake", forKey: .type)
            try box.encode(id, forKey: .id)
            if !pending.isEmpty { try box.encode(pending, forKey: .pendingWakeIDs) }
            try box.encodeIfPresent(captureID, forKey: .captureID)
        case .dictation(let value):
            try box.encode("dictation", forKey: .type)
            try box.encode(value, forKey: .dictation)
        case .openHootTaskEnded(let wakeID, let dispatched):
            try box.encode("openhoot.task.ended", forKey: .type)
            try box.encode(wakeID, forKey: .wakeID)
            try box.encode(dispatched, forKey: .dispatched)
        case .openHootTaskGuided(let wakeID, let taskID):
            try box.encode("openhoot.task.guided", forKey: .type)
            try box.encode(wakeID, forKey: .wakeID)
            try box.encode(taskID, forKey: .taskId)
        case .openHootTaskInput(let wakeID, let text):
            try box.encode("openhoot.task.input", forKey: .type)
            try box.encode(wakeID, forKey: .wakeID)
            try box.encode(text, forKey: .text)
        case .cue(let value, let id, let wakeID):
            try box.encode("cue", forKey: .type)
            try box.encode(value, forKey: .cue)
            try box.encode(id, forKey: .taskId)
            try box.encodeIfPresent(wakeID, forKey: .wakeID)
        case .recordRemoved(let id):
            try box.encode("record.removed", forKey: .type)
            try box.encode("task", forKey: .kind)
            try box.encode(id, forKey: .id)
            try box.encode([id], forKey: .tasks)
        case .tasksCleared(let ids):
            try box.encode("tasks.cleared", forKey: .type)
            try box.encode(ids, forKey: .ids)
        case .taskArchived(let value):
            try box.encode("task.archived", forKey: .type)
            try box.encode(value, forKey: .task)
        case .page(let page):
            try box.encode("result.page", forKey: .type)
            try box.encode(page, forKey: .page)
        case .executors(let value):
            try box.encode("executors", forKey: .type)
            try box.encode(value, forKey: .executors)
        case .taskSessionOpened(let handoff):
            try box.encode("task.session.opened", forKey: .type)
            try box.encode(handoff, forKey: .handoff)
        case .voiceRequest(let request):
            try box.encode("voice.session.request", forKey: .type)
            try box.encode(request, forKey: .voice)
        case .taskSteered(let requestID, let outcome):
            try box.encode("task.steered", forKey: .type)
            try box.encode(requestID, forKey: .requestID)
            try box.encode(outcome, forKey: .outcome)
        }
    }

    private enum Key: String, CodingKey {
        case type, state, transcript, tasks, task, cue, taskId, ids, kind, id, voice,
            page, executors, wakeID, owner, handoff, text, retryable, pcm, requestID, outcome,
            succeeded, problem, dispatched, dictation, decision, option, tentative, pendingWakeIDs, captureID
    }

    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        let type = try box.decode(String.self, forKey: .type)
        switch type {
        case "snapshot":
            self = .snapshot(
                state: try box.decode(CoreState.self, forKey: .state),
                transcript: try box.decodeIfPresent(Transcript.self, forKey: .transcript),
                tasks: try box.decode([TaskSnapshot].self, forKey: .tasks)
            )
        case "state": self = .state(try box.decode(CoreState.self, forKey: .state))
        case "transcript": self = .transcript(try box.decode(Transcript.self, forKey: .transcript))
        case "review.speech.result":
            self = .reviewSpeechResult(
                id: try box.decode(UUID.self, forKey: .id),
                text: try box.decodeIfPresent(String.self, forKey: .text),
                retryable: try box.decodeIfPresent(Bool.self, forKey: .retryable) ?? false)
        case "review.speech.decision":
            let decision: ReviewSpeechDecision =
                switch try box.decode(String.self, forKey: .decision) {
                case "confirm": .confirm
                case "cancel": .cancel
                case "option": .option(try box.decode(Int.self, forKey: .option))
                // Older helpers returned separate labels for replies without a matching action.
                case "answer", "unclear", "unavailable": .answer
                case let other:
                    throw DecodingError.dataCorruptedError(
                        forKey: .decision, in: box, debugDescription: "Unknown decision \(other)")
                }
            self = .reviewSpeechDecision(
                id: try box.decode(UUID.self, forKey: .id),
                text: try box.decode(String.self, forKey: .text),
                decision: decision)
        case "review.speech.partial":
            self = .reviewSpeechPartial(
                id: try box.decode(UUID.self, forKey: .id),
                text: try box.decode(String.self, forKey: .text),
                tentative: try box.decode(String.self, forKey: .tentative))
        case "task": self = .task(try box.decode(TaskSnapshot.self, forKey: .task))
        case "wake":
            self = .wake(
                id: try box.decode(String.self, forKey: .id),
                pendingWakeIDs: try box.decodeIfPresent([String].self, forKey: .pendingWakeIDs) ?? [],
                captureID: try box.decodeIfPresent(String.self, forKey: .captureID))
        case "dictation":
            self = .dictation(try box.decode(DictationTranscript.self, forKey: .dictation))
        case "openhoot.task.ended":
            self = .openHootTaskEnded(
                wakeID: try box.decode(String.self, forKey: .wakeID),
                dispatched: try box.decode(Bool.self, forKey: .dispatched))
        case "openhoot.task.guided":
            self = .openHootTaskGuided(
                wakeID: try box.decode(String.self, forKey: .wakeID),
                taskID: try box.decode(String.self, forKey: .taskId))
        case "openhoot.task.input":
            self = .openHootTaskInput(
                wakeID: try box.decode(String.self, forKey: .wakeID),
                text: try box.decode(String.self, forKey: .text))
        case "cue":
            self = .cue(
                try box.decode(Cue.self, forKey: .cue),
                taskId: try box.decode(String.self, forKey: .taskId),
                wakeID: try box.decodeIfPresent(String.self, forKey: .wakeID)
            )
        case "record.removed":
            let id = try box.decode(String.self, forKey: .id)
            guard try box.decode(String.self, forKey: .kind) == "task",
                try box.decode([String].self, forKey: .tasks) == [id]
            else {
                throw DecodingError.dataCorruptedError(
                    forKey: .kind, in: box, debugDescription: "Expected one removed task")
            }
            self = .recordRemoved(id: id)
        case "tasks.cleared": self = .tasksCleared(ids: try box.decode([String].self, forKey: .ids))
        case "task.archived": self = .taskArchived(try box.decode(TaskSnapshot.self, forKey: .task))
        case "result.page": self = .page(try box.decode(ResultPage.self, forKey: .page))
        case "executors":
            self = .executors(try box.decode(ExecutorsSnapshot.self, forKey: .executors))
        case "task.session.opened":
            self = .taskSessionOpened(try box.decode(TaskSessionHandoff.self, forKey: .handoff))
        case "voice.session.request":
            self = .voiceRequest(try box.decode(VoiceRequest.self, forKey: .voice))
        case "task.steered":
            self = .taskSteered(
                requestID: try box.decode(String.self, forKey: .requestID),
                outcome: try box.decode(TaskSteerOutcome.self, forKey: .outcome))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: box, debugDescription: "unknown message type \(type)")
        }
    }
}

package enum AppMessage: Codable, Sendable {
    /// The combined limit applies after escaping text and encoding the optional JPEG as base64.
    package static let maximumSteerBytes = 128 * 1024
    package static let maximumSteerImageBytes = 700_000
    package static let maximumSteerFrameBytes = 1_048_576

    package static func validSteerImage(_ image: Data?) -> Bool {
        guard let image else { return true }
        return image.count > 5 && image.count <= maximumSteerImageBytes
            && image.starts(with: [0xFF, 0xD8, 0xFF]) && image.suffix(2).elementsEqual([0xFF, 0xD9])
    }

    case pageGenerate(id: String, revision: Int, retry: Bool, requestID: UUID = UUID())
    case pageCancel(id: String, revision: Int)
    /// A spoken task: everything said until `capture.stop` is one request to OpenHoot, dispatched
    /// without confirmation. Wire: `capture.start`, `kind: task`.
    /// When present, the App receives this capture's live draft tagged with the same id.
    case openHootTaskStart(id: String? = nil)
    /// Opening or unmuting always requires an explicit request from the owning App connection.
    case voiceResponse(VoiceResponse)
    case voiceSessionStart(id: String, captureID: String)
    case voiceSessionFinish(id: String, captureID: String)
    case voiceSessionMute(id: String, captureID: String)
    case voiceSessionEnd(id: String)
    case voiceSessionHold(captureID: String, held: Bool)
    case voiceSessionControl(id: String, requestID: UUID, allow: Bool)
    case voiceSessionText(id: String, requestID: UUID, text: String)
    /// A missing screen explicitly clears any previously visible window.
    case voiceSessionFrame(captureID: String, sequence: Int, capturedAt: Double, screen: TaskScreen?, image: Data?)
    /// What was in front on the Mac when the current spoken task started; the App sends it after
    /// `capture.start` once it is read, only while tasks get OpenHoot Computer Use. Wire:
    /// `capture.screen` with `screen` and, when the App could take one, `image`: a JPEG picture of
    /// that window, base64.
    case openHootTaskScreen(TaskScreen, image: Data? = nil)
    /// The person holds the shortcut that started the current spoken task: it
    /// listens through every pause and ends only at `capture.stop`, sent when the shortcut is
    /// released. Wire: `capture.hold`.
    case openHootTaskHold
    /// Dictation: what is said becomes text for the App to type, with no task detection or wake.
    /// Wire: `capture.start`, `kind: dictation`, and the App's `id` for
    /// this dictation, which its `dictation` events carry back. `sensitive` (sent only when
    /// true): it started at a password field or under secure input, so its words reach no file or
    /// log and are not polished.
    case dictationStart(id: String?, sensitive: Bool = false, systemAudio: Bool = false)
    case captureStop
    /// Ends a capture the App cancelled: a dictation (Esc, or the second tap that turns it into a
    /// spoken task), whose audio is transcribed no further and nothing is polished, or a spoken task
    /// while it listens (Esc), which detects, dispatches and types nothing and sends no
    /// `openhoot.task.ended`. Wire: `capture.stop`, `discard: true`; an older core ignores the field
    /// and stops it as usual.
    case dictationDiscard
    case cancelFinishingDictation(id: String)
    /// Esc after a spoken task stopped listening, while its request is still being detected: the
    /// core drops the detection, dispatches and types nothing and sends no `openhoot.task.ended`.
    /// Wire: `capture.stop`, `discard: true`, `wakeID`.
    case cancelFinishingOpenHootTask(wakeID: String)
    /// The card on show waits for a spoken reply; the core judges each heard reply against `card`.
    case reviewSpeechStart(id: UUID, capturing: Bool, card: ReviewSpeechCard)
    /// Audio of an idle utterance while it is spoken, `offset` bytes into it, for its live words.
    /// Its `reviewSpeechClip` still carries the whole utterance.
    case reviewSpeechAudio(id: UUID, pcm: Data, offset: Int)
    case reviewSpeechClip(id: UUID, pcm: Data)
    case reviewSpeechStop(id: UUID)
    case taskCancel(id: String)
    /// Older clients may still send this command. It has no effect.
    case taskApprove(id: String)
    /// Locate the local CLI and check login; nil checks every executor.
    case executorsCheck(ExecutorsSnapshot.ID?)
    case executorLogin(ExecutorsSnapshot.ID)
    /// An authorization code the person pasted from the sign-in page, for a login that accepts one.
    case executorLoginCode(ExecutorsSnapshot.ID, code: String)
    case executorSelect(ExecutorsSnapshot.ID, path: String)
    case executorPrefer(ExecutorsSnapshot.ID)
    case executorSetModel(ExecutorsSnapshot.ID, model: String?, tuning: ExecutorTaskTuning? = nil)
    case executorCancel(ExecutorsSnapshot.ID)
    case recordDelete(id: String)
    /// The person's rating of a completed task revision; the helper saves it with the task.
    case taskFeedback(id: String, revision: Int, TaskFeedbackChoice)
    /// The microphone changed device or rebuilt its engine during the current capture.
    case captureAudioEvent(CaptureAudioEvent)
    /// A written answer or a selected option. A waiting task takes a nil answer for "Run now".
    /// New clients identify the question and distinguish literal text from selected options.
    case taskReply(
        id: String, revision: Int, answer: String?, questionID: UUID? = nil, replyKind: TaskReplyKind? = nil)
    case taskSteer(id: String, revision: Int, steeringID: String, requestID: String, text: String, image: Data? = nil)
    /// The Mac woke from sleep: a checkpoint for waiting tasks.
    case systemWoke
    /// Continue the task's saved agent conversation in that agent's own app; answered with
    /// `task.session.opened`.
    case taskOpenSession(id: String)
    /// Reload the selected language and local dictation models.
    case intentModelChanged
    case dictationModelsChanged

    private enum Key: String, CodingKey {
        case type, id, revision, retry, requestID, executor, path, code, model, tuning, steeringID, text,
            days, kind, language, rating,
            reason, event, answer, capturing, pcm, request, discard, sensitive, systemAudio, card, offset
        case wakeID, questionID, replyKind
        case pending, approved, alwaysAllow
        case screen, image, captureID, sequence, capturedAt, held, allow, voice
    }
    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        switch try box.decode(String.self, forKey: .type) {
        case "page.generate":
            self = .pageGenerate(
                id: try box.decode(String.self, forKey: .id),
                revision: try box.decode(Int.self, forKey: .revision),
                retry: try box.decodeIfPresent(Bool.self, forKey: .retry) ?? false,
                requestID: try box.decodeIfPresent(UUID.self, forKey: .requestID) ?? UUID())
        case "review.speech.start":
            self = .reviewSpeechStart(
                id: try box.decode(UUID.self, forKey: .id),
                capturing: try box.decode(Bool.self, forKey: .capturing),
                card: try box.decode(ReviewSpeechCard.self, forKey: .card))
        case "review.speech.audio":
            self = .reviewSpeechAudio(
                id: try box.decode(UUID.self, forKey: .id),
                pcm: try box.decode(Data.self, forKey: .pcm),
                offset: try box.decode(Int.self, forKey: .offset))
        case "review.speech.clip":
            self = .reviewSpeechClip(
                id: try box.decode(UUID.self, forKey: .id), pcm: try box.decode(Data.self, forKey: .pcm))
        case "review.speech.stop": self = .reviewSpeechStop(id: try box.decode(UUID.self, forKey: .id))
        case "page.cancel":
            self = .pageCancel(
                id: try box.decode(String.self, forKey: .id),
                revision: try box.decode(Int.self, forKey: .revision))
        case "voice.session.response":
            self = .voiceResponse(try box.decode(VoiceResponse.self, forKey: .voice))
        case "voice.session.start":
            self = .voiceSessionStart(
                id: try box.decode(String.self, forKey: .id), captureID: try box.decode(String.self, forKey: .captureID)
            )
        case "voice.session.finish":
            self = .voiceSessionFinish(
                id: try box.decode(String.self, forKey: .id), captureID: try box.decode(String.self, forKey: .captureID)
            )
        case "voice.session.mute":
            self = .voiceSessionMute(
                id: try box.decode(String.self, forKey: .id), captureID: try box.decode(String.self, forKey: .captureID)
            )
        case "voice.session.end":
            self = .voiceSessionEnd(id: try box.decode(String.self, forKey: .id))
        case "voice.session.hold":
            self = .voiceSessionHold(
                captureID: try box.decode(String.self, forKey: .captureID),
                held: try box.decode(Bool.self, forKey: .held))
        case "voice.session.control":
            self = .voiceSessionControl(
                id: try box.decode(String.self, forKey: .id), requestID: try box.decode(UUID.self, forKey: .requestID),
                allow: try box.decode(Bool.self, forKey: .allow))
        case "voice.session.text":
            self = .voiceSessionText(
                id: try box.decode(String.self, forKey: .id), requestID: try box.decode(UUID.self, forKey: .requestID),
                text: try box.decode(String.self, forKey: .text))
        case "voice.session.frame":
            self = .voiceSessionFrame(
                captureID: try box.decode(String.self, forKey: .captureID),
                sequence: try box.decode(Int.self, forKey: .sequence),
                capturedAt: try box.decode(Double.self, forKey: .capturedAt),
                screen: try box.decodeIfPresent(TaskScreen.self, forKey: .screen),
                image: try box.decodeIfPresent(Data.self, forKey: .image))
        case "capture.start":
            self =
                switch try box.decode(String.self, forKey: .kind) {
                case "task": .openHootTaskStart(id: try box.decodeIfPresent(String.self, forKey: .id))
                case "dictation":
                    .dictationStart(
                        id: try box.decodeIfPresent(String.self, forKey: .id),
                        sensitive: try box.decodeIfPresent(Bool.self, forKey: .sensitive) ?? false,
                        systemAudio: try box.decodeIfPresent(Bool.self, forKey: .systemAudio) ?? false)
                default:
                    throw DecodingError.dataCorruptedError(
                        forKey: .kind, in: box, debugDescription: "Unsupported capture kind")
                }
        case "capture.screen":
            self = .openHootTaskScreen(
                try box.decode(TaskScreen.self, forKey: .screen),
                image: try box.decodeIfPresent(Data.self, forKey: .image))
        case "capture.hold": self = .openHootTaskHold
        case "capture.stop":
            if try box.decodeIfPresent(Bool.self, forKey: .discard) == true {
                if let wakeID = try box.decodeIfPresent(String.self, forKey: .wakeID) {
                    self = .cancelFinishingOpenHootTask(wakeID: wakeID)
                } else {
                    self =
                        try box.decodeIfPresent(String.self, forKey: .id).map { .cancelFinishingDictation(id: $0) }
                        ?? .dictationDiscard
                }
            } else {
                self = .captureStop
            }
        case "task.cancel": self = .taskCancel(id: try box.decode(String.self, forKey: .id))
        case "task.approve": self = .taskApprove(id: try box.decode(String.self, forKey: .id))
        case "task.feedback":
            self = .taskFeedback(
                id: try box.decode(String.self, forKey: .id),
                revision: try box.decode(Int.self, forKey: .revision),
                TaskFeedbackChoice(
                    rating: try box.decode(TaskFeedbackChoice.Rating.self, forKey: .rating),
                    reason: try box.decodeIfPresent(
                        TaskFeedbackChoice.Reason.self, forKey: .reason)))
        case "capture.audioEvent":
            self = .captureAudioEvent(try box.decode(CaptureAudioEvent.self, forKey: .event))
        case "executors.check":
            self = .executorsCheck(
                try box.decodeIfPresent(ExecutorsSnapshot.ID.self, forKey: .executor))
        case "executor.login":
            self = .executorLogin(try box.decode(ExecutorsSnapshot.ID.self, forKey: .executor))
        case "executor.loginCode":
            self = .executorLoginCode(
                try box.decode(ExecutorsSnapshot.ID.self, forKey: .executor),
                code: try box.decode(String.self, forKey: .code))
        case "executor.select":
            self = .executorSelect(
                try box.decode(ExecutorsSnapshot.ID.self, forKey: .executor),
                path: try box.decode(String.self, forKey: .path))
        case "executor.prefer":
            self = .executorPrefer(try box.decode(ExecutorsSnapshot.ID.self, forKey: .executor))
        case "executor.setModel":
            self = .executorSetModel(
                try box.decode(ExecutorsSnapshot.ID.self, forKey: .executor),
                model: try box.decode(String?.self, forKey: .model),
                tuning: try box.decodeIfPresent(ExecutorTaskTuning.self, forKey: .tuning))
        case "executor.cancel":
            self = .executorCancel(try box.decode(ExecutorsSnapshot.ID.self, forKey: .executor))
        case "record.delete":
            let kind = try box.decode(String.self, forKey: .kind)
            guard kind == "task" else {
                throw DecodingError.dataCorruptedError(
                    forKey: .kind, in: box, debugDescription: "Unsupported record kind")
            }
            self = .recordDelete(id: try box.decode(String.self, forKey: .id))
        case "task.reply":
            self = .taskReply(
                id: try box.decode(String.self, forKey: .id),
                revision: try box.decode(Int.self, forKey: .revision),
                answer: try box.decodeIfPresent(String.self, forKey: .answer),
                questionID: try box.decodeIfPresent(UUID.self, forKey: .questionID),
                replyKind: try box.decodeIfPresent(TaskReplyKind.self, forKey: .replyKind))
        case "task.steer":
            self = .taskSteer(
                id: try box.decode(String.self, forKey: .id),
                revision: try box.decode(Int.self, forKey: .revision),
                steeringID: try box.decode(String.self, forKey: .steeringID),
                requestID: try box.decode(String.self, forKey: .requestID),
                text: try box.decode(String.self, forKey: .text),
                image: try box.decodeIfPresent(Data.self, forKey: .image))
        case "system.woke": self = .systemWoke
        case "task.openSession": self = .taskOpenSession(id: try box.decode(String.self, forKey: .id))
        case "models.intent.changed": self = .intentModelChanged
        case "models.dictation.changed": self = .dictationModelsChanged
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: box, debugDescription: "Unknown command")
        }
    }
    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        switch self {
        case .pageGenerate(let id, let revision, let retry, let requestID):
            try box.encode("page.generate", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(revision, forKey: .revision)
            try box.encode(retry, forKey: .retry)
            try box.encode(requestID, forKey: .requestID)
        case .pageCancel(let id, let revision):
            try box.encode("page.cancel", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(revision, forKey: .revision)
        case .voiceResponse(let response):
            try box.encode("voice.session.response", forKey: .type)
            try box.encode(response, forKey: .voice)
        case .voiceSessionStart(let id, let captureID):
            try box.encode("voice.session.start", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(captureID, forKey: .captureID)
        case .voiceSessionFinish(let id, let captureID):
            try box.encode("voice.session.finish", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(captureID, forKey: .captureID)
        case .voiceSessionMute(let id, let captureID):
            try box.encode("voice.session.mute", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(captureID, forKey: .captureID)
        case .voiceSessionEnd(let id):
            try box.encode("voice.session.end", forKey: .type)
            try box.encode(id, forKey: .id)
        case .voiceSessionHold(let captureID, let held):
            try box.encode("voice.session.hold", forKey: .type)
            try box.encode(captureID, forKey: .captureID)
            try box.encode(held, forKey: .held)
        case .voiceSessionControl(let id, let requestID, let allow):
            try box.encode("voice.session.control", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(requestID, forKey: .requestID)
            try box.encode(allow, forKey: .allow)
        case .voiceSessionText(let id, let requestID, let text):
            try box.encode("voice.session.text", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(requestID, forKey: .requestID)
            try box.encode(text, forKey: .text)
        case .voiceSessionFrame(let captureID, let sequence, let capturedAt, let screen, let image):
            try box.encode("voice.session.frame", forKey: .type)
            try box.encode(captureID, forKey: .captureID)
            try box.encode(sequence, forKey: .sequence)
            try box.encode(capturedAt, forKey: .capturedAt)
            try box.encodeIfPresent(screen, forKey: .screen)
            try box.encodeIfPresent(image, forKey: .image)
        case .openHootTaskStart(let id):
            try box.encode("capture.start", forKey: .type)
            try box.encode("task", forKey: .kind)
            try box.encodeIfPresent(id, forKey: .id)
        case .dictationStart(let id, let sensitive, let systemAudio):
            try box.encode("capture.start", forKey: .type)
            try box.encode("dictation", forKey: .kind)
            try box.encodeIfPresent(id, forKey: .id)
            if sensitive { try box.encode(true, forKey: .sensitive) }
            if systemAudio { try box.encode(true, forKey: .systemAudio) }
        case .openHootTaskScreen(let screen, let image):
            try box.encode("capture.screen", forKey: .type)
            try box.encode(screen, forKey: .screen)
            try box.encodeIfPresent(image, forKey: .image)
        case .openHootTaskHold: try box.encode("capture.hold", forKey: .type)
        case .captureStop: try box.encode("capture.stop", forKey: .type)
        case .cancelFinishingDictation(let id):
            try box.encode("capture.stop", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(true, forKey: .discard)
        case .dictationDiscard:
            try box.encode("capture.stop", forKey: .type)
            try box.encode(true, forKey: .discard)
        case .cancelFinishingOpenHootTask(let wakeID):
            try box.encode("capture.stop", forKey: .type)
            try box.encode(wakeID, forKey: .wakeID)
            try box.encode(true, forKey: .discard)
        case .reviewSpeechStart(let id, let capturing, let card):
            try box.encode("review.speech.start", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(capturing, forKey: .capturing)
            try box.encode(card, forKey: .card)
        case .reviewSpeechAudio(let id, let pcm, let offset):
            try box.encode("review.speech.audio", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(pcm, forKey: .pcm)
            try box.encode(offset, forKey: .offset)
        case .reviewSpeechClip(let id, let pcm):
            try box.encode("review.speech.clip", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(pcm, forKey: .pcm)
        case .reviewSpeechStop(let id):
            try box.encode("review.speech.stop", forKey: .type)
            try box.encode(id, forKey: .id)
        case .taskCancel(let id):
            try box.encode("task.cancel", forKey: .type)
            try box.encode(id, forKey: .id)
        case .taskApprove(let id):
            try box.encode("task.approve", forKey: .type)
            try box.encode(id, forKey: .id)
        case .executorsCheck(let executor):
            try box.encode("executors.check", forKey: .type)
            try box.encodeIfPresent(executor, forKey: .executor)
        case .executorLogin(let executor):
            try box.encode("executor.login", forKey: .type)
            try box.encode(executor, forKey: .executor)
        case .executorLoginCode(let executor, let code):
            try box.encode("executor.loginCode", forKey: .type)
            try box.encode(executor, forKey: .executor)
            try box.encode(code, forKey: .code)
        case .executorSelect(let executor, let path):
            try box.encode("executor.select", forKey: .type)
            try box.encode(executor, forKey: .executor)
            try box.encode(path, forKey: .path)
        case .executorPrefer(let executor):
            try box.encode("executor.prefer", forKey: .type)
            try box.encode(executor, forKey: .executor)
        case .executorSetModel(let executor, let model, let tuning):
            try box.encode("executor.setModel", forKey: .type)
            try box.encode(executor, forKey: .executor)
            try box.encode(model, forKey: .model)
            try box.encodeIfPresent(tuning, forKey: .tuning)
        case .executorCancel(let executor):
            try box.encode("executor.cancel", forKey: .type)
            try box.encode(executor, forKey: .executor)
        case .recordDelete(let id):
            try box.encode("record.delete", forKey: .type)
            try box.encode("task", forKey: .kind)
            try box.encode(id, forKey: .id)
        case .taskFeedback(let id, let revision, let choice):
            try box.encode("task.feedback", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(revision, forKey: .revision)
            try box.encode(choice.rating, forKey: .rating)
            try box.encodeIfPresent(choice.reason, forKey: .reason)
        case .captureAudioEvent(let event):
            try box.encode("capture.audioEvent", forKey: .type)
            try box.encode(event, forKey: .event)
        case .taskReply(let id, let revision, let answer, let questionID, let kind):
            try box.encode("task.reply", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(revision, forKey: .revision)
            try box.encodeIfPresent(answer, forKey: .answer)
            try box.encodeIfPresent(questionID, forKey: .questionID)
            try box.encodeIfPresent(kind, forKey: .replyKind)
        case .taskSteer(let id, let revision, let steeringID, let requestID, let text, let image):
            try box.encode("task.steer", forKey: .type)
            try box.encode(id, forKey: .id)
            try box.encode(revision, forKey: .revision)
            try box.encode(steeringID, forKey: .steeringID)
            try box.encode(requestID, forKey: .requestID)
            try box.encode(text, forKey: .text)
            try box.encodeIfPresent(image, forKey: .image)
        case .systemWoke: try box.encode("system.woke", forKey: .type)
        case .taskOpenSession(let id):
            try box.encode("task.openSession", forKey: .type)
            try box.encode(id, forKey: .id)
        case .intentModelChanged:
            try box.encode("models.intent.changed", forKey: .type)
        case .dictationModelsChanged:
            try box.encode("models.dictation.changed", forKey: .type)
        }
    }
    package var json: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }
}
