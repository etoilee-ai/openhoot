import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootPresentation
import OpenHootViews

extension AppController {
    func startLocalPreview() {
        guard coreProcess != nil,
            var preview = LocalPreview(path: ProcessInfo.processInfo.environment["OPENHOOT_LOCAL_PREVIEW"])
        else { return }
        localPreviewMenu = LocalPreviewMenu(directory: preview.directory)
        Task { [weak self] in
            while let self {
                // Only a snapshot from this connection enables record actions.
                if preview.shouldRestart(
                    connected: self.coreConnected && self.recordActions.available, idle: self.idleForPreviewRestart)
                {
                    NSApp.terminate(nil)
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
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
