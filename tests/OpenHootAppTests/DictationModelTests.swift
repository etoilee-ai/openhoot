import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// A dictation or task listens in the bottom capsule and reports its outcome there.
@Suite @MainActor
struct DictationModelTests {
    @Test func legacyAstraChoiceNeverSilentlyAddsLuna() throws {
        let name = "OpenHoot.DictationModelTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!AppPreferences.mayReviewWithLuna(in: defaults))
        defaults.set(true, forKey: AppPreferences.astraDictationReviewKey)
        AppPreferences.applyProofreadingDefaults(in: defaults)
        #expect(!AppPreferences.mayReviewWithLuna(in: defaults))
        defaults.set(true, forKey: AppPreferences.lunaDictationReviewKey)
        #expect(AppPreferences.mayReviewWithLuna(in: defaults))
        defaults.set(false, forKey: AppPreferences.astraDictationReviewKey)
        #expect(!AppPreferences.mayReviewWithLuna(in: defaults))
        #expect(defaults.bool(forKey: AppPreferences.lunaDictationReviewKey))
        defaults.set(true, forKey: AppPreferences.astraDictationReviewKey)
        defaults.set(false, forKey: AppPreferences.lunaDictationReviewKey)
        AppPreferences.setProofreading(false, in: defaults)
        AppPreferences.setProofreading(true, in: defaults)
        #expect(!AppPreferences.mayReviewWithLuna(in: defaults))
    }

    @Test func onlyFlaggedFinalDraftsRequestAnEditorForProofreading() {
        let model = DictationModel()
        model.begin()
        model.finishing()
        var final = DictationTranscript(text: "测试 Codex。", ended: true, id: model.id)
        func eligible() -> Bool {
            model.canReview(final, enabled: true, sensitive: false)
        }
        #expect(!eligible())
        final.reviewTranscript = "嗯，测试 Codex。"
        for score in [Double.nan, -.infinity, -0.1, 1.1, DictationRisk.reviewThreshold.nextDown] {
            final.reviewRisk = .init(score: score, suspects: [])
            #expect(!eligible())
        }
        final.reviewRisk = .init(score: 0.12, suspects: [], threshold: 0.12)
        #expect(eligible())
        final.reviewRisk = .init(score: 0.12, suspects: [], threshold: 0.13)
        #expect(!eligible())
        final.reviewRisk = .init(score: 0.35, suspects: [], englishTermReview: true)
        #expect(!eligible())
        final.reviewRisk = .init(score: 0.35, suspects: [], englishTermReview: true, localWindowEvidence: true)
        #expect(eligible())
        final.reviewRisk = .init(
            score: 0.35, suspects: [.init(startUTF8: 6, endUTF8: 11, risk: 0.8)], englishTermReview: true)
        #expect(eligible())
        final.reviewRisk = .init(score: DictationRisk.reviewThreshold, suspects: [])
        #expect(eligible())
        for draft in ["", "   ", " 测试 Codex。", "测试 Codex。\n"] {
            final.text = draft
            #expect(!eligible())
        }
        final.text = "测试 Codex。"
        final.reviewTranscript = ""
        #expect(!eligible())
        final.reviewTranscript = nil
        #expect(!eligible())
        #expect(model.takeTextForInsertion(final) == "测试 Codex。")
        #expect(model.takeTextForInsertion(final) == nil)
    }

    @Test func aFlaggedKeyboardDraftGoesDirectlyFromFinishingToVerificationAndReview() {
        let model = DictationModel()
        model.begin()
        model.finishing()
        let id = model.id
        var final = DictationTranscript(text: "本次输入。", ended: true, id: id)
        #expect(!model.flaggedInsertion(final))
        final.reviewRisk = .init(score: 0.9, suspects: [])
        #expect(model.flaggedInsertion(final))
        #expect(!model.canReview(final, enabled: true, sensitive: true))
        #expect(!model.canReview(final, enabled: true, sensitive: false))
        #expect(model.takeTextForInsertion(final) == final.text)
        model.waitForReview(id: id)
        #expect(model.phase == .verifyingReview)
        model.reviewStatus(.checking, id: id)
        #expect(model.phase == .reviewing)
        model.reviewStatus(.previewing, id: id)
        #expect(model.phase == .hidden)
        model.begin()
        model.waitForReview(id: id)
        #expect(model.phase == .listening)
    }

    private func insertedDraft(_ model: DictationModel) throws -> String {
        model.begin()
        let id = model.id
        let draft = DictationTranscript(text: "private draft", ended: true, id: id)
        model.heard(draft)
        model.finishing()
        _ = try #require(model.takeTextForInsertion(draft))
        model.waitForReview(id: id)
        #expect(model.phase == .verifyingReview && model.caption == nil)
        #expect(model.liveCaption == nil && !model.owns(draft))
        return id
    }

    @Test func skippedDraftsDismissWithoutAnnouncingAReview() throws {
        var spoken: [String] = []
        let model = DictationModel(announce: { spoken.append($0) })
        for status: DictationReviewStatus in [
            .stale, .interrupted, .newRecording, .failed,
        ] {
            let id = try insertedDraft(model)
            model.reviewStatus(status, id: id)
            model.reviewStatus(.checking, id: id)
            #expect(!model.visible && spoken.isEmpty)
        }
    }

    @Test(arguments: [DictationReviewStatus.astraUnchanged, .lunaReleased, .filtered])
    func reviewWithoutSuggestionsClosesImmediatelyAndSilently(_ result: DictationReviewStatus) throws {
        var spoken: [String] = []
        let model = DictationModel(announce: { spoken.append($0) })
        let id = try insertedDraft(model)
        model.reviewStatus(.checking, id: id)
        model.reviewStatus(.checking, id: id)
        #expect(model.visible && model.phase == .reviewing && model.liveCaption == nil)
        #expect(model.caption?.text(in: .chinese) == "校对中…")
        #expect(model.caption?.text(in: .english) == "Checking…")
        #expect(spoken == [L10n.text("校对中…", "Checking…")])
        model.reviewStatus(result, id: id)
        #expect(model.phase == .hidden && !model.visible)
        #expect(model.caption == nil && model.spoken == nil)
        model.reviewStatus(.astraTimedOut, id: id)
        model.reviewStatus(.previewing, id: id)
        #expect(!model.visible && spoken == [L10n.text("校对中…", "Checking…")])
        model.begin()
        model.reviewStatus(.interrupted, id: id)
        model.reviewStatus(.astraTimedOut, id: id)
        #expect(model.phase == .listening && model.caption == nil)
    }

    @Test func stripAndCancellationBothRetireTheSpinnerAndIgnoreLateResults() throws {
        let model = DictationModel()
        for status: DictationReviewStatus in [.offered, .copyOnly, .stale, .interrupted, .newRecording] {
            let id = try insertedDraft(model)
            model.reviewStatus(.checking, id: id)
            model.reviewStatus(status, id: id)
            #expect(!model.visible)
            for late: DictationReviewStatus in [
                .checking, .applied, .undone, .astraUnchanged, .astraTimedOut, .lunaReleased,
            ] {
                model.reviewStatus(late, id: id)
                #expect(!model.visible)
            }
        }
    }

    @Test func reviewFailuresNeverMaskPasteWarningsOrTheNextRecording() throws {
        let model = DictationModel()
        for status: DictationReviewStatus in [
            .failed, .astraTimedOut, .astraUnavailable, .astraInvalid, .astraFailed, .astraDisconnected,
            .astraRateLimited, .astraNotSignedIn, .astraRerouted, .astraUnsupported, .astraClient,
        ] {
            let id = try insertedDraft(model)
            model.reviewStatus(.checking, id: id)
            model.reviewStatus(status, id: id)
            model.reviewStatus(.lunaReleased, id: id)
            #expect(model.phase == .reviewFailed && model.spoken == model.caption?.text)
        }
        let old = try insertedDraft(model)
        model.reviewStatus(.checking, id: old)
        let current = try insertedDraft(model)
        model.reviewStatus(.newRecording, id: old)
        model.reviewStatus(.astraUnchanged, id: old)
        model.reviewStatus(.lunaReleased, id: old)
        #expect(model.phase == .verifyingReview)
        model.show(.pasteUnconfirmed)
        model.reviewStatus(.checking, id: current)
        #expect(model.phase == .pasteUnconfirmed)
        model.begin(.task)
        model.waitForReview(id: model.id)
        model.reviewStatus(.checking, id: model.id)
        #expect(model.phase == .listening && model.kind == .task)
    }

    @Test func onlySilenceSinceTheMicrophoneOpenedSaysNoSound() {
        let model = DictationModel()
        let start = Date(timeIntervalSince1970: 1_000)
        model.begin(at: start)
        #expect(model.visible && model.phase == .listening && model.kind == .input)
        #expect(!model.silent(at: start.addingTimeInterval(60)), "macOS may still ask for the microphone")
        let opened = start.addingTimeInterval(60)
        model.sound(level: 0.1, at: opened)
        #expect(!model.silent(at: opened.addingTimeInterval(DictationModel.silenceHint - 0.1)))
        #expect(model.silent(at: opened.addingTimeInterval(DictationModel.silenceHint)))
        model.sound(level: 0.6, at: opened.addingTimeInterval(5))
        #expect(!model.silent(at: opened.addingTimeInterval(60)), "A later pause is not a problem")
        #expect(model.spoken != nil, "VoiceOver still hears what the capsule shows")
    }

    @Test func practiceNeverSaysNoSoundSinceNothingIsTranscribed() {
        let model = DictationModel()
        let start = Date(timeIntervalSince1970: 1_000)
        model.begin(.input, practice: true, at: start)
        model.sound(level: 0, at: start)
        #expect(model.practice && model.phase == .listening)
        #expect(!model.silent(at: start.addingTimeInterval(10)))
        model.begin(at: start)
        model.sound(level: 0, at: start)
        #expect(!model.practice && model.silent(at: start.addingTimeInterval(10)))
    }

    @Test func undoBringsBackACanceledDictationWithWhatArrivedMeanwhile() {
        let model = DictationModel()
        var dropped: [String] = []
        model.onDrop = { dropped.append($0) }
        model.begin()
        let id = model.id
        model.heard(.init(text: "One", id: id))
        model.cancel()
        #expect(model.phase == .canceled && model.said == "One")
        #expect(!model.owns(.init(text: "One two", ended: true, id: id)))
        #expect(model.hold(.init(text: "One two", ended: true, id: id)))
        #expect(!model.hold(.init(text: "Another", ended: true, id: "other")))
        #expect(model.undoCancel() == nil, "The second click of a double click on ✕")
        #expect(model.phase == .canceled)
        #expect(model.undoCancel(at: Date() + 1)?.map(\.text) == ["One two"])
        #expect(model.phase == .finishing && dropped.isEmpty)
        #expect(model.owns(.init(text: "One two", ended: true, id: id)))

        model.cancel()
        model.begin()
        #expect(dropped == [id], "A new recording gives the canceled one up")
        #expect(model.phase == .listening && model.undoCancel(at: Date() + 1) == nil)
        model.cancel()
        model.hide()
        #expect(dropped.count == 2 && model.phase == .hidden)
    }

    @Test func theNextRecordingWaitsOnlyForTheText() {
        let model = DictationModel()
        model.begin()
        #expect(!model.awaitsText)
        model.finishing()
        #expect(model.awaitsText)
        let final = DictationTranscript(text: "It is Monday", ended: true, id: model.id)
        model.place(id: model.id)
        #expect(model.awaitsText, "Nothing was taken for the field yet")
        _ = model.takeTextForInsertion(final)
        #expect(model.awaitsText)
        model.place(id: "other")
        #expect(model.awaitsText)
        model.place(id: model.id)
        #expect(model.phase == .finishing && !model.awaitsText, "What changed may still be worked out")
        model.begin()
        model.finishing()
        #expect(model.awaitsText)
    }

    @Test func onlyTheOfferWaitsForAPointerThatRestsOnIt() async throws {
        let model = DictationModel()
        model.begin()
        model.cancel()
        model.pointer(inside: true)
        #expect(model.phase == .canceled && model.hides, "The pointer is still where ✕ was")
        model.begin()
        model.offer(.init(spoken: "um so", text: "So"), spoken: "um so", restorable: false)
        model.pointer(inside: true)
        #expect(!model.hides)
        model.pointer(inside: false)
        #expect(model.hides)
        model.hide()
    }

    @Test func onlyARecordingWithSomethingSaidCanComeBack() {
        let model = DictationModel()
        #expect(model.cancelStep(finishes: true) == .none)
        model.begin()
        #expect(model.cancelStep(finishes: true) == .discard, "Nothing was said yet")
        model.sound(level: 0.1)
        #expect(model.cancelStep(finishes: true) == .discard)
        model.sound(level: 0.6)
        #expect(model.cancelStep(finishes: true) == .keep, "No words arrive before the end with On stop")
        #expect(model.cancelStep(finishes: false) == .discard, "The helper has no recording to finish")
        model.begin()
        model.heard(.init(text: "", unconfirmed: "quiet words", id: model.id))
        #expect(model.cancelStep(finishes: true) == .keep)
        model.finishing()
        #expect(model.cancelStep(finishes: true) == .keep, "Also while waiting for the text")
        model.cancel()
        #expect(model.cancelStep(finishes: true) == .drop, "A second Esc")

        model.begin()
        model.finishing()
        let final = DictationTranscript(text: "on its way", ended: true, id: model.id)
        model.heard(final)
        #expect(model.takeTextForInsertion(final) == "on its way")
        #expect(model.cancelStep(finishes: true) == .none, "The text is already on its way")
        model.begin(.input, practice: true)
        #expect(model.cancelStep(finishes: true) == .none)
        model.begin(.task)
        #expect(model.cancelStep(finishes: true) == .none, "A spoken task is canceled its own way")
    }

    @Test func undoTypesOnceWithTheTimeSpokenBeforeTheCancel() {
        let model = DictationModel()
        let start = Date(timeIntervalSince1970: 1_000)
        model.begin(at: start)
        model.cancel(at: start.addingTimeInterval(4))
        var raw = DictationTranscript(text: "um the plan", id: model.id)
        raw.polishing = true
        let final = DictationTranscript(text: "The plan", ended: true, id: model.id)
        #expect(model.hold(raw) && model.hold(final))
        #expect(model.takeTextForInsertion(final) == nil, "Nothing is typed while canceled")
        #expect(model.undoCancel() == [raw, final])
        #expect(model.undoCancel() == nil && !model.hold(final))
        #expect(model.speakingTime(at: start.addingTimeInterval(60)) == 4)
        #expect(model.takeTextForInsertion(final) == "The plan" && model.takeTextForInsertion(final) == nil)
    }

    @Test func aCanceledTaskSaysSoAndNeverComesBack() {
        var spoken: [String] = []
        let model = DictationModel(announce: { spoken.append($0) })
        model.onDrop = { _ in Issue.record("Nothing is kept for a spoken task") }
        model.begin(.task)
        model.handling()
        model.cancel()
        #expect(model.phase == .canceled && spoken == [L10n.text("已取消", "Canceled")])
        #expect(model.undoCancel(at: Date() + 1) == nil && !model.hold(.init(text: "late", ended: true, id: model.id)))
        model.hide()
        #expect(!model.visible)
    }

    @Test func wordsAreFirmOnceTwoDraftsAgree() {
        let model = DictationModel()
        model.begin()
        model.heard(.init(text: "", unconfirmed: "Move it to Mon", id: model.id))
        #expect(model.firm.isEmpty && model.loose == "Move it to Mon")
        model.heard(.init(text: "", unconfirmed: "Move it to Monday at", id: model.id))
        #expect(model.firm == "Move it to " && model.loose == "Monday at")
        #expect(DictationModel.agreed("我们周三开", "我们周五开会") == "我们周")
        #expect(DictationModel.agreed("用 Open", "用 OpenHoot 开会") == "用 ")
        #expect(DictationModel.agreed("Done.", "Done. Next") == "Done.")
    }

    @Test func manyChangesStayOnOfferUntilClosed() {
        let model = DictationModel()
        model.begin()
        let changes = DictationChanges(spoken: "um so it is monday", text: "It is Monday")
        model.offer(changes, spoken: "um so it is monday", restorable: true)
        #expect(model.phase == .changed && model.changes == changes && model.restorable && !model.changesOpen)
        model.openChanges()
        #expect(model.changesOpen && model.spokenWords == "um so it is monday")
        model.hide()
        #expect(model.changes == nil && !model.changesOpen && !model.restorable && !model.visible)
    }

    private let rambling = """
        um so the first round went well uh four of the five people that we asked finished like without help \
        and uh second the finish page is you know too long
        """
    private let tidy = """
        The first round went well. Four of the five people we asked finished without help. \
        Second, the finish page is too long.
        """

    @Test func onlyManyChangesToALongDictationAreWorthALook() throws {
        let offer = try #require(DictationOffer(spoken: rambling, typed: tidy))
        #expect(offer.changes.count >= DictationOffer.fewestChanges && offer.spoken == rambling)
        #expect(DictationOffer(spoken: rambling, typed: rambling) == nil)
        #expect(DictationOffer(spoken: rambling, typed: rambling + ".") == nil, "Too little changed")
        #expect(DictationOffer(spoken: "um a b c d e f", typed: "A, B, C, D, E, F") == nil, "Too short")
        let rewritten = try #require(
            DictationOffer(spoken: "we should probably meet some time soon", typed: "Let's schedule a call."))
        #expect(rewritten.changes.rewritten && rewritten.changes.count < DictationOffer.fewestChanges)
        let chinese = String(repeating: "嗯我们周三开会", count: 5)
        #expect(DictationOffer(spoken: chinese, typed: chinese.replacingOccurrences(of: "嗯", with: "")) == nil)
        #expect(DictationOffer.possible(spoken: chinese, typed: "我们周三开会"))
        #expect(!DictationOffer.possible(spoken: String(chinese.prefix(29)), typed: "我们周三开会"))
    }

    @Test func aPasteThatChangedALotOffersALookInsteadOfTheTick() throws {
        let offer = try #require(DictationOffer(spoken: rambling, typed: tidy))
        let model = DictationModel()
        model.begin()
        model.delivered(.typed, offer: offer, restorable: true)
        #expect(model.phase == .changed && model.spokenWords == rambling && model.restorable)
        model.openChanges()
        model.delivered(.typed)
        #expect(model.phase == .pasted && model.changes == nil && !model.changesOpen, "The words were put back")
        model.begin()
        model.delivered(.copied, offer: offer, restorable: true)
        #expect(model.phase == .copied && model.changes == nil, "Nothing in the field to look at")
    }

    @Test func wordsThatCannotGoBackAreCopiedAndTheCapsuleSaysSo() throws {
        let offer = try #require(DictationOffer(spoken: rambling, typed: tidy))
        var spoken: [String] = []
        let model = DictationModel(announce: { spoken.append($0) })
        model.begin()
        model.showRestoreFailed()
        #expect(model.phase == .listening, "Only while the changes are on offer")
        model.delivered(.typed, offer: offer, restorable: true)
        model.showRestoreFailed()
        #expect(model.phase == .copied && model.caption?.text(in: .english) == "Couldn’t replace it. Copied as spoken.")
        #expect(model.caption?.text(in: .chinese) == "没能换回，原话已复制" && spoken == [model.caption?.text])
        model.begin()
        model.show(.copied)
        #expect(model.caption?.text(in: .english) == "Copied")
    }

    @Test func inputCaptionShowsThisRecordingsFirstDraftAndHidesWhenListeningEnds() {
        let model = DictationModel()
        model.begin()
        let first = model.id
        model.heard(.init(text: "  ", id: first))
        #expect(model.liveCaption == nil)

        model.heard(.init(text: "A ", unconfirmed: "draft", id: first))
        #expect(model.liveCaption == "A draft")
        model.finishing()
        #expect(model.liveCaption == nil)
        model.begin()
        model.heard(.init(text: "stale draft", id: first))
        #expect(model.liveCaption == nil)
        model.heard(.init(text: "", unconfirmed: "new draft", id: model.id))
        #expect(model.liveCaption == "new draft")
    }

    @Test func taskCaptionFollowsOnlyThisRecordingAndReplacesItsTentativeTail() {
        let model = DictationModel()
        model.begin(.task)
        let first = model.id
        model.heardTaskDraft(.init(text: "帮我查", unconfirmed: "下个", id: first))
        #expect(model.liveCaption == "帮我查下个")
        model.heardTaskDraft(.init(text: "帮我查", unconfirmed: "下周的日程", id: first))
        #expect(model.liveCaption == "帮我查下周的日程")
        model.handling()
        model.heardTaskDraft(.init(text: "下周一的日程", id: first))
        #expect(model.liveCaption == nil)
        model.listenAgain()
        #expect(model.liveCaption == "下周一的日程", "Speech resumed after an endpoint")
        model.hide()
        model.begin(.task)
        model.heardTaskDraft(.init(text: "上次的话", id: first))
        model.heardTaskDraft(.init(text: "没有标识"))
        model.heardTaskDraft(.init(text: "结束的语音输入", ended: true, id: model.id))
        #expect(model.said.isEmpty)
        model.heardTaskDraft(.init(text: "新的任务", id: model.id))
        #expect(model.liveCaption == "新的任务")
        model.begin(.task, practice: true)
        model.heardTaskDraft(.init(text: "练习", id: model.id))
        #expect(model.liveCaption == nil)
    }

    @Test func anOpenHootTaskListensInTheSameCapsuleAndIgnoresDictation() {
        let model = DictationModel()
        let start = Date(timeIntervalSince1970: 1_000)
        model.begin(.task, at: start)
        #expect(model.phase == .listening && model.kind == .task)
        model.sound(level: 0, at: start)
        #expect(
            !model.silent(at: start.addingTimeInterval(60)), "Its silence is the core's to judge")
        #expect(!model.owns(.init(text: "不该出现", ended: true, id: model.id)))
        model.heard(.init(text: "不该出现", id: model.id))
        model.finishing()
        #expect(model.said.isEmpty && model.phase == .listening)
        model.hide()
        #expect(!model.visible)
    }

    /// A spoken task's said request turns the capsule until it is handled, as dictation turns for
    /// its last words; going on listens again; nothing to do says so in words (owner 2026-12-05).
    @Test func anOpenHootTaskTurnsWhileItsRequestIsHandled() {
        let model = DictationModel()
        model.begin(.task)
        model.handling()
        #expect(model.phase == .finishing && model.visible)
        #expect(model.spoken == L10n.text("正在处理", "Working on it"))
        model.listenAgain()
        #expect(model.phase == .listening, "They went on after the endpoint")
        model.handling()
        model.show(.unheard)
        #expect(model.caption?.text(in: .chinese) == "没听到要做的事")
        #expect(model.caption?.text(in: .english) == "Didn’t catch a task")
        model.begin()
        model.handling()
        #expect(model.phase == .listening, "Dictation finishes its own way")
        model.begin(.task, practice: true)
        model.handling()
        #expect(model.phase == .listening, "Practice handles nothing")
    }

    @Test func aDeliveryEndsWithATickOrSaysWhatToDo() {
        let model = DictationModel()
        func after(_ delivery: DictationModel.Delivery, polishFailed: Bool = false) -> DictationModel.Phase {
            model.begin()
            model.finishing()
            model.delivered(delivery, polishFailed: polishFailed)
            return model.phase
        }
        #expect(after(.typed) == .pasted && model.caption == nil && model.spoken?.isEmpty == false)
        #expect(after(.typed, polishFailed: true) == .polishFailed)
        #expect(after(.unconfirmed, polishFailed: true) == .pasteUnconfirmed)
        #expect(after(.copied) == .copied && model.spoken?.isEmpty == false)
        #expect(after(.failed) == .deliveryFailed && model.spoken == model.caption?.text)
        model.begin(.task)
        model.handling()
        model.delivered(.typed)
        #expect(model.phase == .pasted, "Voice Assistant's typed text ends the same way")
    }

    @Test func anUnconfirmedPasteAsksForACheckWithoutRepeatingTheWords() {
        let model = DictationModel()
        model.begin()
        model.heard(.init(text: "private draft", id: model.id))
        model.finishing()
        model.show(.pasteUnconfirmed)
        #expect(model.visible && model.liveCaption == nil)
        #expect(model.caption?.text(in: .chinese) == "请检查是否已粘贴")
        #expect(model.caption?.text(in: .english) == "Check whether the text was pasted")
        #expect(model.spoken == model.caption?.text)
        model.begin()
        #expect(model.caption == nil)
    }

    @Test func voiceOverGetsOneWarningPerUnconfirmedPasteWithoutAViewOrFocusChange() {
        var announcements: [String] = []
        let model = DictationModel(announce: { announcements.append($0) })
        let warning = L10n.text("请检查是否已粘贴", "Check whether the text was pasted")
        for attempt in 1...2 {
            model.begin()
            model.heard(.init(text: "private words", unconfirmed: "private draft", id: model.id))
            model.finishing()
            #expect(announcements.count == attempt - 1)
            model.show(.pasteUnconfirmed)
            model.show(.pasteUnconfirmed)
            #expect(announcements == Array(repeating: warning, count: attempt))
            model.hide()
        }
        model.begin()
        model.show(.copied)
        model.hide()
        #expect(announcements == [warning, warning])
    }

    @Test func aClipboardCopyShowsACaptionInEitherLanguage() {
        let model = DictationModel()
        model.begin()
        #expect(model.caption == nil, "Listening shows a waveform alone")
        model.finishing()
        #expect(model.caption == nil)
        model.show(.copied)
        #expect(model.caption?.text(in: .chinese) == "已复制")
        #expect(model.caption?.text(in: .english) == "Copied")
        #expect(model.spoken != model.caption?.text, "VoiceOver also says what to do next")
        model.show(.failed)
        #expect(model.caption?.text(in: .english) == "Transcription failed")
        model.begin(.task)
        model.show(.failed)
        #expect(model.caption?.text(in: .english) == "Couldn't handle it")
        model.hide()
        #expect(model.caption == nil)
    }

    @Test func wordsArrivingAfterItLeftAreIgnored() {
        let model = DictationModel()
        model.heard(.init(text: "迟到的字", id: model.id))
        #expect(model.text.isEmpty && !model.visible)
    }

    @Test func aDictationHandsOneNonemptyFinalToInsertion() {
        let model = DictationModel()
        model.begin()
        let partial = DictationTranscript(text: "one", id: model.id)
        #expect(model.takeTextForInsertion(partial) == nil)
        model.finishing()
        var failed = DictationTranscript(text: "one two", ended: true, id: model.id)
        failed.failed = true
        #expect(model.takeTextForInsertion(failed) == nil)
        #expect(model.takeTextForInsertion(.init(text: "  ", ended: true, id: model.id)) == nil)
        let final = DictationTranscript(text: " one two ", ended: true, id: model.id)
        #expect(model.takeTextForInsertion(final) == "one two")
        #expect(model.takeTextForInsertion(final) == nil)
        model.begin()
        #expect(model.takeTextForInsertion(final) == nil)
        #expect(model.takeTextForInsertion(.init(text: "next", ended: true, id: model.id)) == "next")
    }

    @Test func theEndOfACancelledOpenHootInputIsNotTheNextOnes() {
        let model = DictationModel()
        model.begin()
        let cancelled = model.id
        model.hide()
        #expect(!model.owns(.init(text: "取消的话", ended: true, id: cancelled)))
        model.begin()
        #expect(model.id != cancelled, "Each dictation has its own id")
        #expect(!model.owns(.init(text: "取消的话", ended: true, id: cancelled)))
        #expect(!model.owns(.init(text: "没有 id", ended: true)))
        #expect(model.owns(.init(text: "这次的话", ended: true, id: model.id)))
        model.heard(.init(text: "取消的话", id: cancelled))
        #expect(model.text.isEmpty)
        let current = model.id
        model.begin(.task)
        #expect(
            !model.owns(.init(text: "这次的话", ended: true, id: current)), "A spoken task took over")
    }
}
