import Testing

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct RetainedInterfaceTextTests {
    private func model() -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 500, topY: 900, screenWidth: 1000))
    }

    @Test func silentMicrophoneNoticeOpensTheSettingsPageWithTheInputSelector() throws {
        let model = model()
        let window = MainWindowState()
        window.showSettings(.transcription)
        #expect(window.openSettings == [.transcription])
        let problem = AudioSourceError(reason: .silent, message: AppText("耳机没有声音", "Headset is silent."))
        let action = SettingsPage.microphoneRecoveryAction(for: problem.reason, show: window.showSettings)
        model.report(problem: problem.message, action: action)
        let toast = try #require(model.toast)
        #expect(toast.row(in: .chinese) == .problem("耳机没有声音", action: "麦克风设置"))
        #expect(
            toast.row(in: .english)
                == .problem("Headset is silent.", action: "Microphone Settings"))
        model.pointer(inside: true)
        model.click()
        #expect(window.selection == .settings && window.revealSettings == .main)
        #expect(window.openSettings.isEmpty)
        let sameText = AudioSourceError(reason: .disconnected, message: problem.message)
        let disconnected = SettingsPage.microphoneRecoveryAction(for: sameText.reason) { _ in }
        #expect(disconnected == nil)
    }

    @Test func theLatestSettingsLinkWinsUntilLeavingSettings() {
        let window = MainWindowState()
        window.showSettings(.subscription)
        window.showSettings(.intentDetection)
        #expect(window.openSettings == [.subscription, .intentDetection])
        #expect(window.revealSettings == .intentDetection)
        window.showSettings(.updates)
        #expect(window.revealSettings == .updates)
        #expect(window.openSettings == [.subscription, .intentDetection])
        window.selection = .tasks
        #expect(window.revealSettings == nil)
    }

    @Test func existingPermissionNoticeAndActionRenderInTheNewLanguage() throws {
        let model = model()
        var actions = 0
        model.report(
            problem: AppText("请允许麦克风", "Allow microphone access"),
            action: .init(label: AppText("打开系统设置", "Open System Settings"), run: { actions += 1 }))
        let toast = try #require(model.toast)
        #expect(toast.row(in: .chinese) == .problem("请允许麦克风", action: "打开系统设置"))
        #expect(
            toast.row(in: .english)
                == .problem("Allow microphone access", action: "Open System Settings")
        )
        #expect(model.problemAction?.title.text(in: .english) == "Open System Settings")
        #expect(model.toast == toast)
        model.pointer(inside: true)
        model.click()
        #expect(actions == 1)
    }

    @Test func informationToastIsNotAProblemAndItsActionRunsOnce() throws {
        let model = model()
        var actions = 0
        model.inform(
            AppText(
                "已关闭 HTML 结果页，可在设置中重新开启",
                "Result pages are off. Turn them back on in Settings."),
            action: .init(label: AppText("设置", "Settings"), run: { actions += 1 }))
        let toast = try #require(model.toast)
        #expect(toast.row(in: .chinese) == .notice("已关闭 HTML 结果页，可在设置中重新开启", action: "设置"))
        #expect(
            toast.row(in: .english)
                == .notice(
                    "Result pages are off. Turn them back on in Settings.", action: "Settings"))
        #expect(model.problem == nil)
        #expect(!model.clickable)
        model.pointer(inside: true)
        #expect(model.clickable)
        model.click()
        #expect(actions == 1)
        #expect(model.toast == nil)
        #expect(!model.clickable)
        model.click()
        #expect(actions == 1)
    }

    @Test func receivedCoreErrorRemainsVerbatimAcrossLanguages() throws {
        let model = model()
        var state = CoreState.initial
        state.error = "服务返回的原始错误"
        model.apply(.state(state))
        let toast = try #require(model.toast)
        #expect(toast.row(in: .chinese) == .problem("服务返回的原始错误", action: nil))
        #expect(toast.row(in: .english) == toast.row(in: .chinese))
        #expect(
            AppText(error: AudioInputError.disconnected).text(in: .english)
                == "The selected microphone is disconnected. Choose another input in Settings.")
    }

    @Test func existingTaskToastChangesLabelsWithoutReplayingCueOrChangingContent() throws {
        let model = model()
        let task = TaskSnapshot(
            id: "fixture", seq: 1, origin: .user, kind: .note, title: "原始任务",
            dispatchText: "原始请求", status: .done, progress: nil,
            summary: nil, detail: nil, startedAt: 1, finishedAt: 2)
        var sounds = 0
        model.onCue = { _ in sounds += 1 }
        model.apply(.task(task))
        model.apply(.cue(.done, taskId: task.id))
        let toast = try #require(model.toast)
        #expect(toast.row(in: .chinese) == .finished(tone: .done, chip: "记录", text: "原始任务"))
        #expect(toast.row(in: .english) == .finished(tone: .done, chip: "Note", text: "原始任务"))
        #expect(sounds == 1)
        #expect(model.tasks == [task])
        // A dispatch shows no line in either language (owner 2026-12-05).
        #expect(Toast.cue(.dispatch, tasks: [task]).row(in: .chinese) == nil)
        #expect(Toast.cue(.dispatch, tasks: [task]).row(in: .english) == nil)
    }
}
