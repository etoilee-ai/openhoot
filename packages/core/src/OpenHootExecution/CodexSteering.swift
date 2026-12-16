import Foundation
import OpenHootConnectorContracts
import OpenHootPorts

import enum OpenHootContracts.AppMessage
import enum OpenHootContracts.TaskSteerOutcome

/// A temporary address for one turn of one local task. The desktop only sees the random ID.
/// Closing a turn retires the address even if another turn starts in the same process.
@MainActor
final class CodexSteering {
    let id = UUID().uuidString
    let revision: Int
    let process: AgentProcess
    let turnID: String
    private let threadID: String
    private let access: AgentConnectorAccess?
    private let nextRequest: () -> Int
    private var closed = false
    private var sendingRevision: Int?
    private(set) var acceptedRevision: Int?
    private var pending: (id: Int, reply: CheckedContinuation<TaskSteerOutcome, Never>)?

    init(
        process: AgentProcess, revision: Int, threadID: String, turnID: String,
        access: AgentConnectorAccess?, nextRequest: @escaping () -> Int
    ) {
        self.process = process
        self.revision = revision
        self.threadID = threadID
        self.turnID = turnID
        self.access = access
        self.nextRequest = nextRequest
    }

    var available: Bool {
        !closed && process.running && !process.timedOut && access?.valid != false
    }

    /// Only the Computer Use grant already held by this turn can authorize a window image.
    private var canReceiveImage: Bool {
        access?.availableServers.contains { $0.connectorID == .official("computer-use") } == true
    }

    /// A lost acknowledgement leaves delivery uncertain. Never retry it or stop the original turn.
    func send(_ text: String, image: Data? = nil, timeout: Duration = .seconds(5)) async -> TaskSteerOutcome {
        await send(text, images: image.map { [$0] } ?? [], timeout: timeout)
    }

    func send(_ input: VoiceInput) async -> TaskSteerOutcome {
        await send(input.text, images: [], timeout: .seconds(5), voice: input)
    }

    private func send(_ text: String, images: [Data], timeout: Duration, voice: VoiceInput? = nil) async
        -> TaskSteerOutcome
    {
        guard available, !Task.isCancelled, images.isEmpty || canReceiveImage else { return .unavailable }
        guard pending == nil, images.count <= 3, images.allSatisfy({ AppMessage.validSteerImage($0) }) else {
            return .rejected
        }
        sendingRevision = voice?.revision
        let request = nextRequest()
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { finish(request, .unconfirmed) }
        }
        defer { deadline.cancel() }
        return await withCheckedContinuation { reply in
            pending = (request, reply)
            Task {
                guard pending?.id == request, available, images.isEmpty || canReceiveImage else {
                    finish(request, .unavailable)
                    return
                }
                let content = voice?.content(access: access)
                var input = [["type": "text", "text": content?.prompt ?? text]]
                for image in content?.pictures ?? images {
                    input.append(["type": "image", "url": "data:image/jpeg;base64," + image.base64EncodedString()])
                }
                let params: [String: Any] = [
                    "threadId": threadID, "expectedTurnId": turnID,
                    "input": input,
                ]
                do {
                    try await process.send(["id": request, "method": "turn/steer", "params": params], trace: false)
                } catch {
                    finish(request, .unconfirmed)
                }
            }
        }
    }

    /// Only a matching response from the same turn proves that Codex accepted the input.
    func receive(_ request: Int, response: [String: Any]) -> Bool {
        guard pending?.id == request else { return false }
        if response["error"] is [String: Any] {
            finish(request, .rejected)
        } else if (response["result"] as? [String: Any])?["turnId"] as? String == turnID {
            finish(request, .accepted)
        } else {
            finish(request, .unconfirmed)
        }
        return true
    }

    func close() {
        closed = true
        if let pending { finish(pending.id, .unconfirmed) }
    }

    private func finish(_ request: Int, _ outcome: TaskSteerOutcome) {
        guard let pending, pending.id == request else { return }
        self.pending = nil
        if outcome == .accepted, let revision = sendingRevision { acceptedRevision = revision }
        sendingRevision = nil
        pending.reply.resume(returning: outcome)
    }
}
