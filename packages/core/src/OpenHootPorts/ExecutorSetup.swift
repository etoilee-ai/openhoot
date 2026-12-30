import Foundation

import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.ExecutorTaskModel
import struct OpenHootContracts.ExecutorTaskTuning

/// The agent CLIs that run tasks on this computer.
package enum ExecutorID: String, Sendable, CaseIterable, Codable {
    case codex, claude

    package var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        }
    }

    /// The other executor, used when this one cannot start.
    package var fallback: ExecutorID { self == .codex ? .claude : .codex }
}

/// A sentence the setup shows the person: the core's own, with its code, or a tool's words (an
/// installer's error line, a system error) as written.
package struct ExecutorText: Sendable, Equatable {
    package let text: String
    package let problem: CoreProblem?

    package init(_ problem: CoreProblem) {
        text = problem.legacyText
        self.problem = problem
    }

    package init(verbatim text: String) {
        self.text = text
        problem = nil
    }

    /// The error's description, with its code when it was raised with one.
    package init(_ error: Error) {
        text = error.localizedDescription
        problem = CoreProblem.of(error)
    }

    /// Parameters that put this sentence inside another one under `name`.
    package func embedded(as name: String) -> [String: String] {
        CoreProblem.embedding(name, problem, text: text)
    }
}

/// What the setup knows about one executor, from its saved location and the latest check.
package struct ExecutorStatus: Sendable, Equatable {
    package enum State: String, Sendable {
        /// Not checked since the core started; `path`/`version` come from the saved choice.
        case unchecked
        case checking
        /// No usable command, or the saved location no longer exists.
        case missing
        case installing
        case signedOut
        /// Waiting for the person to finish the CLI's browser login.
        case signingIn
        /// Found, but its service does not answer through the network setup the CLI gets.
        case offline
        /// Setup failed, for example because the CLI did not report its login status.
        case failed
        /// The local CLI reports that it is signed in.
        case ready
    }
    /// The part of an operation that is running: locate, version, network, login, trial, download,
    /// install.
    package enum Step: String, Sendable {
        case locate, version, network, login, trial, download, install
    }

    package var id: ExecutorID
    package var taskModel: ExecutorTaskModel?
    package var state: State
    package var step: Step?
    package var path: String?
    /// True when `path` is the saved choice that tasks use.
    package var saved: Bool
    package var node: String?
    package var version: String?
    /// Other executable locations found for this CLI, in discovery order.
    package var candidates: [String]
    /// User-facing explanation of what is wrong and what to do next.
    package var problem: ExecutorText?
    /// The browser address a running login printed, for reopening it.
    package var loginURL: String?
    /// The running login also takes the authorization code its sign-in page shows, pasted in.
    package var acceptsCode: Bool
    /// What a running install is doing now, from the installer's own output.
    package var activity: ExecutorText?
    /// How much of the file the installer is downloading has arrived, 0–100.
    package var percent: Double?
    /// Epoch milliseconds of the last successful login check.
    package var verifiedAt: Double?
    /// The proxy the CLI gets, such as "系统代理 127.0.0.1:7890"; nil when it connects directly.
    package var proxy: CoreProblem?

    package init(
        id: ExecutorID, state: State, step: Step? = nil, path: String? = nil, saved: Bool = false,
        node: String? = nil, version: String? = nil, candidates: [String] = [],
        problem: ExecutorText? = nil, loginURL: String? = nil, acceptsCode: Bool = false,
        activity: ExecutorText? = nil, percent: Double? = nil, verifiedAt: Double? = nil,
        proxy: CoreProblem? = nil
    ) {
        self.id = id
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
    }
}

package struct ExecutorReport: Sendable, Equatable {
    package var preferred: ExecutorID
    package var hasExplicitPreference: Bool
    package var executors: [ExecutorStatus]
    /// The saved choices could not be read or written; tasks report the same problem.
    package var storageError: ExecutorText?

    package init(
        preferred: ExecutorID, executors: [ExecutorStatus], storageError: ExecutorText?, hasExplicitPreference: Bool
    ) {
        self.preferred = preferred
        self.hasExplicitPreference = hasExplicitPreference
        self.executors = executors
        self.storageError = storageError
    }
}

/// Locates, installs, signs in and verifies the agent CLIs, and keeps the choice tasks launch.
@MainActor
package protocol ExecutorSetting: AnyObject {
    var report: ExecutorReport { get }
    var onChange: @MainActor (ExecutorReport) -> Void { get set }
    /// Locates, checks the login and runs a trial call; nil checks every executor.
    func check(_ id: ExecutorID?)
    func login(_ id: ExecutorID)
    /// Passes a pasted authorization code to the running login, when it accepts one.
    func submitLoginCode(_ id: ExecutorID, code: String)
    func select(_ id: ExecutorID, path: String)
    func prefer(_ id: ExecutorID)
    func setModel(_ model: String?, for id: ExecutorID, tuning: ExecutorTaskTuning?)
    func cancel(_ id: ExecutorID)
    func shutdown() async
}
