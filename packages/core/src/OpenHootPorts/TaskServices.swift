import Foundation
import OpenHootDomain
import OpenHootTelemetry

import struct OpenHootConnectorContracts.ConnectorActionReceipt
import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.TaskScreen
import struct OpenHootContracts.TaskSessionHandoff
import enum OpenHootContracts.TaskSteerOutcome

/// A detector owns model requests. The application owns when a batch is requested.
@MainActor
package protocol TaskDetecting: AnyObject {
    var configured: Bool { get }
    var answeredRequestID: UUID? { get }
    var events: [[String: Any]] { get }
    var onRecovery: @MainActor (CoreProblem?) -> Void { get set }
    var sleep: @MainActor (Double) async throws -> Void { get }
    func detect(messages: [DetectionFrame], automaticRecovery: Bool) async throws -> [TaskUpdate]
    func reportApplication(
        requestID: UUID, updates: [TaskUpdate], applied: Int, rejected: Int,
        tasks: [(id: String, revision: Int, action: String)], elapsedMS: Int, superseded: Bool,
        issues: [String])
    func reset()
    func prepareSpokenTask() async
    func cancel(preservingCompleted: Bool)
    func routes() -> [String: Any]
    func spendSnapshot() -> [String: Any]
}

package struct ExecutionResult: Sendable {
    package enum Status: String, Sendable { case done, failed, cancelled }
    package var status: Status
    /// What the person reads. Statistics use `failure`, never this text.
    package var text: String
    package var actionReceipts: [ConnectorActionReceipt]?

    package mutating func applyActionReceipts(_ receipts: [ConnectorActionReceipt]) {
        guard !receipts.isEmpty else { return }
        actionReceipts = receipts
        // A completed turn can ask a question or schedule its next check. The ledger parses
        // those reports, including malformed ones, before deciding the task's outcome.
        let replaced = Dictionary(grouping: receipts, by: \.connector).mapValues { Set($0.compactMap(\.replaces)) }
        guard status == .done, TaskReport.parse(text) == nil,
            let issue = receipts.first(where: { $0.state == .failed && replaced[$0.connector]?.contains($0.id) != true }
            )
                ?? receipts.first(where: { $0.state == .unconfirmed })
        else { return }
        status = .failed
        let reason =
            issue.explanation
            ?? (issue.state == .failed ? "操作失败。 / Action failed." : "尚未确认执行结果。 / Action outcome unconfirmed.")
        problem = CoreProblem("task.action_outcome", issue.problemParameters, text: reason)
        text = ["BLOCKED: " + reason, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        failure = TaskFailure(.running, .taskBlocked)
    }
    /// Why a failed run failed; nil when the run did not say.
    package var failure: TaskFailure?

    /// The executor that ran last; nil when none was started.
    package var executor: ExecutorID?
    /// The saved executor's version number, when it is known.
    package var executorVersion: String?
    /// The preferred executor could not take the task and the other one was started instead.
    package var fallbackUsed = false
    package var timeoutMS: Int?
    /// How the executor process of the failed attempt ended, when known.
    package var processExit: ProcessExit?
    /// The coded form of a failure OpenHoot itself wrote into `text`; nil for an agent's own words.
    package var problem: CoreProblem?
    /// The executor conversation this run used, for the task's next turn to continue.
    package var session: TaskSession?

    package init(
        status: Status, text: String, failure: TaskFailure? = nil, problem: CoreProblem? = nil
    ) {
        self.status = status
        self.text = text
        self.failure = failure
        self.problem = problem
    }
}

/// How a child process ended: its exit status, or the signal that ended it when OpenHoot had not asked
/// it to stop.
package struct ProcessExit: Sendable, Equatable {
    package var code: Int?
    package var signal: Int?
    package init(code: Int? = nil, signal: Int? = nil) {
        self.code = code
        self.signal = signal
    }
}

extension TaskFailure {
    package init(_ phase: Phase, _ code: TelemetryCode) { self.init(phase, code: code.rawValue) }
}

/// One progress line of a running task: an agent's own words, or the core's with their code.
package struct TaskProgress: Sendable, Equatable {
    package let text: String
    package let problem: CoreProblem?

    package init(_ text: String) {
        self.text = text
        problem = nil
    }

    package init(_ problem: CoreProblem) {
        text = problem.legacyText
        self.problem = problem
    }
}

/// Pictures never enter TaskRecord. Only the installed executor, while granted Computer Use,
/// receives this short sequence of observations alongside a speech draft or a final message.
package struct VoiceInput: Sendable, Equatable {
    /// Every queued copy of a sample shares its revocation, even while a CLI starts.
    @MainActor
    package final class FrameAccess: Equatable {
        package private(set) var valid = true
        package init() {}
        private var previous: (id: Int, image: Data)?
        package func revoke() {
            valid = false
            previous = nil
        }
        /// Compare full JPEG bytes at the last possible moment. Queued drafts
        /// can be coalesced before delivery, and a final always gets fresh context.
        package func pictures(_ images: [Data], for stage: Stage) -> [Data] {
            guard valid else { return [] }
            guard case .preview(let id) = stage, let image = images.last else {
                previous = nil
                return images
            }
            guard previous?.id != id || previous?.image != image else { return [] }
            previous = (id, image)
            return [image]
        }
        package nonisolated static func == (lhs: FrameAccess, rhs: FrameAccess) -> Bool { lhs === rhs }
    }

    package struct Frame: Sendable, Equatable {
        package let capturedAt: Double
        package let screen: TaskScreen
        package let image: Data?
        package init(capturedAt: Double, screen: TaskScreen, image: Data?) {
            self.capturedAt = capturedAt
            self.screen = screen
            self.image = image
        }
    }
    /// A stream is a series of replacements for one utterance. A standalone
    /// message has no earlier draft. The ID is local to this conversation.
    package enum Stage: Equatable, Sendable {
        case message
        case preview(Int)
        case settled(Int)

        package var isPreview: Bool {
            if case .preview = self { return true }
            return false
        }
    }
    package let stage: Stage
    package let revision: Int
    package let text: String
    package var frames: [Frame]
    package let frameAccess: FrameAccess?
    package init(
        revision: Int, text: String, frames: [Frame] = [], frameAccess: FrameAccess? = nil,
        stage: Stage = .message
    ) {
        self.stage = stage
        self.frameAccess = frameAccess
        self.revision = revision
        self.text = text
        self.frames = frames
    }
}

/// A completed preparation can wait for another snapshot on its open pipe.
/// The owner controls dequeueing and checks liveness again after waking up.
/// Pipe closure wakes a pending read without consuming an input.
@MainActor
package struct VoiceTurnUpdates {
    package typealias Available = @MainActor () -> Bool
    package let next: @MainActor (Available) async -> VoiceInput?
    package let closed: @MainActor () -> Void

    package init(next: @escaping @MainActor (Available) async -> VoiceInput?, closed: @escaping @MainActor () -> Void) {
        self.next = next
        self.closed = closed
    }
}

@MainActor
package protocol TaskExecuting: AnyObject {
    /// A deferred task can wake up later to continue the same conversation.
    func run(
        _ task: TaskRecord, transcript: String, mayDefer: Bool,
        progress: @escaping (TaskProgress) -> Void
    ) async -> ExecutionResult
    func acceptsSpeechPreviews(in session: TaskSession?) -> Bool
    func runVoiceTurn(
        _ task: TaskRecord, input: VoiceInput, tools: VoiceSessionTools, updates: VoiceTurnUpdates?,
        opened: @escaping @MainActor (TaskSession) -> Void,
        progress: @escaping (TaskProgress) -> Void
    ) async -> ExecutionResult
    func steerVoiceTurn(_ task: TaskRecord, steeringID: String, input: VoiceInput) async -> TaskSteerOutcome
    func cancel(_ id: String)
    func shutdown() async
    func observeSteering(_ changed: @escaping (String) -> Void)
    func steeringID(for task: TaskRecord) -> String?
    func steer(_ task: TaskRecord, steeringID: String, text: String, image: Data?) async -> TaskSteerOutcome
    /// Hands the task's saved agent conversation to that agent's own app, or says how the App can.
    func openSession(_ task: TaskRecord) async -> TaskSessionHandoff
}

extension TaskExecuting {
    package func acceptsSpeechPreviews(in session: TaskSession?) -> Bool { false }
    package func runVoiceTurn(
        _ task: TaskRecord, input: VoiceInput, tools: VoiceSessionTools, updates: VoiceTurnUpdates?,
        opened: @escaping @MainActor (TaskSession) -> Void,
        progress: @escaping (TaskProgress) -> Void
    ) async -> ExecutionResult {
        await run(task, transcript: input.text, mayDefer: false, progress: progress)
    }
    package func steerVoiceTurn(_ task: TaskRecord, steeringID: String, input: VoiceInput) async -> TaskSteerOutcome {
        await steer(task, steeringID: steeringID, text: input.text, image: input.frames.last?.image)
    }

    package func observeSteering(_ changed: @escaping (String) -> Void) {}
    package func steeringID(for task: TaskRecord) -> String? { nil }
    package func steer(_ task: TaskRecord, steeringID: String, text: String, image: Data? = nil) async
        -> TaskSteerOutcome
    {
        .unavailable
    }

    package func openSession(_ task: TaskRecord) async -> TaskSessionHandoff {
        .unavailable(task.id)
    }
}

/// Dictation's polish (docs/design/core/behavior.md, 语音输入): the transcript tidied as the
/// person would have written it, empty when the model left nothing to write (nothing is typed), or
/// nil when polish is disabled. An error preserves the transcript and reports that polish failed.
package typealias PolishDictation = @MainActor (String) async throws -> String?

package typealias DictationCapture = (stream: any TranscriptionStream, polish: PolishDictation?)

// Offline/test detectors have no cloud transport. Real adapters report after the ledger owns acceptance.
extension TaskDetecting {
    package func prepareSpokenTask() async {}

    package func reportApplication(
        requestID: UUID, updates: [TaskUpdate], applied: Int, rejected: Int,
        tasks: [(id: String, revision: Int, action: String)], elapsedMS: Int, superseded: Bool,
        issues: [String] = []
    ) {}
}
