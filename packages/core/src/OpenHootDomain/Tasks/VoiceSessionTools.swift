import Foundation

import struct OpenHootContracts.VoiceSessionState

/// Lives for one conversation. A Mac grant covers exactly one connected desktop generation.
/// It cannot satisfy a connector's independent review of a sensitive action or a batch.
@MainActor
package final class VoiceSessionTools {
    package let plan = VoicePlan()
    package var canRequest: () -> Bool = { false }
    package var canNavigate: () -> Bool = { false }
    package var changed: () -> Void = {}
    package private(set) var request: VoiceSessionState.ControlRequest?
    package private(set) var granted: UUID?
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private var connection: UUID?
    private var declinedRevision: Int?
    private var timeout: Task<Void, Never>?
    private var closed = false

    package init() {}

    /// The caller validates tool identity, server binding and continued access on both sides.
    package func authorize(
        tool: String, connection id: UUID, draft: Int? = nil, preflight: Bool = false
    ) async -> Bool {
        guard !closed, !Task.isCancelled else { return false }
        // A CLI preflight only asks whether to pass the request to the local relay.
        // The relay validates the actual arguments and exact live revision again.
        if draft != nil || canNavigate() {
            return tool == "act" && granted == id && canNavigate()
                && (preflight || draft == plan.inputRevision)
        }
        guard canRequest() else { return false }
        if granted == id { return true }
        guard declinedRevision != plan.inputRevision, waiting.count < 16 else { return false }
        if let connection, connection != id { return false }
        let requestID = request?.id ?? UUID()
        let revision = plan.inputRevision
        let allowed = await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                waiting.append(reply)
                guard request == nil else { return }
                granted = nil
                connection = id
                request = .init(id: requestID, tool: tool)
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(60))
                    if !Task.isCancelled { self?.decide(requestID, allow: false) }
                }
                changed()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.decide(requestID, allow: false) }
        }
        return allowed && !Task.isCancelled && granted == id && revision == plan.inputRevision && canRequest()
    }

    package func decide(_ requestID: UUID, allow: Bool) {
        guard !closed, request?.id == requestID, let connection else { return }
        let approved = allow && canRequest()
        if approved { granted = connection } else { declinedRevision = plan.inputRevision }
        finish(approved)
    }

    package func interrupt(ending: Bool = false) {
        if ending {
            closed = true
            granted = nil
        }
        if request != nil { finish(false) }
    }

    private func finish(_ approved: Bool) {
        timeout?.cancel()
        timeout = nil
        request = nil
        connection = nil
        let replies = waiting
        waiting.removeAll()
        for reply in replies { reply.resume(returning: approved) }
        changed()
    }
}
