import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// The offline helper schedules recognition, interruption and the local task card. Only the
/// desktop that owns the session can run the model, return progress or obtain a control grant.
@MainActor
final class DesktopVoiceChannel: VoiceExecuting {
    private let thread: TaskSession
    private let send: (VoiceRequest) -> Void
    private let ready: () -> Void
    private var address: VoiceTurnAddress?
    private var taskID: String?
    private var tools: VoiceSessionTools?
    private var progress: ((TaskProgress) -> Void)?
    private var result: CheckedContinuation<ExecutionResult, Never>?
    private var delivery: CheckedContinuation<TaskSteerOutcome, Never>?
    private var acknowledged = false
    private var preview = false
    private var timer: Task<Void, Never>?
    private var approval: Task<Void, Never>?

    init(session: String, send: @escaping (VoiceRequest) -> Void, ready: @escaping () -> Void) {
        thread = TaskSession(executor: "openhoot", id: session)
        self.send = send
        self.ready = ready
    }

    func acceptsSpeechPreviews(in session: TaskSession?) -> Bool {
        session == nil || session == thread
    }

    func steeringID(for task: TaskRecord) -> String? {
        guard task.id == taskID, acknowledged else { return nil }
        return address?.turn.uuidString
    }

    func runVoiceTurn(
        _ task: TaskRecord, input: VoiceInput, tools: VoiceSessionTools, updates: VoiceTurnUpdates?,
        opened: @escaping @MainActor (TaskSession) -> Void, progress: @escaping (TaskProgress) -> Void
    ) async -> ExecutionResult {
        guard !Task.isCancelled, result == nil, acceptsSpeechPreviews(in: task.session) else {
            return ExecutionResult(status: .failed, text: "Voice session unavailable.")
        }
        taskID = task.id
        self.progress = progress
        self.tools = tools
        opened(thread)
        return await withCheckedContinuation { callback in
            result = callback
            dispatch(input, turn: UUID())
        }
    }

    func steerVoiceTurn(_ task: TaskRecord, steeringID: String, input: VoiceInput) async -> TaskSteerOutcome {
        guard !Task.isCancelled, self.steeringID(for: task) == steeringID,
            let address, address.revision < input.revision, delivery == nil
        else { return .unavailable }
        return await withCheckedContinuation { callback in
            delivery = callback
            dispatch(input, turn: address.turn)
        }
    }

    private func dispatch(_ input: VoiceInput, turn: UUID) {
        let next = VoiceTurnAddress(session: thread.id, turn: turn, revision: input.revision)
        address = next
        acknowledged = false
        approval?.cancel()
        approval = nil
        preview = input.stage.isPreview
        let utterance: Int?
        switch input.stage {
        case .message: utterance = nil
        case .preview(let id), .settled(let id): utterance = id
        }
        deadline(.seconds(8))
        send(.init(next, .input(text: input.text, draft: preview, utterance: utterance)))
    }

    func canReply(to target: VoiceTurnAddress) -> Bool {
        address == target && !preview && acknowledged && result != nil && target.revision == tools?.plan.inputRevision
    }

    func receive(_ message: VoiceResponse) {
        guard let address, message.address == address, let tools, result != nil else { return }
        if case .received = message.event {
            guard !acknowledged else { return }
            acknowledged = true
            delivery?.resume(returning: .accepted)
            delivery = nil
            // Once the owner acknowledges confirmed work, elapsed time conveys
            // nothing about completion. The owner handles transport failures.
            timer?.cancel()
            timer = nil
            if preview { deadline(.seconds(180)) }
            ready()
            return
        }
        guard acknowledged, address.revision == tools.plan.inputRevision else { return }
        switch message.event {
        case .received, .listen, .stopListening, .cancelled: break
        case .waitingForIdle: break
        case .progress(let line):
            if !preview, !line.isEmpty { progress?(TaskProgress(String(line.prefix(500)))) }
        case .plan(let steps):
            guard !preview else { return }
            tools.plan.replace(steps, base: tools.plan.version, input: address.revision, updateID: UUID().uuidString)
        case .authorize(let request, let name, let connection, let draft):
            guard approval == nil, name.utf8.count <= 64, !name.isEmpty,
                preview ? draft == address.revision : draft == nil
            else { return }
            approval = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let ok = await tools.authorize(tool: name, connection: connection, draft: draft)
                guard !Task.isCancelled, let self, self.address == address else { return }
                self.approval = nil
                self.send(.init(address, .authorization(request: request, allowed: ok)))
            }
        case .completed(let text):
            guard !preview, !text.isEmpty, text.utf8.count <= 128 * 1024 else { return }
            finish(.done, text: text)
        case .failed(let text):
            finish(.failed, text: String(text.prefix(1000)))
        }
    }

    private func deadline(_ interval: Duration) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: interval) } catch { return }
            guard !Task.isCancelled, let self, let address = self.address else { return }
            self.send(.init(address, .stop))
            self.finish(.failed, text: "OpenHoot did not receive a complete reply. Check the app before trying again.")
        }
    }

    func cancel(_ id: String) {
        guard id == taskID, let address else { return }
        send(.init(address, .stop))
        finish(.cancelled, text: "")
    }

    private func finish(_ status: ExecutionResult.Status, text: String) {
        address = nil
        taskID = nil
        progress = nil
        tools = nil
        timer?.cancel()
        timer = nil
        approval?.cancel()
        approval = nil
        acknowledged = false
        delivery?.resume(returning: .unconfirmed)
        delivery = nil
        var output = ExecutionResult(status: status, text: text)
        output.session = thread
        result?.resume(returning: output)
        result = nil
    }
}
