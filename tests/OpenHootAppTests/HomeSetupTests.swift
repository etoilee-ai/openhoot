import Foundation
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
        state: ExecutorsSnapshot.Executor.State = .ready, saved: Bool = false, skipped: Bool = false
    ) -> HomeSetup {
        HomeSetup(
            model: model, taskModelReady: taskReady, missing: missing,
            screenRecordingMissing: screenRecordingMissing, reopen: reopen,
            snapshot: .init(preferred: .codex, executors: [.init(id: .codex, state: state, saved: saved)]),
            intent: .codex, subscriptionSkipped: skipped)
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
        let deferred = setup(screenRecordingMissing: true, state: .missing)
        #expect(deferred.remaining == 1 && !deferred.permissions.done)
        #expect(setup(state: .missing).complete)
        let ready = setup()
        #expect(ready.complete && !ready.inputUnset && !ready.taskUnset)
    }

    @Test func independentActionsAndPerShortcutReadiness() {
        let fresh = setup(.missing, taskReady: false, missing: ["Microphone"], state: .missing)
        #expect(fresh.remaining == 2)
        #expect(fresh.model.actionTitle == L10n.text("下载", "Download"))
        #expect(fresh.items.map(\.action) == [.startModel, .allowPermissions, .connect])
        #expect(fresh.canSkipSubscription)
        #expect(fresh.assistantNeeds?.action == .connect)
        #expect(fresh.inputUnset && fresh.taskUnset)
        let waiting = setup(.verificationPending)
        #expect(waiting.inputUnset && waiting.model.mark == .todo && waiting.model.action == nil)
        #expect(waiting.model.status != setup(.downloading(nil)).model.status)
        #expect(setup(.downloading(54)).model.mark == .busy(0.54))
        #expect(setup(.downloading(54)).model.action == nil)
        #expect(setup(.failed).model.mark == .problem)
        #expect(setup(.failed).model.action == .startModel)
        #expect(setup(.downloaded).model.action == .startModel)
        #expect(setup(.unavailable).model.action == .modelSettings)
        let unreadable = setup(.settingsUnavailable)
        #expect(unreadable.inputUnset && !unreadable.taskUnset)
        #expect(unreadable.model.mark == .problem && unreadable.model.action == .modelSettings)
        let signedOut = setup(state: .signedOut)
        #expect(signedOut.complete && !signedOut.inputUnset && signedOut.taskUnset)
        #expect(signedOut.subscription.action == .signIn(.codex))
        #expect(setup(state: .offline).subscription.action == .connect)
        #expect(setup(state: .unchecked, saved: true).assistantNeeds == nil)
        #expect(setup(state: .unchecked).assistantNeeds != nil)
        #expect(setup(state: .checking).assistantNeeds == nil)
        let taskModelMissing = setup(taskReady: false)
        #expect(!taskModelMissing.inputUnset && taskModelMissing.taskUnset)
        #expect(taskModelMissing.model.action == .modelSettings)
    }

    @Test func skippingOnlyChangesTheOptionalStep() throws {
        let suite = "openhoot.home.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = MainWindowState(defaults: defaults)
        state.noteSetupRequirement()
        state.skipSubscription()
        #expect(state.setupCompletionPending)
        let reopened = MainWindowState(defaults: defaults)
        #expect(reopened.subscriptionSkipped)
        let missing = setup(.missing, state: .missing, skipped: reopened.subscriptionSkipped)
        #expect(missing.remaining == 1 && missing.inputUnset && !missing.canSkipSubscription)
        #expect(HomeOverview.showsCard(missing, state: reopened))
        #expect(missing.items.map(\.mark) == [.todo, .done, .skipped])
        #expect(missing.subscription.action == nil && missing.assistantNeeds?.action == .connect)
        let signedOut = setup(state: .signedOut, skipped: true)
        #expect(signedOut.complete && !signedOut.inputUnset && signedOut.taskUnset)
        #expect(!HomeOverview.showsCard(signedOut, state: reopened))
        #expect(signedOut.assistantNeeds?.action == .signIn(.codex))
        let connected = setup(skipped: true)
        #expect(connected.subscription.done && !connected.taskUnset && !connected.canSkipSubscription)
        #expect(connected.assistantNeeds == nil)
    }

    @Test func signingInKeepsTheSubscriptionActionOnHome() {
        let pending = setup(state: .signingIn)
        #expect(pending.subscription.mark == .busy(nil))
        #expect(pending.subscription.action == .signIn(.codex))
        #expect(pending.assistantNeeds != nil && !pending.inputUnset && pending.taskUnset)
        #expect(!HomeOverview.showsCard(pending, state: MainWindowState()))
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

    @Test func verifyingInstalledSpeechDoesNotReopenSetupWhileOtherChecksFinish() {
        let state = MainWindowState()
        for model in [HomeSetup.Model.verificationPending, .downloading(nil)] {
            for agent in [ExecutorsSnapshot.Executor.State.checking, .ready] {
                let checking = setup(model, state: agent)
                #expect(checking.onlyChecking)
                #expect(!checking.complete)
                #expect(!HomeOverview.showsCard(checking, state: state))
            }
            #expect(HomeOverview.showsCard(setup(model, missing: ["Microphone"]), state: state))
            #expect(HomeOverview.showsCard(setup(model, taskReady: false), state: state))
            #expect(!HomeOverview.showsCard(setup(model, state: .signedOut), state: state))
        }
        #expect(HomeOverview.showsCard(setup(.failed), state: state))
        #expect(HomeOverview.showsCard(setup(.downloading(25)), state: state))
    }

    @Test func dismissalSurvivesRepairsAndRelaunchWithoutHidingMissingRequirements() throws {
        let suite = "openhoot.home.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Earlier releases have a first-run completion flag but no Home acknowledgement.
        AppPreferences.completeOnboarding(in: defaults)
        let state = MainWindowState(defaults: defaults)
        let starting = HomeSetup(model: .ready, taskModelReady: true, missing: [], snapshot: nil, intent: nil)
        #expect(starting.complete && !HomeOverview.showsCard(starting, state: state))
        #expect(!HomeOverview.showsCard(setup(state: .checking), state: state))
        #expect(!HomeOverview.showsCard(setup(), state: state))
        let unfinished = setup(missing: ["Accessibility"])
        #expect(HomeOverview.showsCard(unfinished, state: state))
        state.noteSetupRequirement()
        #expect(HomeOverview.showsCard(starting, state: state))
        #expect(HomeOverview.showsCard(setup(), state: state))
        state.dismissSetupCompletion()

        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(AppPreferences.onboardingCompleted(in: reopened))
        for window in [state, MainWindowState(defaults: reopened)] {
            #expect(!HomeOverview.showsCard(starting, state: window))
            #expect(!HomeOverview.showsCard(setup(.verificationPending), state: window))
            #expect(!HomeOverview.showsCard(setup(), state: window))
            for problem in [unfinished, setup(.failed), setup(screenRecordingMissing: true)] {
                #expect(HomeOverview.showsCard(problem, state: window))
                window.noteSetupRequirement()
                #expect(HomeOverview.showsCard(problem, state: window))
                #expect(!HomeOverview.showsCard(setup(), state: window))
            }
        }
    }
}
