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
        #expect(model.caption?.text(in: .chinese) == "校对中")
        #expect(model.caption?.text(in: .english) == "Checking")
        #expect(spoken == [L10n.text("校对中", "Checking")])
        model.reviewStatus(result, id: id)
        #expect(model.phase == .hidden && !model.visible)
        #expect(model.caption == nil && model.spoken == nil)
        model.reviewStatus(.astraTimedOut, id: id)
        model.reviewStatus(.previewing, id: id)
        #expect(!model.visible && spoken == [L10n.text("校对中", "Checking")])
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

    @Test func openHootInputListensAndTurnsQuietOnlyAfterSilence() {
        let model = DictationModel()
        let start = Date(timeIntervalSince1970: 1_000)
        model.begin(at: start)
        #expect(model.visible && model.phase == .listening && model.kind == .input)
        #expect(!model.quiet(at: start.addingTimeInterval(DictationModel.silenceHint - 0.1)))
        #expect(model.quiet(at: start.addingTimeInterval(DictationModel.silenceHint)))
        model.heard(.init(text: "你好", id: model.id))
        #expect(!model.quiet(at: start.addingTimeInterval(10)), "Words were heard")
        #expect(model.spoken != nil, "VoiceOver still hears what the capsule shows")
    }

    @Test func practiceNeverTurnsQuietSinceNothingIsTranscribed() {
        let model = DictationModel()
        let start = Date(timeIntervalSince1970: 1_000)
        model.begin(.input, practice: true, at: start)
        #expect(model.practice && model.phase == .listening)
        #expect(!model.quiet(at: start.addingTimeInterval(10)))
        model.begin(at: start)
        #expect(!model.practice && model.quiet(at: start.addingTimeInterval(10)))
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
        #expect(
            !model.quiet(at: start.addingTimeInterval(60)), "Its silence is the core's to judge")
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
        #expect(model.caption?.text(in: .english) == "Didn't catch a task")
        model.begin()
        model.handling()
        #expect(model.phase == .listening, "Dictation finishes its own way")
        model.begin(.task, practice: true)
        model.handling()
        #expect(model.phase == .listening, "Practice handles nothing")
    }

    @Test func typedInTheCapsuleLeavesAndOtherwiseAnIconSaysWhy() async throws {
        let model = DictationModel()
        model.begin()
        model.heard(.init(text: "你好", id: model.id))
        model.finishing()
        #expect(model.phase == .finishing && model.text == "你好")
        model.hide()
        #expect(!model.visible, "Typed in: no tick, the capsule just leaves")
        model.begin()
        model.show(.copied)
        #expect(model.phase == .copied && model.spoken?.isEmpty == false)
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
        #expect(model.caption?.text(in: .chinese) == "已复制到剪贴板")
        #expect(model.caption?.text(in: .english) == "Copied to clipboard")
        model.show(.failed)
        #expect(model.caption == nil, "An icon alone: nothing for the person to do")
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
