import Foundation
import OpenHootContracts
import OpenHootInterface

/// Adapts the live session to the existing task capsule and island. A remote snapshot
/// cannot start capture, replace the current microphone or approve a tool request.
@MainActor
package final class VoiceSessionModel {
    package private(set) var id: String?
    package private(set) var captureID: String?
    package private(set) var state: VoiceSessionState?
    package var sharing = false
    package var open: Bool { id != nil }
    package var muted: Bool { captureID == nil }
    package var ready: Bool { open && state?.id == id && state?.captureID == captureID }
    package var lost: Bool { state?.notice == .conversationLost }
    package var speaking: Bool { !muted && state?.speaking == true }

    /// Wait for the helper to release the voice input before routing audio to local
    /// dictation. A snapshot of someone else's conversation cannot grant that right.
    package func allowsDictation(alongside live: VoiceSessionState?) -> Bool {
        guard open else { return live == nil }
        return muted && ready && live?.id == id && live?.muted == true
    }

    private weak var capsule: DictationModel?
    private var review: Task<Void, Never>?
    private var requested: UUID?
    package var onReview: (@MainActor () async -> Bool)?
    package var onControl: (@MainActor (UUID, Bool) -> Void)?
    package var onNotice: (@MainActor (AppText) -> Void)?

    package init() {}

    package func beginCapture(in capsule: DictationModel) {
        if id == nil { id = UUID().uuidString }
        self.capsule = capsule
        capsule.begin(.task)
        captureID = capsule.id
        sharing = false
    }

    package func mute() {
        if let capsule, capsule.kind == .task, capsule.id == captureID { capsule.hide() }
        capsule = nil
        captureID = nil
        sharing = false
    }

    package func close() {
        review?.cancel()
        review = nil
        requested = nil
        mute()
        state = nil
        id = nil
    }

    @discardableResult
    package func accept(_ value: VoiceSessionState) -> Bool {
        guard value.id == id, value.captureID == captureID,
            value.revision >= (state?.revision ?? 0)
        else { return false }
        let previous = state
        state = value
        if let notice = value.notice, previous?.notice != notice || previous?.revision != value.revision {
            onNotice?(Self.message(notice))
        }
        // Keep the original listening waveform while the mic is open, even if the
        // agent is busy. Progress and results already belong to the task on the island.
        if requested != value.controlRequest?.id {
            review?.cancel()
            review = nil
            requested = value.controlRequest?.id
            if let request = requested {
                review = Task { [weak self] in
                    guard !Task.isCancelled, let show = self?.onReview else { return }
                    let decision = await show()
                    guard !Task.isCancelled, let self, self.requested == request,
                        self.id == value.id, !self.lost
                    else { return }
                    self.onControl?(request, decision)
                }
            }
        }
        return true
    }

    private static func message(_ notice: VoiceSessionState.Notice) -> AppText {
        switch notice {
        case .inputTooLong: AppText("内容过长，未发送", "Too long to send")
        case .queueFull: AppText("待发送输入已满", "Input queue full")
        case .deliveryUnknown: AppText("未确认送达，请检查", "Delivery unconfirmed")
        case .deliveryRejected: AppText("指令未送达", "Input rejected")
        case .conversationLost: AppText("对话已中断，请结束后重新开启", "Conversation unavailable. End and start again.")
        case .taskLimit: AppText("任务列表已满", "Task list full")
        }
    }
}
