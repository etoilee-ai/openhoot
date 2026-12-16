import Foundation
import OpenHootContracts
import OpenHootPresentation
import Testing

@Suite @MainActor
struct VoiceSessionModelTests {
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
