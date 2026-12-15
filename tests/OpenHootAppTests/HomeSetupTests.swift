import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct HomeSetupTests {
    private func setup(
        _ model: HomeSetup.Model = .ready, taskReady: Bool = true, missing: [String] = [],
        screenRecordingMissing: Bool = false, reopen: Bool = false,
        state: ExecutorsSnapshot.Executor.State = .ready, saved: Bool = false
    ) -> HomeSetup {
        HomeSetup(
            model: model, taskModelReady: taskReady, missing: missing,
            screenRecordingMissing: screenRecordingMissing, reopen: reopen,
            snapshot: .init(preferred: .codex, executors: [.init(id: .codex, state: state, saved: saved)]),
            intent: .codex)
    }

    @Test func voiceAssistantSetupNeedsScreenRecordingButDictationDoesNot() {
        let off = setup(screenRecordingMissing: true)
        #expect(off.remaining == 1 && off.permissions.action == .allowPermissions)
        #expect(HomeOverview.showsCard(off, state: MainWindowState()))
        #expect(!off.inputUnset && off.taskUnset)
        #expect(
            off.permissions.status == L10n.text("允许语音助手截取当前窗口", "Allow Voice Assistant to capture the current window"))
        let both = setup(missing: ["Microphone"], screenRecordingMissing: true)
        #expect(both.permissions.status.hasSuffix(L10n.text("屏幕与系统录音", "Screen & System Audio Recording")))
        #expect(both.inputUnset && both.taskUnset)
        let waiting = setup(screenRecordingMissing: true, reopen: true)
        #expect(waiting.remaining == 1 && waiting.permissions.action == .reopen)
        #expect(!waiting.inputUnset && waiting.taskUnset)
        let requiredFirst = setup(missing: ["Microphone"], reopen: true)
        #expect(requiredFirst.permissions.action == .allowPermissions)
        #expect(requiredFirst.inputUnset && requiredFirst.taskUnset)
        let checking = setup(screenRecordingMissing: true, state: .checking)
        #expect(!checking.onlyChecking && !checking.inputUnset && checking.taskUnset)
        let ready = setup()
        #expect(ready.complete && !ready.inputUnset && !ready.taskUnset)
    }

    @Test func threeIndependentActionsAndPerShortcutReadiness() {
        let fresh = setup(.missing, taskReady: false, missing: ["Microphone"], state: .missing)
        #expect(fresh.remaining == 3)
        #expect(fresh.items.map(\.action) == [.startModel, .allowPermissions, .connect])
        #expect(fresh.inputUnset && fresh.taskUnset)
        let waiting = setup(.verificationPending)
        #expect(waiting.inputUnset && waiting.model.mark == .todo && waiting.model.action == .chooseModel)
        #expect(waiting.model.status != setup(.downloading(nil)).model.status)
        #expect(setup(.downloading(54)).model.mark == .busy(0.54))
        #expect(setup(.downloading(54)).model.action == .chooseModel)
        #expect(setup(.failed).model.mark == .problem)
        #expect(setup(.failed).model.action == .startModel)
        #expect(setup(.downloaded).model.action == .startModel)
        #expect(setup(.unavailable).model.action == .chooseModel)
        let unreadable = setup(.settingsUnavailable)
        #expect(unreadable.inputUnset && !unreadable.taskUnset)
        #expect(unreadable.model.mark == .problem && unreadable.model.action == .chooseModel)
        let signedOut = setup(state: .signedOut)
        #expect(!signedOut.inputUnset && signedOut.taskUnset)
        #expect(signedOut.subscription.action == .signIn(.codex))
        #expect(setup(state: .offline).subscription.action == .connect)
        #expect(setup(state: .unchecked, saved: true).complete)
        #expect(!setup(state: .unchecked).complete)
        let taskModelMissing = setup(taskReady: false)
        #expect(!taskModelMissing.inputUnset && taskModelMissing.taskUnset)
        #expect(taskModelMissing.model.action == .chooseModel)
    }

    @Test func signingInKeepsTheSubscriptionActionOnHome() {
        let pending = setup(state: .signingIn)
        #expect(pending.subscription.mark == .busy(nil))
        #expect(pending.subscription.action == .signIn(.codex))
        #expect(!pending.onlyChecking && !pending.inputUnset && pending.taskUnset)
        #expect(HomeOverview.showsCard(pending, state: MainWindowState()))
    }

    @Test(arguments: ExecutorsSnapshot.ID.allCases)
    func signingInToEitherRolePreservesSeparateAgentChoices(_ signedOut: ExecutorsSnapshot.ID) {
        let setup = HomeSetup(
            model: .ready, taskModelReady: true, missing: [],
            snapshot: .init(
                preferred: .codex,
                executors: [
                    .init(id: .codex, state: signedOut == .codex ? .signedOut : .ready),
                    .init(id: .claude, state: signedOut == .claude ? .signedOut : .ready),
                ]), intent: .claude)
        #expect(setup.subscription.action == .signIn(signedOut))
        #expect(!setup.inputUnset && setup.taskUnset)
        #expect(SubscriptionConnect.signIn(signedOut).selectionOnSuccess == nil)
        #expect(SubscriptionConnect.select(signedOut).selectionOnSuccess == signedOut)
    }

    @Test func checkingDoesNotFlashTheCardAndARegressionBringsItBack() {
        let state = MainWindowState()
        let starting = HomeSetup(model: .ready, taskModelReady: true, missing: [], snapshot: nil, intent: nil)
        #expect(starting.onlyChecking && !HomeOverview.showsCard(starting, state: state))
        #expect(!HomeOverview.showsCard(setup(state: .checking), state: state))
        #expect(!HomeOverview.showsCard(setup(), state: state))
        let unfinished = setup(missing: ["Accessibility"])
        #expect(HomeOverview.showsCard(unfinished, state: state))
        state.setupCardOpen = true
        #expect(HomeOverview.showsCard(setup(), state: state))
        state.setupCardOpen = false
        #expect(!HomeOverview.showsCard(setup(), state: state))
        #expect(HomeOverview.showsCard(unfinished, state: state))
    }
}
