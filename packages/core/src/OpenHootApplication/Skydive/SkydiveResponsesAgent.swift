import Foundation
import OpenHootContracts
import OpenHootPorts

extension SkydiveServices {
    package static func responses(
        speech: @escaping () throws -> any TranscriptionStream,
        prepareSpeech: @escaping @MainActor @Sendable () async -> Void = {}
    ) -> Self {
        let agent = SkydiveResponsesAgent()
        var services = Self(
            speech: speech, prepareSpeech: prepareSpeech, release: agent.release,
            beginCodex: agent.begin, resetCodex: agent.reset,
            steer: agent.steer,
            control: agent.control, decide: agent.decide, codexPlan: agent.plan)
        services.inference = agent.bridge
        services.signals = agent.signals
        return services
    }
}

/// One listening session. The Mac owns the sockets, this actor owns which
/// response a receipt belongs to and the only path from a call to a tool.
@MainActor
final class SkydiveResponsesAgent {
    typealias Object = [String: Any]
    typealias Policy = SkydiveResponsePolicy
    let bridge = SkydiveInferenceBridge()
    let signals = SkydiveSignals()
    var choice = SkydiveCodexSelection()
    private var definitions: Data?
    private(set) var policy: Policy?
    private var warmup: Task<Void, Never>?
    private var history: (connection: UUID, id: String, tokens: Int)?
    private var generation = UUID()
    private var controlTail: (id: UUID, task: Task<String, Error>)?
    private var memory = SkydiveWorkingMemory()
    private typealias Receipt = (text: String, frame: Int?, failed: Bool)
    private struct LeadingRead {
        let response: String
        let call: Call
        let task: Task<Receipt, Error>
    }
    var stream: Stream?
    var corrections: [String] = []
    var executing = false
    var revision = 0
    var acceptedUpdates = [String]()
    var fastUnavailable = false
    var webUnavailable = false

    func release() {
        reset()
        bridge.unbind()
        memory = SkydiveWorkingMemory()
        definitions = nil
        policy = nil
        fastUnavailable = false
        webUnavailable = false
    }

    func reset() {
        generation = UUID()
        signals.reflection.invalidate()
        controlTail?.task.cancel()
        warmup?.cancel()
        warmup = nil
        for lane in SkydiveLane.allCases { bridge.close(lane, connection: nil) }
        stream?.resolve(false)
        stream = nil
        history = nil
        corrections.removeAll()
        memory.didPresent(nil)
        executing = false
        revision = 0
        acceptedUpdates.removeAll()
    }

    func begin(_ catalog: Data, _ selection: SkydiveCodexSelection) throws {
        let policy = try configure(catalog, selection)
        guard bridge.bound, warmup == nil, history == nil else { return }
        let version = generation
        warmup = Task { [weak self] in
            guard let self else { return }
            defer { if version == generation { warmup = nil } }
            do {
                let connection = try await open(.main)
                let result = try await generate(
                    .main, connection: connection, instructions: policy.instructions,
                    input: [], tools: policy.mainTools, format: Policy.statusFormat, warm: true)
                guard version == generation, !Task.isCancelled, result.calls.isEmpty else { return }
                history = (connection, result.id, result.tokens)
            } catch {
                // Warming is optional. An incompatible prewarm must not block speech.
            }
        }
    }

    private func configure(_ catalog: Data, _ selection: SkydiveCodexSelection) throws -> Policy {
        if let policy, catalog == definitions, selection == choice { return policy }
        let next = try Policy(definitions: catalog)
        if definitions != nil { reset() }
        choice = selection
        definitions = catalog
        policy = next
        return next
    }

    func control(
        _ instructions: String, _ goal: String, _ view: SkydiveServices.ControlView,
        _ delta: @escaping @MainActor (String) throws -> Void
    ) async throws -> String {
        guard instructions == SkydiveVision.instructions else { throw SkydiveCodexIssue.isolation }
        var input = [Object]()
        if let before = view.before { input.append(user("Earlier view. Compare only.", before)) }
        input.append(user(goal, view.current))
        return try await toolFree(instructions, input, delta)
    }

    func decide(_ instructions: String, _ goal: String, _ delta: @escaping @MainActor (String) throws -> Void)
        async throws -> String
    {
        try await toolFree(instructions, [user(goal)], delta)
    }

    private func toolFree(
        _ instructions: String, _ input: [Object], _ delta: @escaping @MainActor (String) throws -> Void
    ) async throws -> String {
        // A retired read closes its connection asynchronously. Let it drain
        // before reusing this lane, without blocking observation or dispatch.
        let id = UUID()
        let version = generation
        let previous = controlTail?.task
        let job = Task { @MainActor [self] in
            if let previous { _ = await previous.result }
            try Task.checkCancellation()
            guard version == generation else { throw CancellationError() }
            return try await generate(
                .control, connection: open(.control), instructions: instructions, input: input, delta: delta
            ).text
        }
        controlTail = (id, job)
        defer { if controlTail?.id == id { controlTail = nil } }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }

    func plan(
        _ prompt: SkydivePlanPrompt, _ catalog: Data, _ selection: SkydiveCodexSelection,
        _ host: @escaping SkydiveHost, _ preview: SkydivePreviewHandler?, _ report: @escaping SkydiveCodexReporter
    ) async throws -> SkydivePlanResult {
        let policy = try configure(catalog, selection)
        let version = generation
        await warmup?.value
        try Task.checkCancellation()
        guard version == generation else { throw CancellationError() }
        defer {
            if version == generation {
                executing = false
                corrections.removeAll()
                acceptedUpdates.removeAll()
                stream?.resolve(false)
                stream = nil
            }
        }
        let reflection = signals.reflection
        reflection.check = { [weak self] evidence in
            guard let self, version == generation else { throw CancellationError() }
            return try await generate(
                .reflection, connection: open(.reflection),
                instructions: SkydiveReflection.instructions, input: [user(evidence)],
                format: SkydiveResponsesAPI.reflectionFormat
            ).text
        }
        reflection.report = preview
        defer {
            // A strategy check spans planner stages within one command.
            // SkydiveSignals.end owns cancellation and releases the callbacks.
            if version == generation, !signals.commandActive {
                reflection.invalidate()
                reflection.check = nil
                reflection.report = nil
            }
        }
        // Provider history can rotate while the task is still in flight. Only
        // retain public, task-local notes, separately from execution evidence.
        var notes = [String]()
        var noteRevision = revision
        var noteScope = signals.memoryScope
        var outputs = [Object]()
        var seen = Set<String>()
        var first = true
        while true {
            try Task.checkCancellation()
            let connection = try await open(.main)
            guard version == generation else { throw CancellationError() }
            let previous = history.flatMap {
                $0.connection == connection && $0.tokens < 32768 ? $0.id : nil
            }
            // Bind this decision to the page that supplied its context. A tool
            // can change the foreground before a receipt comes back.
            let scope = signals.memoryScope
            let view = signals.viewRevision
            var input = outputs
            if noteRevision != revision || noteScope != scope {
                notes.removeAll()
                noteRevision = revision
                noteScope = scope
            }
            let request = first || previous == nil ? try prompt(previous != nil) : ""
            let evidence = memory.context(for: scope, hasHistory: previous != nil, excluding: request)
            if previous == nil {
                // No dangling function_call_output on a new connection.
                let hints =
                    notes.isEmpty
                    ? "" : "\nUnverified earlier hypotheses. Recheck before use.\n" + notes.joined(separator: "\n")
                input = [user(request + evidence + hints)] + acceptedUpdates.map { user($0) }
            } else {
                if first || !evidence.isEmpty { input.append(user(request + evidence)) }
                input += corrections.map { user($0) }
            }
            if let update = signals.take() { input.append(user(update)) }
            if let evidence = reflection.take() { input.append(user(evidence)) }
            corrections.removeAll()
            executing = false
            let current = revision
            let result: Response
            var read: LeadingRead?
            var observed: Receipt?
            do {
                result = try await generate(
                    .main, connection: connection, instructions: policy.instructions,
                    input: input, tools: policy.mainTools, format: Policy.statusFormat,
                    previous: previous, preview: preview, report: report,
                    onRead: { [self, seen] id, call in
                        guard version == generation, current == revision, read == nil, policy.names.contains(call.name),
                            !seen.contains(call.id)
                        else { return }
                        let task = Task { @MainActor [self] in
                            try Task.checkCancellation()
                            guard version == generation else { throw CancellationError() }
                            return try await host("native-" + UUID().uuidString, call.name, call.arguments, .none)
                        }
                        read = LeadingRead(response: id, call: call, task: task)
                    })
            } catch WireFailure.missingHistory where previous != nil {
                history = nil
                continue
            } catch {
                // The host has one dispatch slot. Drain it even if the socket
                // failed, so a late reply cannot interfere with the next turn.
                read?.task.cancel()
                _ = await read?.task.result
                throw error
            }
            guard !Task.isCancelled, version == generation else {
                read?.task.cancel()
                _ = await read?.task.result
                throw CancellationError()
            }
            executing = true
            if let read {
                if result.superseded || result.id != read.response {
                    read.task.cancel()
                    _ = await read.task.result
                } else {
                    observed = try await withTaskCancellationHandler {
                        try await read.task.value
                    } onCancel: {
                        read.task.cancel()
                    }
                    guard result.calls.first == read.call else { throw SkydiveCodexIssue.isolation }
                }
                try Task.checkCancellation()
                guard version == generation else { throw CancellationError() }
            }
            first = false
            outputs.removeAll(keepingCapacity: true)
            for call in result.calls {
                guard policy.names.contains(call.name), seen.insert(call.id).inserted else {
                    throw SkydiveCodexIssue.isolation
                }
            }
            history = (connection, result.id, result.tokens)
            memory.didPresent(scope)
            // An overlapping read can finish after a correction. Only the
            // validated final item can publish progress, never the early copy.
            func publish(_ update: SkydiveCodexPreview?) {
                guard let update, !result.superseded, current == revision, corrections.isEmpty,
                    version == generation, !Task.isCancelled
                else { return }
                preview?(update)
            }
            guard !result.calls.isEmpty else {
                // A locally queued update supersedes even a terminal answer or a
                // request for more speech. The next decision gets the update once.
                if !corrections.isEmpty { continue }
                // When evidence is missing, consume an outstanding observation
                // once. Never stall independent inputs or a completed answer.
                let needsEvidence = Policy.needsObservation(result.text)
                if needsEvidence {
                    await signals.eye.finish()
                    try Task.checkCancellation()
                    guard version == generation else { throw CancellationError() }
                    if current != revision || !corrections.isEmpty { continue }
                    if view == signals.viewRevision, let update = signals.eye.takeForGap() {
                        outputs.append(user(update))
                        continue
                    }
                }
                if needsEvidence, let check = reflection.take() {
                    outputs.append(user(check))
                    continue
                }
                if needsEvidence, let pending = signals.opening {
                    signals.opening = nil
                    let evidence = try? await pending.value
                    try Task.checkCancellation()
                    guard version == generation else { throw CancellationError() }
                    if current != revision || !corrections.isEmpty { continue }
                    if let evidence, !evidence.failed, evidence.frame != nil, view == signals.viewRevision {
                        outputs.append(user(evidence.text))
                        continue
                    }
                }
                let outcome = try Policy.outcome(
                    result.text,
                    canInspect: seen.isEmpty && !policy.names.isDisjoint(with: SkydiveAction.streamableReads))
                publish(result.update)
                if case .answer(let answer) = outcome, answer != "—", answer != "WAIT_FOR_SPEECH" {
                    preview?(.reply(answer))
                }
                return outcome
            }
            publish(result.update)
            var inputFailed = false
            for (index, call) in result.calls.enumerated() {
                try Task.checkCancellation()
                guard version == generation else { throw CancellationError() }
                // After a failed copy the clipboard can still contain unrelated private data.
                let skip = inputFailed && (!call.isObservation || call.name == "desktop_clipboard_get")
                // All siblings were chosen on the same view. A concurrent read
                // cannot transfer an earlier input to a different foreground.
                let changed = view != signals.viewRevision
                let active = !skip && !changed && !result.superseded && current == revision && corrections.isEmpty
                if active, let finding = call.finding, memory.learn(finding, on: scope) {
                    publish(.learning(finding))
                }
                if active, let progress = call.progress { reflection.milestone = progress }
                if active, let progress = call.progress, result.update != .progress(progress) {
                    publish(.progress(progress))
                }
                let text: String
                if index == 0, let observed {
                    text = (observed.failed ? "Failed: " : "") + observed.text
                } else if result.superseded || current != revision || !corrections.isEmpty {
                    text = "Not executed. The instruction changed. Reassess the updated goal."
                } else if skip {
                    text = "Not executed. A preceding input failed or was uncertain. Reassess from the latest evidence."
                } else if changed && !call.isObservation {
                    inputFailed = true
                    text = "Not executed. The view changed during this decision. Use the updated foreground."
                } else if call.name == "shell", !signals.canSendInput() {
                    inputFailed = true
                    text = "Not executed. Newer speech is pending."
                } else if call.name == "shell" {
                    signals.sendingInput()
                    let receipt = try await shell(call, report: report)
                    text = signals.tag("hand") + " shell\n" + receipt
                } else {
                    let key = "native-" + UUID().uuidString
                    let next = result.calls.dropFirst(index + 1).first?.queuedStep ?? .none
                    let receipt = try await host(key, call.name, call.arguments, next)
                    guard version == generation else { throw CancellationError() }
                    if receipt.failed && !call.isObservation { inputFailed = true }
                    text = (receipt.failed ? "Failed: " : "") + receipt.text
                }
                guard version == generation else { throw CancellationError() }
                if active, scope != nil, current == revision, let note = call.progress, notes.last != note,
                    SkydiveWorkingMemory.reusable(note)
                {
                    notes.append(note)
                    if notes.count > 4 { notes.removeFirst() }
                }
                if active {
                    memory.record(call.name, read: call.isObservation, result: text, on: scope)
                }
                outputs.append(["type": "function_call_output", "call_id": call.id, "output": text])
            }
        }
    }

    private func shell(_ call: Call, report: SkydiveCodexReporter) async throws -> String {
        guard let args = try? JSONSerialization.jsonObject(with: call.arguments) as? Object, args.count == 1,
            let command = args["command"] as? String, !command.isEmpty, command.utf8.count <= 16384,
            !command.contains("\0")
        else { return "Not executed. Expected one nonempty command string." }
        let id = UUID()
        report(.init(id: id, tool: .shell, state: .started), nil)
        do {
            let result = try await bridge.request(.main, .shell(command))
            let text = String(decoding: result.data, as: UTF8.self)
            let receipt = SkydiveCodexActivity.Receipt(shellResult: text)
            let ok = if case .shell(.exit(0), _, _)? = receipt { true } else { false }
            report(
                .init(id: id, tool: .shell, state: ok ? .returned : .failed, receipt: receipt),
                command.hashValue)
            return text
        } catch {
            report(.init(id: id, tool: .shell, state: .failed), command.hashValue)
            throw error
        }
    }
}
