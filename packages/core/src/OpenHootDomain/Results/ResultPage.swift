import Foundation

import struct OpenHootContracts.CoreProblem

package struct ResultPageRecord: Codable, Sendable {
    package enum Status: String, Codable, Sendable { case running, done, failed, cancelled }
    /// Consumed attempts for this task revision, retained to reject delayed replay after newer retries.
    package var previousAttempts: [UUID]?
    package var storageError: String? = nil
    package var storageProblem: CoreProblem? = nil
    package let taskID: String
    package let revision: Int
    package var attempt: UUID
    package var status: Status
    package var html: String
    package var error: String?
    package var problem: CoreProblem?
    package var usage: PageUsage?

    package init(
        taskID: String, revision: Int, attempt: UUID = UUID(), status: Status = .running,
        html: String = "", problem: CoreProblem? = nil, usage: PageUsage? = nil
    ) {
        self.taskID = taskID
        self.revision = revision
        self.attempt = attempt
        self.status = status
        self.html = html
        self.error = problem?.legacyText
        self.problem = problem
        self.usage = usage
    }
    /// `error` keeps the sentence older Apps show; `problem` carries its code.
    package mutating func report(_ value: CoreProblem?) {
        problem = value
        error = value?.legacyText
    }
    package var key: String { "\(taskID):\(revision)" }
}

package struct PageUsage: Codable, Sendable {
    package let model: String
    package let inputTokens: Int?
    package let outputTokens: Int?
    package let cachedInputTokens: Int?
    package let costUsd: Double?
    package init(
        model: String, inputTokens: Int?, outputTokens: Int?, cachedInputTokens: Int?,
        costUsd: Double?
    ) {
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.costUsd = costUsd
    }
}
