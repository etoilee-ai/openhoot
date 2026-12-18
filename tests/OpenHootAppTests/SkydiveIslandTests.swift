import AppKit
import OpenHootContracts
import SwiftUI
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct SkydiveIslandTests {
    @Test func liveSpeechGivesWayToEachModelToolAndResult() async throws {
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: true, notchWidth: 184, rowHeight: 32, topInset: 0, centerX: 680, topY: 900, screenWidth: 1360)
        )
        let state = model.skydive
        state.phase = .listening
        let host = NSHostingView(
            rootView: ActivityOverlayView(model: model, meter: LevelMeter())
                .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: model.geometry.canvasSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func expectLine(_ text: String, task: String? = nil) async throws {
            func caption() -> String? { accessibilityNode("skydive.overlay.caption", in: host)?.accessibilityLabel?() }
            func title() -> String? { accessibilityNode("skydive.overlay.task", in: host)?.accessibilityLabel?() }
            try await waitForLayout(in: host, timeout: .milliseconds(150)) {
                caption() == text && title() == task
            }
            #expect(caption() == text)
            #expect(title() == task)
        }
        state.showResult("Previous failure", failed: true)
        state.transcribing("Read")
        try await expectLine("Read")
        state.transcribing("Read this page")
        try await expectLine("Read this page")
        #expect(!state.resultFailed && state.detail == nil)
        state.chat.recognized("Read this page")
        state.resetStatus()
        state.phase = .understanding
        state.associateSpeech("Read this page")
        state.showInference("GPT-6.1 Terra")
        try await expectLine(L10n.text("正在判断下一步", "Planning the next step"), task: "Read this page")
        let runningLayout = model.layout
        let call = UUID()
        state.showAction(.init(target: "desktop_find"), call: call)
        try await expectLine(L10n.text("正在查找控件", "Finding controls"), task: "Read this page")
        state.showTool("desktop_get", call: call)
        try await expectLine(L10n.text("正在查看控件", "Checking a control"), task: "Read this page")
        state.showProgress("Locating the main section")
        state.showPointerAction(.key)
        try await expectLine("Locating the main section", task: "Read this page")
        state.endCall(call)
        state.showInference("GPT-6.1 Terra")
        try await expectLine(L10n.text("正在判断下一步", "Planning the next step"), task: "Read this page")
        state.thinking("Checking the list")
        try await expectLine("Checking the list", task: "Read this page")
        state.transcribing("And count")
        try await expectLine("Checking the list", task: "And count")
        state.thinking("Counting visible items")
        try await expectLine("Counting visible items", task: "And count")
        #expect(model.layout == runningLayout)
        state.transcribing("")
        try await expectLine("Counting visible items", task: "Read this page")
        state.responding("Three")
        try await expectLine("Three", task: "Read this page")
        state.responding("Three items")
        try await expectLine("Three items", task: "Read this page")
        state.chat.reply("Three items found")
        state.phase = .listening
        state.showResult("Three items found")
        try await expectLine("Three items found", task: "Read this page")
        #expect(model.layout == runningLayout)
        state.transcribing("Next")
        try await expectLine("Next")
        #expect(model.layout.height < runningLayout.height)
        state.transcribing("")
        try await expectLine(state.phase.title)
        #expect(!window.isVisible)
    }

    @Test func nativeTurnResumesAfterEachHostCallWithoutAddingInferenceRows() throws {
        let state = SkydivePresentation()
        let turn = SkydiveLiveTurn(chat: state.chat)
        let model = "GPT-6.1 Terra"
        state.phase = .understanding
        state.showInference(model)
        turn.begin(model)
        let calls = [
            ("desktop_find", L10n.text("正在查找控件", "Finding controls")),
            ("desktop_click", L10n.text("正在点按", "Clicking")),
            ("desktop_snapshot", L10n.text("正在查看窗口", "Checking windows")),
        ]
        for (name, label) in calls {
            let call = UUID()
            turn.begin(name)
            state.showAction(.init(target: name), call: call)
            let duration = try #require(state.chat.entries.first?.milliseconds)
            #expect(state.line == label)
            state.endCall(call)
            turn.completeAction(.verified("Private tool result"))
            #expect(state.phase == .codex && state.activeCall == nil && state.actionLabel == nil)
            #expect(state.line == L10n.text("正在判断下一步", "Planning the next step"))
            #expect(state.chat.entries.first?.milliseconds == duration)
        }
        #expect(state.chat.entries.map(\.text) == [model] + calls.map { $0.0 })
        state.responding("Finished")
        #expect(state.line == "Finished")
        turn.finish("Finished checking")
        state.phase = .listening
        state.showResult("Finished checking")
        #expect(state.line == "Finished checking" && state.chat.entries.count == calls.count + 2)
    }

    @Test func desktopReceiptRestoresCodexAndGivesWayToNewProgress() throws {
        let state = SkydivePresentation()
        let turn = SkydiveLiveTurn(chat: state.chat)
        state.phase = .understanding
        state.showInference("GPT-6.1 Terra")
        let call = UUID()
        turn.begin("desktop_click")
        state.showAction(.init(target: "desktop_click"), call: call)
        state.transcribing("Next")
        let receipt = try #require(turn.completeAction(.delivered("Private output")))
        state.endCall(call, receipt: receipt)
        let result = L10n.text("点按 · 已下发，效果待核实", "Click · Sent, effect unverified")
        #expect(state.phase == .codex && state.activeCall == nil)
        #expect(state.line == "Next" && state.activityLine == result)
        state.transcribing("")
        #expect(state.line == result)
        state.thinking("Two more rows appeared")
        state.endCall(call, receipt: receipt)
        #expect(state.line == "Two more rows appeared")
        state.thinking("")
        #expect(state.line == result)
    }

    @Test func overlappingNativeAndDesktopToolsShowOnlyTheLastFinishedReceipt() throws {
        let state = SkydivePresentation()
        let turn = SkydiveLiveTurn(chat: state.chat)
        state.phase = .understanding
        state.showInference("GPT-6.1 Terra")
        let search = UUID()
        turn.update(.init(id: search, tool: .search, state: .started))
        state.showNativeTool(turn.activeNativeTool)
        let call = UUID()
        turn.begin("desktop_find")
        state.showAction(.init(target: "desktop_find"), call: call)
        let desktop = try #require(turn.completeAction(.verified("Private controls")))
        state.endCall(call, nativeTool: turn.activeNativeTool, receipt: desktop)
        #expect(state.line == L10n.text("正在搜索网页", "Searching the web"))
        let receipt = try #require(turn.update(.init(id: search, tool: .search, state: .returned)))
        state.showNativeTool(turn.activeNativeTool, receipt: receipt)
        #expect(state.line == L10n.text("网页搜索 · 已返回", "Web search · Returned"))
        state.responding("Here is the result")
        #expect(state.line == "Here is the result")
        state.phase = .off
        #expect(state.line == nil)
    }

    @Test func publicGoalsSpanActionsButYieldToCorrectionsAndFailures() {
        let state = SkydivePresentation()
        let turn = SkydiveLiveTurn(chat: state.chat)
        state.phase = .understanding
        state.associateSpeech("Check the document")
        state.showInference("Model")
        state.showProgress("Finding the missing section")
        let call = UUID()
        turn.begin("desktop_press")
        state.showAction(.init(target: "desktop_press"), call: call)
        state.showPointerAction(.key)
        #expect(state.islandTask == "Check the document")
        #expect(SkydiveStatusLine.current(state, belowTask: true)?.source == .progress)
        #expect(state.activityLine == "Finding the missing section")
        state.endCall(call, receipt: turn.completeAction(.delivered("Private output")))
        #expect(state.activityLine == "Finding the missing section")
        state.showProgress("Comparing the headings")
        state.showPlanProgress(.step(number: 2, operation: "desktop_find"))
        #expect(state.activityLine == L10n.text("第 2 步", "Step 2") + " · Comparing the headings")
        state.showPlanProgress(.finished(failed: false))
        #expect(state.stage == nil)
        state.showProgress("Checking the final page")
        state.associateSpeech("Only check the title")
        #expect(state.stage == nil && state.islandTask == "Only check the title")
        state.showProgress("Locating the title")
        let next = UUID()
        turn.begin("desktop_click")
        state.showAction(.init(target: "desktop_click"), call: next)
        state.endCall(next, receipt: turn.completeAction(.uncertain("Private failure")))
        #expect(state.stage == nil)
        #expect(state.activityLine == L10n.text("点按 · 送达情况未知", "Click · Delivery unknown"))
        state.phase = .listening
        state.showProgress("Late update")
        #expect(state.stage == nil)
        #expect(state.chat.entries.map(\.text) == ["desktop_press", "desktop_click"])
    }

    @Test func staleStageYieldsToTheLiveGestureAndHandoffRevealsItsReceipt() async throws {
        let state = SkydivePresentation()
        let turn = SkydiveLiveTurn(chat: state.chat)
        state.phase = .understanding
        state.associateSpeech("Review the entire document")
        state.showInference("Model")
        state.showProgress("Locate the next heading", for: .zero)
        let call = UUID()
        turn.begin(SkydiveKeyHold.name)
        state.showAction(.init(target: SkydiveKeyHold.name), call: call)
        state.showPointerAction(.key)
        try await eventually("the stale stage to retire") { state.stage == nil }
        #expect(state.activityLine == L10n.text("正在按住方向键", "Holding arrow keys"))
        state.showProgress("Check the next page")
        state.endCall(call, receipt: turn.completeAction(.delivered("Private output")))
        #expect(state.stage == "Check the next page")
        state.showProgress("")
        #expect(state.stage == nil)
        #expect(state.activityLine == L10n.text("已松开方向键，效果待核实", "Arrow keys released · Effect unverified"))
        #expect(state.islandTask == "Review the entire document")
        #expect(SkydiveStatusLine.current(state, belowTask: true)?.source == .status)
    }

    @Test func renewedStageOwnsItsExpiryAndDoesNotReplaceTheTask() async throws {
        let state = SkydivePresentation()
        state.phase = .understanding
        state.associateSpeech("Inspect the results")
        state.showInference("Model")
        state.showProgress("Old stage", for: .zero)
        state.showProgress("Compare revisions")
        try await Task.sleep(for: .milliseconds(5))
        #expect(state.islandTask == "Inspect the results")
        #expect(state.stage == "Compare revisions")
        state.showProgress("")
        #expect(state.activityLine == L10n.text("正在判断下一步", "Planning the next step"))
        #expect(state.chat.entries.isEmpty)
    }

    @Test func phaseLabelsAndTaskEchoesDoNotDisplaceSpecificProgressOrAReceipt() async throws {
        let state = SkydivePresentation()
        let turn = SkydiveLiveTurn(chat: state.chat)
        state.phase = .understanding
        state.associateSpeech("Inspect the results.")
        state.showInference("Model")
        state.showProgress("Compare the headings")
        state.showProgress("Inspect the results")
        state.thinking("Preview result…")
        state.showProgress("正在核对操作结果")
        #expect(state.activityLine == "Compare the headings")
        let call = UUID()
        turn.begin("desktop_snapshot")
        state.showAction(.init(target: "desktop_snapshot"), call: call)
        state.endCall(call, receipt: turn.completeAction(.verified("Private text")))
        state.thinking("Preview result: a heading is missing", for: .zero)
        #expect(state.activityLine == "Preview result: a heading is missing")
        try await eventually("the finding to expire") { !state.isThinking }
        state.showInference("Model")
        state.thinking(SkydiveNotice.display(SkydiveNotice.checkingResult.rawValue))
        #expect(state.stage == nil)
        #expect(state.activityLine == L10n.text("窗口内容 · 已返回", "Window contents · Returned"))
        state.associateSpeech("New command")
        #expect(state.activityLine == L10n.text("正在判断下一步", "Planning the next step"))
    }

    @Test func planWithoutPublicGoalDescribesTheActiveGestureAndCannotCoverItsFailure() {
        let state = SkydivePresentation()
        let turn = SkydiveLiveTurn(chat: state.chat)
        state.phase = .understanding
        state.showInference("Model")
        state.showPlanProgress(.step(number: 1, operation: "type"))
        let call = UUID()
        turn.begin("desktop_type")
        state.showAction(.init(target: "desktop_type"), call: call)
        #expect(state.activityLine == L10n.text("第 1 步 · 正在输入", "Step 1 · Typing"))
        state.endCall(call, receipt: turn.completeAction(.blocked("Private reason")))
        #expect(state.stage == nil)
        #expect(state.activityLine == L10n.text("文字输入 · 未执行", "Text input · Not executed"))
        state.showPlanProgress(.finished(failed: true))
        #expect(state.activityLine == L10n.text("文字输入 · 未执行", "Text input · Not executed"))
    }

    @Test func interruptionClearsOldSpeechAndRecoveryCannotHideTheNextDraft() {
        let state = SkydivePresentation()
        state.setEnabled(true)
        state.phase = .understanding
        state.transcribed("First task")
        state.associateSpeech("First task")
        state.showInference("GPT-6.1 Terra")
        state.thinking("Earlier progress")
        state.transcribing("Discard this")
        state.interrupt(.escape)
        state.resetStatus()
        state.restoringSpeech = true
        state.phase = .listening
        #expect(state.speaking == nil && state.currentSpeech == nil && state.islandTask == nil)
        #expect(state.line == L10n.text("正在恢复语音", "Restoring speech"))
        state.transcribing("New task")
        #expect(SkydiveStatusLine.current(state)?.speaking == true && state.line == "New task")
        state.restoringSpeech = false
        state.showResult(SkydivePresentation.Interruption.escape.message)
        #expect(state.line == "New task" && state.detail == nil)
        state.transcribed("New task")
        #expect(state.line == state.phase.title && state.currentSpeech?.text == "New task")
        state.restoringSpeech = true
        state.phase = .off
        #expect(!state.restoringSpeech && state.line == nil)
    }

    @Test func missingTranscriptDisplaysRecoveryThenAReasonUntilSpeechResumes() {
        let state = SkydivePresentation()
        state.setEnabled(true)
        state.phase = .listening
        state.showResult("Earlier result")
        state.restoringSpeech = true
        state.missingTranscript()
        #expect(state.line == L10n.text("正在恢复语音", "Restoring speech"))
        #expect(state.chat.entries.last?.state == .noResult)
        state.restoringSpeech = false
        #expect(state.line == state.chat.entries.last?.text && state.resultFailed)
        state.transcribing("Next request")
        #expect(state.line == "Next request" && !state.resultFailed && state.detail == nil)
    }

    @Test func streamingMessagesYieldToActiveToolsAndNeverCrossCommands() {
        let state = SkydivePresentation()
        state.phase = .understanding
        state.showInference("GPT-6.1 Terra")
        state.responding("Earlier progress")
        state.showNativeTool("Shell")
        #expect(state.line == L10n.text("正在运行命令", "Running a command"))
        state.showNativeTool(nil)
        #expect(state.line == L10n.text("正在判断下一步", "Planning the next step"))
        let call = UUID()
        state.showAction(.init(target: "desktop_screenshot"), call: call)
        state.showNativeTool("web_search")
        state.responding("Checking completed")
        #expect(state.line == L10n.text("正在查看屏幕", "Checking the screen"))
        state.endCall(call, nativeTool: "web_search")
        #expect(state.line == L10n.text("正在搜索网页", "Searching the web"))
        state.showNativeTool(nil)
        #expect(state.line == "Checking completed")
        state.chat.cancel()
        state.resetStatus()
        state.phase = .listening
        state.responding("Late message")
        #expect(state.line == state.phase.title && state.chat.entries.count == 1)
        state.phase = .understanding
        state.showInference("GPT-6.1 Terra")
        #expect(state.line == L10n.text("正在判断下一步", "Planning the next step"))
        state.responding("New response")
        state.phase = .off
        state.phase = .understanding
        state.showInference("GPT-6.1 Terra")
        #expect(state.line == L10n.text("正在判断下一步", "Planning the next step"))
    }

    @Test func anotherStageWithdrawsOnlyThePrematureAnswer() {
        let state = SkydivePresentation()
        state.phase = .understanding
        state.transcribed("Update the document")
        state.associateSpeech("Update the document")
        state.showInference("GPT-6.1 Terra")
        let receipt = state.chat.begin("desktop_click")
        state.chat.end(receipt, status: "Dispatched")
        state.responding("Finished")
        state.transcribing("Also")
        state.showInference("GPT-6.1 Terra")
        state.thinking("Checking the revised title")
        #expect(state.chat.entries.map(\.text) == ["Update the document", "desktop_click", "Also"])
        #expect(state.activityLine == "Checking the revised title")
        state.transcribing("")
        #expect(state.islandTask == "Update the document")
    }

    @Test func nextSpeechCanStartBeforeTheCurrentReplyFinishes() {
        let state = SkydivePresentation()
        state.phase = .understanding
        state.chat.recognized("Previous task")
        state.showInference("GPT-6.1 Terra")
        state.transcribing("Next task")
        #expect(SkydiveStatusLine.current(state)?.text == "Next task")
        #expect(SkydiveStatusLine.current(state)?.speaking == true)
        state.chat.reply("Previous answer")
        state.phase = .listening
        state.showResult("Previous answer")
        #expect(SkydiveStatusLine.current(state)?.text == "Next task")
        #expect(SkydiveStatusLine.current(state)?.speaking == true)
        state.transcribing("")
        #expect(state.line == state.phase.title)
        state.resetStatus()
        state.phase = .understanding
        #expect(SkydiveStatusLine.current(state)?.text == state.phase.title)
        state.chat.recognized("Queued task")
        #expect(SkydiveStatusLine.current(state)?.text == "Queued task")
    }

    @Test func summariesAreTransientAndCannotResurfaceAfterAnActionOrCorrection() {
        let state = SkydivePresentation()
        state.phase = .understanding
        state.showInference("GPT-6.1 Terra")
        let baseline = state.line
        state.thinking("Finding")
        state.thinking("Finding the current window")
        #expect(state.line == "Finding the current window" && state.chat.entries.isEmpty)
        state.thinking("")
        #expect(state.line == baseline)
        state.thinking("Waiting for evidence")
        state.showNativeTool("Shell")
        state.thinking("Late summary")
        #expect(state.line == L10n.text("正在运行命令", "Running a command"))
        state.showNativeTool(nil)
        #expect(state.line == baseline)
        state.thinking("Inspecting the result")
        let call = UUID()
        state.showAction(.init(target: "desktop_find"), call: call)
        state.thinking("Late desktop summary")
        state.endCall(call)
        #expect(state.line == baseline && state.chat.entries.isEmpty)
        state.thinking("Previous goal")
        state.transcribed("Instead, check the title")
        state.associateSpeech("Instead, check the title")
        #expect(state.line == baseline)
        state.thinking("Looking up the title")
        state.responding("Here it is")
        state.thinking("Late response summary")
        #expect(state.line == "Here it is")
        state.associateSpeech("Correction")
        #expect(state.line == baseline)
        state.responding("")
        #expect(state.line == baseline)
        #expect(state.chat.entries.map(\.text) == ["Instead, check the title"])
        state.thinking("Finishing")
        state.resetStatus()
        #expect(state.streamedCaption == nil)
        state.showInference("GPT-6.1 Terra")
        #expect(state.line == baseline)
        state.thinking("In progress")
        state.phase = .listening
        state.thinking("Late update")
        #expect(state.line == state.phase.title)
        state.phase = .understanding
        state.thinking("Unbound summary")
        #expect(state.streamedCaption == nil)
        state.phase = .off
        #expect(state.line == nil && state.chat.entries.isEmpty)
    }

    @Test func speechTemporarilyCoversAnActionAndReturnsToTheLatestStep() {
        let state = SkydivePresentation()
        state.phase = .understanding
        state.transcribed("Read the page")
        state.associateSpeech("Read the page")
        state.showInference("GPT-6.1 Terra")
        let call = UUID()
        state.showAction(.init(target: "desktop_find"), call: call)
        state.transcribing("And")
        state.showTool("desktop_screenshot", call: call)
        state.showPointerAction(.working)
        #expect(state.currentSpeech?.text == "Read the page")
        #expect(state.line == "And" && state.activeCall == call)
        state.transcribing("And the title")
        #expect(SkydiveStatusLine.current(state)?.text == "And the title")
        state.transcribed("And the title")
        #expect(state.speaking == nil && state.line == L10n.text("正在查看屏幕", "Checking the screen"))
        state.transcribing("Next")
        state.endCall(call)
        state.responding("The result")
        #expect(state.line == "Next")
        state.speechMissed()
        #expect(state.line == "The result")
    }

    @Test func callbacksBelongToOneCallAndNeverRevealToolArguments() {
        let state = SkydivePresentation()
        state.phase = .understanding
        let first = UUID()
        state.showAction(.init(target: "desktop_click"), call: first)
        state.showPointerAction(.click)
        #expect(state.line == state.actionLabel && state.line != nil)
        state.endCall(first)
        state.showTool("desktop_find", call: first)
        #expect(state.operation == "desktop_click")
        let second = UUID()
        state.showAction(.init(target: "desktop_type", arguments: Data(#"{"text":"private text"}"#.utf8)), call: second)
        state.showTool("desktop_snapshot", call: first)
        state.endCall(first)
        #expect(state.activeCall == second && state.actionLabel == nil)
        #expect(state.line == L10n.text("正在输入", "Typing"))
        state.resetStatus()
        state.phase = .listening
        state.showTool("desktop_get", call: second)
        state.showPointerAction(.key)
        state.showInference("Old model")
        #expect(state.line == state.phase.title && state.activeCall == nil)
        state.showResult("Could not read the page", failed: true)
        state.phase = .off
        state.showTool("desktop_get", call: second)
        state.showInference("Old model")
        #expect(state.line == nil && state.operation == nil && !state.resultFailed)
    }

    @Test func cancelledExpiryCannotEraseTheNextQuestion() async {
        let state = SkydivePresentation()
        state.phase = .listening
        state.showQuestion("Earlier", seconds: 0)
        state.transcribing("More")
        #expect(state.question == nil)
        state.transcribing("")
        state.showQuestion("Which item?", seconds: 12)
        await Task.yield()
        #expect(state.line == "Which item?")
        state.phase = .off
        state.phase = .listening
        #expect(state.line == state.phase.title)
    }
}
