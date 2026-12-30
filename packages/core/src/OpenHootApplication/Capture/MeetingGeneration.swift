import Foundation
import OpenHootContracts

/// A bounded, private inference exchange. A request never enters the task ledger or the replay snapshot.
struct MeetingGeneration {
    let owner: UUID
    let agent: ExecutorsSnapshot.ID
    let work: Task<Void, Never>
    let deadline: Task<Void, Error>
}

extension CoreEngine {
    func startMeetingGeneration(owner: UUID, request: MeetingGenerationRequest, limit: Duration = .seconds(90)) {
        let id = request.id
        guard let reply = clients[owner], meetingGenerations[id]?.owner != owner else { return }
        let failure = MeetingGenerationResult(id: id)
        guard openHootTasksEnabled, let generateMeeting, let executorSetup,
            meeting == nil, meetingGenerations.count < 2, meetingGenerations[id] == nil,
            request.isValid, WireMapping.executors(executorSetup.report).meetingAgent == request.agent
        else {
            reply(.meetingGenerated(failure))
            return
        }
        let deadline = Task { [weak self] in
            try await Task.sleep(for: limit)
            try Task.checkCancellation()
            self?.cancelMeetingGeneration(owner: owner, id: id)
        }
        let work = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let output = try? await generateMeeting(request)
            guard let self, !Task.isCancelled else { return }
            deadline.cancel()
            meetingGenerations[id] = nil
            if let output, output.id == id {
                reply(.meetingGenerated(output))
            } else {
                reply(.meetingGenerated(failure))
            }
        }
        meetingGenerations[id] = MeetingGeneration(owner: owner, agent: request.agent, work: work, deadline: deadline)
    }

    func cancelMeetingGeneration(owner: UUID, id: UUID, notify: Bool = true) {
        guard let job = meetingGenerations[id], job.owner == owner else { return }
        meetingGenerations[id] = nil
        job.deadline.cancel()
        job.work.cancel()
        if notify { clients[owner]?(.meetingGenerated(.init(id: id))) }
    }

    func cancelMeetingGenerations(owner: UUID? = nil, except agent: ExecutorsSnapshot.ID? = nil) {
        for (id, job) in meetingGenerations where (owner == nil || job.owner == owner) && job.agent != agent {
            cancelMeetingGeneration(owner: job.owner, id: id, notify: owner == nil && !closing)
        }
    }
}
