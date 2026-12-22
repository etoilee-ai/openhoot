import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// A dictation or task listens in the bottom capsule and reports its outcome there.
@Suite @MainActor
struct DictationModelTests {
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

    @Test func onlyFinishingDictationReservesTheCapsuleAfterCaptureStops() {
        let model = DictationModel()
        model.begin(.task)
        let task = model.id
        model.handling()
        #expect(model.phase == .finishing && !model.isFinishingInput)

        model.begin()
        model.heardTaskDraft(.init(text: "late task draft", id: task))
        #expect(model.phase == .listening && model.said.isEmpty)
        model.finishing()
        #expect(model.isFinishingInput)
        let final = DictationTranscript(text: "draft", ended: true, id: model.id)
        #expect(model.takeTextForInsertion(final) == "draft")
        #expect(model.isFinishingInput)
        model.hide()
        #expect(!model.isFinishingInput)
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
