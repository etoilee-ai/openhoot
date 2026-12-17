import SwiftUI
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootPresentation
@testable import OpenHootViews

/// The detail sheet opened from the island while tasks keep arriving (#76).
@Suite @MainActor
struct ActivityOverlayDetailTests {
    private func model(voice: VoiceSessionModel? = nil) -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900, screenWidth: 1440), voice: voice)
    }

    private func task(_ id: String, seq: Int, _ status: TaskSnapshot.Status = .running)
        -> TaskSnapshot
    {
        TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .research, title: "任务 \(id)",
            dispatchText: "请求 \(id)", status: status, progress: nil,
            summary: status == .done ? "摘要 \(id)" : nil, detail: nil, startedAt: Double(seq),
            finishedAt: nil)
    }

    /// Hovers the island and clicks it open, as the pointer does.
    private func open(_ model: ActivityOverlayModel) {
        model.pointer(inside: true)
        model.click()
    }

    /// The open island laid out offscreen, so the sheet measures itself.
    private func host(_ model: ActivityOverlayModel) -> (NSWindow, NSHostingView<AnyView>) {
        let view = ActivityOverlayView(model: model, meter: LevelMeter())
            .frame(width: model.layout.width, height: model.geometry.topInset + model.layout.height)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: AnyView(view))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func buttons(in node: AnyObject) -> [(label: String, frame: NSRect)] {
        if node.accessibilityRole?() == .button || node.accessibilityRole?() == .popUpButton
            || node.accessibilityRole?() == .menuButton,
            let frame = node.accessibilityFrame?()
        {
            return [(node.accessibilityLabel?() ?? node.accessibilityTitle?() ?? "", frame)]
        }
        return (node.accessibilityChildren?() ?? []).flatMap { buttons(in: $0 as AnyObject) }
    }

    @Test func onlyTheCollapsedIslandCanExposeTransparentSpaceToTheGestureExecutor() throws {
        let overlay = model()
        let panel = ActivityOverlayPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.overlay = overlay
        let strip = try #require(panel.gestureOccupiedHeight)
        #expect(strip >= overlay.geometry.topInset + overlay.layout.height)
        #expect(strip < overlay.geometry.canvasSize.height)
        panel.reviewing = true
        #expect(panel.gestureOccupiedHeight == nil)
        panel.reviewing = false
        overlay.menuOpen = true
        #expect(panel.gestureOccupiedHeight == nil)
    }

    @Test func externalDisplayDrawsChromeStatusBetweenTheEyesAndTaskRing() throws {
        let model = model()
        model.apply(.task(task("t1", seq: 1)))
        model.setComputerUse(.looking(app: "Google Chrome"))
        #expect(model.presenceLine?.contains("Google Chrome") == true)
        #expect(model.layout.height == 32)

        // The panel always hosts the full canvas; only the crop saved here follows the pill.
        let canvas = model.geometry.canvasSize
        let content = ActivityOverlayView(model: model, meter: LevelMeter())
            .environment(\.forceReduceMotion, true)
            .frame(width: canvas.width, height: canvas.height)
            .frame(width: model.layout.width, height: model.geometry.topInset + model.rowHeight, alignment: .top)
            .clipped()
        // This static crop has a known size and reduced motion. Lay it out once
        // without running unrelated main-loop work or measuring the full canvas.
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0, width: model.layout.width, height: model.geometry.topInset + model.rowHeight),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try withExtendedLifetime(window) {
            try renderPreview("external-island-status", in: host)
        }
        // Only the text can put light ink in the middle of this black row. The eyes and ring
        // sit outside this strip. Counting columns stays independent of font rasterization and scale.
        let middle = (bitmap.pixelsHigh / 3)..<(2 * bitmap.pixelsHigh / 3)
        let columns = (bitmap.pixelsWide / 3)..<(2 * bitmap.pixelsWide / 3)
        let textWidth = columns.filter { x in
            middle.contains { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    return false
                }
                let lowestComponent = min(color.redComponent, color.greenComponent, color.blueComponent)
                return color.alphaComponent > 0.8 && lowestComponent > 0.4
            }
        }.count
        #expect(textWidth > 24, "The Chrome status text must be visible inside the pill")
    }

    @Test func completedConnectorTaskEndsAtItsResultActions() throws {
        let model = model()
        var reminder = TaskSnapshot(
            id: "sample-reminder", seq: 1, origin: .user, kind: .action,
            title: "设置还书提醒", dispatchText: "", status: .done, summary: "已创建提醒事项“归还图书”，时间为周五下午三点。",
            startedAt: 1000, finishedAt: 24000, resultMode: .text)
        reminder.actionReceipts = [.init(connector: .official("reminders"), id: UUID(), state: .succeeded)]
        model.apply(.task(reminder))
        open(model)
        #expect(model.layout.height == NotchGeometry.sheet)

        let (window, host) = host(model)
        // A short result keeps the island short, and its icons end the sheet.
        #expect(model.sheetHeight < NotchGeometry.sheet)
        #expect(model.layout.height == model.sheetHeight)
        let lowestButton = try #require(buttons(in: host).map(\.frame.minY).min())
        let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
        let sheetBottom = bounds.maxY - model.geometry.topInset - model.sheetHeight
        #expect(abs(lowestButton - sheetBottom - 16) <= 1)
        try renderPreview("reminder-task-result", in: host)
    }

    /// Running, the sheet keeps no result area: the latest progress and Cancel under the tab, and no
    /// task folder (owner 2026-12-02, 2026-12-06).
    @Test func runningTaskKeepsTheSheetShort() {
        let model = model()
        var running = task("t1", seq: 1)
        running.progress = "正在查询上海天气"
        model.apply(.task(running))
        open(model)
        let (_, host) = host(model)
        let labels = buttons(in: host).map(\.label)
        #expect(labels.contains("取消任务") || labels.contains("Cancel task"))
        #expect(!labels.contains { $0.contains("文件夹") || $0.contains("folder") })
        #expect(model.sheetHeight < NotchGeometry.sheet / 2)
        #expect(model.layout.height == model.sheetHeight)
    }

    /// With no title line under the tabs, a lone tab's title is not cut at the width tabs share
    /// with each other: it runs up to the collapse button (owner 2026-12-06).
    @Test func aLoneTabsTitleUsesTheRow() throws {
        let model = model()
        var alone = task("t1", seq: 1, .done)
        alone.title = String(repeating: "很长的任务标题", count: 6)
        model.apply(.task(alone))
        open(model)
        let (_, host) = host(model)
        let tab = try #require(buttons(in: host).first { $0.label == alone.title })
        let collapse = try #require(
            buttons(in: host).first { $0.label == "收起" || $0.label == "Collapse" })
        #expect(tab.frame.width > 300, "\(tab.frame)")
        #expect(tab.frame.maxX <= collapse.frame.minX, "\(tab.frame) \(collapse.frame)")
    }

    /// A result has copy, useful and not useful under it; a running task has none of them.
    @Test func resultIconsOnlyUnderAResult() {
        let model = model()
        var done = task("t1", seq: 1, .done)
        done.revision = 1
        model.apply(.task(done))
        open(model)
        let (_, host) = host(model)
        let labels = buttons(in: host).map(\.label)
        for icon in [["复制结果", "Copy result"], ["有用", "Useful"], ["没用", "Not useful"]] {
            #expect(labels.contains { icon.contains($0) }, "\(icon[0]) in \(labels)")
        }
        #expect(!labels.contains { $0.contains("文件夹") || $0.contains("folder") })
        #expect(!labels.contains("取消任务") && !labels.contains("Cancel task"))
    }

    /// A long result scrolls inside the tallest sheet.
    @Test func longResultFillsTheTallestSheet() {
        let model = model()
        var done = task("t1", seq: 1, .done)
        done.detail = (1...40).map { "第 \($0) 行结果" }.joined(separator: "\n\n")
        model.apply(.task(done))
        open(model)
        _ = host(model)
        #expect(model.sheetHeight == NotchGeometry.sheet)
    }

    /// Opening on another task never takes that task's height: the island opens as tall as the
    /// sheet can be until the sheet has measured what it shows now, then fits it (2026-12-04).
    @Test func aSheetOpensAtFullHeightUntilItMeasuresWhatItShows() {
        let model = model()
        model.setConnected(true)
        var short = task("t1", seq: 1, .done)
        short.revision = 1
        short.resultMode = .text
        model.apply(.task(short))
        model.select(task: "t1")
        let (_, host) = host(model)
        #expect(model.sheetHeight < NotchGeometry.sheet)

        var long = task("t2", seq: 2, .done)
        long.revision = 1
        long.resultMode = .text
        long.detail = (1...40).map { "第 \($0) 行结果" }.joined(separator: "\n\n")
        model.apply(.task(long))
        model.apply(.cue(.done, taskId: "t2"))
        #expect(model.showsDetail && model.detailTask?.id == "t2")
        #expect(model.layout.height == NotchGeometry.sheet)
        settle(host)
        #expect(model.layout.height == NotchGeometry.sheet)

        // Back on the short result: full height until it is measured again, then its own height.
        model.select(task: "t1")
        #expect(model.layout.height == NotchGeometry.sheet)
        settle(host)
        #expect(model.sheetHeight < NotchGeometry.sheet)
        #expect(model.layout.height == model.sheetHeight)
    }

    /// Lets the hosted island update and measure itself.
    private func settle(_ host: NSView) {
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        host.layoutSubtreeIfNeeded()
    }

    @Test func openSheetShowsTheTaskThatArrives() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, .done)))
        open(model)
        #expect(model.showsDetail)
        #expect(model.detailTask?.id == "t1")

        model.apply(.task(task("t2", seq: 2)))
        model.apply(.cue(.dispatch, taskId: "t2"))
        #expect(model.showsDetail)
        #expect(model.tasks.map(\.id) == ["t1", "t2"])
        #expect(model.detailTask?.id == "t2")

        // An update to an older task is not an arrival and leaves the sheet where it is.
        model.apply(.task(task("t1", seq: 1, .failed)))
        #expect(model.detailTask?.id == "t2")
    }

    @Test func sheetFallsBackToTheNewestOtherTask() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, .done)))
        model.apply(.task(task("t2", seq: 2)))
        open(model)
        #expect(model.detailTask?.id == "t2")

        model.apply(.tasksCleared(ids: ["t2"]))
        #expect(model.showsDetail)
        #expect(model.detailTask?.id == "t1")
    }

    /// Stopping a capture archives the finished task while a running one stays; whichever was dispatched
    /// first, a result page finishing late re-sends the archived task and clears it in the same turn.
    @Test(arguments: zip([1, 2], [2, 1]))
    func lateUpdateOfAnArchivedTaskLeavesTheSheetAlone(archivedSeq: Int, runningSeq: Int) {
        let model = model()
        let archived = task("archived", seq: archivedSeq, .done)
        model.apply(.task(archived))
        model.apply(.task(task("running", seq: runningSeq)))
        model.apply(.taskArchived(archived))
        model.apply(.tasksCleared(ids: ["archived"]))
        open(model)
        #expect(model.detailTask?.id == "running")

        model.apply(.task(archived))
        model.apply(.cue(.done, taskId: "archived"))
        model.apply(.tasksCleared(ids: ["archived"]))
        #expect(model.detailTask?.id == "running")
        #expect(model.detailActionsReady)
    }

    @Test func pickedTabStaysWhileTasksArrive() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, .done)))
        model.apply(.task(task("t2", seq: 2)))
        open(model)
        #expect(model.detailTask?.id == "t2")

        model.select(task: "t1")
        model.apply(.task(task("t3", seq: 3)))
        #expect(model.tasks.map(\.id) == ["t1", "t2", "t3"])
        #expect(model.detailTask?.id == "t1")

        // Picking the newest tab follows arrivals again.
        model.select(task: "t3")
        model.apply(.task(task("t4", seq: 4)))
        #expect(model.detailTask?.id == "t4")
    }

    @Test func sheetFollowsAgainOnceThePickedTaskLeaves() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, .done)))
        model.apply(.task(task("t2", seq: 2)))
        open(model)
        model.select(task: "t1")

        model.apply(.tasksCleared(ids: ["t1"]))
        #expect(model.detailTask?.id == "t2")
        #expect(!model.detailActionsReady)
        model.apply(.task(task("t3", seq: 3)))
        #expect(model.detailTask?.id == "t3")
    }

    @Test func reopeningFollowsArrivalsAfterAPickedTab() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, .done)))
        model.apply(.task(task("t2", seq: 2)))
        open(model)
        model.select(task: "t1")
        model.closeDetail()

        model.click()
        #expect(model.detailTask?.id == "t2")
        model.apply(.task(task("t3", seq: 3)))
        #expect(model.detailTask?.id == "t3")
    }

    // MARK: Hover

    /// Top center of the external screen, where hovering can reopen recent tasks.
    private let topEdge = CGPoint(x: 720, y: 899)

    /// Moves the pointer as the overlay controller reports it.
    private func move(_ model: ActivityOverlayModel, to point: CGPoint) {
        model.pointer(inside: model.contains(point) || model.canRevealAtTopEdge(point))
        model.pointer(at: point)
    }

    /// Long enough for the hover timer to have fired: for checks that the sheet stays closed.
    private func settle() async throws {
        try await Task.sleep(for: .seconds(ActivityOverlayModel.hoverOpenDelay + 0.25))
    }

    @Test func hoveringTheIslandOpensTheWholeSheetAtOnce() {
        let model = model()
        model.apply(.task(task("t1", seq: 1, .done)))
        move(model, to: topEdge)
        // No one-line overview first: the sheet itself.
        #expect(model.showsDetail)
        #expect(!model.showsRows)
        #expect(model.detailTask?.id == "t1")
    }

    @Test func hoveringAnIdleExternalDisplayLeavesThePillHidden() {
        let model = model()
        move(model, to: topEdge)
        #expect(!model.showsIsland)
        #expect(!model.pointerInside)
    }
}

extension ActivityOverlayDetailTests {
    private func voice(_ id: String = "v", revision: Int = 1, reply: String? = nil) -> TaskSnapshot {
        var item = task(id, seq: 100 + revision, reply == nil ? .running : .done)
        item.session = .init(executor: "openhoot", id: "room")
        item.title = "A spoken request"
        item.revision = revision
        item.summary = reply
        item.detail = reply
        item.resultMode = reply == nil ? nil : .text
        return item
    }

    @Test(arguments: [true, false])
    func liveVoiceUsesOneStableIndicatorThroughActionsAndCorrections(notched: Bool) throws {
        let session = VoiceSessionModel()
        let capture = DictationModel()
        let model = model(voice: session)
        model.geometry.hasNotch = notched
        session.beginCapture(in: capture)
        let initial = model.layout
        #expect(model.showsIsland && model.presence == .screen && !model.showsVoiceWaveform)
        #expect(!capture.showsBar && !model.showsGlance)
        var live = VoiceSessionState(id: try #require(session.id), captureID: session.captureID)
        live.taskID = "v"
        live.working = true
        var state = CoreState.initial
        state.capture = .on
        state.voiceSession = live
        #expect(session.accept(live))
        model.apply(.state(state))
        var active = voice()
        active.progress = "Checking the current page"
        model.apply(.task(active))
        model.setComputerUse(.looking(app: "Chrome"))
        #expect(model.presence == .screen && model.presenceLine == nil && !model.showsGlance)
        #expect(model.layout == initial)
        model.setComputerUse(.acting(app: "Browser"))
        model.pointer(inside: true)
        #expect(!model.open && !model.showsDetail && !model.showsChevron)
        #expect(model.presence == .screen && model.voiceIndicator == .watching)
        #expect(model.presenceLine == nil && !model.showsGlance && model.ringTasks.isEmpty)
        model.voiceThinking = true
        #expect(model.voiceIndicator == .thinking && model.layout == initial)
        live.speaking = true
        #expect(session.accept(live))
        #expect(model.showsVoiceWaveform && model.layout == initial)
        live.speaking = false
        #expect(session.accept(live))
        #expect(model.voiceIndicator == .thinking)
        model.voiceThinking = false
        #expect(model.voiceIndicator == .watching)
        model.setComputerUse(nil)
        model.watchScreen(false)
        #expect(model.presence == .screen && !model.showsVoiceWaveform && model.layout == initial)
        live.speaking = true
        #expect(session.accept(live))
        session.mute()
        capture.begin(.input)
        #expect(!model.showsVoiceWaveform && capture.showsBar)
        session.beginCapture(in: capture)
        #expect(!session.accept(live))
        #expect(!model.showsVoiceWaveform && !capture.showsBar)
        session.close()
        #expect(model.presence == nil && !model.voiceActive)
    }

    @Test(arguments: [true, false])
    func voiceCaptionTracksOnlyTheCurrentUtterance(notched: Bool) throws {
        let session = VoiceSessionModel()
        let capture = DictationModel()
        let model = model(voice: session)
        model.geometry.hasNotch = notched
        session.beginCapture(in: capture)
        let mic = try #require(session.captureID)
        var live = VoiceSessionState(id: try #require(session.id), captureID: mic)
        live.speaking = true
        model.setComputerUse(.acting(app: "Browser"))
        let compact = model.layout

        capture.heardTaskDraft(.init(text: "Draw a ", unconfirmed: "circle", id: mic))
        #expect(model.voiceCaption == nil)
        #expect(session.accept(live))
        #expect(model.voiceCaption == "Draw a circle")
        #expect(model.showsGlance && !model.open && model.showsVoiceWaveform && !capture.showsBar)
        #expect(model.layout.width == model.geometry.compactWidth)
        #expect(model.layout.height == compact.height + (notched ? NotchGeometry.glanceLine : 0))
        let below = CGPoint(
            x: model.geometry.centerX, y: model.geometry.topY - model.geometry.topInset - model.rowHeight - 4)
        #expect(!model.contains(below))
        let captionLayout = model.layout
        capture.heardTaskDraft(.init(text: "Draw a ", unconfirmed: "square", id: mic))
        capture.heardTaskDraft(.init(text: "Stale", id: "old"))
        #expect(model.voiceCaption == "Draw a square" && model.layout == captionLayout)
        let (window, view) = host(model)
        defer { window.orderOut(nil) }
        #expect(accessibilityNode("island.voiceWaveform", in: view) != nil)
        #expect(accessibilityNode("island.voiceCaption", in: view) != nil)

        live.speaking = false
        #expect(session.accept(live))
        #expect(model.voiceCaption == nil && !model.showsGlance && model.layout == compact)
        #expect(!model.showsVoiceWaveform && model.presence == .screen)
        live.speaking = true
        #expect(session.accept(live))
        #expect(model.showsVoiceWaveform && model.voiceCaption == nil)
        capture.heardTaskDraft(.init(text: "", unconfirmed: "Change it", id: mic))
        #expect(model.voiceCaption == "Change it")
        session.close()
        #expect(model.voiceCaption == nil && !model.showsVoiceWaveform)
    }

    @Test func voiceIslandKeepsOldRecordsInTasksWithoutTabsOrQueuedDispatches() throws {
        let model = model()
        model.setConnected(true)
        model.setCapturing(true)
        model.apply(.taskArchived(task("old", seq: 1, .done)))
        model.apply(.taskArchived(voice("previous", reply: "Earlier reply")))
        #expect(model.islandTasks.map(\.id) == ["previous"])
        var state = CoreState.initial
        state.capture = .on
        state.voiceSession = .init(id: "room", captureID: "mic")
        model.apply(.state(state))
        #expect(model.islandTasks.isEmpty && model.glance == nil)
        var sounds: [Cue] = []
        model.onCue = { sounds.append($0) }
        var turn = voice()
        model.apply(.task(turn))
        model.apply(.cue(.dispatch, taskId: turn.id))
        #expect(sounds.isEmpty && model.toast == nil && model.queue.isEmpty)
        state.voiceSession?.taskID = turn.id
        state.voiceSession?.revision = 1
        model.apply(.state(state))
        #expect(model.glance == nil)
        #expect(model.allTasks.count == 3)
        #expect(model.islandTasks.map(\.id) == ["v"])
        turn.progress = "Looking"
        model.apply(.task(turn))
        #expect(!model.showsDetail && model.showsGlance)
        turn.progress = "Looking in Calendar for the next free hour."
        model.apply(.task(turn))
        #expect(model.glance?.text == turn.progress)
        #expect(!model.open && model.showsGlance)
        let (window, host) = host(model)
        defer { window.orderOut(nil) }
        #expect(!model.showsDetail && !model.showsRows)
        #expect(!buttons(in: host).map(\.label).contains(turn.title))
        try renderPreview("voice-island-progress", in: host)
        turn.progress = "Found two slots."
        model.apply(.task(turn))
        #expect(!model.showsDetail)
        #expect(model.glance?.text == turn.progress)
        let answer = voice(reply: "There are two free slots.")
        model.apply(.task(answer))
        model.apply(.cue(.done, taskId: answer.id))
        #expect(model.showsDetail && model.voiceDetail?.resultText == answer.summary)
        #expect(!ActivityOverlayModel.canOpenSession(answer))
        #expect(sounds == [.done])
        var next = voice(revision: 2)
        model.apply(.task(next))
        model.apply(.cue(.dispatch, taskId: next.id))
        #expect(model.toast == nil && model.queue.isEmpty && model.resultOnShow == nil)
        next.progress = "Checking the afternoon."
        model.apply(.task(next))
        #expect(!model.showsDetail && model.showsGlance)
        #expect(model.glance?.text == next.progress)
        let second = voice(revision: 2, reply: "You are free at 3 PM.")
        model.apply(.task(second))
        model.apply(.cue(.done, taskId: second.id))
        #expect(model.voiceDetail?.resultText == second.summary)
        #expect(model.queue.isEmpty && model.showsDetail)
        #expect(sounds == [.done, .done])
        model.apply(.state(.initial))
        model.apply(.taskArchived(second))
        model.apply(.tasksCleared(ids: [second.id]))
        #expect(model.islandTasks.map(\.id) == ["v"])
        #expect(model.allTasks.count == 3)
    }

    @Test func waitingForInputStaysCompactOnHoverAndYieldsToReview() {
        let model = model()
        var state = CoreState.initial
        state.voiceSession = .init(id: "room", captureID: "mic")
        state.voiceSession?.taskID = "v"
        model.apply(.state(state))
        var turn = voice()
        turn.progress = "Opening the next page"
        model.apply(.task(turn))
        model.setComputerUse(.waiting)
        open(model)
        #expect(model.showsInputWait && model.showsGlance && !model.showsDetail)
        #expect(model.layout.height == model.rowHeight)
        model.connectorReviewHeight = 150
        #expect(!model.showsInputWait && model.confirmingConnectorAction && model.open)
        model.connectorReviewHeight = nil
        #expect(model.showsInputWait)
        model.setComputerUse(.acting(app: "Browser"))
        #expect(!model.showsInputWait && model.glance?.text == turn.progress)
    }

    @Test func voiceCancellationRetiresProgressWithoutHidingTheNextReply() {
        let model = model()
        var state = CoreState.initial
        state.voiceSession = .init(id: "room", captureID: "mic")
        state.voiceSession?.taskID = "v"
        model.apply(.state(state))
        var turn = voice()
        turn.progress = "Preparing the draft."
        model.apply(.task(turn))
        #expect(!model.showsDetail && model.showsGlance)
        model.connectorReviewHeight = 150
        turn.status = .cancelled
        model.apply(.task(turn))
        #expect(model.confirmingConnectorAction && !model.showsDetail)
        model.connectorReviewHeight = nil
        #expect(!model.showsDetail && model.glance == nil && model.toast == nil)
        #expect(model.core.voiceSession?.captureID == "mic")
        var next = voice(revision: 2)
        next.progress = "Looking for a different draft."
        model.apply(.task(next))
        #expect(!model.showsDetail && model.glance?.text == next.progress)
        next.status = .failed
        next.summary = "The window changed."
        model.apply(.task(next))
        model.apply(.cue(.failed, taskId: next.id))
        #expect(!model.showsDetail && model.showsGlance && model.voiceFailureLine == next.summary)
    }

    @Test func voiceFailureUsesAmberWithoutChangingTheOutcomeOrOtherTasks() throws {
        let overlay = model()
        var state = CoreState.initial
        state.voiceSession = .init(id: "room", captureID: "mic")
        state.voiceSession?.taskID = "v"
        overlay.apply(.state(state))
        var turn = voice()
        let before = TaskRing.latest([turn])
        turn.status = .failed
        turn.summary = "The original window is unavailable."
        overlay.apply(.task(turn))
        overlay.apply(.cue(.failed, taskId: turn.id))
        #expect(overlay.voiceFailureLine == turn.summary)
        #expect(overlay.islandTasks.first?.status == .failed)
        guard case .finished(let tone, _, let text) = overlay.rows.first else {
            Issue.record("Expected the voice outcome in the island row")
            return
        }
        #expect(tone == .running && text == turn.summary)
        let after = TaskRing.latest([turn])
        #expect(after.first?.status == .failed && after.first?.tone == .running)
        #expect(TaskRing.reaction(from: before, to: after) == nil)

        let other = task("another", seq: 30, .failed)
        #expect(other.islandFailureTone(voiceTaskID: "v") == .failed)
        turn.session = nil
        let mixed = TaskRing.latest([turn, other], voiceTaskID: "v")
        #expect(mixed.map(\.tone) == [.running, .failed])
        #expect(mixed.map(\.status) == [.failed, .failed])
        #expect(TaskRing.latest([turn]).first?.tone == .failed)
    }

    @Test func voiceReplyAppearsAsSoonAsTheAnsweredReviewYieldsTheIsland() {
        let model = model()
        var state = CoreState.initial
        state.voiceSession = .init(id: "room", captureID: "mic")
        state.voiceSession?.taskID = "v"
        model.apply(.state(state))
        model.connectorReviewHeight = 150
        let task = voice(reply: "I opened the chosen window.")
        model.apply(.task(task))
        model.apply(.cue(.done, taskId: task.id))
        #expect(model.toast == nil && model.queue.count == 1)
        model.connectorReviewHeight = nil
        #expect(model.showsDetail && model.queue.isEmpty)
        #expect(model.voiceDetail?.resultText == task.summary)
        #expect(model.resultOnShow == task.id)
    }

    @Test func liveVoiceSheetGrowsToItsLimitAndShrinksAgainInTheSameSession() throws {
        let session = VoiceSessionModel()
        let capture = DictationModel()
        let overlay = model(voice: session)
        session.beginCapture(in: capture)
        var live = VoiceSessionState(id: try #require(session.id), captureID: session.captureID)
        live.taskID = "v"
        #expect(session.accept(live))
        var state = CoreState.initial
        state.capture = .on
        state.voiceSession = live
        overlay.apply(.state(state))
        let canvas = overlay.geometry.canvasSize
        let host = NSHostingView(
            rootView: ActivityOverlayView(model: overlay, meter: LevelMeter())
                .frame(width: canvas.width, height: canvas.height, alignment: .top))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: canvas), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil) }

        func show(_ revision: Int, paragraphs: Int) -> CGFloat {
            let text = Array(repeating: "Ready.", count: paragraphs).joined(separator: "\n\n")
            overlay.apply(.task(voice(revision: revision, reply: text)))
            overlay.apply(.cue(.done, taskId: "v"))
            host.layoutSubtreeIfNeeded()
            return overlay.layout.height - overlay.headerHeight
        }
        let short = show(1, paragraphs: 1)
        let medium = show(2, paragraphs: 3)
        let long = show(3, paragraphs: 24)
        let last = show(4, paragraphs: 1)
        #expect(short > 0 && short < medium)
        #expect(medium < long && long == NotchGeometry.sheet)
        #expect(last == short)
    }

    @Test func voiceReplyRetainsTheFirstLineAndNeverShowsTaskTabs() throws {
        let model = model()
        var answer = voice(reply: "Your draft is ready.")
        answer.detail = "I left it open for you to review."
        model.apply(.taskArchived(task("old", seq: 1, .done)))
        model.apply(.task(answer))
        model.apply(.cue(.done, taskId: answer.id))
        #expect(model.voiceDetail?.resultText == "Your draft is ready.\n\nI left it open for you to review.")
        let (window, view) = host(model)
        defer { window.orderOut(nil) }
        let labels = buttons(in: view).map(\.label)
        #expect(!labels.contains(answer.title))
        #expect(!labels.contains("任务 old"))
        #expect(labels.isEmpty)
        #expect(model.sheetHeight < NotchGeometry.sheet)
        try renderPreview("voice-island-result", in: view)
    }

    @Test(arguments: [false, true])
    func voiceCardShowsListeningAndTheCurrentReplyWhileTheSameCaptureStaysOpen(confirmation: Bool) async throws {
        let session = VoiceSessionModel()
        let capture = DictationModel()
        session.beginCapture(in: capture)
        var live = VoiceSessionState(id: try #require(session.id), captureID: session.captureID)
        #expect(session.accept(live))
        let model = model(voice: session)
        model.geometry.hasNotch = confirmation
        let queue = ConnectorActionQueue()
        let call = Task { () -> String? in
            if confirmation {
                let answer = await queue.confirm(
                    .init(title: "Send", detail: "Send the project update to the design team?"),
                    connector: .official("computer-use"))
                guard case .reply(let text) = answer else { return nil }
                return text
            }
            return await queue.ask(
                .init(
                    kind: .question, text: "Which project should I open?", options: ["Desktop", "Website"],
                    freeAnswer: true),
                connector: .official("computer-use"))
        }
        for _ in 0..<100 where queue.review == nil { await Task.yield() }
        defer { queue.dismiss() }
        let card = try #require(queue.review)
        queue.setIslandVisible(true)
        queue.appeared(card.id)
        queue.replyState = .listening
        model.connectorReviewHeight = card.content.height
        #expect(model.headerHeight == model.rowHeight)
        #expect(model.layout.height == model.rowHeight + card.content.height)
        let view = ActivityOverlayView(model: model, meter: LevelMeter(), actions: queue)
            .frame(width: model.layout.width, height: model.geometry.topInset + model.layout.height)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        #expect((model.connectorReviewHeight ?? NotchGeometry.sheet) < 150)
        #expect(accessibilityNode("island.collapse", in: host) == nil)
        #expect(accessibilityNode("island.voiceWatching", in: host) != nil)
        #expect(buttons(in: host).map(\.label).contains(confirmation ? "Send" : "Website"))
        #expect(accessibilityNode("island.spokenReply", in: host) == nil)
        #expect(accessibilityNode("island.voiceWaveform", in: host) == nil)
        try renderPreview(confirmation ? "voice-island-confirm" : "voice-island-ask", in: host)
        let tail = confirmation ? "shorter draft" : "desktop project"
        live.replyCardID = UUID()
        live.speaking = true
        #expect(session.accept(live))
        capture.heardTaskDraft(.init(text: "Use the ", unconfirmed: tail, id: session.captureID))
        #expect(model.voiceCaption == nil)
        queue.replyState = .hearing("Use the ", tentative: tail)
        try await waitForLayout(in: host, timeout: .milliseconds(400)) {
            accessibilityNode("island.voiceWaveform", in: host) != nil
        }
        #expect(accessibilityNode("island.spokenReply", in: host) == nil)
        #expect(accessibilityNode("island.voiceCaption", in: host) != nil)
        #expect(!capture.showsBar)
        try renderPreview(confirmation ? "voice-island-confirm-hearing" : "voice-island-hearing", in: host)
        queue.handle(confirmation ? .answer : .confirm, heard: "Use the " + tail, for: card.id)
        let result = await call.value
        #expect(result == "Use the " + tail, "A clarification or revision cannot authorize the action")
    }
}
