import Foundation
import Synchronization
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct OnboardingPracticeTests {
    private let dictation: Set<PracticeAsk> = [.microphone, .accessibility]
    private let allPermissions = Set(PracticeAsk.allCases)

    private func dictationPractice() -> OnboardingFlow {
        let flow = OnboardingFlow()
        flow.next(granted: [])
        return flow
    }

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
        let flow = dictationPractice()
        flow.togglePractice()
        var state = CoreState.initial
        state.capture = .starting
        model.apply(.snapshot(state: state, transcript: nil, tasks: []))
        #expect(model.captureControl == .stopAttached)
        state.capture = .on
        model.apply(.state(state))
        flow.next(granted: dictation)
        flow.next(granted: allPermissions)
        #expect(!flow.listening && !model.capturing)
        #expect(model.captureControl == .stopAttached)
        state.capture = .stopping
        model.apply(.state(state))
        #expect(model.captureControl == .start && model.understandingCapture)
        model.apply(.state(.initial))
        #expect(model.captureControl == .start && !model.understandingCapture)

        model.setCapturing(true)
        #expect(model.captureControl == .stopLocal)
        model.setCapturing(false)
        state.capture = .on
        model.apply(.state(state))
        model.setConnected(false)
        #expect(model.captureControl == .start)
    }

    @Test func theNextRecordingCanStartWhileThePreviousIsWorkedOut() {
        let model = connectedModel()
        var state = CoreState.initial
        state.capture = .on
        model.setCapturing(true)
        model.apply(.state(state))
        model.setCapturing(false)
        model.requestedCaptureStop()
        state.capture = .stopping
        model.apply(.state(state))
        #expect(model.captureControl == .start && model.understandingCapture)

        // Dictated text must arrive before the next recording.
        model.dictating = true
        #expect(model.captureControl == .stopping && model.understandingCapture)
        model.dictating = false

        // Releasing a held shortcut can finish the next recording before its first state arrives.
        model.setCapturing(true)
        #expect(model.captureControl == .stopLocal && !model.understandingCapture)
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

    @Test func languageStepNeedsNoPermissionsAndIgnoresPracticeShortcuts() {
        let flow = OnboardingFlow()
        flow.reconcile(granted: allPermissions)
        #expect(flow.isLanguageStep && flow.practice == nil && flow.permissionRows.isEmpty)
        #expect(flow.isSetUp(granted: []) && flow.nextAsk(granted: []) == nil)
        #expect(!flow.ask(.microphone))
        var shortcut = PracticeShortcut()
        let toggle = shortcut.toggle(.down(second: false), trigger: .shared, flow: flow) {
            Issue.record("Language selection must not request permission")
            return false
        }
        flow.togglePractice()
        #expect(toggle == nil && flow.presses == 0 && !flow.listening)
        flow.next(granted: [])
        #expect(flow.practice == .openHootInput && flow.asking == nil)
        #expect(flow.ask(.microphone))
        flow.back()
        #expect(flow.isLanguageStep && flow.asking == nil)
    }

    @Test func savedStepsKeepTheirMeaningAcrossTheNewLanguageStep() throws {
        let suite = "openhoot.onboarding.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let previousSteps: [OnboardingFlow.Step] = [.openHootInput, .openHootTask, .setup]
        for (offset, step) in previousSteps.enumerated() {
            defaults.set(offset + 1, forKey: AppPreferences.onboardingStepKey)
            #expect(AppPreferences.onboardingStep(in: defaults) == step.rawValue)
        }
        for step in OnboardingFlow.Step.allCases {
            AppPreferences.saveOnboardingStep(step.rawValue, in: defaults)
            #expect(AppPreferences.onboardingStep(in: defaults) == step.rawValue)
        }
    }

    @Test func resumeTheLastStepWithoutReopeningTheMicrophone() throws {
        let suite = "openhoot.onboarding.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AppPreferences.onboardingStep(in: defaults) == 1)
        let flow = OnboardingFlow()
        flow.onStepChanged = { AppPreferences.saveOnboardingStep($0, in: defaults) }
        flow.next(granted: [])
        flow.next(granted: dictation)
        flow.next(granted: allPermissions)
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
        #expect(flow.isLanguageStep)
        flow.resume(at: Int.max)
        flow.next(granted: allPermissions)
        #expect(flow.isLastStep && flow.practice == nil)
        flow.togglePractice()
        flow.pressed(second: true)
        #expect(!flow.listening && !flow.practiced && flow.presses == 0 && !flow.shortcutDown)
    }

    @Test func eachPracticeOnlyOffersItsOwnPermissions() {
        let flow = dictationPractice()
        #expect(flow.permissionRows.map(\.kind) == PermissionKind.requiredForDictation)
        #expect(!flow.ask(.screenRecording))
        #expect(flow.nextAsk(granted: []) == .microphone)
        #expect(flow.ask(.microphone))
        #expect(!flow.ask(.accessibility))
        flow.cancelPermissionRequest()
        #expect(flow.nextAsk(granted: [.microphone]) == .accessibility)
        #expect(flow.ask(.accessibility))
        #expect(!flow.isSetUp(granted: [.microphone]))
        flow.next(granted: dictation)
        #expect(flow.asking == nil)
        #expect(flow.permissionRows == [.screenRecording])
        #expect(flow.nextAsk(granted: dictation) == .screenRecording)
        flow.ask(.screenRecording)
        #expect(flow.asking == .screenRecording)
        #expect(!flow.isSetUp(granted: [.microphone, .accessibility]))
        #expect(!flow.isSetUp(granted: [.screenRecording]))
        #expect(flow.isSetUp(granted: allPermissions))
        flow.back()
        #expect(flow.permissionRows == [.microphone, .accessibility])
        flow.next(granted: dictation)
        #expect(flow.asking == nil && flow.permissionRows == [.screenRecording])
        #expect(flow.nextAsk(granted: dictation) == .screenRecording)
        #expect(!flow.isSetUp(granted: dictation))
        flow.next(granted: allPermissions)
        #expect(flow.isLastStep && flow.permissionRows.isEmpty && flow.nextAsk(granted: []) == nil)
    }

    @Test func grantingMicrophoneWaitsForAFreshTapBeforeAccessibility() async throws {
        let mic = Mutex(PermissionStatus.notAsked)
        var prompts = 0
        var opened: [URL] = []
        let permissions = SystemPermissions(
            openURL: {
                opened.append($0)
                return true
            }, screenRecordingInNewLaunch: { false },
            requestMicrophone: {
                prompts += 1
                mic.withLock { $0 = .granted }
                return true
            },
            readStatuses: { [.microphone: mic.withLock { $0 }, .accessibility: .notAsked] })
        await permissions.refresh(checkForReopen: false).value
        let flow = dictationPractice()
        var shortcut = PracticeShortcut()
        for press in [ShortcutPress.down(second: false), .held, .up(long: true, alone: true)] {
            let toggle = shortcut.toggle(press, trigger: .shared, flow: flow) {
                PracticePermissions.canPractice(flow, permissions)
            }
            #expect(toggle == nil && flow.asking == .microphone && !flow.listening)
            #expect(flow.shortcutDown == (press != .up(long: true, alone: true)))
        }
        try await eventually("microphone consent") { permissions.status(.microphone) == .granted }
        #expect(prompts == 1 && opened.isEmpty)
        await permissions.refresh(checkForReopen: false).value
        flow.reconcile(granted: PracticePermissions.granted(permissions))
        #expect(flow.asking == nil && flow.practice == .openHootInput && opened.isEmpty)
        #expect(flow.nextAsk(granted: PracticePermissions.granted(permissions)) == .accessibility)
        let toggle = shortcut.toggle(.down(second: false), trigger: .shared, flow: flow) {
            PracticePermissions.canPractice(flow, permissions)
        }
        #expect(toggle == nil && flow.asking == .accessibility)
        try await eventually("Accessibility settings") { permissions.status(.accessibility) == .waiting }
        #expect(flow.asking == nil && flow.practice == .openHootInput && !flow.practiced)
        #expect(opened == [PermissionKind.accessibility.settingsURL])
    }

    @Test func decliningMicrophoneWaitsForAnotherPressBeforeOpeningSettings() async throws {
        let mic = Mutex(PermissionStatus.notAsked)
        var prompts = 0
        var opened: [URL] = []
        let permissions = SystemPermissions(
            openURL: {
                opened.append($0)
                return true
            }, screenRecordingInNewLaunch: { false },
            requestMicrophone: {
                prompts += 1
                mic.withLock { $0 = .denied }
                return false
            },
            readStatuses: { [.microphone: mic.withLock { $0 }, .accessibility: .notAsked] })
        await permissions.refresh(checkForReopen: false).value
        let flow = dictationPractice()
        #expect(!PracticePermissions.canPractice(flow, permissions))
        try await eventually("microphone denial") { permissions.status(.microphone) == .denied }
        #expect(opened.isEmpty)
        #expect(!PracticePermissions.canPractice(flow, permissions))
        try await eventually("microphone settings") { permissions.status(.microphone) == .waiting }
        #expect(prompts == 1 && opened == [PermissionKind.microphone.settingsURL])
        #expect(!PracticePermissions.canPractice(flow, permissions))
        try await eventually("a new visit after returning without a grant") { opened.count == 2 }
        #expect(prompts == 1 && opened.last == PermissionKind.microphone.settingsURL)
        #expect(!flow.listening && flow.practice == .openHootInput)
    }

    @Test func leavingPracticeCancelsAQueuedShortcutPrompt() async {
        let permissions = SystemPermissions(
            openURL: { _ in
                Issue.record("Left practice")
                return false
            },
            screenRecordingInNewLaunch: { false },
            requestMicrophone: {
                Issue.record("Left practice")
                return false
            },
            readStatuses: { [.microphone: .notAsked] })
        await permissions.refresh(checkForReopen: false).value
        let flow = dictationPractice()
        #expect(!PracticePermissions.canPractice(flow, permissions))
        flow.cancelPermissionRequest()
        await Task.yield()
        #expect(flow.asking == nil && permissions.status(.microphone) == .notAsked)
    }

    @Test func taskShortcutOpensRecordingSettingsOnlyOnSecondTap() async throws {
        var opened: [URL] = []
        let permissions = SystemPermissions(
            openURL: {
                opened.append($0)
                return true
            }, screenRecordingInNewLaunch: { false },
            readStatuses: { [.microphone: .granted, .accessibility: .granted, .screenRecording: .notAsked] })
        await permissions.refresh(checkForReopen: false).value
        let flow = dictationPractice()
        flow.next(granted: dictation)
        var shortcut = PracticeShortcut()
        for second in [false, true] {
            for press in [ShortcutPress.down(second: second), .up(long: false, alone: true)] {
                let toggle = shortcut.toggle(press, trigger: .shared, flow: flow) {
                    PracticePermissions.canPractice(flow, permissions)
                }
                #expect(toggle == nil && !flow.listening)
            }
            if !second { #expect(flow.asking == nil && opened.isEmpty) }
        }
        try await eventually("screen recording settings") { permissions.status(.screenRecording) == .waiting }
        #expect(opened == [PermissionKind.screenRecording.settingsURL] && flow.practice == .openHootTask)
    }

    @Test(arguments: [Set<PracticeAsk>(), [.microphone], [.accessibility], [.microphone, .screenRecording]])
    func practicingDictationCannotReplaceEitherGrant(_ partial: Set<PracticeAsk>) {
        let flow = dictationPractice()
        flow.togglePractice()
        flow.togglePractice()
        #expect(flow.practiced && !flow.isSetUp(granted: partial))
        flow.next(granted: partial)
        #expect(flow.practice == .openHootInput)
        flow.reconcile(granted: allPermissions)
        #expect(flow.practice == .openHootInput && flow.isSetUp(granted: dictation))
        flow.next(granted: dictation)
        #expect(flow.practice == .openHootTask)
    }

    @Test func resumedSetupReturnsToTheEarliestMissingPermissionWithoutAdvancingOnGrant() {
        let flow = OnboardingFlow()
        flow.resume(at: OnboardingFlow.Step.setup.rawValue)
        #expect(!flow.isSetUp(granted: dictation))
        flow.reconcile(granted: dictation)
        #expect(flow.practice == .openHootTask)
        flow.reconcile(granted: allPermissions)
        #expect(flow.practice == .openHootTask)
        flow.next(granted: allPermissions)
        #expect(flow.isLastStep && flow.isSetUp(granted: allPermissions))
        flow.reconcile(granted: [.accessibility])
        #expect(flow.practice == .openHootInput)
        #expect(flow.nextAsk(granted: [.accessibility]) == .microphone)
    }

    @Test func revokingAnEarlierGrantEndsPracticeAndBlocksTheNextStep() {
        let flow = OnboardingFlow()
        flow.resume(at: OnboardingFlow.Step.openHootTask.rawValue)
        flow.togglePractice()
        flow.reconcile(granted: [.microphone, .screenRecording])
        #expect(flow.practice == .openHootInput && !flow.listening)
        flow.next(granted: dictation)
        flow.ask(.screenRecording)
        // A click may arrive before the view reconciles the changed grants.
        flow.next(granted: [.accessibility, .screenRecording])
        #expect(flow.practice == .openHootInput && flow.asking == nil)
        #expect(flow.nextAsk(granted: [.accessibility, .screenRecording]) == .microphone)
        #expect(flow.nextAsk(granted: allPermissions) == nil)
    }

    @Test func taskDoubleTapWaitsForScreenRecordingBeforePractice() async {
        let permissions = SystemPermissions(
            openURL: { _ in
                Issue.record("A shortcut must not reopen Settings when only relaunch is pending")
                return false
            },
            screenRecordingInNewLaunch: { false },
            readStatuses: { [.microphone: .granted, .accessibility: .granted, .screenRecording: .notAsked] })
        await permissions.refresh().value
        permissions.applyScreenRecordingProbe(true)
        let flow = dictationPractice()
        flow.next(granted: PracticePermissions.granted(permissions))
        var shortcut = PracticeShortcut()
        func tap(second: Bool) {
            for press in [ShortcutPress.down(second: second), .up(long: false, alone: true)] {
                let toggle = shortcut.toggle(press, trigger: .shared, flow: flow) {
                    PracticePermissions.canPractice(flow, permissions)
                }
                #expect(flow.shortcutDown == (press == .down(second: second)))
                if toggle != nil { flow.togglePractice() }
            }
        }
        tap(second: false)
        #expect(flow.asking == nil && !flow.listening)
        tap(second: true)
        #expect(flow.asking == nil && !flow.listening)
        tap(second: false)
        tap(second: true)
        #expect(flow.asking == nil && !flow.listening && !flow.practiced)
        flow.next(granted: PracticePermissions.granted(permissions))
        #expect(flow.practice == .openHootTask)
        permissions.applyScreenRecordingResult(.granted, shouldOpenSettings: false)
        tap(second: false)
        tap(second: true)
        #expect(flow.listening && flow.asking == nil)
        tap(second: false)
        #expect(!flow.listening && flow.practiced)
        flow.next(granted: PracticePermissions.granted(permissions))
        #expect(flow.isLastStep)
    }

    @Test func onlyCompletingATryCountsAndCancellationStopsListeningOnce() {
        let flow = dictationPractice()
        var changes: [Bool] = []
        flow.onListeningChanged = { changes.append($0) }
        flow.togglePractice()
        flow.heardVoice = true
        flow.next(granted: dictation)
        #expect(!flow.listening && !flow.heardVoice)
        flow.togglePractice()
        flow.stopPractice()
        flow.stopPractice()
        #expect(!flow.practiced)
        flow.togglePractice()
        flow.heardVoice = true
        flow.togglePractice()
        #expect(flow.heardVoice && flow.practiced && !flow.isSetUp(granted: dictation))
        flow.togglePractice()
        #expect(!flow.heardVoice)
        flow.back()
        #expect(!flow.practiced && !flow.listening)
        flow.next(granted: dictation)
        #expect(flow.practiced)
        #expect(changes == [true, false, true, false, true, false, true, false])
    }

    @Test func shortcutLightsWhileHeldEvenWhenThePermissionPromptStopsPractice() {
        let flow = dictationPractice()
        var shortcut = PracticeShortcut()
        let toggle = shortcut.toggle(.down(second: false), trigger: .shared, flow: flow) {
            flow.stopPractice()
            return false
        }
        #expect(toggle == nil && !flow.listening && flow.shortcutDown && flow.presses == 1)
        _ = shortcut.toggle(.held, trigger: .shared, flow: flow)
        #expect(flow.shortcutDown && flow.presses == 1)
        _ = shortcut.toggle(.up(long: true, alone: true), trigger: .shared, flow: flow)
        #expect(!flow.shortcutDown && !flow.listening)
    }

    @Test func cancelledPracticeAndNavigationClearAnUnreleasedShortcut() {
        let flow = dictationPractice()
        var shortcut = PracticeShortcut()
        _ = shortcut.toggle(.down(second: false), trigger: .shared, flow: flow)
        #expect(flow.shortcutDown)
        shortcut.resetGesture()
        flow.stopPractice()
        #expect(!flow.shortcutDown)
        _ = shortcut.toggle(.down(second: false), trigger: .shared, flow: flow)
        #expect(flow.shortcutDown)
        flow.next(granted: dictation)
        #expect(!flow.shortcutDown && flow.presses == 2)
    }

    @Test func sharedBindingPracticesOnlyTheGestureOnScreen() {
        let flow = dictationPractice()
        var shortcut = PracticeShortcut()
        func press(_ press: ShortcutPress) {
            if shortcut.toggle(press, trigger: .shared, flow: flow) != nil { flow.togglePractice() }
        }
        func tap(second: Bool = false) {
            press(.down(second: second))
            press(.up(long: false, alone: true))
        }
        tap()
        #expect(flow.listening && !flow.shortcutDown && flow.presses == 1 && !flow.secondTap)
        tap()
        #expect(!flow.listening && flow.practiced)
        flow.next(granted: dictation)
        shortcut = PracticeShortcut()
        tap()
        #expect(!flow.listening && !flow.practiced)
        tap(second: true)
        #expect(flow.listening && flow.secondTap)
        tap()
        #expect(!flow.listening && flow.practiced)
        flow.next(granted: allPermissions)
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
        let flow = dictationPractice()
        var shortcut = PracticeShortcut()
        func press(_ press: ShortcutPress) {
            if shortcut.toggle(press, trigger: .openHootInput, flow: flow) != nil { flow.togglePractice() }
        }
        press(.down(second: false))
        #expect(flow.shortcutDown)
        press(.joined)
        #expect(!flow.shortcutDown && !flow.listening && !flow.practiced)
        press(.down(second: false))
        press(.held)
        #expect(flow.shortcutDown && flow.listening)
        press(.up(long: true, alone: true))
        #expect(!flow.shortcutDown && !flow.listening && flow.practiced)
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
