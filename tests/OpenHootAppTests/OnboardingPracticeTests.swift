import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct OnboardingPracticeTests {
    private func connectedModel() -> ActivityOverlayModel {
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        model.setConnected(true)
        return model
    }

    @Test func homeUsesTheLatestCaptureStateAfterPractice() {
        let model = connectedModel()
        let flow = OnboardingFlow()
        flow.togglePractice()
        var state = CoreState.initial
        state.capture = .starting
        model.apply(.snapshot(state: state, transcript: nil, tasks: []))
        #expect(model.captureControl == .stopAttached)
        state.capture = .on
        model.apply(.state(state))
        flow.next()
        flow.next()
        #expect(!flow.listening && !model.capturing)
        #expect(model.captureControl == .stopAttached)
        state.capture = .stopping
        model.apply(.state(state))
        #expect(model.captureControl == .stopping)
        model.apply(.state(.initial))
        #expect(model.captureControl == .start)

        model.setCapturing(true)
        #expect(model.captureControl == .stopLocal)
        model.setCapturing(false)
        state.capture = .on
        model.apply(.state(state))
        model.setConnected(false)
        #expect(model.captureControl == .start)
    }

    @Test func menuAndShortcutCanStartWhileHomeStillShowsStopping() {
        let model = connectedModel()
        var state = CoreState.initial
        state.capture = .on
        model.setCapturing(true)
        model.apply(.state(state))
        model.setCapturing(false)
        model.requestedCaptureStop()
        state.capture = .stopping
        model.apply(.state(state))
        #expect(model.captureControl == .stopping)
        #expect(model.captureControl(for: .menu) == .start)
        #expect(model.captureControl(for: .shortcut) == .start)

        // Releasing a held shortcut can finish the next recording before its first state arrives.
        model.setCapturing(true)
        #expect(model.captureControl(for: .shortcut) == .stopLocal)
        #expect(model.captureControl(for: .menu) == .stopLocal)
    }

    @Test func eachAttachedRecordingCanBeStoppedEvenWithoutAnIdleState() {
        let model = connectedModel()
        var state = CoreState.initial
        state.capture = .on
        model.apply(.snapshot(state: state, transcript: nil, tasks: []))
        #expect(model.captureControl == .stopAttached)
        model.requestedCaptureStop()
        model.apply(.state(state))
        #expect(model.captureControl == .stopping)
        state.capture = .stopping
        model.apply(.state(state))
        state.capture = .starting
        model.apply(.state(state))
        #expect(model.captureControl == .stopAttached)
        state.capture = .on
        model.apply(.state(state))
        #expect(model.captureControl == .stopAttached)
        model.requestedCaptureStop()
        #expect(model.captureControl == .stopping)
        model.setConnected(false)
        model.setConnected(true)
        model.apply(.snapshot(state: state, transcript: nil, tasks: []))
        #expect(model.captureControl == .stopAttached)
    }

    @Test func resumeTheLastStepWithoutReopeningTheMicrophone() throws {
        let suite = "openhoot.onboarding.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AppPreferences.onboardingStep(in: defaults) == 1)
        let flow = OnboardingFlow()
        flow.onStepChanged = { AppPreferences.saveOnboardingStep($0, in: defaults) }
        flow.next()
        flow.next()
        #expect(AppPreferences.onboardingStep(in: defaults) == OnboardingFlow.Step.setup.rawValue)
        flow.back()
        flow.togglePractice()
        let reopened = OnboardingFlow()
        reopened.resume(at: AppPreferences.onboardingStep(in: defaults))
        #expect(reopened.practice == .openHootTask)
        #expect(!reopened.listening && !reopened.practiced)
        #expect(reopened.microphone == .off)
        #expect(!AppPreferences.onboardingCompleted(in: defaults))

        defaults.set("kept", forKey: AppPreferences.captureShortcutKey)
        AppPreferences.completeOnboarding(in: defaults)
        #expect(AppPreferences.onboardingCompleted(in: defaults))
        #expect(defaults.object(forKey: AppPreferences.onboardingStepKey) == nil)
        #expect(defaults.string(forKey: AppPreferences.captureShortcutKey) == "kept")
    }

    @Test func savedStepsAndNavigationStayInRange() {
        let flow = OnboardingFlow()
        flow.resume(at: -1)
        flow.back()
        #expect(flow.practice == .openHootInput)
        flow.resume(at: Int.max)
        flow.next()
        #expect(flow.isLastStep && flow.practice == nil)
        flow.togglePractice()
        flow.pressed(second: true)
        #expect(!flow.listening && !flow.practiced && flow.presses == 0)
    }

    @Test func eachPracticeOnlyOffersItsOwnPermissions() {
        let flow = OnboardingFlow()
        #expect(flow.permissionRows.map(\.kind) == PermissionKind.required)
        #expect(!flow.ask(.screenRecording))
        #expect(flow.nextAsk(granted: []) == .microphone)
        flow.ask(.microphone)
        #expect(flow.nextAsk(granted: []) == .accessibility)
        flow.ask(.accessibility)
        #expect(flow.nextAsk(granted: []) == nil)
        #expect(!flow.isSetUp(granted: [.microphone]))
        flow.next()
        #expect(flow.asking == nil && flow.askedOnStep.isEmpty)
        #expect(flow.permissionRows == [.screenRecording])
        #expect(flow.nextAsk(granted: []) == .screenRecording)
        flow.ask(.screenRecording)
        #expect(flow.permissionRows == [.screenRecording])
        #expect(flow.asking == .screenRecording && flow.askedOnStep == [.screenRecording])
        #expect(!flow.isSetUp(granted: [.microphone, .accessibility]))
        #expect(flow.isSetUp(granted: [.screenRecording]))
        flow.back()
        #expect(flow.permissionRows == [.microphone, .accessibility])
        flow.next()
        #expect(flow.askedOnStep.isEmpty && flow.permissionRows == [.screenRecording])
        #expect(flow.nextAsk(granted: []) == nil)
        #expect(!flow.isSetUp(granted: []))
        flow.next()
        #expect(flow.isLastStep && flow.permissionRows.isEmpty && flow.nextAsk(granted: []) == nil)
    }

    @Test func grantsAdvanceOnlyThroughPermissionsOnTheSameStep() {
        let flow = OnboardingFlow()
        flow.ask(.microphone)
        #expect(flow.resolveAsk(granted: []) == nil)
        #expect(flow.asking == .microphone)
        #expect(flow.resolveAsk(granted: [.microphone]) == .accessibility)
        flow.ask(.accessibility)
        #expect(flow.askedOnStep == [.microphone, .accessibility])
        #expect(flow.resolveAsk(granted: [.microphone, .accessibility]) == nil)
        #expect(flow.asking == nil)
        flow.next()
        #expect(flow.askedOnStep.isEmpty)
        #expect(flow.nextAsk(granted: []) == .screenRecording)

        let skipped = OnboardingFlow()
        skipped.ask(.microphone)
        skipped.next()
        #expect(skipped.resolveAsk(granted: [.microphone]) == nil)
        #expect(skipped.nextAsk(granted: [.microphone]) == .screenRecording)
        skipped.ask(.screenRecording)
        #expect(!skipped.ask(.accessibility))
        #expect(skipped.asking == .screenRecording)
        #expect(skipped.resolveAsk(granted: [.microphone, .screenRecording]) == nil)
        #expect(skipped.asking == nil && skipped.askedOnStep == [.screenRecording])
        #expect(skipped.nextAsk(granted: [.microphone, .screenRecording]) == nil)
    }

    @Test func resumingVoiceAssistantNeverRequestsSkippedOrRevokedDictationGrants() {
        let flow = OnboardingFlow()
        flow.resume(at: 2)
        #expect(flow.permissionRows == [.screenRecording])
        #expect(flow.nextAsk(granted: [.screenRecording]) == nil)
        #expect(flow.nextAsk(granted: [.accessibility]) == .screenRecording)
        #expect(!flow.ask(.microphone))
        #expect(flow.asking == nil && flow.asked.isEmpty)
        flow.ask(.screenRecording)
        #expect(flow.resolveAsk(granted: [.screenRecording]) == nil)
        #expect(flow.nextAsk(granted: []) == nil)
        flow.back()
        #expect(flow.nextAsk(granted: []) == .microphone)
        #expect(flow.nextAsk(granted: [.microphone]) == .accessibility)
    }

    @Test(arguments: [Set<PracticeAsk>(), [.microphone], [.accessibility], [.microphone, .accessibility]])
    func taskDoubleTapAsksOnceThenPracticesWithoutScreenRecording(_ granted: Set<PracticeAsk>) {
        let flow = OnboardingFlow()
        flow.next()
        var shortcut = PracticeShortcut()
        func tap(second: Bool) {
            for press in [ShortcutPress.down(second: second), .up(long: false, alone: true)] {
                guard shortcut.toggle(press, trigger: .shared, flow: flow) != nil else { continue }
                if !flow.listening, let permission = flow.nextAsk(granted: granted) {
                    flow.ask(permission)
                } else {
                    flow.togglePractice()
                }
            }
        }
        tap(second: false)
        #expect(flow.asking == nil && !flow.listening)
        tap(second: true)
        #expect(flow.asking == .screenRecording && !flow.listening)
        #expect(!flow.isSetUp(granted: granted))
        tap(second: false)
        tap(second: true)
        #expect(flow.listening && flow.asking == nil)
        tap(second: false)
        #expect(!flow.listening && flow.practiced && flow.isSetUp(granted: granted))
    }

    @Test func onlyCompletingATryCountsAndCancellationStopsListeningOnce() {
        let flow = OnboardingFlow()
        var changes: [Bool] = []
        flow.onListeningChanged = { changes.append($0) }
        flow.togglePractice()
        flow.heardVoice = true
        flow.next()
        #expect(!flow.listening && !flow.heardVoice)
        flow.togglePractice()
        flow.stopPractice()
        flow.stopPractice()
        #expect(!flow.practiced)
        flow.togglePractice()
        flow.heardVoice = true
        flow.togglePractice()
        #expect(flow.heardVoice && flow.practiced && flow.isSetUp(granted: []))
        flow.togglePractice()
        #expect(!flow.heardVoice)
        flow.back()
        #expect(!flow.practiced && !flow.listening)
        flow.next()
        #expect(flow.practiced)
        #expect(changes == [true, false, true, false, true, false, true, false])
    }

    @Test func sharedBindingPracticesOnlyTheGestureOnScreen() {
        let flow = OnboardingFlow()
        var shortcut = PracticeShortcut()
        func press(_ press: ShortcutPress) {
            if shortcut.toggle(press, trigger: .shared, flow: flow) != nil { flow.togglePractice() }
        }
        func tap(second: Bool = false) {
            press(.down(second: second))
            press(.up(long: false, alone: true))
        }
        tap()
        #expect(flow.listening && flow.presses == 1 && !flow.secondTap)
        tap()
        #expect(!flow.listening && flow.practiced)
        flow.next()
        shortcut = PracticeShortcut()
        tap()
        #expect(!flow.listening && !flow.practiced)
        tap(second: true)
        #expect(flow.listening && flow.secondTap)
        tap()
        #expect(!flow.listening && flow.practiced)
        flow.next()
        let presses = flow.presses
        tap()
        tap(second: true)
        #expect(flow.presses == presses && !flow.listening)
    }

    @Test func aDoubleTapSpanningSetupCompletionCannotStartARealTask() {
        var shortcut = PracticeShortcut()
        func blocked(_ press: ShortcutPress, onboarding: Bool, trigger: ShortcutGesture.Trigger = .shared) -> Bool {
            shortcut.blocksCapture(press, trigger: trigger, onboarding: onboarding)
        }
        #expect(blocked(.down(second: false), onboarding: true))
        shortcut.resetGesture()
        #expect(blocked(.up(long: false, alone: true), onboarding: false))
        #expect(blocked(.down(second: true), onboarding: false))
        #expect(blocked(.up(long: false, alone: true), onboarding: false))
        #expect(blocked(.singleTapConfirmed, onboarding: false))
        #expect(!blocked(.down(second: false), onboarding: false))
        #expect(!blocked(.down(second: true), onboarding: false))
        #expect(blocked(.down(second: false), onboarding: true, trigger: .sharedTaskSingle))
        #expect(blocked(.singleTapConfirmed, onboarding: false, trigger: .sharedTaskSingle))
        #expect(!blocked(.down(second: false), onboarding: false, trigger: .sharedTaskSingle))
    }

    @Test func aJoinedPressCancelsAndAHeldBindingEndsOnRelease() {
        let flow = OnboardingFlow()
        var shortcut = PracticeShortcut()
        func press(_ press: ShortcutPress) {
            if shortcut.toggle(press, trigger: .openHootInput, flow: flow) != nil { flow.togglePractice() }
        }
        press(.down(second: false))
        press(.joined)
        #expect(!flow.listening && !flow.practiced)
        press(.down(second: false))
        press(.held)
        #expect(flow.listening)
        press(.up(long: true, alone: true))
        #expect(!flow.listening && flow.practiced)
    }

    @Test func practiceCannotAcceptHelperWordsOrPrepareTextForInsertion() {
        let capsule = DictationModel()
        capsule.begin(.input, practice: true)
        let result = DictationTranscript(text: "practice", ended: true, id: capsule.id)
        capsule.heard(result)
        #expect(capsule.said.isEmpty && capsule.liveCaption == nil)
        #expect(capsule.takeTextForInsertion(result) == nil)
        capsule.begin(.task, practice: true)
        capsule.heardTaskDraft(.init(text: "practice", id: capsule.id))
        capsule.handling()
        #expect(capsule.said.isEmpty && capsule.phase == .listening)
    }
}
