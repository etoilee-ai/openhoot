import Foundation
import OpenHootContracts

extension CoreEngine {
    func startVoiceSession(owner: UUID, id: String, captureID: String) {
        guard openHootTasksEnabled, (1...128).contains(id.utf8.count), (1...128).contains(captureID.utf8.count),
            pendingStart == nil, active?.capturing != true, retiringVoice == nil,
            !finishing.contains(where: { $0.openHootTask }), executions.pendingCount == 0
        else {
            clients[owner]?(.state(state))
            return
        }
        let session: VoiceSession
        if let live = voiceSession {
            guard live.owner == owner, live.state.id == id else {
                clients[owner]?(.state(state))
                return
            }
            session = live
        } else {
            guard !ledger.tasks.contains(where: { $0.status == "running" }) else {
                clients[owner]?(.state(state))
                return
            }
            session = VoiceSession(core: self, owner: owner, id: id)
        }
        guard session.listen(captureID) else {
            clients[owner]?(.state(state))
            return
        }
        voiceSession = session
        wakeups.suspended = true
        startCapture(owner: owner, kind: .voiceSession, clientCaptureID: captureID)
        if active?.kind != .voiceSession || active?.clientCaptureID != captureID || active?.capturing != true {
            endVoiceSession()
        }
    }

    func muteVoiceSession() {
        guard let voiceSession, !voiceSession.state.muted else { return }
        voiceSession.mute()
        if let run = active, run.kind == .voiceSession, run.capturing {
            run.discarded = true
            run.stream?.close()
            stopCapture(reason: "user")
        } else {
            publishState()
        }
    }

    func endVoiceSession(reason: String = "user") {
        guard let session = voiceSession else { return }
        voiceSession = nil
        let job = session.close()
        if let run = active, run.kind == .voiceSession, run.capturing {
            run.discarded = true
            run.stream?.close()
            stopCapture(failed: reason == "failure", reason: reason)
        }
        if let job {
            retiringVoice = Task { [weak self] in
                await job.value
                guard let self else { return }
                self.retiringVoice = nil
                self.wakeups.suspended = false
                self.archiveFinishedTasks()
                self.publishState()
            }
        } else {
            wakeups.suspended = false
            archiveFinishedTasks()
        }
        publishState()
    }
}
