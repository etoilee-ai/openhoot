import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

extension MeetingNote {
    // Count labels and separators without building a prompt on every editor keystroke.
    package var generationProblem: String? {
        var hasText = thoughts.rangeOfCharacter(from: .alphanumerics) != nil
        var remaining = MeetingGenerationRequest.maximumBytes - thoughts.utf8.count
        var separator = 0
        for turn in turns where turn.isFinal {
            remaining -= separator + turn.source.label.utf8.count + 2 + turn.text.utf8.count
            if remaining < 0 { break }
            if !hasText { hasText = turn.text.rangeOfCharacter(from: .alphanumerics) != nil }
            separator = 2
        }
        if remaining < 0 {
            return L10n.text("笔记过长，无法生成摘要。", "This note is too long to summarize.")
        }
        return hasText ? nil : L10n.text("没有最终转写。可以先写下你的想法。", "No final transcript. Add text in My thoughts first.")
    }

    package func generationRequest(agent: ExecutorsSnapshot.ID, automatic: Bool) -> MeetingGenerationRequest? {
        let needsTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let needsSummary = !automatic || duration >= 60
        guard needsTitle || needsSummary, generationProblem == nil else { return nil }
        let text = turns.lazy.filter(\.isFinal).map(\.labeledText).joined(separator: "\n\n")
        let request = MeetingGenerationRequest(
            id: UUID(), agent: agent, transcript: text, thoughts: thoughts, title: needsTitle, summary: needsSummary)
        return request.isValid ? request : nil
    }
}

/// One shared owner for the hub and detached editor. Retain the editor while its request
/// is pending so switching notes cannot create a second, stale copy of the same note.
@MainActor @Observable
package final class MeetingSummaries {
    package enum Failure { case title, summary }

    private struct Pending {
        let session: MeetingSessionModel
        let request: MeetingGenerationRequest
        let titleRevision: Int
        let deadline: Task<Void, Error>
    }

    @ObservationIgnored private weak var input: (any MeetingInput)?
    // A detached view can outlive deletion. All editors share this lifetime guard.
    package private(set) var deleted: Set<UUID> = []
    private var jobs: [UUID: Pending] = [:]
    package private(set) var failures: [UUID: Failure] = [:]
    package private(set) var recording = false
    package private(set) var automaticAgent: ExecutorsSnapshot.ID?
    package var agent: ExecutorsSnapshot.ID? { input?.meetingAgent }
    package var busy: Bool { jobs.count >= 2 }
    package var hasPendingGeneration: Bool { !jobs.isEmpty }

    package init(input: any MeetingInput) { self.input = input }

    package func pending(_ noteID: UUID) -> MeetingSessionModel? { jobs[noteID]?.session }
    package func generatingSummary(_ noteID: UUID) -> Bool { jobs[noteID]?.request.summary == true }

    package func discard(_ id: UUID) {
        deleted.insert(id)
        failures[id] = nil
        if let job = jobs.removeValue(forKey: id) {
            job.deadline.cancel()
            input?.sendMeeting(.meetingCancel(id: job.request.id))
        }
    }

    func beginRecording(disclosing agent: ExecutorsSnapshot.ID?) {
        cancelAll()
        recording = true
        automaticAgent = agent
    }

    func endRecording(_ session: MeetingSessionModel, successful: Bool) {
        recording = false
        defer { automaticAgent = nil }
        guard successful, let automaticAgent, automaticAgent == agent else { return }
        generate(session, automatic: true)
    }

    package func generate(_ session: MeetingSessionModel, automatic: Bool = false, replaceEdits: Bool = false) {
        let note = session.note
        guard !deleted.contains(note.id), !recording, session.phase == .ended, jobs[note.id] == nil, !busy,
            note.summaryEdited != true || replaceEdits, let agent,
            let request = note.generationRequest(agent: agent, automatic: automatic)
        else { return }
        // Automatic generation immediately follows a successful final save.
        guard automatic || session.prepareForGeneration() else {
            failures[note.id] = session.savedCopyChanged ? nil : .summary
            return
        }
        let deadline = Task { [weak self] in
            try await Task.sleep(for: .seconds(95))
            self?.cancel(request.id)
        }
        failures[note.id] = nil
        jobs[note.id] = Pending(
            session: session, request: request, titleRevision: session.titleRevision, deadline: deadline)
        input?.sendMeeting(.meetingGenerate(request))
    }

    package func receive(_ result: MeetingGenerationResult) {
        guard let job = jobs.values.first(where: { $0.request.id == result.id }) else { return }
        let note = job.session.note
        jobs[note.id] = nil
        job.deadline.cancel()
        guard job.request.agent == agent, job.request.thoughts == note.thoughts,
            job.request.title == (result.title != nil), job.request.summary == (result.summary != nil),
            job.session.apply(result, titleRevision: job.titleRevision)
        else {
            failures[note.id] = job.request.summary ? .summary : .title
            return
        }
    }

    package func cancelAll() {
        automaticAgent = nil
        for job in jobs.values { cancel(job.request.id) }
    }

    private func cancel(_ id: UUID) {
        receive(.init(id: id))
        input?.sendMeeting(.meetingCancel(id: id))
    }
}
