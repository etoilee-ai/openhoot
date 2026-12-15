import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// A launch from a saved session shows on the island in place of the main window.
@Suite @MainActor
struct ActivityOverlayLaunchTests {
    private func model() -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900, screenWidth: 1440))
    }

    @Test func voiceAssistantWaitsForTheCurrentHelpersAgents() {
        let overlay = model()
        var snapshot = ExecutorsSnapshot(preferred: .codex, executors: [.init(id: .codex, state: .ready)])
        overlay.setConnected(true)
        overlay.apply(.executors(snapshot))
        #expect(overlay.voiceAssistantReadiness(intent: .codex) == .ready)
        overlay.setConnected(false)
        overlay.setConnected(true)
        #expect(overlay.voiceAssistantReadiness(intent: .codex) == .checking)

        for (state, expected): (ExecutorsSnapshot.Executor.State, AgentSetup.CaptureReadiness) in [
            (.checking, .checking), (.signedOut, .needsSetup), (.ready, .ready),
        ] {
            snapshot.executors[0].state = state
            overlay.apply(.executors(snapshot))
            #expect(overlay.voiceAssistantReadiness(intent: .codex) == expected)
        }
    }

    private func launchRow(_ model: ActivityOverlayModel) -> (text: String, ready: Bool)? {
        guard model.rows.count == 1, case .launch(let text, let ready) = model.rows[0] else {
            return nil
        }
        return (text, ready)
    }

    @Test func launchThatIsNotReadyClosesAtOnce() {
        let model = model()
        model.beginLaunch()
        model.finishLaunch(ready: false)
        #expect(model.launch == nil)
        #expect(!model.open)
        // Ending a launch that is already over changes nothing.
        model.finishLaunch(ready: true)
        #expect(model.launch == nil)
    }

    @Test func clickOnTheLaunchOpensTheMainWindow() {
        let model = model()
        var opened = 0
        model.onOpenMainWindow = { opened += 1 }
        model.beginLaunch()
        model.pointer(inside: true)
        #expect(model.opensMainWindow)
        #expect(model.clickable)
        model.click()
        #expect(opened == 1)

        // Once the launch is over, the idle island is not a way to the main window.
        model.finishLaunch(ready: false)
        #expect(!model.opensMainWindow)
        #expect(!model.clickable)
        model.click()
        #expect(opened == 1)
    }

    @Test func aHintOrAToastIsShownBeforeTheLaunch() {
        let model = model()
        model.beginLaunch()
        // Capture pressed while connecting: the island says it starts once connected.
        model.show(hint: AppText(verbatim: "正在连接，连上后自动开始采集"))
        #expect(model.rows == [.hint("正在连接，连上后自动开始采集")])
        model.show(hint: nil)
        #expect(launchRow(model)?.ready == false)

        model.inform(AppText(verbatim: "已关闭 HTML 结果页"))
        #expect(model.rows == [.notice("已关闭 HTML 结果页", action: nil)])
    }
}
