import Foundation
import OpenHootContracts
import OpenHootInterface

/// A sign-in stays valid only while the same helper continuously reports the agent ready.
package struct ReadySubscription: Equatable, Sendable {
    package let agent: ExecutorsSnapshot.ID
    fileprivate let session: UUID
    fileprivate let since: Date
}

extension ActivityOverlayModel {
    /// The last known snapshot survives a disconnect, but cannot authorize a new selection.
    package var currentExecutors: ExecutorsSnapshot? {
        connected && executorSessionID != nil ? executors : nil
    }

    package var codexConnected: Bool {
        guard let codex = currentExecutors?.executors.first(where: { $0.id == .codex }) else { return false }
        return codex.state == .ready || (codex.state == .unchecked && codex.saved && codex.verifiedAt != nil)
    }

    /// Only an explicit connection can set the first proofreading preference.
    /// Switching spoken tasks to a saved agent keeps even an absent choice intact.
    package func didChooseSubscription(
        _ id: ExecutorsSnapshot.ID, action: AgentSubscription.Offer, defaults: UserDefaults = .standard
    ) {
        guard action == .connect, id == .codex, readySubscription(id) != nil,
            defaults.object(forKey: AppPreferences.astraDictationReviewKey) == nil
        else { return }
        AppPreferences.setProofreading(true, in: defaults)
    }

    package func readySubscription(_ id: ExecutorsSnapshot.ID) -> ReadySubscription? {
        guard let session = executorSessionID, let since = executorStateSince[id],
            currentExecutors?.executors.first(where: { $0.id == id })?.state == .ready
        else { return nil }
        return ReadySubscription(agent: id, session: session, since: since)
    }
}

/// Home and Settings use local installation hints to rank subscriptions, never to label them.
package struct AgentSubscription: Equatable, Identifiable, Sendable {
    /// How far the agent is already set up on this Mac, least to most.
    package enum Found: Int, Comparable, Sendable {
        case none, app, tool, signedIn

        package static func < (lhs: Found, rhs: Found) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    package let id: ExecutorsSnapshot.ID
    package let found: Found
    package let lastUsed: Date?
    /// The command-line tool is on this Mac: connecting needs only a sign-in.
    package let installed: Bool
    /// Its check passed: nothing is left to connect.
    package let ready: Bool
    /// A previously configured agent can be used on relaunch until a check says otherwise.
    package let unverified: Bool

    /// - Parameters:
    ///   - folder: the tool's own folder in the home folder, as `~/.claude`.
    ///   - app: the desktop app's path.
    package init(
        _ id: ExecutorsSnapshot.ID, executor: ExecutorsSnapshot.Executor?, folder: String? = nil,
        app: String? = nil, lastUsed: Date? = nil
    ) {
        self.id = id
        self.lastUsed = lastUsed
        let state = executor?.state
        ready = state == .ready
        unverified = state == .unchecked && executor?.saved == true
        installed =
            switch state {
            case .signedOut?, .signingIn?, .ready?, .offline?, .failed?: true
            case .unchecked?, .checking?: executor?.path != nil
            case .missing?, .installing?, nil: false
            }
        if ready {
            found = .signedIn
        } else if installed || folder != nil {
            found = .tool
        } else if app != nil {
            found = .app
        } else {
            found = .none
        }
    }

    /// Claude first, then ChatGPT, each with its traces on this Mac.
    package static func all(
        _ snapshot: ExecutorsSnapshot?,
        traces: [ExecutorsSnapshot.ID: (folder: String?, app: String?, lastUsed: Date?)]
    ) -> [AgentSubscription] {
        [ExecutorsSnapshot.ID.claude, .codex].map { id in
            let found = traces[id]
            return AgentSubscription(
                id, executor: snapshot?.executors.first { $0.id == id }, folder: found?.folder,
                app: found?.app, lastUsed: found?.lastUsed)
        }
    }

    /// The row chosen before the person picks (owner 2026-12-06): a signed-in tool, then an
    /// installed tool, then an app alone, then the one used last. None when neither was found.
    package static func preselected(_ rows: [AgentSubscription]) -> ExecutorsSnapshot.ID? {
        let found = rows.filter { $0.found != .none }
        let best = found.max { lhs, rhs in
            if lhs.found != rhs.found { return lhs.found < rhs.found }
            return (lhs.lastUsed ?? .distantPast) < (rhs.lastUsed ?? .distantPast)
        }
        // Ties keep the first row.
        return best.flatMap { best in
            found.first {
                $0.found == best.found
                    && ($0.lastUsed ?? .distantPast)
                        == (best.lastUsed ?? .distantPast)
            }?.id
        }
    }

    /// The subscription's name.
    package var title: String { id == .claude ? "Claude" : "ChatGPT" }
    package var note: String {
        if ready { return L10n.text("已登录", "Signed in") }
        return id == .claude
            ? L10n.text("使用你已有的 Claude Pro 或 Max 订阅", "Uses your Claude Pro or Max plan")
            : L10n.text("使用你已有的 ChatGPT Plus 或 Pro 订阅", "Uses your ChatGPT Plus or Pro plan")
    }

    /// What its row in Settings › 「AI 订阅」 offers (owner 2026-12-07).
    package enum Offer: Equatable, Sendable {
        /// OpenHoot tasks use it, and it works.
        case inUse
        /// It works, or was set up before: 「改用」 makes spoken tasks use it.
        case use
        /// 「连接」 opens the connect dialog, which checks the installed CLI and offers sign-in.
        case connect
    }

    /// - Parameter inUse: the subscription spoken tasks use.
    package func offer(inUse: ExecutorsSnapshot.ID?) -> Offer {
        guard ready || unverified else { return .connect }
        return id == inUse ? .inUse : .use
    }

    package var next: String? {
        guard !ready else { return nil }
        return L10n.text(
            "OpenHoot 会检查 \(title)，需要登录时会提示你。",
            "OpenHoot checks \(title) and asks you to sign in if needed.")
    }
}

/// Connect an installed CLI, following its own sign-in flow when required.
package struct AgentConnect: Equatable, Sendable {
    package enum Stage: Equatable, Sendable {
        /// Finding out whether the tool is here and signed in.
        case checking
        /// The sign-in this dialog started ended without it.
        case signInFailed(String?)
        /// The browser has the sign-in page. 「打开登录页」 opens the tool's printed link, whose page
        /// may end with a code to paste here.
        case waiting(loginURL: URL?, acceptsCode: Bool)
        /// The check found it cannot run, for this reason; checking again may help.
        case unavailable(String?)
        case connected
    }

    package let id: ExecutorsSnapshot.ID
    package private(set) var stage = Stage.checking
    private var checkAsked = false
    private var signInAsked = false
    /// A sign-in this dialog started is under way or has ended.
    private var signingIn = false
    /// 「打开登录页」 was pressed during this sign-in.
    private var pageOpened = false

    package init(_ id: ExecutorsSnapshot.ID) { self.id = id }

    package var name: String { AgentSetup.name(id) }
    package var account: String { id == .codex ? "ChatGPT" : "Claude" }

    package mutating func update(_ executor: ExecutorsSnapshot.Executor?) -> AppMessage? {
        guard let executor else {
            stage = .checking
            return nil
        }
        let problem = CoreText.text(executor.problem, executor.problemCode)?.text
        switch executor.state {
        case .unchecked:
            stage = .checking
            guard !checkAsked else { return nil }
            checkAsked = true
            return .executorsCheck(id)
        case .checking:
            checkAsked = false
            stage = .checking
        case .missing:
            stage = .unavailable(
                problem
                    ?? AppText(
                        "请先在这台 Mac 上安装 \(name)，再点重试。",
                        "Install \(name) on this Mac, then retry."
                    ).text)
        case .installing: stage = .checking
        case .signedOut:
            if signInAsked {
                stage = .waiting(loginURL: nil, acceptsCode: false)
            } else if signingIn {
                stage = .signInFailed(problem)
            } else {
                // Opened to connect, so installed and signed out goes straight to the sign-in,
                // with no button to press first (owner 2026-12-07).
                return signIn()
            }
        case .signingIn:
            signInAsked = false
            signingIn = true
            stage = .waiting(
                loginURL: executor.loginURL.flatMap(URL.init), acceptsCode: executor.acceptsCode)
        case .offline, .failed:
            stage = .unavailable(problem)
        case .ready:
            stage = .connected
        }
        return nil
    }

    /// The sign-in: as the tool turns up signed out, or on 「重试」 after one that failed.
    package mutating func signIn() -> AppMessage {
        signInAsked = true
        signingIn = false
        pageOpened = false
        stage = .waiting(loginURL: nil, acceptsCode: false)
        return .executorLogin(id)
    }

    /// 「打开登录页」: the link to open, when the tool has printed it.
    package mutating func openPage() -> URL? {
        guard case .waiting(let url?, _) = stage else { return nil }
        pageOpened = true
        return url
    }

    /// The field for a pasted code. The tool's own browser window returns to it on its own; only
    /// the page 「打开登录页」 opens ends with a code, so the field waits for that (owner 2026-12-07).
    package var asksForCode: Bool {
        guard case .waiting(_, true) = stage else { return false }
        return pageOpened
    }

    package mutating func retry() -> AppMessage? {
        switch stage {
        case .signInFailed: return signIn()
        case .unavailable:
            // A failed launch can leave the previous sign-in request unanswered.
            self = Self(id)
            checkAsked = true
            return .executorsCheck(id)
        default: return nil
        }
    }
}
