import Observation
import Testing

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

@Suite @MainActor
struct ActivityOverlayToastTests {
    @MainActor @Observable
    fileprivate final class SpeechStatus {
        var problem: AppText? = AppText("缺少语音模型", "Speech model missing")
    }

    @Test func speechRecoveryWithdrawsTheQueuedNoticeAndKeepsUnrelatedNews() async throws {
        let overlay = model()
        let status = SpeechStatus()
        let news = AppText("已复制", "Copied")
        overlay.inform(news)
        overlay.reportHomeSetup(problem: { [weak status] in status?.problem }, showHome: {})
        #expect(overlay.localProblem == status.problem?.text)
        #expect(overlay.homeProblemAction == nil)
        #expect(overlay.queue.count == 1)
        status.problem = nil
        try await eventually("speech recovery") { overlay.localProblem == nil }
        #expect(overlay.queue.isEmpty)
        #expect(overlay.toast == .info(news, action: nil))
        overlay.showNext()
        #expect(overlay.toast == nil)
    }

    @Test func speechRecoveryRespectsConnectionErrorsAndNewerCaptureProblems() async throws {
        let overlay = model()
        let status = SpeechStatus()
        let connection = AppText("连接中", "Connecting")
        overlay.reportHomeSetup(problem: { [weak status] in status?.problem }, showHome: {})
        overlay.connectionProblem = connection
        #expect(overlay.localProblem == connection.text && overlay.problemAction == nil)
        overlay.connectionProblem = nil
        #expect(overlay.localProblem == status.problem?.text && overlay.problemAction != nil)
        overlay.connectionProblem = connection
        status.problem = nil
        try await eventually("model restored during reconnect") { overlay.captureProblem == nil }
        #expect(overlay.localProblem == connection.text)
        overlay.connectionProblem = nil
        #expect(overlay.localProblem == nil && overlay.problemAction == nil)

        status.problem = AppText("请重新选择模型", "Choose another model")
        overlay.reportHomeSetup(problem: { [weak status] in status?.problem }, showHome: {})
        status.problem = nil
        let microphone = AppText("未检测到声音", "Silent microphone")
        overlay.report(problem: microphone, action: .init(label: AppText("设置", "Settings")) {})
        await Task.yield()
        #expect(overlay.localProblem == microphone.text && overlay.homeProblemAction != nil)
    }

    private func model() -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900,
                screenWidth: 1440))
    }

    private func task(
        _ id: String, _ status: TaskSnapshot.Status, dispatchText: String = "正在查询"
    ) -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: "查询", dispatchText: dispatchText,
            status: status,
            progress: nil, summary: status == .done ? "已查到" : nil, detail: nil, startedAt: 0,
            finishedAt: nil)
    }

    /// Every sound the model asks for, in order: the wake and the end of a request by name, task
    /// cues by their raw value.
    private func sounds(of model: ActivityOverlayModel) -> () -> [String] {
        var played: [String] = []
        model.onCue = { played.append($0.rawValue) }
        model.onWake = { played.append("wake") }
        model.onRequestEnd = { played.append("end") }
        return { played }
    }

    /// A dispatch sounds but shows no 已派发 line (owner 2026-12-05): the island stays closed, with
    /// the task on the ring and its line under the notch.
    @Test func wakeHasItsOwnSoundAndTheDispatchThatFollowsSoundsToo() {
        let model = model()
        let played = sounds(of: model)
        model.apply(.wake(id: "w1"))
        model.apply(.wake(id: "w1"))
        #expect(played() == ["wake"])
        #expect(model.tasks.isEmpty && model.toast == nil)
        model.apply(.task(task("t1", .running)))
        model.apply(.cue(.dispatch, taskId: "t1", wakeID: "w1"))
        #expect(played() == ["wake", "dispatch"])
        #expect(dispatching(model))
        #expect(model.toast?.row == nil && !model.open)
        #expect(model.ringTasks.map(\.id) == ["t1"])
        #expect(model.glance == Glance(taskID: "t1", stage: .executing, text: "查询"))
        #expect(model.showsGlance)
        // A task joining the same turn shares its one sound.
        model.apply(.task(task("t2", .running)))
        model.apply(.cue(.dispatch, taskId: "t2"))
        #expect(played() == ["wake", "dispatch"])
    }

    /// Listening shows in the capsule at the bottom of the screen (owner 2026-12-02): the island keeps
    /// its size and tasks, and adds no rows.
    @Test func listeningLeavesTheIslandAsItIsAndPreservesTasksWithoutAddingRows() {
        let model = model()
        model.setCapturing(true)
        model.setConnected(true)
        var state = CoreState.initial
        state.capture = .on
        model.apply(.state(state))
        model.apply(.task(task("existing", .done)))
        let ordinary = model.layout
        let played = sounds(of: model)
        state.wakeID = "w1"
        model.apply(.state(state))
        #expect(model.listening)
        #expect(model.layout == ordinary)
        #expect(!model.showsRows && model.toast == nil)
        #expect(model.tasks.map(\.id) == ["existing"])
        #expect(played().isEmpty)
        model.apply(.wake(id: "w1"))
        model.apply(.wake(id: "w1"))
        #expect(played() == ["wake"])
        state.wakeID = nil
        model.apply(.state(state))
        #expect(!model.listening && model.layout == ordinary)
        #expect(model.tasks.map(\.id) == ["existing"])
    }

    @Test func listeningRestoresSilentlyAndClearsOnStopOrDisconnect() {
        let model = model()
        model.setCapturing(true)
        model.setConnected(true)
        var state = CoreState.initial
        state.capture = .on
        state.wakeID = "w1"
        let played = sounds(of: model)
        model.apply(.snapshot(state: state, transcript: nil, tasks: []))
        #expect(model.listening && !model.busy && !model.showsRows)
        #expect(played().isEmpty)
        model.setCapturing(false)
        #expect(!model.listening)
        model.setCapturing(true)
        #expect(!model.listening)
        model.setConnected(false)
        #expect(!model.listening)
        model.apply(.snapshot(state: state, transcript: nil, tasks: []))
        state.capture = .stopping
        model.apply(.state(state))
        #expect(!model.listening)
    }

    /// While the person speaks a new request, earlier tasks' news waits (owner 2026-12-01).
    private func listening(_ model: ActivityOverlayModel, wake: String = "w1") -> CoreState {
        model.setConnected(true)
        model.setCapturing(true)
        var state = CoreState.initial
        state.capture = .on
        state.wakeID = wake
        model.apply(.state(state))
        return state
    }

    @Test func anEarlierResultWaitsWhileThePersonSpeaksANewRequest() {
        let model = model()
        let played = sounds(of: model)
        var state = listening(model)
        #expect(model.listening)
        model.apply(.task(task("old", .done)))
        model.apply(.cue(.done, taskId: "old"))
        #expect(model.toast == nil && !model.showsDetail, "Nothing interrupts the request")
        #expect(played().isEmpty)
        state.wakeID = nil
        model.apply(.state(state))
        #expect(played() == ["done"])
        #expect(model.showsDetail && model.detailTask?.id == "old")
    }

    @Test func aResultOnShowStepsAsideWhenANewRequestStarts() async throws {
        let model = model()
        let played = sounds(of: model)
        model.setConnected(true)
        model.apply(.task(task("old", .done)))
        model.apply(.cue(.done, taskId: "old"))
        #expect(model.showsDetail)
        var state = listening(model)
        #expect(model.toast == nil && !model.showsDetail)
        state.wakeID = nil
        model.apply(.state(state))
        // It returns, without sounding a second time.
        #expect(model.showsDetail && model.detailTask?.id == "old")
        #expect(played() == ["done"])
    }

    /// The request's own dispatch sounds while listening; earlier news still waits.
    @Test func theRequestsOwnDispatchSoundsWhileListening() {
        let model = model()
        let played = sounds(of: model)
        _ = listening(model)
        model.apply(.wake(id: "w1"))
        model.apply(.task(task("old", .done)))
        model.apply(.cue(.done, taskId: "old"))
        model.apply(.task(task("new", .running)))
        model.apply(.cue(.dispatch, taskId: "new", wakeID: "w1"))
        #expect(dispatching(model) && model.toast?.row == nil)
        #expect(model.ringTasks.map(\.id).contains("new"))
        #expect(played() == ["wake", "dispatch"])
    }

    /// Ending a spoken task while saying something sounds the end and receives the request at once,
    /// not after detection (owner 2026-12-03). The island shows nothing for it: no ring, no words
    /// under the notch; the capsule turns (owner 2026-12-05). Earlier news waits behind it, and the
    /// dispatch puts the task on the ring without sounding or showing a line.
    @Test func endingAnOpenHootTaskHoldsNewsUntilItsDispatch() {
        let model = model()
        let played = sounds(of: model)
        _ = listening(model)
        model.apply(.wake(id: "w1"))
        model.apply(.task(task("old", .done)))
        model.apply(.cue(.done, taskId: "old"))
        model.apply(.transcript(Transcript(text: "把这段翻译成英文", speaker: nil, final: false, at: 0)))
        model.requestEnded()
        model.setCapturing(false)
        #expect(model.receivingRequest)
        #expect(model.toast == nil)
        #expect(model.glance == nil, "No line under the notch for the request")
        #expect(played() == ["wake", "end"])
        model.apply(.task(task("new", .running)))
        model.apply(.cue(.dispatch, taskId: "new", wakeID: "w1"))
        #expect(!model.receivingRequest)
        #expect(dispatching(model) && model.toast?.row == nil)
        #expect(model.ringTasks.map(\.id).contains("new"))
        #expect(played() == ["wake", "end"])
        model.apply(.openHootTaskEnded(wakeID: "w1", dispatched: true))
        #expect(dispatching(model))
    }

    /// An input task: the detector wrote the text and the App types it, its capsule turning until
    /// then (owner 2026-12-05). The island shows nothing: no toast, no second sound, and the end of
    /// the spoken task says nothing either (docs/design/core/behavior.md, 输入任务).
    @Test func anInputLeavesTheIslandAsItIs() {
        let model = model()
        let played = sounds(of: model)
        _ = listening(model)
        model.apply(.wake(id: "w1"))
        model.apply(.transcript(Transcript(text: "把这段翻译成英文", speaker: nil, final: false, at: 0)))
        model.requestEnded()
        model.setCapturing(false)
        #expect(model.receivingRequest)
        model.apply(.openHootTaskInput(wakeID: "w1", text: "Could you send me the report?"))
        #expect(!model.receivingRequest)
        #expect(model.toast == nil)
        model.apply(.openHootTaskEnded(wakeID: "w1", dispatched: true))
        #expect(model.toast == nil)
        #expect(played() == ["wake", "end"])
    }

    /// It still sounds the end: the listening is over (owner 2026-12-04). The capsule, not the
    /// island, says nothing was heard (owner 2026-12-05).
    @Test func endingAnOpenHootTaskWithNothingSaidReceivesNothing() {
        let model = model()
        let played = sounds(of: model)
        var state = listening(model)
        model.apply(.wake(id: "w1"))
        model.requestEnded()
        state.capture = .stopping
        model.apply(.state(state))
        model.setCapturing(false)
        #expect(!model.receivingRequest)
        #expect(model.toast == nil)
        #expect(played() == ["wake", "end"])
        model.apply(.openHootTaskEnded(wakeID: "w1", dispatched: false))
        #expect(model.toast == nil)
    }

    /// The last words are transcribed after the person ends: the end sounded already, so the
    /// dispatch they bring takes its turn without a second sound.
    @Test func aDispatchAfterTheEndSoundedDoesNotSoundAgain() {
        let model = model()
        let played = sounds(of: model)
        var state = listening(model)
        model.apply(.wake(id: "w1"))
        model.requestEnded()
        state.capture = .stopping
        model.apply(.state(state))
        model.setCapturing(false)
        model.apply(.transcript(Transcript(text: "提醒我喝水", speaker: nil, final: true, at: 0)))
        model.apply(.task(task("new", .running)))
        model.apply(.cue(.dispatch, taskId: "new", wakeID: "w1"))
        #expect(dispatching(model))
        #expect(played() == ["wake", "end"])
    }

    /// Esc on the capsule (owner 2026-12-05): nothing more comes of the request, and the news it
    /// held shows.
    @Test func cancellingAnOpenHootTaskReleasesTheNewsItHeld() {
        let model = model()
        _ = listening(model)
        model.apply(.wake(id: "w1"))
        model.apply(.task(task("old", .done)))
        model.apply(.cue(.done, taskId: "old"))
        model.apply(said("帮我查一下天气"))
        model.requestEnded()
        model.setCapturing(false)
        #expect(model.receivingRequest)
        #expect(model.toast == nil)
        model.openHootTaskCancelled()
        #expect(!model.receivingRequest)
        #expect(model.toast != nil, "The earlier task's news shows")
    }

    /// The core says the person stopped at an endpoint: the end sounds and the request is received
    /// while it still listens, withdrawn if they go on, and received again, sounding again, when
    /// they stop again. The core stopping the capture afterwards does not sound a third time.
    @Test func aRequestHeardAtAnEndpointIsReceivedAndWithdrawnIfThePersonGoesOn() {
        let model = model()
        let played = sounds(of: model)
        var state = listening(model)
        model.apply(.wake(id: "w1"))
        model.apply(.transcript(Transcript(text: "帮我看一下", speaker: nil, final: false, at: 0)))
        state.requestHeard = true
        model.apply(.state(state))
        #expect(model.receivingRequest)
        #expect(model.toast == nil)
        #expect(played() == ["wake", "end"])
        model.apply(.state(state))
        #expect(played() == ["wake", "end"])
        state.requestHeard = nil
        model.apply(.state(state))
        #expect(!model.receivingRequest)
        model.apply(said("帮我看一下。", final: true))
        model.apply(said("这个消息怎么回"))
        state.requestHeard = true
        model.apply(.state(state))
        #expect(model.receivingRequest)
        #expect(played() == ["wake", "end", "end"])
        state.capture = .stopping
        model.apply(.state(state))
        #expect(played() == ["wake", "end", "end"])
        // Nothing came of it after all: the capsule says so, not the island.
        model.apply(.openHootTaskEnded(wakeID: "w1", dispatched: false))
        #expect(!model.receivingRequest)
        #expect(model.toast == nil)
    }

    private func said(_ text: String, final: Bool = false) -> CoreMessage {
        .transcript(Transcript(text: text, speaker: nil, final: final, at: 0))
    }

    /// The core ended the listening itself (the quiet limit) before any endpoint was judged.
    @Test func anOpenHootTaskTheCoreStopsIsReceivedWhenSomethingWasSaid() {
        let model = model()
        let played = sounds(of: model)
        var state = listening(model)
        model.apply(.wake(id: "w1"))
        model.apply(.transcript(Transcript(text: "查一下天气", speaker: nil, final: true, at: 0)))
        state.wakeID = nil
        state.capture = .stopping
        model.apply(.state(state))
        #expect(model.receivingRequest)
        #expect(model.toast == nil)
        #expect(played() == ["wake", "end"])
        // Handled without a new task (an answer, a cancel): nothing more to wait for.
        model.apply(.openHootTaskEnded(wakeID: "w1", dispatched: true))
        #expect(!model.receivingRequest)
    }

    /// A capture that fails after the request was received ends with neither a dispatch nor
    /// `openhoot.task.ended`: the request is let go once the capture is off, and the news it held
    /// shows.
    @Test func aFailedCaptureLetsTheRequestGoOnceItIsOff() {
        let model = model()
        var state = listening(model)
        model.apply(.wake(id: "w1"))
        model.apply(.task(task("old", .done)))
        model.apply(.cue(.done, taskId: "old"))
        model.apply(.transcript(Transcript(text: "查一下天气", speaker: nil, final: true, at: 0)))
        state.wakeID = nil
        state.capture = .stopping
        model.apply(.state(state))
        #expect(model.receivingRequest)
        #expect(model.toast == nil)
        state.capture = .off
        model.apply(.state(state))
        #expect(!model.receivingRequest)
        guard case .cue(.done, _)? = model.toast else {
            Issue.record("The result held behind the request shows once the ring stops")
            return
        }
    }

    /// A dispatch's turn is on, with no line to show.
    private func dispatching(_ model: ActivityOverlayModel) -> Bool {
        guard case .cue(.dispatch, _) = model.toast else { return false }
        return true
    }

    @Test func anAmendmentJoiningItsRequestsDispatchSoundsOnce() {
        let model = model()
        let played = sounds(of: model)
        model.apply(.task(task("t1", .running)))
        model.apply(.cue(.dispatch, taskId: "t1"))
        model.apply(.task(task("t1", .running, dispatchText: "正在查询上海天气")))
        model.apply(.cue(.dispatch, taskId: "t1"))
        #expect(played() == ["dispatch"])
        #expect(dispatching(model) && model.toast?.row == nil)
    }

    @Test func anAnswerShowsAsAFinishedTaskForLongEnoughToRead() {
        let model = model()
        let played = sounds(of: model)
        let text = "我可以在会上帮你查资料、看代码、查产品数据、记待办，或把结果发到 Lark。"
        let answer = TaskSnapshot(
            id: "a1", seq: 1, origin: .user, kind: .answer, title: "Catch 能做什么",
            dispatchText: "Catch 能做什么", status: .done, progress: nil, summary: text, detail: text,
            startedAt: 0, finishedAt: 1)
        model.apply(.task(answer))
        model.apply(.cue(.done, taskId: "a1"))
        #expect(played() == ["done"])
        #expect(model.toast?.row(in: .chinese) == .finished(tone: .done, chip: "回答", text: text))
        #expect(
            model.toast?.row(in: .english) == .finished(tone: .done, chip: "Answer", text: text))
        let duration = ActivityOverlayModel.answerToastDuration
        #expect(duration("短") == ActivityOverlayModel.doneToastDuration)
        #expect(abs(duration(String(repeating: "字", count: 30)) - 5) < 0.001)
        #expect(duration(String(repeating: "字", count: 200)) == 8)
    }

    @Test func clearingTheFirstTaskDoesNotEraseItWhenAnotherCueJoins() {
        let model = model()
        var cues: [Cue] = []
        model.onCue = { cues.append($0) }
        model.apply(.task(task("t1", .done)))
        model.apply(.cue(.done, taskId: "t1"))
        model.apply(.tasksCleared(ids: ["t1"]))
        model.apply(.task(task("t2", .done)))
        model.apply(.cue(.done, taskId: "t2"))
        model.apply(.tasksCleared(ids: ["t2"]))
        #expect(
            model.toast?.row(in: .chinese)
                == .finished(tone: .done, chip: "已完成", text: "2 个任务：查询、查询"))
        #expect(cues == [.done])
        #expect(!model.busy)
    }

    @Test func resultChosenAfterArchivalShowsItsSummaryWithoutRestoringTheTask() {
        let model = model()
        var result = task("t1", .done)
        result.resultMode = .pending
        model.apply(.task(result))
        model.apply(.taskArchived(result))
        model.apply(.tasksCleared(ids: [result.id]))
        result.resultMode = .text
        result.summary = "结果已整理"
        model.apply(.taskArchived(result))
        model.apply(.cue(.done, taskId: result.id))
        #expect(model.toast?.row(in: .chinese) == .finished(tone: .done, chip: "调研", text: "结果已整理"))
        #expect(model.tasks.isEmpty && !model.busy)
    }
}
