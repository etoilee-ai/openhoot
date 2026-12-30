import Foundation

/// Only the options the person changed. A missing field inherits that CLI's default.
package struct ExecutorTaskTuning: Codable, Equatable, Sendable {
    package var effort: String?
    package var fast: Bool?

    package init(effort: String? = nil, fast: Bool? = nil) {
        self.effort = effort
        self.fast = fast
    }
}

/// The defaults and overrides used for a run with this CLI.
package struct ExecutorTaskModel: Codable, Equatable, Sendable {
    package let defaultModel: String
    package let selected: String?
    /// Model-only helpers omit defaultEffort. Only Codex has a service tier.
    package let defaultEffort: String?
    package let defaultServiceTier: String?
    package let tuning: ExecutorTaskTuning?
    package var hasOverrides: Bool { selected != nil || tuning != nil }
    package var effective: String { selected ?? defaultModel }
    package var explicitModel: String? { effective == "default" ? nil : effective }
    package var effort: String? { tuning?.effort ?? defaultEffort }
    package var explicitEffort: String? { effort == "default" ? nil : effort }
    package var fast: Bool { tuning?.fast ?? (defaultServiceTier == "fast" || defaultServiceTier == "priority") }
    package var serviceTier: String? {
        guard defaultServiceTier != nil, let fast = tuning?.fast else { return defaultServiceTier }
        return fast ? "fast" : "default"
    }

    package init(
        defaultModel: String, selected: String? = nil, defaultEffort: String? = nil,
        defaultServiceTier: String? = nil, tuning: ExecutorTaskTuning? = nil
    ) {
        self.defaultModel = defaultModel
        self.selected = selected
        self.defaultEffort = defaultEffort
        self.defaultServiceTier = defaultServiceTier
        self.tuning = tuning
    }
}

/// The agent CLIs on this computer and how far each is from running a task; see docs/CONTRACT.md.
package struct ExecutorsSnapshot: Codable, Equatable, Sendable {
    package enum ID: String, Codable, Sendable, CaseIterable { case codex, claude }

    package struct Executor: Codable, Equatable, Sendable, Identifiable {
        package enum State: String, Codable, Sendable {
            case unchecked, checking, missing, installing, signedOut, signingIn, offline, failed,
                ready
        }
        package enum Step: String, Codable, Sendable {
            case locate, version, network, login, trial, download, install
        }

        package var id: ID
        package var taskModel: ExecutorTaskModel?
        package var state: State
        package var step: Step?
        package var path: String?
        package var saved: Bool
        package var node: String?
        package var version: String?
        package var candidates: [String]
        package var problem: String?
        package var loginURL: String?
        package var acceptsCode: Bool
        package var activity: String?
        package var percent: Double?
        package var verifiedAt: Double?
        package var proxy: String?
        /// Coded forms of `problem`, `activity` and `proxy` when the core wrote them; a tool's own
        /// words (an installer's error line, a system error) have none.
        package var problemCode: CoreProblem?
        package var activityCode: CoreProblem?
        package var proxyCode: CoreProblem?

        package init(
            id: ID, state: State, step: Step? = nil, path: String? = nil, saved: Bool = false,
            node: String? = nil, version: String? = nil, candidates: [String] = [],
            problem: String? = nil, loginURL: String? = nil, acceptsCode: Bool = false,
            activity: String? = nil, percent: Double? = nil, verifiedAt: Double? = nil,
            proxy: String? = nil, problemCode: CoreProblem? = nil,
            activityCode: CoreProblem? = nil, proxyCode: CoreProblem? = nil, taskModel: ExecutorTaskModel? = nil
        ) {
            self.id = id
            self.taskModel = taskModel
            self.state = state
            self.step = step
            self.path = path
            self.saved = saved
            self.node = node
            self.version = version
            self.candidates = candidates
            self.problem = problem
            self.loginURL = loginURL
            self.acceptsCode = acceptsCode
            self.activity = activity
            self.percent = percent
            self.verifiedAt = verifiedAt
            self.proxy = proxy
            self.problemCode = problemCode
            self.activityCode = activityCode
            self.proxyCode = proxyCode
        }
    }

    package var preferred: ID
    /// Older helpers and a deferred setup do not establish a choice for meeting text.
    package var hasExplicitPreference: Bool?
    package var executors: [Executor]
    package var preferredTaskModel: ExecutorTaskModel? { executors.first { $0.id == preferred }?.taskModel }
    package var storageError: String?
    /// The coded form of `storageError` when the core wrote it.
    package var storageProblem: CoreProblem?

    package var meetingAgent: ID? {
        guard hasExplicitPreference == true, storageError == nil, storageProblem == nil,
            let agent = executors.first(where: { $0.id == preferred }),
            agent.saved, agent.verifiedAt != nil, agent.state == .ready || agent.state == .unchecked
        else { return nil }
        return preferred
    }

    package init(
        preferred: ID, executors: [Executor], storageError: String? = nil,
        storageProblem: CoreProblem? = nil, hasExplicitPreference: Bool? = nil
    ) {
        self.preferred = preferred
        self.hasExplicitPreference = hasExplicitPreference
        self.executors = executors
        self.storageError = storageError
        self.storageProblem = storageProblem
    }
}
