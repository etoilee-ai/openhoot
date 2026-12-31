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
        #expect(off.requiredRemaining == 1 && off.permissions.action == .allowPermissions)
        #expect(HomeOverview.showsCard(off, state: MainWindowState()))
        #expect(!off.inputUnset && off.taskUnset)
        #expect(
            off.permissions.status == L10n.text("允许语音助手截取当前窗口", "Allow Voice Assistant to capture the current window"))
        let both = setup(missing: ["Microphone"], screenRecordingMissing: true)
        #expect(both.permissions.status.hasSuffix(L10n.text("屏幕与系统录音", "Screen & System Audio Recording")))
        #expect(both.inputUnset && both.taskUnset)
        let waiting = setup(screenRecordingMissing: true, reopen: true)
        #expect(waiting.requiredRemaining == 1 && waiting.permissions.action == .reopen)
        #expect(!waiting.inputUnset && waiting.taskUnset)
        let requiredFirst = setup(missing: ["Microphone"], reopen: true)
        #expect(requiredFirst.permissions.action == .allowPermissions)
        #expect(requiredFirst.inputUnset && requiredFirst.taskUnset)
        let checking = setup(screenRecordingMissing: true, state: .checking)
        #expect(!checking.onlyChecking && !checking.inputUnset && checking.taskUnset)
        let deferred = setup(screenRecordingMissing: true, state: .missing)
        #expect(deferred.requiredRemaining == 1 && !deferred.permissions.done)
        let ready = setup()
        #expect(ready.complete && !ready.inputUnset && !ready.taskUnset)
    }

    @Test func independentActionsAndPerShortcutReadiness() {
        let fresh = setup(.missing, taskReady: false, missing: ["Microphone"], state: .missing)
        #expect(fresh.requiredRemaining == 2)
        #expect(fresh.model.actionTitle == L10n.text("下载", "Download"))
        #expect(fresh.items.map(\.action) == [.startModel, .allowPermissions, .connect])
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
        #expect(!signedOut.complete && !signedOut.inputUnset && signedOut.taskUnset)
        #expect(signedOut.subscription.action == .signIn(.codex))
        #expect(setup(state: .offline).subscription.action == .connect)
        #expect(setup(state: .unchecked, saved: true).subscription.done)
        #expect(setup(state: .unchecked).subscription.action == .connect)
        #expect(setup(state: .checking).subscription.action == nil)
        let taskModelMissing = setup(taskReady: false)
        #expect(!taskModelMissing.inputUnset && taskModelMissing.taskUnset)
        #expect(taskModelMissing.model.action == .modelSettings)
    }

    @Test func deferredSubscriptionKeepsAnActionWithoutBlockingDictation() throws {
        let suite = "openhoot.home.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppPreferences.completeOnboarding(in: defaults)
        // An earlier Preview also remembered a separate Skip button on Home.
        defaults.set(true, forKey: "openhoot.subscriptionSkipped")
        defaults.set(true, forKey: AppPreferences.homeSetupDismissedKey)
        let window = MainWindowState(defaults: defaults)
        for status in [ExecutorsSnapshot.Executor.State.missing, .signedOut, .failed, .offline, .signingIn] {
            let home = setup(state: status)
            #expect(home.subscription.title == L10n.text("AI 订阅", "AI subscription"))
            #expect(home.requiredRemaining == 0 && !home.complete)
            #expect(!home.inputUnset && home.taskUnset)
            #expect(home.subscription.action != nil)
            #expect(HomeOverview.showsCard(home, state: window))
        }
        #expect(!HomeOverview.showsCard(setup(), state: window))
    }

    @Test(arguments: ExecutorsSnapshot.ID.allCases)
    func subscriptionReminderIsTheSameForEveryProvider(_ id: ExecutorsSnapshot.ID) {
        for status in [ExecutorsSnapshot.Executor.State.missing, .signedOut] {
            let home = HomeSetup(
                model: .ready, taskModelReady: true, missing: [],
                snapshot: .init(preferred: id, executors: [.init(id: id, state: status)]), intent: id)
            #expect(home.subscription.title == L10n.text("AI 订阅", "AI subscription"))
            #expect(
                home.subscription.status
                    == L10n.text(
                        "没有 AI 订阅，就无法使用专有名词校对",
                        "Without an AI subscription, proper nouns won’t be checked."))
        }
    }

    @Test func oneMissingRoleDoesNotImplyNoSubscription() {
        let home = HomeSetup(
            model: .ready, taskModelReady: true, missing: [],
            snapshot: .init(
                preferred: .codex,
                executors: [.init(id: .codex, state: .ready), .init(id: .claude, state: .missing)]),
            intent: .claude)
        #expect(home.subscription.status == L10n.text("请连接所选的 AI 订阅", "Connect the selected subscription"))
        #expect(home.subscription.action == .connect)
        #expect(!home.inputUnset && home.taskUnset)
    }

    @Test func signingInKeepsTheSubscriptionActionOnHome() {
        let pending = setup(state: .signingIn)
        #expect(pending.subscription.mark == .busy(nil))
        #expect(pending.subscription.action == .signIn(.codex))
        #expect(!pending.inputUnset && pending.taskUnset)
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
            #expect(HomeOverview.showsCard(setup(model, state: .signedOut), state: state))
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
        #expect(starting.onlyChecking && !HomeOverview.showsCard(starting, state: state))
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
