import AppKit
import Carbon.HIToolbox
import SwiftUI
import Synchronization
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootModelLibrary
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct SkydiveControlTests {
    @Test func speechOnsetClearsTheWaitingCaptionBeforeRecognition() {
        let state = SkydivePresentation()
        state.phase = .listening
        state.chat.waitingForSpeech("Listening for more…")
        state.showQuestion("Listening for more…", seconds: 12)
        state.speechBegan()
        #expect(state.speaking != nil && state.question == nil)
        #expect(state.chat.entries.map(\.kind) == [.notice])
        state.transcribing("Start")
        #expect(state.speaking == "Start")
        state.transcribed("Start again")
        #expect(state.speaking == nil)
        #expect(state.chat.entries.map(\.kind) == [.notice, .user])
        state.speechBegan()
        state.speechMissed()
        #expect(state.speaking == nil)
    }

    @Test func sessionFeedbackFollowsTheInterfaceLanguageAndPreservesFreeText() {
        let notice = SkydiveNotice.unconfirmedText.rawValue
        #expect(SkydiveNotice.display(notice, language: .chinese).contains("重复输入"))
        #expect(SkydiveNotice.display(notice, language: .english) == notice)
        let reply = "A different response. " + notice
        #expect(SkydiveNotice.display(reply, language: .chinese) == reply)
    }

    private func displays(_ fragment: String, in node: AnyObject) -> Bool {
        let value: Any? = node.accessibilityValue?()
        let text = value as? String ?? node.accessibilityLabel?() ?? node.accessibilityTitle?() ?? ""
        if text.contains(fragment) { return true }
        return (node.accessibilityChildren?() ?? []).contains { displays(fragment, in: $0 as AnyObject) }
    }

    @Test func toggleRejectsRepeatReleaseAndPhysicalConflicts() throws {
        let standard = SkydiveShortcut.standard
        #expect(standard == .combination(keyCode: UInt16(kVK_Space), modifiers: [.control, .shift]))
        try SkydiveShortcut.validate(standard, against: .standard)
        var key = SkydiveShortcut()
        let events = [true, true, false, false, true].map { key.toggles(pressed: $0) }
        #expect(events == [true, false, false, false, true])
        for purpose in ShortcutPurpose.allCases {
            var shortcuts = CaptureShortcuts.standard
            shortcuts[purpose] = standard.doubleTap
            #expect(throws: HotkeyError.duplicateBinding) {
                try SkydiveShortcut.validate(standard, against: shortcuts)
            }
        }
        #expect(throws: HotkeyError.unsupportedKey) {
            try SkydiveShortcut.validate(
                .combination(keyCode: UInt16(kVK_Escape), modifiers: .control), against: .standard)
        }
        #expect(throws: HotkeyError.unsupportedKey) {
            try SkydiveShortcut.validate(
                .combination(keyCode: UInt16(kVK_ANSI_A), modifiers: .shift), against: .standard)
        }
    }

    @Test func settingsAndShortcutRememberChoicesWithoutRestoringAnOpenSession() throws {
        let name = "openhoot.skydive.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let legacyHistoryKey = "openhoot.skydive.saveActivity"
        defaults.set(true, forKey: legacyHistoryKey)
        let state = SkydivePresentation()
        state.load(from: defaults)
        let monitor = HotkeyMonitor(defaults: defaults)
        #expect(monitor.enabledSkydiveShortcut == nil)
        #expect(!state.enabled && !state.active)
        var events = [String]()
        state.onEnabled = { monitor.setSkydiveEnabled($0) }
        state.onPrepare = { events.append("prepare") }
        state.onStop = { [weak state] in
            events.append("stop")
            state?.phase = .off
        }
        state.setEnabled(true)
        #expect(monitor.enabledSkydiveShortcut == SkydiveShortcut.standard)
        #expect(!state.active && !state.microphoneActive)
        state.phase = .acting
        state.microphoneActive = true
        state.setEnabled(false)
        state.setEnabled(true)
        #expect(events == ["prepare", "stop", "prepare"])
        #expect(!state.active && !state.microphoneActive)
        state.phase = .listening
        state.microphoneActive = true
        state.showResult("Transient test result")
        state.chat.recognized("Transient test command")
        let relaunched = SkydivePresentation()
        relaunched.load(from: defaults)
        #expect(relaunched.enabled)
        #expect(!relaunched.active && !relaunched.microphoneActive && relaunched.detail == nil)
        #expect(relaunched.chat.entries.isEmpty)
        state.setEnabled(false)
        #expect(state.chat.entries.isEmpty && defaults.bool(forKey: legacyHistoryKey))
        #expect(events.last == "stop")
        #expect(state.detail == nil && !state.active && !state.microphoneActive)
        #expect(monitor.enabledSkydiveShortcut == nil)
        monitor.clearSkydiveShortcut()
        let newMonitor = HotkeyMonitor(defaults: defaults)
        newMonitor.setSkydiveEnabled(true)
        #expect(newMonitor.enabledSkydiveShortcut == nil && newMonitor.skydiveTitle == nil)
        #expect(newMonitor.shortcuts == .standard)
    }

    @Test func firstSetupPreselectsVisionWithoutEnablingListening() throws {
        let suite = "openhoot.skydive.primary.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = SkydivePresentation()
        state.load(from: defaults)
        #expect(!state.enabled && !state.active)
        #expect(state.usesCodexObserver && state.usesCodexSpeculation)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexObserverKey) == nil)
        #expect(state.reasoningEffort == .none && defaults.object(forKey: AppPreferences.skydiveCodexEffortKey) == nil)
        #expect(state.screenshotsEnabled && state.usesLiveWindow && state.usesCodexVision)
        #expect(state.canShareNativeWindow && state.sharesNativeWindow)
        #expect(defaults.object(forKey: AppPreferences.skydiveShareNativeWindowKey) == nil)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexPreviewKey) == nil)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexVisionKey) == nil)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexFallbackVisionKey) == nil)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexKey) == nil)
        state.setEnabled(true)
        let restored = SkydivePresentation()
        restored.load(from: defaults)
        #expect(restored.enabled && !restored.active && restored.sharesNativeWindow)
    }

    @Test func localOnlySetupsMustExplicitlyEnableCodexBeforeTheShortcutOrPreparation() throws {
        let suite = "openhoot.skydive.local.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AppPreferences.skydiveEnabledKey)
        let session = SkydivePresentation()
        var checks = 0
        session.onPrepare = { checks += 1 }
        for consent: Bool? in [nil, false] {
            defaults.set(consent, forKey: AppPreferences.skydiveCodexKey)
            session.load(from: defaults)
            #expect(!session.enabled && !session.active && checks == 0)
            #expect(HotkeyMonitor(defaults: defaults).enabledSkydiveShortcut == nil)
            #expect(defaults.object(forKey: AppPreferences.skydiveCodexKey) as? Bool == consent)
            #expect(defaults.bool(forKey: AppPreferences.skydiveEnabledKey))
        }
        session.setEnabled(true)
        #expect(checks == 1 && AppPreferences.skydiveEnabled(in: defaults))
        #expect(HotkeyMonitor(defaults: defaults).enabledSkydiveShortcut == SkydiveShortcut.standard)
        session.load(from: defaults)
        #expect(session.enabled && !session.active)
        session.setEnabled(false)
        session.load(from: defaults)
        #expect(!session.enabled && !AppPreferences.skydiveEnabled(in: defaults))
    }

    @Test func selectingModelChangesTheWarmAndLiveSettingsTogether() throws {
        let suite = "openhoot.skydive.model.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SkydivePresentation()
        session.load(from: defaults)
        #expect(session.codexSelection == .init(model: "gpt-6.1-terra", effort: .none, fast: true))
        session.setEnabled(true)
        session.setReasoningEffort(.high)
        var preparations = 0
        session.onPrepare = { preparations += 1 }
        session.codexReady = true
        for unsupported in [
            IntentModelOption(id: "default", name: "Follow", efforts: ["low"]),
            .init(id: "text-only", name: "Text", efforts: ["low"], supportsImages: false),
            .init(id: "unsupported", name: "Other", efforts: ["unknown"]),
        ] { session.setCodexModel(unsupported) }
        #expect(preparations == 0 && session.codexReady == true)
        let choice = IntentModelOption(
            id: "alternate", name: "Alternate", efforts: ["medium", "low"], supportsFast: false)
        session.setCodexModel(choice)
        session.setCodexModel(choice)
        #expect(preparations == 1 && session.codexReady == nil)
        let saved = SkydivePresentation()
        saved.load(from: defaults)
        guard case .prepare(_, _, _, _, .low, "alternate", false) = saved.prepareRequest(UUID(), catalog: Data()),
            case .start(_, _, _, _, _, .low, "alternate", false, _, _, _) = saved.startRequest(
                UUID(), catalog: Data())
        else {
            Issue.record("Both requests must use the saved selection")
            return
        }
        saved.setReasoningEffort(.medium)
        saved.setCodexModel(.init(id: "faster", name: "Faster", efforts: ["medium", "low"], supportsFast: true))
        #expect(saved.codexSelection == .init(model: "faster", effort: .medium, fast: true))
        saved.phase = .listening
        saved.setCodexModel(choice)
        #expect(saved.codexSelection.model == "faster")
    }

    @Test func fastAndDirectVisionFollowSavedChoicesAndLiveSharing() throws {
        let suite = "openhoot.skydive.visual.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SkydivePresentation()
        session.load(from: defaults)
        func check(_ fast: Bool, connected: Bool = true, direct: Bool) {
            guard case .prepare(_, _, _, _, _, _, let prepared) = session.prepareRequest(UUID(), catalog: Data()),
                case .start(_, _, _, _, _, _, _, let started, _, _, let route) =
                    session.startRequest(UUID(), catalog: Data(), directVisionEnabled: connected)
            else {
                Issue.record("Unexpected request")
                return
            }
            #expect(prepared == fast && started == fast)
            #expect(route == (direct ? true : nil))
        }
        check(true, connected: false, direct: false)
        check(true, direct: true)
        session.setFast(false)
        session.load(from: defaults)
        check(false, direct: true)
        session.setCodexModel(.init(id: "standard", name: "Standard", efforts: ["low"], supportsFast: false))
        session.load(from: defaults)
        session.setCodexModel(.init(id: "both", name: "Both", efforts: ["low"], supportsFast: true))
        check(false, direct: true)
        session.setFast(true)
        session.phase = .listening
        session.setFast(false)
        check(true, direct: true)
        session.phase = .off
        session.setLiveWindowEnabled(false)
        check(true, direct: false)
        session.setLiveWindowEnabled(true)
        session.setCodexVisionEnabled(false)
        check(true, direct: false)
        session.setCodexVisionEnabled(true)
        session.setScreenshotsEnabled(false)
        check(true, direct: false)
    }

    @Test func preparationAndStartCarryTheSameCatalogAndOnlyActiveVisionChoices() {
        let session = SkydivePresentation()
        let catalog = Data("[]".utf8)
        let id = UUID()
        for screenshots in [true, false] {
            session.setScreenshotsEnabled(screenshots)
            guard
                case .prepare(let start, let data, let prepareCapture, let preparePreviews, let preparedEffort, _, _) =
                    session.prepareRequest(id, catalog: catalog),
                case .start(
                    let run, let tools, let capture, let previews, let observer, let effort, _, _, let prediction, _, _) =
                    session.startRequest(id, catalog: catalog)
            else {
                Issue.record("Unexpected Skydive requests")
                return
            }
            #expect(start == id && run == id)
            #expect(data == catalog && tools == catalog)
            #expect(capture == screenshots && previews == screenshots && observer && prediction == true)
            #expect(prepareCapture == capture && preparePreviews == previews)
            #expect(preparedEffort == .none && effort == preparedEffort)
        }
    }

    @Test func reasoningEffortPersistsAndRechecksTheMainModelOnlyWhenIdle() throws {
        let suite = "openhoot.skydive.effort.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SkydivePresentation()
        session.load(from: defaults)
        var checks = 0
        session.onPrepare = { checks += 1 }
        session.onStop = { Issue.record("An effort change cannot interrupt a running command") }
        session.setReasoningEffort(.medium)
        #expect(checks == 0 && session.reasoningEffort == .medium)
        session.setEnabled(true)
        session.codexReady = false
        session.codexIssue = .model
        #expect(session.codexProblem.english.contains("Medium"))
        session.setReasoningEffort(.xhigh)
        session.setReasoningEffort(.xhigh)
        #expect(checks == 2)
        #expect(session.codexReady == nil && session.codexIssue == nil)
        for phase in [SkydivePresentation.Phase.preparing, .listening, .understanding, .codex, .acting] {
            session.phase = phase
            session.setReasoningEffort(.low)
            #expect(session.reasoningEffort == .xhigh && checks == 2)
        }
        #expect(defaults.string(forKey: AppPreferences.skydiveCodexEffortKey) == "xhigh")
        let restored = SkydivePresentation()
        restored.load(from: defaults)
        func check(_ expected: SkydiveReasoningEffort) {
            guard case .prepare(_, _, _, _, let prepared, _, _) = restored.prepareRequest(UUID(), catalog: Data()),
                case .start(_, _, _, _, let observer, let started, _, _, _, _, _) =
                    restored.startRequest(UUID(), catalog: Data())
            else {
                Issue.record("Expected Skydive requests")
                return
            }
            #expect(prepared == expected && started == expected)
            #expect(observer)
        }
        check(.xhigh)
        restored.setEnabled(false)
        restored.setEnabled(true)
        check(.xhigh)
        restored.setReasoningEffort(.low)
        restored.load(from: defaults)
        check(.low)
        restored.setReasoningEffort(.none)
        restored.load(from: defaults)
        check(.none)
        restored.setReasoningEffort(.high)
        check(.high)
    }

    @Test func parallelObservationDefaultsOnAndPreservesOptOutIndependentlyOfScreenshots() throws {
        let suite = "openhoot.skydive.observer.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SkydivePresentation()
        session.load(from: defaults)
        session.setEnabled(true)
        func check(_ expected: Bool, sharing: Bool) {
            guard
                case .start(_, _, _, let previews, let observer, _, _, _, _, _, _) =
                    session.startRequest(UUID(), catalog: Data())
            else {
                Issue.record("Expected a start request")
                return
            }
            #expect(session.usesCodexObserver == expected)
            #expect(observer == expected)
            #expect(previews == sharing)
        }
        check(true, sharing: true)
        session.setScreenshotsEnabled(false)
        session.setLiveWindowEnabled(false)
        var previousValues = [Bool]()
        session.onStop = { [weak session] in
            guard let session else { return }
            previousValues.append(session.usesCodexObserver)
            session.phase = .off
        }
        check(true, sharing: false)
        session.phase = .listening
        session.setCodexObserverEnabled(true)
        #expect(session.active && previousValues.isEmpty)
        session.setCodexObserverEnabled(false)
        #expect(!session.active && previousValues == [true])
        session.load(from: defaults)
        check(false, sharing: false)
        session.phase = .listening
        session.setCodexObserverEnabled(true)
        #expect(!session.active && previousValues == [true, false])
        session.load(from: defaults)
        check(true, sharing: false)
        session.setScreenshotsEnabled(true)
        check(true, sharing: true)
        session.setCodexVisionEnabled(false)
        check(true, sharing: false)
        session.setCodexObserverEnabled(false)
        check(false, sharing: false)
    }

    @Test func draftPlanningDefaultsOnRequiresObservationAndPreservesOptOut() throws {
        let suite = "openhoot.skydive.speculation.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SkydivePresentation()
        session.load(from: defaults)
        func check(_ enabled: Bool) {
            guard
                case .start(_, _, _, _, _, _, _, _, let speculation, _, _) =
                    session.startRequest(UUID(), catalog: Data())
            else {
                Issue.record("Expected a start request")
                return
            }
            #expect(session.usesCodexSpeculation == enabled)
            #expect((speculation == true) == enabled)
        }
        check(true)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexSpeculationKey) == nil)
        var priorChoices = [Bool]()
        session.onStop = { [weak session] in
            guard let session else { return }
            priorChoices.append(session.usesCodexSpeculation)
            session.phase = .off
        }
        session.phase = .listening
        session.setCodexSpeculationEnabled(true)
        #expect(session.active && priorChoices.isEmpty)
        session.setCodexSpeculationEnabled(false)
        #expect(!session.active && priorChoices == [true])
        session.load(from: defaults)
        check(false)
        session.setCodexObserverEnabled(false)
        session.setCodexObserverEnabled(true)
        check(false)
        session.phase = .listening
        session.setCodexSpeculationEnabled(true)
        #expect(!session.active && priorChoices == [true, false])
        session.setCodexObserverEnabled(false)
        session.load(from: defaults)
        check(false)
        session.setCodexObserverEnabled(true)
        check(true)
    }

    @Test func nativeWindowSharingHonorsOptOutAndRequiresAllThreeVisionSettings() throws {
        let suite = "openhoot.skydive.native-window.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AppPreferences.skydiveCodexPreviewKey)
        defaults.set(true, forKey: AppPreferences.skydiveLiveWindowKey)
        defaults.set(true, forKey: AppPreferences.skydiveScreenshotsKey)
        let session = SkydivePresentation()
        session.load(from: defaults)
        #expect(session.sharesNativeWindow)
        session.setNativeWindowSharingEnabled(false)
        session.load(from: defaults)
        #expect(!session.sharesNativeWindow)
        session.setLiveWindowEnabled(false)
        session.setNativeWindowSharingEnabled(true)
        session.setLiveWindowEnabled(true)
        #expect(!session.sharesNativeWindow)

        var priorChoices = [Bool]()
        session.onStop = { [weak session] in
            guard let session else { return }
            priorChoices.append(session.sharesNativeWindow)
            session.phase = .off
        }
        session.phase = .listening
        session.setNativeWindowSharingEnabled(true)
        #expect(!session.active && priorChoices == [false])
        session.load(from: defaults)
        #expect(session.sharesNativeWindow)
        session.phase = .listening
        session.setNativeWindowSharingEnabled(true)
        #expect(session.active)
        session.setLiveWindowEnabled(false)
        #expect(!session.active && priorChoices == [false, true])
        #expect(!session.canShareNativeWindow && !session.sharesNativeWindow)
        session.setLiveWindowEnabled(true)
        session.setCodexVisionEnabled(false)
        #expect(!session.canShareNativeWindow && !session.sharesNativeWindow)
        session.setCodexVisionEnabled(true)
        session.setScreenshotsEnabled(false)
        #expect(!session.canShareNativeWindow && !session.sharesNativeWindow)
        session.setScreenshotsEnabled(true)
        #expect(session.sharesNativeWindow)
        session.phase = .listening
        session.setNativeWindowSharingEnabled(false)
        session.load(from: defaults)
        #expect(!session.active && priorChoices == [false, true, true])
        #expect(session.canShareNativeWindow && !session.sharesNativeWindow)
    }

    @Test func savedVisionChoicesOverrideDefaultsWithoutRewritingLegacyPreferences() throws {
        let suite = "openhoot.skydive.existing-vision.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: AppPreferences.skydiveScreenshotsKey)
        defaults.set(false, forKey: AppPreferences.skydiveLiveWindowKey)
        defaults.set(false, forKey: AppPreferences.skydiveCodexVisionKey)
        let session = SkydivePresentation()
        session.load(from: defaults)
        #expect(!session.screenshotsEnabled && !session.usesLiveWindow && !session.usesCodexVision)
        session.setScreenshotsEnabled(true)
        #expect(!session.usesCodexVision && !session.usesLiveWindow)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexFallbackVisionKey) == nil)
        defaults.set(true, forKey: AppPreferences.skydiveCodexKey)
        defaults.set(true, forKey: AppPreferences.skydiveCodexVisionKey)
        defaults.set(false, forKey: AppPreferences.skydiveCodexFallbackVisionKey)
        session.load(from: defaults)
        #expect(!session.usesCodexVision)
        session.setCodexVisionEnabled(true)
        session.load(from: defaults)
        #expect(session.usesCodexVision && !session.usesLiveWindow)
        #expect(defaults.object(forKey: AppPreferences.skydiveCodexFallbackVisionKey) as? Bool == false)
    }

    @Test func codexPreviewsStartOnAndRememberTheChoiceAcrossSessions() throws {
        let suite = "openhoot.skydive.previews.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = SkydivePresentation()
        session.load(from: defaults)
        func check(_ expected: Bool) {
            guard
                case .start(_, _, _, let previews, let observer, _, _, _, _, _, _) =
                    session.startRequest(UUID(), catalog: Data())
            else {
                Issue.record("Expected a start request")
                return
            }
            #expect(session.usesCodexVision == expected)
            #expect(previews == expected)
            #expect(observer)
        }
        session.setEnabled(true)
        check(true)
        var stops = 0
        session.onStop = { [weak session] in
            stops += 1
            session?.phase = .off
        }
        session.phase = .listening
        session.setCodexVisionEnabled(false)
        session.setCodexVisionEnabled(false)
        #expect(stops == 1 && !session.active)
        session.load(from: defaults)
        check(false)
        session.setCodexVisionEnabled(true)
        session.setLiveWindowEnabled(false)
        check(true)
        session.phase = .listening
        session.setScreenshotsEnabled(false)
        #expect(stops == 2 && !session.active)
        check(false)
        session.setScreenshotsEnabled(true)
        check(true)
        session.setCodexVisionEnabled(false)
        session.setEnabled(false)
        session.setEnabled(true)
        session.load(from: defaults)
        check(false)
    }

    @Test func separateStatusRowShowsProgressAndDropsPrivateDetailsOnStop() {
        let island = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 680, topY: 900, screenWidth: 1360))
        let state = island.skydive
        state.setEnabled(true)
        #expect(!island.showsIsland)
        for phase in [SkydivePresentation.Phase.preparing, .listening, .understanding, .acting, .codex] {
            state.phase = phase
            state.microphoneActive = phase != .preparing
            #expect(island.showsIsland && island.showsGlance)
            #expect(island.presenceLine == phase.title && state.status == phase.title)
            #expect(state.canCancel == (phase != .preparing && phase != .listening))
            #expect(island.layout.height == island.rowHeight)
        }
        state.phase = .listening
        state.showResult("Action finished")
        #expect(island.presenceLine == "Action finished")
        state.phase = .understanding
        #expect(state.detail == nil)
        state.phase = .off
        #expect(!state.microphoneActive && !island.showsIsland && island.presenceLine == nil)
    }

    @Test func islandKeepsTheQuestionWhenTemporaryResultsClearUntilTheSessionEnds() async throws {
        let island = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 680, topY: 900, screenWidth: 1360))
        let state = island.skydive
        state.setEnabled(true)
        state.phase = .listening
        state.microphoneActive = true
        let question = "Which contact?"
        state.question = question
        let view = ActivityOverlayView(model: island, meter: LevelMeter())
            .environment(\.forceReduceMotion, true)
            .environment(\.accessibilityEnabled, true)
            .frame(width: island.layout.width, height: island.geometry.topInset + island.rowHeight)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func showsQuestion(_ node: AnyObject) -> Bool {
            if node.accessibilityLabel?() == question { return true }
            return (node.accessibilityChildren?() ?? []).contains { showsQuestion($0 as AnyObject) }
        }
        try await waitForLayout(in: host, timeout: .milliseconds(250)) { showsQuestion(host) }
        #expect(showsQuestion(host))
        state.showResult("Looking for a contact")
        #expect(island.presenceLine == "Looking for a contact")
        // The result timer clears only the transient detail.
        state.detail = nil
        #expect(island.presenceLine == question)
        state.phase = .understanding
        #expect(island.presenceLine == state.phase.title)
        state.phase = .listening
        #expect(island.presenceLine == question)
        state.phase = .off
        #expect(state.question == nil && !island.showsIsland)
        state.phase = .listening
        #expect(island.presenceLine == state.phase.title && !window.isVisible)
    }

    @Test func skippingScreenRecordingRequiresTheEarlierGrantsAndSurvivesOnlyTheFinalStep() throws {
        let granted: Set<PracticeAsk> = [.microphone, .accessibility]
        let flow = OnboardingFlow()
        flow.next(granted: granted)
        flow.next(granted: granted)
        #expect(flow.practice == .openHootTask)
        flow.skipScreenRecording(granted: granted)
        #expect(flow.isLastStep && flow.isSetUp(granted: granted))
        let name = "openhoot.skydive.onboarding.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        AppPreferences.saveOnboardingStep(
            flow.step, deferredScreenRecording: flow.deferredScreenRecording, in: defaults)
        let resumed = OnboardingFlow()
        resumed.resume(
            at: AppPreferences.onboardingStep(in: defaults),
            deferredScreenRecording: defaults.bool(forKey: AppPreferences.deferredScreenRecordingKey))
        #expect(resumed.isLastStep && resumed.isSetUp(granted: granted))
        resumed.reconcile(granted: [.microphone])
        #expect(resumed.practice == .openHootInput && !resumed.deferredScreenRecording)
        flow.back()
        #expect(flow.nextAsk(granted: granted) == .screenRecording && !flow.deferredScreenRecording)
        flow.skipScreenRecording(granted: [.accessibility])
        #expect(flow.practice == .openHootInput)
        AppPreferences.completeOnboarding(in: defaults)
        #expect(!defaults.bool(forKey: AppPreferences.deferredScreenRecordingKey))
    }

    @Test func experimentDirectoryAndBreadcrumbStayInTheRightPanel() async throws {
        let state = MainWindowState()
        let session = SkydivePresentation()
        let suite = "openhoot.experiment.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hotkey = HotkeyMonitor(defaults: defaults)
        state.openTasks()
        state.openExperiment()
        #expect(state.selection == .experiment && state.experimentPage == nil && !state.taskListOpen)
        #expect(NSImage(systemSymbolName: MainSection.experiment.symbol, accessibilityDescription: nil) != nil)
        let view = ExperimentDirectory(state: state, session: session).frame(width: 486)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { accessibilityNode("experiment.skydive", in: host) != nil }
        #expect(accessibilityNode("skydive.history.open", in: host) == nil)
        let row = try #require(accessibilityNode("experiment.skydive", in: host))
        try #require(row.accessibilityPerformPress?() == true)
        #expect(state.experimentPage == .skydive && !session.enabled && !session.active)
        session.setEnabled(true)
        session.phase = .acting
        for width: CGFloat in [390, 760] {
            state.openExperiment(.skydive)
            let header = ExperimentHeader(page: .skydive, session: session, hotkey: hotkey) { state.openExperiment($0) }
                .frame(width: width).environment(\.accessibilityEnabled, true)
            let bar = NSHostingView(rootView: header)
            window.setContentSize(bar.fittingSize)
            window.contentView = bar
            try await waitForLayout(in: bar) { accessibilityNode("breadcrumb.experiment", in: bar) != nil }
            let back = try #require(accessibilityNode("breadcrumb.experiment", in: bar))
            let stop = try #require(accessibilityNode("skydive.toggle", in: bar))
            let backFrame = try #require(back.accessibilityFrame?())
            let stopFrame = try #require(stop.accessibilityFrame?())
            #expect(!backFrame.intersects(stopFrame))
            #expect(stopFrame.maxX - backFrame.minX <= width + 1)
            #expect(accessibilityNode("skydive.cancel", in: bar) != nil)
            try #require(back.accessibilityPerformPress?() == true)
            #expect(state.selection == .experiment && state.experimentPage == nil)
        }
        state.openSettings(.transcription)
        #expect(state.selection == .settings && state.settingsPage == .transcription)
        state.openExperiment(.skydive)
        #expect(state.selection == .experiment && state.experimentPage == .skydive)
        #expect(!window.isVisible)
    }

    @Test func skydiveHistoryOpensInThePanelAndYieldsToLiveChat() async throws {
        let state = MainWindowState()
        state.openExperiment(.skydive)
        let session = SkydivePresentation()
        session.setEnabled(true)
        let suite = "openhoot.skydive.history.panel.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hotkey = HotkeyMonitor(defaults: defaults)
        let row = SkydiveChatHistoryRow(history: session.history) { state.openExperiment(.skydiveHistory) }
            .frame(width: 486).environment(\.accessibilityEnabled, true)
        let entry = NSHostingView(rootView: row)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: entry.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = entry
        defer { window.contentView = nil }
        try await waitForLayout(in: entry) { accessibilityNode("skydive.history.open", in: entry) != nil }
        let link = try #require(accessibilityNode("skydive.history.open", in: entry))
        try #require(link.accessibilityPerformPress?() == true)
        #expect(state.experimentPage == .skydiveHistory && window.attachedSheet == nil)
        let view = VStack {
            ExperimentHeader(page: .skydiveHistory, session: session, hotkey: hotkey) { state.openExperiment($0) }
            ExperimentPanel(page: .skydiveHistory, session: session) {
                SkydiveChatHistoryView(history: session.history)
            }
        }
        .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.setContentSize(NSSize(width: 560, height: 540))
        window.contentView = host
        func shows(_ id: String) -> Bool { accessibilityNode(id, in: host) != nil }
        try await waitForLayout(in: host) { shows("skydive.history.save") && shows("breadcrumb.skydive") }
        #expect(shows("breadcrumb.experiment"))
        session.phase = .listening
        try await waitForLayout(in: host) { shows("skydive.chat.empty") }
        #expect(!shows("skydive.history.save") && !shows("breadcrumb.skydive"))
        session.phase = .off
        try await waitForLayout(in: host) { shows("skydive.history.save") && shows("breadcrumb.skydive") }
        let back = try #require(accessibilityNode("breadcrumb.skydive", in: host))
        try #require(back.accessibilityPerformPress?() == true)
        #expect(state.experimentPage == .skydive && !window.isVisible)
    }

    @Test func fullDiskAccessDistinguishesDenialFromAnUnavailableProbe() {
        for code in [EPERM, EACCES] { #expect(PermissionProbe.diskAccessFailure(code) == .denied) }
        for code in [ENOENT, ELOOP, EIO] { #expect(PermissionProbe.diskAccessFailure(code) == .unknown) }
    }

    @Test func fullDiskAccessRefreshesOnlyWhileTheSkydivePermissionRowIsLive() async throws {
        var opened = [URL]()
        let probe = Mutex((reads: 0, access: PermissionProbe.DiskAccess.denied))
        let permissions = SystemPermissions(
            openURL: { url in
                opened.append(url)
                return opened.count > 1
            },
            readFullDiskAccess: {
                probe.withLock {
                    $0.reads += 1
                    return $0.access
                }
            }, screenRecordingInNewLaunch: { nil },
            readStatuses: { [:] })
        let initial = permissions.statuses
        func rows(skydive: Bool, resting: Bool = false) -> some View {
            PermissionsSection(
                permissions: permissions, surface: "settings", resting: resting, kinds: [.microphone, .accessibility],
                forSkydive: skydive
            )
            .frame(width: 486)
            .environment(\.accessibilityEnabled, true)
        }
        let host = NSHostingView(rootView: rows(skydive: true, resting: true))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 486, height: 540), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ id: String) throws {
            let control = try #require(accessibilityNode(id, in: host))
            try #require(control.accessibilityPerformPress?() == true)
        }
        let path = L10n.text("系统设置 › 隐私与安全性 › 完全磁盘访问权限", "System Settings › Privacy & Security › Full Disk Access")
        try await waitForLayout(in: host) { accessibilityNode("skydive.disk.settings", in: host) != nil }
        #expect(probe.withLock { $0.reads } == 0)
        host.rootView = rows(skydive: true)
        try await waitForLayout(in: host) {
            probe.withLock { $0.reads } > 0 && accessibilityNode("skydive.disk.settings", in: host) != nil
        }
        #expect(displays(L10n.text("完全磁盘访问权限", "Full Disk Access"), in: host))
        #expect(displays(L10n.text("访问受保护的文件", "access protected files while listening"), in: host))
        #expect(!displays(path, in: host))
        #expect(opened.isEmpty && accessibilityNode("skydive.disk.finder", in: host) == nil)
        try press("skydive.disk.settings")
        try await waitForLayout(in: host) { displays(path, in: host) }
        #expect(displays(path, in: host))
        try press("skydive.disk.settings")
        try await waitForLayout(in: host) { !displays(path, in: host) }
        #expect(!displays(path, in: host))
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        #expect(opened.map(\.absoluteString) == [pane, pane])
        #expect(permissions.statuses == initial && permissions.settingsVisit == 0)
        #expect(accessibilityNode("skydive.disk.granted", in: host) == nil)
        #expect(displays(L10n.text("请退出并重新打开", "quit and reopen"), in: host))
        func update(_ status: PermissionProbe.DiskAccess) {
            probe.withLock { $0.access = status }
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        }
        update(.granted)
        try await waitForLayout(in: host) { accessibilityNode("skydive.disk.granted", in: host) != nil }
        #expect(accessibilityNode("skydive.disk.settings", in: host) == nil)
        update(.unknown)
        try await waitForLayout(in: host) { displays(L10n.text("无法确认当前权限", "Couldn’t verify access"), in: host) }
        #expect(accessibilityNode("skydive.disk.granted", in: host) == nil)
        update(.denied)
        try await waitForLayout(in: host) { !displays(L10n.text("无法确认当前权限", "Couldn’t verify access"), in: host) }
        #expect(accessibilityNode("skydive.disk.settings", in: host) != nil)
        host.rootView = rows(skydive: false)
        try await waitForLayout(in: host) { accessibilityNode("skydive.disk.settings", in: host) == nil }
        let reads = probe.withLock { $0.reads }
        update(.granted)
        await permissions.refresh(checkForReopen: false).value
        #expect(probe.withLock { $0.reads } == reads)
        #expect(opened.count == 2)
        #expect(!window.isVisible)
    }

    @Test func codexControlsTrackModelAvailabilityAndConnection() async throws {
        let session = SkydivePresentation()
        session.setEnabled(true)
        session.setScreenshotsEnabled(false)
        let profiles = VoiceProfiles(
            profiles: [
                .init(
                    client: "sample", account: .init(subject: "sample", email: nil),
                    credential: try .init(
                        .init(
                            accessToken: "sample", refreshToken: "sample", tokenType: "bearer", expiresIn: 600,
                            scope: "resource.invoke " + ChatGPTLogin.permission, idToken: nil)),
                    models: [
                        .init(
                            slug: "gpt-6.1-terra", displayName: "GPT-6.1 Terra", visibility: "list",
                            supportedReasoningLevels: [.init(effort: "low"), .init(effort: "medium")],
                            inputModalities: ["text", "image"])
                    ])
            ], selected: "sample")
        let plan = ChatGPTPlan(
            load: { profiles }, save: { _ in },
            fetch: { _ in
                Issue.record("Showing the subscription model list should stay offline")
                throw VoiceServiceError.network
            })
        await plan.restored()
        let view = SkydiveCodexControls(session: session, plan: plan)
            .frame(width: 486).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func shows(_ id: String) -> Bool { accessibilityNode("skydive.codex.\(id)", in: host) != nil }
        try await waitForLayout(in: host) { shows("model") && shows("effort") }
        #expect(shows("effort") && displays(L10n.text("推理强度", "Reasoning effort"), in: host))
        #expect(shows("model") && shows("fast") && !displays("Codex app-server", in: host))
        #expect(accessibilityNode("skydive.responses.refresh", in: host) != nil)
        // SwiftUI can expose the title and chevrons as separate elements with
        // the same menu ID. Compare both edges, independent of title length.
        func menuBounds(_ id: String, in node: AnyObject) -> CGRect {
            if node.accessibilityIdentifier?() == id { return node.accessibilityFrame?() ?? .null }
            return (node.accessibilityChildren?() ?? []).reduce(CGRect.null) {
                $0.union(menuBounds(id, in: $1 as AnyObject))
            }
        }
        let account = menuBounds("skydive.responses.account", in: host)
        let picker = menuBounds("skydive.codex.model", in: host)
        #expect(!account.isEmpty && !picker.isEmpty)
        #expect(abs(account.minX - picker.minX) <= 1 && abs(account.maxX - picker.maxX) <= 1)
        #expect(plan.supports(session.codexSelection))
        session.setReasoningEffort(.xhigh)
        let unavailable = L10n.text("当前模型列表不支持已选强度", "The current catalog doesn’t list this level")
        try await waitForLayout(in: host) { displays(unavailable, in: host) }
        #expect(session.reasoningEffort == .xhigh && shows("effort"))
        session.setReasoningEffort(.medium)
        try await waitForLayout(in: host) { !displays(unavailable, in: host) }
        session.codexReady = false
        session.codexIssue = .connection
        try await waitForLayout(in: host) { displays(session.codexProblem.text, in: host) }
        #expect(shows("effort") && !window.isVisible)
        plan.expired("sample")
        try await waitForLayout(in: host) { accessibilityNode("skydive.responses.connect", in: host) != nil }
        #expect(!shows("effort") && !shows("model") && !shows("fast"))
    }

    @Test func liveChatReplacesAllSettingsUntilListeningStops() async throws {
        let suite = "openhoot.skydive.panel.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hotkey = HotkeyMonitor(defaults: defaults)
        let session = SkydivePresentation()
        session.setEnabled(true)
        session.onToggle = { [weak session] in session?.phase = .off }
        let plan = ChatGPTPlan(load: { VoiceProfiles() }, save: { _ in })
        let view = VStack {
            ExperimentHeader(page: .skydive, session: session, hotkey: hotkey) { _ in }
            ExperimentPanel(page: .skydive, session: session) {
                SkydiveCodexControls(session: session, plan: plan)
            }
        }
        .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 620), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func shows(_ id: String) -> Bool { accessibilityNode("skydive.\(id)", in: host) != nil }
        func settings() -> Bool {
            func containsScrollArea(_ node: AnyObject) -> Bool {
                if node.accessibilityRole?() == .scrollArea { return true }
                return (node.accessibilityChildren?() ?? []).contains { containsScrollArea($0 as AnyObject) }
            }
            return containsScrollArea(host)
        }
        try await waitForLayout(in: host, timeout: .milliseconds(150)) { settings() }
        #expect(settings())
        session.phase = .preparing
        try await waitForLayout(in: host, timeout: .milliseconds(150)) { shows("preparing") }
        #expect(shows("preparing") && !settings() && shows("toggle"))
        session.phase = .listening
        try await waitForLayout(in: host, timeout: .milliseconds(150)) { shows("chat.empty") }
        #expect(shows("chat.empty") && !settings() && !shows("preparing") && shows("toggle"))
        #expect(accessibilityNode("breadcrumb.experiment", in: host) != nil)
        session.phase = .acting
        try await waitForLayout(in: host, timeout: .milliseconds(150)) { shows("cancel") }
        #expect(shows("cancel") && shows("chat.empty") && !settings())
        let toggle = try #require(accessibilityNode("skydive.toggle", in: host))
        try #require(toggle.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host, timeout: .milliseconds(150)) { settings() && !shows("chat.empty") }
        #expect(settings() && !shows("chat.empty") && !session.active && !window.isVisible)
    }

    @Test func visionControlsKeepParallelObservationAvailableWithoutScreenshots() async throws {
        let session = SkydivePresentation()
        let view = VStack(spacing: 0) { SkydiveVisionControls(session: session) }
            .frame(width: 486).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { accessibilityNode("skydive.vision.enabled", in: host) != nil }
        #expect(accessibilityNode("skydive.vision.codex", in: host) != nil)
        #expect(displays(L10n.text("工作区预览可能包含隐私", "Workspace previews may show private information"), in: host))
        #expect(session.usesCodexVision && session.usesLiveWindow)
        let native = try #require(accessibilityNode("skydive.vision.nativeWindow", in: host))
        #expect(displays(L10n.text("私密聊天", "private chats"), in: host))
        #expect(displays(L10n.text("浏览器除外", "Excludes browsers"), in: host))
        #expect(session.sharesNativeWindow)
        try #require(native.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { !session.sharesNativeWindow }
        let off = try #require(accessibilityNode("skydive.vision.nativeWindow", in: host))
        try #require(off.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { session.sharesNativeWindow }
        let toggle = try #require(accessibilityNode("skydive.vision.codex", in: host))
        try #require(toggle.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) {
            !session.usesCodexVision
                && accessibilityNode("skydive.vision.nativeWindow", in: host)?.isAccessibilityEnabled?() == false
        }
        #expect(!session.sharesNativeWindow)
        let disabled = try #require(accessibilityNode("skydive.vision.codex", in: host))
        try #require(disabled.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { session.usesCodexVision }
        session.setScreenshotsEnabled(false)
        try await waitForLayout(in: host) {
            accessibilityNode("skydive.vision.codex", in: host)?.isAccessibilityEnabled?() == false
        }
        #expect(!session.usesCodexVision && !session.usesLiveWindow && !window.isVisible)
        let observer = try #require(accessibilityNode("skydive.codex.observer", in: host))
        #expect(displays(L10n.text("同步检查控件和已共享的预览", "checks controls and shared previews"), in: host))
        #expect(displays(L10n.text("不接收音频", "No audio is sent"), in: host))
        #expect(displays(L10n.text("会额外消耗额度", "Uses extra quota"), in: host))
        #expect(session.usesCodexObserver)
        let speculation = try #require(accessibilityNode("skydive.codex.speculation", in: host))
        #expect(displays(L10n.text("转写草稿和上下文", "draft text and context"), in: host))
        #expect(displays(L10n.text("指令定稿后才执行", "Actions wait for the final command"), in: host))
        #expect(session.usesCodexSpeculation)
        try #require(speculation.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { !session.usesCodexSpeculation }
        let disabledPlan = try #require(accessibilityNode("skydive.codex.speculation", in: host))
        try #require(disabledPlan.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { session.usesCodexSpeculation }
        try #require(observer.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) {
            accessibilityNode("skydive.codex.speculation", in: host)?.isAccessibilityEnabled?() == false
        }
        #expect(!session.usesCodexVision && !session.usesCodexObserver && !session.usesCodexSpeculation)
    }

    @Test func screenshotControlsUpdateLiveAndKeepPreviewSharingOff() async throws {
        let name = "openhoot.skydive.vision.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = SkydivePresentation()
        session.load(from: defaults)
        session.setCodexVisionEnabled(false)
        session.setEnabled(true)
        session.phase = .listening
        session.microphoneActive = true
        session.onStop = { Issue.record("Changing screenshot settings stopped listening") }
        session.onPrepare = { Issue.record("Changing screenshot settings started model preparation") }
        var changes = [Bool]()
        session.onVisionChange = { [weak session] in changes.append(session?.screenshotsEnabled == true) }
        #expect(session.screenshotsEnabled && session.usesLiveWindow)
        let view = VStack(spacing: 0) { SkydiveVisionControls(session: session) }
            .frame(width: 390).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func switchScreenshot() throws {
            let toggle = try #require(accessibilityNode("skydive.vision.enabled", in: host))
            try #require(toggle.accessibilityPerformPress?() == true)
        }
        func previewEnabled() -> Bool? {
            accessibilityNode("skydive.vision.codex", in: host)?.isAccessibilityEnabled?()
        }
        try await waitForLayout(in: host) { previewEnabled() == true }
        #expect(previewEnabled() == true && !session.usesCodexVision)
        #expect(displays(L10n.text("定位控件、核对结果", "find controls and check results"), in: host))
        #expect(displays(L10n.text("不录制视频", "No video is recorded"), in: host))
        try switchScreenshot()
        try await waitForLayout(in: host) { previewEnabled() == false }
        #expect(previewEnabled() == false && !session.screenshotsEnabled && !session.usesLiveWindow)
        #expect(accessibilityNode("skydive.vision.live", in: host)?.isAccessibilityEnabled?() == false)
        let reloaded = SkydivePresentation()
        reloaded.load(from: defaults)
        #expect(!reloaded.screenshotsEnabled && !reloaded.codexVisionEnabled)
        try switchScreenshot()
        try await waitForLayout(in: host) { previewEnabled() == true }
        #expect(previewEnabled() == true && !session.usesCodexVision)
        #expect(changes == [false, true])
        let live = try #require(accessibilityNode("skydive.vision.live", in: host))
        try #require(live.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { !session.usesLiveWindow }
        reloaded.load(from: defaults)
        #expect(!reloaded.usesLiveWindow && reloaded.screenshotsEnabled && !reloaded.usesCodexVision)
        #expect(session.phase == .listening && session.microphoneActive && !window.isVisible)
    }

    @Test func speechRecognitionIsTheOnlyModelDownloadAndScreenAccessStaysSeparate() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = SpeechModelLibrary(home: home, hubCache: home.appending(path: "hub"))
        let network = ModelDownloadFixture.session([])
        defer { network.invalidateAndCancel() }
        let models = TranscriptionModels(library: library, session: network)
        let permissions = SystemPermissions(
            openURL: { _ in
                Issue.record("Rendering settings opened a permission prompt")
                return false
            }, readFullDiskAccess: { .unknown }, screenRecordingInNewLaunch: { nil },
            readStatuses: { [.screenRecording: .denied] })
        let session = SkydivePresentation()
        let state = MainWindowState()
        let view = VStack {
            SkydiveModelSettings(session: session, speechModels: models) { state.openExperiment(.skydiveLearning) }
            SkydivePermissions(permissions: permissions, session: session)
        }
        .frame(width: 486)
        .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { accessibilityNode("skydive.speech.download", in: host) != nil }
        #expect(displays(LocalSpeechModel.skydiveTranscription.variantName, in: host))
        let manage = try #require(accessibilityNode("skydive.learning.open", in: host))
        try #require(manage.accessibilityPerformPress?() == true)
        #expect(state.experimentPage == .skydiveLearning && session.learning.enabled)
        #expect(accessibilityNode("skydive.vision.permission", in: host) != nil)
        session.setScreenshotsEnabled(false)
        try await waitForLayout(in: host) { accessibilityNode("skydive.vision.permission", in: host) == nil }
        session.setScreenshotsEnabled(true)
        try await waitForLayout(in: host) { accessibilityNode("skydive.vision.permission", in: host) != nil }
        #expect(ModelDownloadFixture.requests.isEmpty && models.selectionID == nil)
        #expect(!session.active && !window.isVisible)
    }

    @Test func learnedActionsAndTimingCanBeSelectedWithLearningOffButNotWhileListening() async throws {
        var memory = SkydiveMemory()
        let surface = SkydiveMemory.Surface(app: 7, build: 2, focus: .window, nearby: [.button])
        let step = SkydiveMemory.Step(tool: .click, target: .button, evidence: .appeared, effect: .dialog)
        memory.routes = [.init(surface: surface, steps: [step], support: 4, day: 20_000)]
        let transition = SkydiveMemory.Transition(surface: surface, tool: .click, target: .button, next: .dialog)
        memory.timings = [.init(transition: transition, ticks: 5, repeated: true, day: 20_000)]
        let bytes = try memory.encoded()
        let session = SkydivePresentation()
        session.learning.setEnabled(false)
        session.learning.connect(
            load: { bytes }, save: { _ in Issue.record("Selection must not write") },
            clear: { Issue.record("Selection must not clear") },
            resolve: { _ in [7: ("Sample app", 2, "1.0")] })
        // An offscreen hosting view can skip the page's appearance task.
        await session.learning.refresh()
        try #require(session.learning.records.count == 2)
        // AppKit hides the children of a scroll area in an offscreen window.
        // Host the same rows directly so the test can press their accessibility controls.
        let selection = Mutex(Set<SkydiveLearnedRecord.ID>())
        let binding = Binding(get: { selection.withLock { $0 } }, set: { ids in selection.withLock { $0 = ids } })
        let view = VStack(spacing: 0) {
            SkydiveLearningRows(session: session, selection: binding) { _ in Issue.record("Unexpected deletion") }
        }
        .frame(width: 520)
        .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func checkboxes(_ node: AnyObject) -> [AnyObject] {
            if node.accessibilityIdentifier?() == "skydive.learning.select" { return [node] }
            return (node.accessibilityChildren?() ?? []).flatMap { checkboxes($0 as AnyObject) }
        }
        try await waitForLayout(in: host, timeout: .milliseconds(250)) { checkboxes(host).count == 2 }
        try #require(checkboxes(host).count == 2)
        #expect(!session.learning.enabled && displays("Sample app", in: host))
        #expect(displays("4/8", in: host) && displays("100", in: host))
        for checkbox in checkboxes(host) { try #require(checkbox.accessibilityPerformPress?() == true) }
        #expect(selection.withLock { $0 } == Set(session.learning.records.map(\.id)))
        session.phase = .listening
        try await waitForLayout(in: host, timeout: .milliseconds(150)) {
            accessibilityNode("skydive.learning.delete", in: host)?.isAccessibilityEnabled?() == false
        }
        #expect(accessibilityNode("skydive.learning.delete", in: host)?.isAccessibilityEnabled?() == false)
        #expect(checkboxes(host).allSatisfy { $0.isAccessibilityEnabled?() == false })
        #expect(!window.isVisible)
    }

    @Test func offscreenSettingsUpdateWithTheLiveSession() async throws {
        let name = "openhoot.skydive.settings.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = SkydivePresentation()
        state.load(from: defaults)
        let hotkey = HotkeyMonitor(defaults: defaults)
        let view = VStack {
            HStack {
                Text(ExperimentPage.skydive.title)
                Spacer()
                SkydiveSessionControls(session: state, hotkey: hotkey)
            }
            SkydiveListeningControls(session: state, hotkey: hotkey, captureBusy: false)
        }
        .frame(width: 486)
        .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 420), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { accessibilityNode("skydive.enable", in: host) != nil }
        #expect(displays(L10n.text("操作电脑、发送消息", "control your Mac, send messages"), in: host))
        #expect(displays(L10n.text("按 Esc 可中断", "Press Esc to interrupt"), in: host))
        #expect(displays(L10n.text("ChatGPT 会收到指令", "ChatGPT receives commands"), in: host))
        #expect(displays(L10n.text("向 ChatGPT 发送未定稿的文字", "sends draft text to ChatGPT"), in: host))
        #expect(displays(L10n.text("最高权限（YOLO）", "full access (YOLO)"), in: host))
        #expect(displays(L10n.text("语音由本机 Qwen3-ASR 识别", "Qwen3-ASR recognizes speech on this Mac"), in: host))
        #expect(accessibilityNode("skydive.toggle", in: host) == nil)
        state.setEnabled(true)
        try await waitForLayout(in: host) { accessibilityNode("skydive.shortcut", in: host) != nil }
        #expect(accessibilityNode("skydive.toggle", in: host) != nil)
        #expect(accessibilityNode("skydive.cancel", in: host) == nil)
        state.phase = .acting
        try await waitForLayout(in: host) { accessibilityNode("skydive.cancel", in: host) != nil }
        state.phase = .off
        state.setEnabled(false)
        try await waitForLayout(in: host) { accessibilityNode("skydive.toggle", in: host) == nil }
        #expect(accessibilityNode("skydive.cancel", in: host) == nil)
        #expect(!window.isVisible)
    }
}
