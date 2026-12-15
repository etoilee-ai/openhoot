import Foundation
import OpenHootConnectorContracts
import OpenHootSupport

import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.TaskScreen

package struct TaskRecord: Codable, Equatable, Sendable {
    /// Every task kind, as the detector names it and as tasks are saved. Reading a detector update
    /// and reading a saved task both check against this one list, so neither can lose a kind.
    package static let kinds: Set<String> = [
        "code", "metric", "research", "note", "action", "answer",
    ]

    /// Persisted live membership; nil denotes older history without a membership marker.
    package var archived: Bool? = false
    package let id: String
    package let seq: Int
    package var key: String
    package var origin: String
    package var kind: String
    package var title: String
    package var dispatchText: String
    package var instruction: String
    package var quote: String
    package var repo: String?
    package var status = "running"
    package var revision = 1
    package var progress: String?
    package var summary: String?
    package var spokenResult: String?
    package var detail: String?
    package var startedAt = nowMS()
    package var finishedAt: Double?
    package var quotes: [String] = []
    /// Where its quotes stand in the current transcript (`TranscriptAssembler.spoken`); never sent.
    package var spoken: [Range<Int>] = []
    package var blocker: String?
    /// The recovered speech an approved historical instruction came from, on records saved before
    /// 2026-11-16. It is kept when such a record is saved again, and never used.
    package var recoveryTranscript: String?
    /// One snapshot per accepted create/amend/resume; nil for pre-context records.
    package var contexts: [TaskTranscriptContext]?
    /// Preserve legacy page input when saving feedback on earlier task revisions.
    package var resultPageInput: String?
    package var resultMode: TaskResultDecision.Mode?
    package var remoteConnectorCalls: [RemoteConnectorCall]?
    package var actionReceipts: [ConnectorActionReceipt]?
    /// A router-written summary from records saved before 2026-11-15. It is kept when such a
    /// record is saved again, and never shown or sent to a model.
    package var resultSummary: String?
    package var resultError: String?
    /// Why a failed task failed, for statistics only; nil for other states and for records written
    /// before failures were classified.
    package var failure: TaskFailure?
    /// Historical dispatch on another device. A new local execution keeps this on the old revision.
    package var remote: TaskRemote?
    /// Coded forms of `summary`, `resultError`, `dispatchText` and `progress` when the core wrote
    /// them.
    package var summaryProblem: CoreProblem?
    package var resultProblem: CoreProblem?
    package var dispatchProblem: CoreProblem?
    package var progressProblem: CoreProblem?
    /// The person's rating of this revision's result; nil before one and for older records.
    package var feedback: TaskFeedback?
    /// Follow-ups stay with the agent that handled the last turn, even if the preference changes.
    package var lastExecutor: String?
    /// Preserve the link on earlier records so the person can still open them manually.
    package var session: TaskSession?
    /// Set while `waiting`, and while `asking` a question OpenHoot put on the agent's behalf.
    package var wait: TaskWait?
    /// Set while `asking`.
    package var ask: TaskAsk?
    /// What the running turn of a woken task was told; nil for a first turn or a fresh request.
    package var continuation: TaskContinuation?
    /// When the task first began waiting since it was last requested; kept across its turns.
    package var waitingSince: Double?
    /// When the person last chose to keep it waiting.
    package var keptAt: Double?
    /// Turns its own timer started in the last day, epoch ms, for the turn limits.
    package var timerTurns: [Double]?
    /// The running turn only undoes what the agent arranged elsewhere; the task ends cancelled.
    package var cleanup: Bool?
    /// What the agent last reported arranging in another service (`WAIT` `external`). Kept across
    /// its turns until the task ends, so a cancel asks the agent to undo it.
    package var external: String?
    /// What was in front on the Mac when the spoken task that asked for this revision started; nil
    /// otherwise. The screen stays in the local task workspace.
    package var screen: TaskScreen?

}

extension TaskRecord {
    package static let waiting = "waiting"
    package static let asking = "asking"
    /// Read-only statuses from helpers that held a task for approval.
    package static let legacyAwaitingApproval = "awaitingApproval"
    package static let proposed = "proposed"
    /// Waiting or asking: no turn runs, and the task stays on the island until it is woken, answered
    /// or cancelled.
    package var deferred: Bool { status == Self.waiting || status == Self.asking }

    /// Only turns on the same Mac can reuse a conversation or its tool receipts.
    mutating func beginLocalRevision() {
        revision += 1
        guard remote != nil else { return }
        remote = nil
        lastExecutor = nil
        session = nil
        actionReceipts = nil
        remoteConnectorCalls = nil
    }

    /// Its own timer runs while it waits and while it asks the checkpoint question its agent left;
    /// OpenHoot's own question whether to keep waiting pauses it.
    package var timerRuns: Bool {
        status == Self.waiting || (status == Self.asking && ask?.by == .agent && wait != nil)
    }

}

/// Metadata kept when an earlier OpenHoot version saved work performed on another device.
package struct TaskRemote: Codable, Equatable, Sendable {
    /// A result the runner signed for a revision that was cancelled before the cancel reached it.
    package struct LateResult: Codable, Equatable, Sendable {
        package var status: String
        package var summary: String
        package var detail: String
        package var at: Double
    }

    /// The device that ran the historical revision.
    package var deviceId: String
    /// The runner's public key when the dispatch was signed; its result is verified with this even
    /// if the runner has left the account's device table since. Nil on records saved without it.
    package var publicKey: String?
    package var dispatchId: String
    /// The task revision the dispatch carried. A cancel raises the task's revision past it.
    package var revision: Int
    package var attemptId: String?
    /// nil once the attempt ended.
    package var phase: String?
    package var late: LateResult?
    /// The person stopped waiting for a `Status unknown` task; a result arriving later is late.
    package var dismissed: Bool?

    package init(
        deviceId: String, publicKey: String? = nil, dispatchId: String, revision: Int,
        attemptId: String? = nil, phase: String? = nil, late: LateResult? = nil,
        dismissed: Bool? = nil
    ) {
        self.deviceId = deviceId
        self.publicKey = publicKey
        self.dispatchId = dispatchId
        self.revision = revision
        self.attemptId = attemptId
        self.phase = phase
        self.late = late
        self.dismissed = dismissed
    }

}

extension TaskRecord: ConnectorTask {
    package var allowsLocalConnectors: Bool { remote == nil && cleanup != true }
}
