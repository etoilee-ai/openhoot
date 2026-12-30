import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

/// A private speech stream, outside CaptureRun so no dictation, task, or journal receives its audio or text.
@MainActor
final class MeetingSession {
    let owner: UUID
    let id: UUID
    let stream: any TranscriptionStream
    var draining = false

    init(owner: UUID, id: UUID, stream: any TranscriptionStream) {
        self.owner = owner
        self.id = id
        self.stream = stream
    }

    func accepts(owner: UUID, id: UUID) -> Bool {
        self.owner == owner && self.id == id && !draining
    }
}

extension CoreEngine {
    func startMeeting(owner: UUID, id: UUID) {
        guard let reply = clients[owner] else { return }
        if meeting?.owner == owner, meeting?.id == id { return }
        let session: MeetingSession
        do {
            guard meeting == nil, active?.capturing != true, pendingStart == nil else {
                throw CoreFailure("Finish the current recording before starting a meeting.")
            }
            guard let makeMeetingStream else {
                throw CoreFailure("Meeting transcription is unavailable.")
            }
            session = MeetingSession(owner: owner, id: id, stream: try makeMeetingStream())
        } catch {
            let problem =
                CoreProblem.of(error)
                ?? CoreProblem(
                    "speech.local_failed", ["detail": error.localizedDescription], text: error.localizedDescription)
            reply(.meeting(MeetingUpdate(id: id, ended: true, problem: problem)))
            return
        }
        stopSpeechReview(unavailable: true)
        cancelMeetingGenerations()
        meeting = session
        session.stream.onTokens = { [weak self, weak session] tokens in
            guard let self, let session, meeting === session else { return }
            let turns = tokens.compactMap { token -> MeetingTurn? in
                guard !token.isEndpoint, !token.text.isEmpty,
                    let start = token.startMS, let end = token.endMS
                else { return nil }
                let source: MeetingSource
                switch token.speaker {
                case DictationSourceLabel.microphone: source = .microphone
                case DictationSourceLabel.system: source = .system
                default: return nil
                }
                return MeetingTurn(source: source, startMS: start, endMS: end, text: token.text, isFinal: token.isFinal)
            }
            reply(.meeting(MeetingUpdate(id: id, turns: turns)))
        }
        session.stream.onFailure = { [weak self, weak session] failure in
            guard let session else { return }
            self?.endMeeting(session, problem: failure.active)
        }
        reply(.meeting(MeetingUpdate(id: id)))
        session.stream.start()
    }

    func meetingAudio(owner: UUID, id: UUID, pcm: Data) {
        guard let meeting, meeting.accepts(owner: owner, id: id) else { return }
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 4) else {
            endMeeting(meeting, problem: CoreProblem("speech.audio_unreadable", text: "会议音频格式不正确"))
            return
        }
        meeting.stream.push(pcm)
    }

    // Leave time to report an interruption before the desktop's 120-second deadline.
    func stopMeeting(owner: UUID, id: UUID, drainLimit: Duration = .seconds(115)) {
        guard let meeting, meeting.accepts(owner: owner, id: id) else { return }
        meeting.draining = true
        // Release ownership independently of stop(), which may never return even after close().
        let deadline = Task { [weak self, weak meeting] in
            try await Task.sleep(for: drainLimit)
            guard let meeting else { return }
            self?.endMeeting(meeting, problem: CoreProblem("speech.final_timeout", text: "转写收尾超时，最后一句可能不完整"))
        }
        Task { [weak self, weak meeting] in
            let failure = await meeting?.stream.stop()
            deadline.cancel()
            guard let meeting else { return }
            self?.endMeeting(meeting, problem: failure?.active)
        }
    }

    private func endMeeting(_ session: MeetingSession, problem: CoreProblem?) {
        guard meeting === session else { return }
        meeting = nil
        if problem != nil { session.stream.close() }
        clients[session.owner]?(.meeting(MeetingUpdate(id: session.id, ended: true, problem: problem)))
    }
}
