import Foundation
import OpenHootContracts

@MainActor
final class SkydiveInferenceBridge {
    struct Reply: Sendable {
        var connection: UUID?
        var data = Data()
    }

    private struct Request {
        let lane: SkydiveLane
        let continuation: CheckedContinuation<Reply, Error>
        var value = Reply()
    }

    private var pending: [UUID: Request] = [:]
    private var emit: ((UUID, SkydiveLane, SkydiveWireCommand) -> Void)?
    var bound: Bool { emit != nil }

    func bind(session: UUID, epoch: UInt64, send: @escaping (SkydiveEvent) -> Void) {
        unbind()
        emit = { send(.inferenceIO(session, epoch: epoch, ticket: $0, lane: $1, command: $2)) }
    }

    func unbind() {
        emit = nil
        let outstanding = pending
        pending.removeAll()
        for request in outstanding.values { request.continuation.resume(throwing: CancellationError()) }
    }

    func receive(_ ticket: UUID, _ part: SkydiveWireReply) {
        guard var request = pending.removeValue(forKey: ticket) else { return }
        switch part {
        case .opened(let id): request.value.connection = id
        case .done: break
        case .failed(let issue): return request.continuation.resume(throwing: issue)
        case .chunk(let bytes, let last):
            guard request.value.data.count + bytes.count <= 8 * 1024 * 1024 else {
                return request.continuation.resume(throwing: SkydiveCodexIssue.isolation)
            }
            request.value.data.append(bytes)
            if !last {
                pending[ticket] = request
                return
            }
        }
        request.continuation.resume(returning: request.value)
    }

    func close(_ lane: SkydiveLane, connection: UUID?) {
        emit?(UUID(), lane, .close(connection))
    }

    @discardableResult func request(_ lane: SkydiveLane, _ command: SkydiveWireCommand) async throws -> Reply {
        guard let emit else { throw CancellationError() }
        let ticket = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending[ticket] = Request(lane: lane, continuation: continuation)
                emit(ticket, lane, command)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let request = self?.pending.removeValue(forKey: ticket) else { return }
                self?.emit?(UUID(), request.lane, .cancel(ticket))
                request.continuation.resume(throwing: CancellationError())
            }
        }
    }
}
