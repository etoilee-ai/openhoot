import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootPresentation
import OpenHootViews

extension AppController {
    func startLocalPreview() {
        guard coreProcess != nil,
            let preview = LocalPreview(path: ProcessInfo.processInfo.environment["OPENHOOT_LOCAL_PREVIEW"])
        else { return }
        localPreview = preview
        localPreviewMenu = LocalPreviewMenu(directory: preview.directory)
        // AppKit can spin a nested event loop during terminateLater. Enter it from the run loop
        // so the main dispatch queue remains free to finish cleanup and reply to AppKit.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.pollLocalPreview() }
        }
        RunLoop.main.add(timer, forMode: .default)
    }

    private func pollLocalPreview() {
        // Only a snapshot from this connection enables record actions.
        let connected = coreConnected && recordActions.available
        if localPreview?.shouldRestart(connected: connected, idle: idleForPreviewRestart) == true {
            NSApp.terminate(nil)
        }
    }

    private var idleForPreviewRestart: Bool {
        guard !mainWindow.showsOnboarding, !hotkey.recording, speechModels.busyID == nil,
            NSApp.modalWindow == nil, NSApp.keyWindow?.sheetParent == nil, recordActions.dialog == nil,
            !(NSApp.keyWindow?.firstResponder is NSTextView)
        else { return false }
        guard !capturing, captureAudio == nil, practiceAudio == nil, systemDictationAudio == nil,
            model.core.capture == .off, dictation.phase == .hidden, dictationDeadline == nil,
            astraCaptureID == nil, pendingDictionaryLearning.isEmpty, pendingTaskInsertions == 0,
            meetingAudio == nil, meetings.session?.isLive != true, meetings.session?.phase != .blocked,
            !meetings.summaries.hasPendingGeneration
        else { return false }
        guard !model.receivingRequest, model.presence == nil, spokenReply.card == nil,
            !model.resultPhases.values.contains(.running)
        else { return false }
        return model.tasks.allSatisfy { task in
            switch task.status {
            case .running, .waiting, .asking, .proposed: false
            case .done, .failed, .cancelled: task.resultMode != .pending
            }
        }
    }
}
