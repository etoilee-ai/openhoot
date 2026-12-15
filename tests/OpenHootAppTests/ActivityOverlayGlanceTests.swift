import CoreGraphics
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// The closed island's line under the notch while a task is in progress (#230).
@Suite @MainActor
struct ActivityOverlayGlanceTests {
    private func model(hold: Double = 4) -> ActivityOverlayModel {
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: true, notchWidth: 185, rowHeight: 32, topInset: 0, centerX: 864,
                topY: 1117, screenWidth: 1728))
        model.glanceHold = hold
        return model
    }

    private func task(
        _ id: String, seq: Int, _ status: TaskSnapshot.Status = .running, progress: String? = nil,
        resultMode: TaskSnapshot.ResultMode? = nil
    ) -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .research, title: "任务 \(id)",
            dispatchText: "请求 \(id)", status: status, progress: progress,
            summary: status == .done ? "摘要 \(id)" : nil, detail: nil, startedAt: Double(seq),
            finishedAt: nil, resultMode: resultMode)
    }

    @Test func closedIslandKeepsItsWidthAndAddsOneLineWhileATaskRuns() {
        let model = model()
        let idle = model.layout
        model.apply(.task(task("t1", seq: 1)))
        #expect(model.glance == Glance(taskID: "t1", stage: .executing, text: "任务 t1"))
        #expect(model.showsGlance && !model.open && !model.showsRows)
        let layout = model.layout
        #expect(layout.width == model.geometry.compactWidth)
        #expect(layout.height == idle.height + NotchGeometry.glanceLine)
    }

    @Test func pointerPassesThroughTheLineToTheWindowBelow() {
        let model = model()
        model.apply(.task(task("t1", seq: 1)))
        #expect(model.showsGlance)
        // Screen coordinates: the notch row spans 32 pt down from the top at 1117, the line 24 more.
        let onLine = CGPoint(x: 864, y: 1117 - 32 - NotchGeometry.glanceLine / 2)
        let onRow = CGPoint(x: 864, y: 1117 - 16)
        #expect(!model.contains(onLine), "Window controls under the line keep the pointer")
        #expect(model.contains(onRow), "The row level with the notch still opens the island")

        // Once open, the whole island holds the pointer, so moving down onto the overview keeps it.
        model.pointer(inside: true)
        #expect(!model.showsGlance && model.contains(onLine))
    }

    /// A capturing, connected island; `wake` sets the core's listening interval.
    private func capturing(_ model: ActivityOverlayModel, wake: String? = nil) {
        model.setCapturing(true)
        model.setConnected(true)
        var state = CoreState.initial
        state.capture = .on
        state.wakeID = wake
        model.apply(.state(state))
    }

    private func said(_ text: String, final: Bool = false) -> CoreMessage {
        .transcript(Transcript(text: text, speaker: "1", final: final, at: 0))
    }

    /// Speaking shows in the capsule at the bottom of the screen; the island shows tasks only.
    @Test func speakingLeavesTheIslandAsItIs() {
        let model = model(hold: 60)
        model.setConnected(true)
        model.apply(.task(task("t1", seq: 1, progress: "正在读取提交记录")))
        let ordinary = model.layout
        capturing(model, wake: "w1")
        model.apply(said("帮我查一下上周的工作量。", final: true))
        #expect(model.listening, "The core still listens; only the island stays as it was")
        #expect(model.layout == ordinary)
        #expect(model.glance?.text == "正在读取提交记录")

        // Opened, it tells of the task, not of what is being said.
        model.pointer(inside: true)
        #expect(!model.rows.contains { if case .transcript = $0 { true } else { false } })
    }

    @Test func withoutTasksTheIslandStaysInTheNotchWhileListening() {
        let model = model()
        let idle = model.layout
        capturing(model, wake: "w1")
        model.apply(said("帮我查一下"))
        #expect(!model.busy && !model.showsGlance)
        #expect(model.layout == idle)
        capturing(model, wake: nil)
        #expect(model.layout == idle)
    }

    @Test func progressComesBeforeTheTitleAndTheNewestTaskInProgressIsTold() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, progress: "正在读取 6 位同学的提交记录")))
        #expect(model.glance?.text == "正在读取 6 位同学的提交记录")

        model.apply(.task(task("t2", seq: 2)))
        #expect(model.glance == Glance(taskID: "t2", stage: .executing, text: "任务 t2"))

        // The newest one ends with its text result: the line goes back to the one still running.
        model.apply(.task(task("t2", seq: 2, .done, resultMode: .text)))
        #expect(model.glance?.taskID == "t1")
        #expect(model.glance?.text == "正在读取 6 位同学的提交记录")

        model.apply(.task(task("t1", seq: 1, .cancelled)))
        #expect(model.glance == nil && !model.showsGlance)
        #expect(model.layout.height == model.rowHeight)
    }

    @Test func endsAndStagesAreNewsAndNeverWait() {
        let model = model(hold: 60)
        model.apply(.task(task("t1", seq: 1, progress: "第一步")))
        model.apply(.task(task("t1", seq: 1, progress: "第二步")))
        #expect(model.glance?.text == "第一步")

        // The executor finished: the core is choosing how to show the result, at once.
        model.apply(.task(task("t1", seq: 1, .done, resultMode: .pending)))
        #expect(model.glance == Glance(taskID: "t1", stage: .preparing, text: "任务 t1"))
        #expect(model.glance?.line(in: .chinese) == "正在整理结果：任务 t1")
        #expect(model.glance?.line(in: .english) == "Preparing result: 任务 t1")

        model.apply(.task(task("t1", seq: 1, .done, resultMode: .generativeUI)))
        #expect(model.glance == nil, "A page is not loading until the App starts one")
        model.resultPhases = ["t1": .running]
        #expect(model.glance == Glance(taskID: "t1", stage: .loading, text: "任务 t1"))
        #expect(model.glance?.line(in: .chinese) == "正在加载已保存的页面：任务 t1")
        #expect(model.glance?.line(in: .english) == "Loading saved page: 任务 t1")

        model.resultPhases = ["t1": .done]
        #expect(model.glance == nil && !model.showsGlance)

        // Worked on again, the task is executing whatever its old page did.
        model.apply(.task(task("t1", seq: 1, progress: "修改中")))
        #expect(model.glance == Glance(taskID: "t1", stage: .executing, text: "修改中"))

        model.apply(.task(task("t1", seq: 1, .failed)))
        #expect(model.glance == nil)
    }

    @Test func clearedTasksLeaveNoLineBehind() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, progress: "第一步")))
        #expect(model.glance != nil)
        model.apply(.tasksCleared(ids: ["t1"]))
        #expect(model.glance == nil && !model.showsGlance)
    }
}
