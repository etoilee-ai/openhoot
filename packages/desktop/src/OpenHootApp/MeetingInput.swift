import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

extension AppController: MeetingInput {
    var meetingAgent: ExecutorsSnapshot.ID? {
        guard coreProcess != nil, model.core.supportsMeetingGeneration == true else { return nil }
        return model.currentExecutors?.meetingAgent
    }

    func reserveMeeting() -> AppText? {
        guard coreConnected, model.core.supportsMeeting == true else {
            return AppText("请等待本地转写服务就绪，或重新打开 OpenHoot。", "Wait for the local service or reopen OpenHoot.")
        }
        guard !capturing, captureAudio == nil, !model.core.isCapturing, dictation.phase != .finishing else {
            return AppText("请先结束当前录音。", "Finish the current recording first.")
        }
        if let notice = speechModels.captureNotice(forDictation: true) { return notice.message }
        guard microphone.isPhysicalMicrophone else {
            return AppText("没有可用的麦克风。", "No microphone is available.")
        }
        guard SystemPermissions.microphoneStatus != .denied else {
            return AppText("请在系统设置中允许 OpenHoot 使用麦克风。", "Allow microphone access for OpenHoot in System Settings.")
        }
        guard CGPreflightScreenCaptureAccess() else {
            return AppText(
                "请在系统设置中允许屏幕与系统音频录制，然后重新打开 OpenHoot。",
                "Allow Screen & System Audio Recording in System Settings, then reopen OpenHoot.")
        }
        shortcutGesture.cancelPending()
        spokenReply.suspendForMeeting()
        return nil
    }

    func sendMeeting(_ message: AppMessage) { client.send(message) }

    func openMeetingAudio(_ session: MeetingSessionModel) {
        let audio = MeetingAudio(
            output: { [weak session] data in
                let level = data.withUnsafeBytes {
                    LevelMeter.normalized(rms: LevelMeter.rms($0.bindMemory(to: Int16.self)))
                }
                session?.audio(data, level: Double(level))
            }, failure: { [weak session] error in session?.audioFailed(error.message) })
        meetingAudio = audio
        audio.start(microphone: microphone) { [weak session] in session?.audioReady() }
    }

    func closeMeetingAudio(deliverTail: Bool) {
        meetingAudio?.stop(deliverTail: deliverTail)
        meetingAudio = nil
    }

    func releaseMeeting() { updateIdleReplyInput() }
}
