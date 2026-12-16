import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import Testing

@Suite @MainActor
struct AgentSetupTests {
    @Test func chatGPTSubscriptionReflectsTheDesktopSignInIndependentlyOfCodex() throws {
        let ready = AgentSubscription.all(nil, traces: [:], chatGPTConnected: true)
        #expect(ready.map(\.id) == [.claude, .codex])
        #expect(ready[1].ready)
        #expect(ready[1].title == "ChatGPT")
        #expect(!ready[0].ready)
        let cli = ExecutorsSnapshot.Executor(id: .codex, state: .ready)
        let disconnected = AgentSubscription(.codex, executor: cli, chatGPTConnected: false)
        #expect(!disconnected.ready)
        #expect(!disconnected.unverified)
        #expect(disconnected.offer(inUse: .codex) == .connect)
    }

    @Test func setupOnlyProbesFreshAgents() {
        #expect(!AgentSetup.needsCheck(nil))
        var snapshot = ExecutorsSnapshot(preferred: .codex, executors: [])
        #expect(!AgentSetup.needsCheck(snapshot))
        snapshot.executors = [.init(id: .codex, state: .unchecked), .init(id: .claude, state: .missing, saved: true)]
        #expect(AgentSetup.needsCheck(snapshot))
        snapshot.executors[1].saved = false
        #expect(!AgentSetup.needsCheck(snapshot))
        for state in [ExecutorsSnapshot.Executor.State.checking, .signedOut, .signingIn, .ready, .failed] {
            snapshot.executors[1].state = state
            #expect(!AgentSetup.needsCheck(snapshot))
        }
    }

    @Test func retryAfterAFailedLoginCheckRepeatsTheCheckWithoutStartingSignIn() {
        var connect = AgentConnect(.codex)
        #expect(connect.update(.init(id: .codex, state: .failed, problem: "Check failed")) == nil)
        #expect(connect.stage == .unavailable("Check failed"))
        guard case .executorsCheck(.codex) = connect.retry(),
            case .executorLogin(.codex) = connect.update(.init(id: .codex, state: .signedOut))
        else {
            Issue.record("Only confirmed sign-out should request login")
            return
        }
    }

    @Test(arguments: [ExecutorsSnapshot.Executor.State.missing, .failed])
    func retryAfterInterruptedSignInStartsANewLoginOnlyAfterChecking(_ failure: ExecutorsSnapshot.Executor.State) {
        var connect = AgentConnect(.codex)
        let signedOut = ExecutorsSnapshot.Executor(id: .codex, state: .signedOut)
        guard case .executorLogin(.codex) = connect.update(signedOut) else {
            Issue.record("Expected a login request")
            return
        }
        #expect(connect.update(.init(id: .codex, state: failure)) == nil)
        guard case .executorsCheck(.codex) = connect.retry() else {
            Issue.record("Retry should recheck the tool")
            return
        }
        #expect(connect.update(.init(id: .codex, state: .checking)) == nil)
        guard case .executorLogin(.codex) = connect.update(signedOut) else {
            Issue.record("The previous failed request must not block a new login")
            return
        }
        #expect(connect.update(signedOut) == nil)
    }

    @Test func bothRolesMustBeAvailableAndSavedChoicesSurviveRelaunch() {
        var snapshot = ExecutorsSnapshot(
            preferred: .claude,
            executors: [.init(id: .codex, state: .unchecked, saved: true), .init(id: .claude, state: .ready)])
        #expect(AgentSetup.ready(snapshot, intent: .codex))
        #expect(!AgentSetup.ready(snapshot, intent: nil))
        snapshot.executors[0].saved = false
        #expect(!AgentSetup.ready(snapshot, intent: .codex))
        #expect(AgentSetup.ready(snapshot, intent: .claude))
        snapshot.executors[0].state = .ready
        snapshot.executors[1].state = .signedOut
        #expect(!AgentSetup.ready(snapshot, intent: .codex))
        snapshot.executors[1].saved = true
        snapshot.executors[1].state = .missing
        #expect(!AgentSetup.ready(snapshot, intent: .codex))
    }

    @Test(arguments: ExecutorsSnapshot.ID.allCases)
    func subscriptionRowsHideLocationsAndRequireACheckAfterSwitchingCopies(_ id: ExecutorsSnapshot.ID) {
        let app = id == .codex ? "/Applications/ChatGPT.app" : "/Applications/Claude.app"
        let managed =
            id == .codex
            ? app + "/Contents/Resources/codex-cli/bin/codex"
            : "~/Library/Application Support/Claude/claude-code-fixed/a/claude.app/Contents/MacOS/claude"
        let paths = [managed, "/usr/local/bin/\(id.rawValue)"]
        for path in paths {
            var executor = ExecutorsSnapshot.Executor(
                id: id, state: .unchecked, path: path, saved: false, candidates: paths)
            let row = AgentSubscription(id, executor: executor, folder: "~/.\(id.rawValue)", app: app)
            #expect(AgentSubscription.preselected([row]) == id)
            #expect(row.note == AgentSubscription(id, executor: nil).note)
            #expect(row.offer(inUse: id) == .connect)
            executor.state = .ready
            let ready = AgentSubscription(id, executor: executor)
            #expect(ready.note == L10n.text("已登录", "Signed in"))
            #expect(ready.offer(inUse: id) == .inUse)
        }
    }

    @Test(arguments: ExecutorsSnapshot.ID.allCases)
    func missingAgentCanBeRecheckedAfterLocalInstallation(_ id: ExecutorsSnapshot.ID) {
        var connect = AgentConnect(id)
        guard case .executorsCheck(id) = connect.update(.init(id: id, state: .unchecked)) else {
            Issue.record("Expected a local CLI check")
            return
        }
        #expect(connect.update(.init(id: id, state: .missing)) == nil)
        guard case .unavailable = connect.stage, case .executorsCheck(id) = connect.retry() else {
            Issue.record("Expected another check after installing the agent")
            return
        }
        #expect(connect.update(.init(id: id, state: .ready)) == nil)
        #expect(connect.stage == .connected)
    }
}
