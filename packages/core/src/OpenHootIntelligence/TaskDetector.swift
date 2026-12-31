import Foundation
import OpenHootConfiguration
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport
import OpenHootTelemetry

import struct OpenHootContracts.CoreProblem

@MainActor
package final class TaskDetector: TaskDetecting {
    private let config: Configuration
    private var historyInput = DetectionHistoryInput()
    private let log: any RuntimeLogging
    private let polish: @MainActor (String) async throws -> LocalModelReply?
    private let selectLocal: @MainActor () throws -> LocalIntentInference?
    private var local: Result<LocalIntentInference?, Error>
    private typealias Response = (reply: LocalModelReply, edit: QuickTextRequest?)
    private var localRequest: (id: UUID, task: Task<Response, Error>)?
    private var localEvents: [[String: Any]] = []
    private var localAnswer: String?
    package let now: @MainActor () -> Double
    package let sleep: @MainActor (Double) async throws -> Void
    package var onRecovery: @MainActor (CoreProblem?) -> Void = { _ in }
    package private(set) var generation = 0
    package var answeredBy: String? { localAnswer }
    package private(set) var answeredRequestID: UUID?
    package var events: [[String: Any]] { localEvents }

    package init(
        config: Configuration,
        log: any RuntimeLogging = DisabledRuntimeLog(),
        polish: @escaping @MainActor (String) async throws -> LocalModelReply? = { _ in nil },
        selectLocal: @escaping @MainActor () throws -> LocalIntentInference? = { nil },
        now: @escaping @MainActor () -> Double = nowMS,
        sleep: @escaping @MainActor (Double) async throws -> Void = {
            try await Task.sleep(for: .milliseconds($0))
        }
    ) {
        self.polish = polish
        self.selectLocal = selectLocal
        // Each capture selects its provider in reset(). Until then health reports no active route.
        local = .success(nil)
        self.config = config
        self.log = log
        self.now = now
        self.sleep = sleep
    }

    /// A finishing capture keeps its own request state; the new capture can share warm transports.
    package func sibling() -> TaskDetector {
        TaskDetector(config: config, log: log, polish: polish, selectLocal: selectLocal, now: now, sleep: sleep)
    }

    package var configured: Bool {
        switch local {
        case .success(let model): model != nil
        case .failure: false
        }
    }

    package func reset() {
        cancelPreparation()
        cancel()
        local = Result { try selectLocal() }
        localEvents.removeAll()
        localAnswer = nil
        answeredRequestID = nil
        historyInput = DetectionHistoryInput()
        generation += 1
    }

    package func prepare() {
        (try? local.get())?.prepare()
    }

    package func requiresTextResult(for finalSpeech: String) -> Bool {
        QuickTextRequest.requiresTextResult(for: finalSpeech)
    }

    package func canFinishText(_ frame: DetectionFrame) -> Bool {
        guard (try? local.get())?.rewrite != nil, let spoken = frame.addressed, let last = spoken.last,
            let edit = QuickTextRequest(frame), edit.hasClosingTarget || "。！？.!?".contains(last)
        else { return false }
        if frame.screen?.selection?.isEmpty == false { return true }
        let body = edit.source.trimmingCharacters(in: .punctuationCharacters)
        return body.count >= 4 && !body.contains(#/(?i)(?:因为|但是|如果|还有|所以|以及|和|或者|and|or|but|because|if)$/#)
    }

    package func cancelPreparation() {
        (try? local.get())?.cancelPreparation()
    }

    package func cancel(preservingCompleted: Bool = false) {
        localRequest?.task.cancel()
        localRequest = nil
    }

    package var configuredRoute: String {
        (try? local.get())?.provider ?? "unavailable"
    }

    package func routes() -> [String: Any] {
        let route = configuredRoute
        var result: [String: Any] = [
            "configured": route, "active": configured ? route : NSNull(),
            "primaryPaused": false, "answeredBy": answeredBy as Any? ?? NSNull(), "chain": [],
        ]
        if let model = try? local.get() { result["model"] = model.model }
        return result
    }

    nonisolated package static func encodeFrame(_ frame: DetectionFrame) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(frame), as: UTF8.self)
    }
    package func detect(messages: [DetectionFrame], automaticRecovery: Bool) async throws
        -> [TaskUpdate]
    {
        // For a complete edit the final frame already carries the source. Even when standby
        // is unavailable, unrelated task history cannot turn that source into follow-up work.
        if let frame = messages.last, QuickTextRequest(frame) != nil {
            return try await complete(
                messages: [Self.encodeFrame(frame)], automaticRecovery: automaticRecovery, request: frame)
        }
        return try await complete(
            messages: historyInput.encode(messages), automaticRecovery: automaticRecovery,
            request: messages.last)
    }

    package func complete(
        messages: [String], automaticRecovery: Bool = true, request: DetectionFrame? = nil
    ) async throws
        -> [TaskUpdate]
    {
        let model: LocalIntentInference?
        do { model = try local.get() } catch {
            throw CoreFailure(CoreProblem("model.intent_settings", text: "意图识别模型设置无法读取，请在设置中重新选择模型。"))
        }
        if let model {
            return try await completeLocal(model, messages: messages, request: request)
        }
        throw CoreFailure(CoreProblem("model.intent_settings", text: "请在设置中选择已登录的本机 Agent。"))
    }

    private static func updates(_ content: String, request: DetectionFrame?) throws -> [TaskUpdate] {
        guard let parsed = try? jsonObject(Data(content.utf8)) else { throw DetectionResponseFailure.invalidJSON }
        guard parsed.count == 1, let updates = parsed["updates"] as? [[String: Any]], updates.count <= 8 else {
            throw DetectionResponseFailure.invalidResponse
        }
        guard updates.contains(where: { $0["result"] != nil || $0["source"] != nil }) else {
            return try updates.map(TaskUpdate.init)
        }
        // A compact update consumes the whole utterance. Never combine it with another
        // command or re-dispatch earlier sentences on a later detection pass.
        guard updates.count == 1, let update = updates.first, request?.openHootTask == true,
            let addressed = request?.addressed, !addressed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            update["source"] == nil || request?.judgeFrom == 1
        else { throw DetectionResponseFailure.invalidResponse }
        return [try TaskUpdate(compact: update, addressed: addressed)]
    }

    private func completeLocal(
        _ model: LocalIntentInference, messages: [String], request: DetectionFrame?
    ) async throws
        -> [TaskUpdate]
    {
        try Task.checkCancellation()
        cancel()
        localAnswer = nil
        answeredRequestID = nil
        onRecovery(nil)
        let id = UUID()
        let start = now()
        let edit = model.rewrite != nil ? request.flatMap(QuickTextRequest.init) : nil
        let payload = try edit.map { try jsonText(["instruction": $0.instruction, "source": $0.source]) }
        let requestTrace = RequestTrace.record(
            home: config.home, environment: config.environment, name: "intent-request",
            payload: [
                "requestID": id.uuidString, "route": model.provider,
                "body": [
                    "purpose": edit == nil ? "detect" : "rewrite", "model": model.model,
                    "messages": payload.map { [$0] } ?? messages,
                ],
            ], snapshot: true)
        let job = Task<Response, Error> {
            try Task.checkCancellation()
            if let edit, !edit.isTranslation, let reply = try? await self.polish(edit.source) {
                return (reply, edit)
            }
            try Task.checkCancellation()
            if let payload, let rewrite = model.rewrite, let reply = try await rewrite(payload) {
                return (reply, edit)
            }
            try Task.checkCancellation()
            guard self.localRequest?.id == id else { throw CancellationError() }
            return (try await model.respond(messages), nil)
        }
        localRequest = (id, job)
        if localEvents.count >= 100 { localEvents.removeFirst() }
        let started: [String: Any] = [
            "requestId": id.uuidString, "attempt": 1, "round": 1, "route": model.provider,
            "model": model.model, "startedAt": start, "sentAt": start, "at": start, "state": "started",
            "reason": "local", "inputMessages": messages.count, "requestTrace": requestTrace as Any? ?? NSNull(),
        ]
        localEvents.append(started)
        journal(started)
        var state = "failed"
        var answer: [String: Any] = [:]
        defer {
            if localRequest?.id == id { localRequest = nil }
            if let index = localEvents.firstIndex(where: { $0["requestId"] as? String == id.uuidString }) {
                let end = now()
                localEvents[index].merge(answer) { _, value in value }
                localEvents[index]["at"] = end
                localEvents[index]["elapsedMs"] = max(0, end - start)
                localEvents[index]["state"] = state
                if state == "answered" { localEvents[index]["responseMs"] = max(0, end - start) }
                journal(localEvents[index])
            }
        }
        do {
            let (reply, appliedEdit) = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: {
                job.cancel()
            }
            answer = Self.usage(reply)
            answer["textOnly"] = appliedEdit != nil
            answer["model"] = reply.model ?? model.model
            let responseTrace = RequestTrace.record(
                home: config.home, environment: config.environment, name: "intent-response",
                payload: ["requestID": id.uuidString, "route": model.provider, "text": reply.text].merging(answer) {
                    _, value in value
                }, snapshot: true)
            answer["responseTrace"] = responseTrace as Any? ?? NSNull()
            guard localRequest?.id == id, !Task.isCancelled else { throw CancellationError() }
            let changes: [TaskUpdate]
            if let appliedEdit, let addressed = request?.addressed {
                // The response is always inert text, even if it resembles a task command.
                let label = appliedEdit.isTranslation ? "Translate" : "Polish"
                changes = [
                    try TaskUpdate(
                        compact: [
                            "kind": TaskUpdate.inputKind, "key": label.lowercased(),
                            "title": label, "result": reply.text,
                        ], addressed: addressed)
                ]
            } else {
                changes = try Self.updates(reply.text, request: request)
            }
            localAnswer = model.provider
            answeredRequestID = id
            state = "answered"
            return changes
        } catch {
            if job.isCancelled || Task.isCancelled || localRequest?.id != id {
                state = "cancelled"
                throw CancellationError()
            }
            if let rejection = error as? DetectionResponseFailure { throw CoreFailure(rejection.problem) }
            if CoreProblem.of(error) != nil { throw error }
            let detail = String(error.localizedDescription.prefix(240))
            throw CoreFailure(
                CoreProblem(
                    "model.local_failed", ["model": model.model, "reason": detail],
                    text: "本地意图识别失败（\(model.model)）：\(detail)"))
        }
    }

    private static func usage(_ reply: LocalModelReply) -> [String: Any] {
        let counts: [String: Int?] = [
            "inputTokens": reply.inputTokens, "outputTokens": reply.outputTokens,
            "cachedInputTokens": reply.cachedInputTokens, "cacheWriteInputTokens": reply.cacheWriteInputTokens,
        ]
        return counts.compactMapValues { $0.map(Double.init) }
    }

    private func journal(_ event: [String: Any]) {
        RequestTrace.record(home: config.home, environment: config.environment, name: "intent-event", payload: event)
    }

    package func spendSnapshot() -> [String: Any] {
        // Historical local files are preserved, but cannot represent current cloud charges or limits.
        let model = try? local.get()
        return [
            "source": model?.provider ?? "unavailable",
            "status": model == nil ? "unavailable" : "managed_by_agent", "totalUsd": NSNull(),
            "capUsd": NSNull(),
        ]
    }
}
