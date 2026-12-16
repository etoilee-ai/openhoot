import Foundation
import OpenHootContracts
import OpenHootDesktop
import OpenHootPresentation
import Testing

@Suite @MainActor
struct VoiceSessionModelTests {
    @Test func mutedVoiceUsesTheSameSingleDoubleAndHoldGesturesAsIdle() throws {
        let voice = VoiceSessionModel()
        let capsule = DictationModel()
        var capture = ShortcutCapture<Int>()
        let key = CaptureShortcuts.standard.openHootInput.physical
        let trigger = CaptureShortcuts.standard.trigger(for: key)
        let release = ShortcutPress.up(long: false, alone: true)
        let first = ShortcutPress.down(second: false)
        var hasCapture = false
        var dictating = false
        func press(_ event: ShortcutPress) -> ShortcutGesture.Use? {
            capture.use(event, hasCapture: hasCapture, dictating: dictating, trigger: trigger, current: { 42 })?.0
        }

        let remote = VoiceSessionState(id: "another", captureID: nil)
        #expect(voice.allowsDictation(alongside: nil))
        #expect(voice.allowsDictation(alongside: remote) == false)
        #expect(press(first) == .startOpenHootInput)
        hasCapture = true
        dictating = true
        #expect(press(release) == nil)
        #expect(press(.down(second: true)) == .upgradeToOpenHootTask)
        dictating = false
        voice.beginCapture(in: capsule)
        let id = try #require(voice.id)
        var state = VoiceSessionState(id: id, captureID: voice.captureID)
        #expect(voice.accept(state))
        #expect(press(release) == nil)
        #expect(!voice.allowsDictation(alongside: state))
        #expect(press(first) == nil)
        #expect(press(release) == .finish)
        hasCapture = false
        voice.mute()
        #expect(!voice.allowsDictation(alongside: state))
        state.captureID = nil
        #expect(voice.accept(state))
        #expect(voice.allowsDictation(alongside: state))
        #expect(voice.allowsDictation(alongside: remote) == false)

        for hold in [false, true] {
            #expect(press(first) == .startOpenHootInput)
            capsule.begin()
            dictating = true
            hasCapture = true
            if hold {
                #expect(press(.held) == .hold)
                #expect(press(.up(long: true, alone: true)) == .finish)
            } else {
                #expect(press(release) == nil)
                #expect(press(first) == nil)
                #expect(press(release) == .finish)
            }
            capsule.hide()
            hasCapture = false
            #expect(voice.muted && voice.id == id)
        }

        #expect(press(first) == .startOpenHootInput)
        hasCapture = true
        #expect(press(release) == nil)
        #expect(press(.down(second: true)) == .upgradeToOpenHootTask)
        voice.beginCapture(in: capsule)
        #expect(voice.id == id && !voice.muted)
    }

    @Test func onlyTheOriginalTaskCapsuleOwnsTheCurrentMicrophone() throws {
        let model = VoiceSessionModel()
        let capsule = DictationModel()
        #expect(!model.accept(.init(id: "observer", captureID: "other")))
        #expect(!model.open && !capsule.visible)
        model.beginCapture(in: capsule)
        let id = try #require(model.id)
        let mic = try #require(model.captureID)
        let first = VoiceSessionState(id: id, captureID: mic)
        #expect(model.accept(first))
        #expect(model.ready)
        #expect(capsule.kind == .task && capsule.id == mic && capsule.phase == .listening)
        capsule.heardTaskDraft(.init(text: "Hello", unconfirmed: " world", id: mic))
        #expect(capsule.liveCaption == "Hello world")
        var working = first
        working.working = true
        working.revision = 2
        #expect(model.accept(working))
        #expect(!model.accept(first))
        working.working = false
        #expect(model.accept(working))
        #expect(capsule.phase == .listening && model.captureID == mic)
        model.mute()
        #expect(!capsule.visible && model.muted)
        #expect(!model.accept(working))
        working.captureID = nil
        #expect(model.accept(working))
        model.beginCapture(in: capsule)
        #expect(model.id == id && capsule.id != mic)
        capsule.heardTaskDraft(.init(text: "Stale", id: mic))
        #expect(capsule.liveCaption == nil)
        model.close()
        #expect(!model.open && !capsule.visible)
        #expect(!model.accept(first))
    }

    @Test func aRetiredCaptureCannotHideAnotherDictation() {
        let model = VoiceSessionModel()
        let capsule = DictationModel()
        model.beginCapture(in: capsule)
        capsule.begin(.input)
        model.close()
        #expect(capsule.visible && capsule.kind == .input)
    }

    @Test func oneIslandReviewPerRequestAndNoApprovalAfterClose() async throws {
        let model = VoiceSessionModel()
        let capsule = DictationModel()
        model.beginCapture(in: capsule)
        var state = VoiceSessionState(id: try #require(model.id), captureID: model.captureID)
        var reviews = 0
        var decisions: [UUID] = []
        model.onReview = {
            reviews += 1
            if reviews == 2 { model.close() }
            return true
        }
        model.onControl = { id, allow in if allow { decisions.append(id) } }
        let first = UUID()
        state.controlRequest = .init(id: first, tool: "act")
        #expect(model.accept(state))
        #expect(model.accept(state))
        for _ in 0..<20 where decisions.isEmpty { await Task.yield() }
        #expect(decisions == [first] && reviews == 1)
        state.controlRequest = nil
        #expect(model.accept(state))
        state.controlRequest = .init(id: UUID(), tool: "act")
        #expect(model.accept(state))
        for _ in 0..<20 where model.open { await Task.yield() }
        #expect(decisions == [first] && reviews == 2)
        model.onReview = nil
    }

    @Test func aChangedInstructionWithdrawsThePendingIslandReview() async throws {
        let model = VoiceSessionModel()
        let capsule = DictationModel()
        model.beginCapture(in: capsule)
        var state = VoiceSessionState(id: try #require(model.id), captureID: model.captureID)
        var shown = false
        var decided = false
        var notices = 0
        model.onNotice = { _ in notices += 1 }
        model.onControl = { _, _ in decided = true }
        model.onReview = {
            shown = true
            return true
        }
        state.controlRequest = .init(id: UUID(), tool: "act")
        #expect(model.accept(state))
        state.controlRequest = nil
        state.notice = .deliveryUnknown
        #expect(model.accept(state))
        #expect(model.accept(state))
        await Task.yield()
        #expect(notices == 1 && !shown && !decided)
        model.close()
    }
}
