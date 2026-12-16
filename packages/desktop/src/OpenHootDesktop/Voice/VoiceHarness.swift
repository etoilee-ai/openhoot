import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import OpenHootContracts

@MainActor
protocol VoiceComputer: AnyObject {
    var voiceGeneration: UUID? { get }
    func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID) async throws -> LocalToolOutput
    func dismissVoiceReview()
}

extension ConnectorLibrary: VoiceComputer {}

/// One explicitly opened conversation. New speech replaces the request in flight. Wait for any
/// native input operation to retire before starting its successor, even across a fast restart.
@MainActor
package final class VoiceHarness {
    private let model: any VoiceModel
    private let computer: any VoiceComputer
    private let send: (VoiceResponse) -> Void
    private let invalidate: () -> Void
    private var session: String?
    private var active: VoiceTurnAddress?
    private var highest = 0
    private var observed = 0
    private var worker: Task<Void, Never>?
    package let cards: VoiceCardListener
    package var ask: ((ReviewSpeechCard) async -> String?)?
    private var asking = false
    private var gate: CheckedContinuation<Void, Never>?
    private var pending = false
    private var preparing: Int?
    /// Bound on explicit local start. A reconnect cannot inherit this conversation's device.
    private var device: UUID?
    private var usedDevice = false
    private var history: [VoiceItem] = []
    private var pictures = VoicePictures()
    private var preview: (utterance: Int, time: Date, window: UUID, item: VoiceItem)?
    private var writing = false
    private var uncertain = false
    private var lastPlan: [VoicePlanStep] = []
    private var performed = false

    package convenience init(
        connectors: ConnectorLibrary, presence: ComputerUsePresence, send: @escaping (VoiceResponse) -> Void
    ) {
        self.init(
            model: ChatGPTPlan.shared, computer: connectors, send: send, invalidate: { presence.invalidateActions() })
    }

    init(
        model: any VoiceModel, computer: any VoiceComputer, send: @escaping (VoiceResponse) -> Void,
        invalidate: @escaping () -> Void
    ) {
        cards = VoiceCardListener(model: model, send: send)
        self.model = model
        self.computer = computer
        self.send = send
        self.invalidate = invalidate
    }

    package func begin(_ id: String) {
        guard session != id else { return }
        end()
        session = id
        device = computer.voiceGeneration
    }

    package func end() {
        cancel()
        session = nil
        highest = 0
        observed = 0
        device = nil
        usedDevice = false
        pending = false
        preparing = nil
        history.removeAll()
        lastPlan.removeAll()
        uncertain = false
        performed = false
        clearScreen()
    }

    package func clearScreen() {
        pictures = VoicePictures()
        preview = nil
    }

    package func sample(_ screen: TaskScreen?, image: Data?, time: Date) {
        guard session != nil, computer.voiceGeneration != nil, let screen else { return clearScreen() }
        pictures.append(screen, image: image, time: time)
        if preview?.window != pictures.window { preview = nil }
    }

    package func update(_ state: VoiceSessionState) {
        guard session == state.id, state.revision >= observed else { return }
        observed = state.revision
        pending = state.speaking || state.pending > 0
        preparing = state.preparingRevision
        cards.update(state)
        if let active, state.revision > active.revision || state.notice == .conversationLost { cancel() }
        if !pending || preparing == active?.revision { releaseGate() }
    }

    package func receive(_ request: VoiceRequest) {
        let address = request.address
        guard let session, address.session == session else { return }
        switch request.command {
        case .stop:
            if address == active {
                cancel()
                lastPlan.removeAll()
                preview = nil
                performed = false
            }
        case .authorization:
            // Earlier helpers could request a blanket grant. Only native action reviews apply now.
            break
        case .reply(let id, let mic, let text):
            guard active == address, !pending else { return }
            cards.receive(address, card: id, captureID: mic, text: text)
        case .input(let text, let draft, let utterance):
            guard address.revision > highest, (1...AppMessage.maximumSteerBytes).contains(text.utf8.count),
                !draft || utterance != nil
            else { return }
            let previous = worker
            cancel()
            performed = false
            highest = address.revision
            active = address
            if !draft { remember(.words(role: "user", text: text)) }
            send(.init(address, .received))
            // Keep all confirmed words in order, but coalesce stale revisions already overtaken
            // on the helper. They must not start a billable request while a correction is queued.
            guard address.revision >= observed else { return }
            worker = Task { [weak self] in
                await previous?.value
                guard let self, self.active == address, !Task.isCancelled,
                    address.revision >= self.observed
                else { return }
                do {
                    try await self.run(address, text: text, draft: draft, utterance: utterance)
                } catch {
                    guard self.active == address, !Task.isCancelled else { return }
                    // A speculative failure is not the result of the user's unfinished instruction.
                    if !draft {
                        let failure = error as? VoiceServiceError ?? .network
                        if failure == .declined {
                            self.active = nil
                            self.lastPlan.removeAll()
                            self.remember(
                                .words(role: "assistant", text: "The user cancelled this step. Do not retry it."))
                            self.send(.init(address, .cancelled))
                        } else {
                            self.finish(address, reply: failure.localizedDescription, failed: true)
                        }
                    }
                }
            }
        }
    }

    private func cancel() {
        cards.end()
        if asking { computer.dismissVoiceReview() }
        asking = false
        if writing {
            uncertain = true
            invalidate()
            computer.dismissVoiceReview()
        }
        writing = false
        active = nil
        worker?.cancel()
        releaseGate()
    }

    private func releaseGate() {
        let old = gate
        gate = nil
        old?.resume()
    }

    private func check(_ address: VoiceTurnAddress) throws {
        guard !Task.isCancelled, address == active else { throw CancellationError() }
    }

    private func settled(_ address: VoiceTurnAddress) async throws {
        try check(address)
        while pending {
            await withCheckedContinuation { gate = $0 }
            try check(address)
        }
    }

    private func remember(_ item: VoiceItem) {
        history.append(item)
        while history.count > 36 || history.reduce(0, { $0 + $1.size }) > 196_608 {
            history.removeFirst()
        }
    }

    private func finish(_ address: VoiceTurnAddress, reply: String, failed: Bool) {
        guard active == address, !Task.isCancelled else { return }
        active = nil
        if !failed { lastPlan.removeAll() }
        remember(.words(role: "assistant", text: reply))
        send(.init(address, failed ? .failed(reply) : .completed(reply)))
    }

    private func run(
        _ address: VoiceTurnAddress, text: String, draft: Bool, utterance: Int?
    ) async throws {
        var input = history
        if draft {
            input.append(.words(role: "user", text: "[Partial speech, generation \(address.revision)]\n" + text))
        }
        if !lastPlan.isEmpty {
            let list = lastPlan.map { $0.status.rawValue + " " + $0.step }.joined(separator: "\n")
            input.append(
                .words(role: "assistant", text: "Previous checklist. Reconsider against the latest request.\n" + list))
        }
        let connection = device == computer.voiceGeneration ? device : nil
        let window = pictures.window
        if connection != nil, let screen = pictures.item(draft: draft) { input.append(screen) }
        if !draft {
            if let preview, preview.window == window, preview.utterance == utterance,
                Date().timeIntervalSince(preview.time) < 2,
                connection != nil
            {
                input.append(preview.item)
            }
            preview = nil
        }
        if uncertain {
            input.append(
                .words(
                    role: "assistant",
                    text:
                        "A previous operation was interrupted. Check the window before acting. Never repeat an uncertain operation blindly."
                ))
        }
        var calls: Set<String> = []
        var attempted = false
        var missingEvidence = false
        var rejected = 0
        for _ in 0..<(draft ? 1 : 32) {
            try check(address)
            let navigate = draft && connection != nil && usedDevice && preparing == address.revision
            let request = VoiceModelRequest(input: input, draft: draft ? address.revision : nil, canNavigate: navigate)
            let reply = try await model.respond(request) { [weak self] line in
                guard let self, self.active == address, !draft, !self.pending else { return }
                self.send(.init(address, .progress(line)))
            }
            try check(address)
            if !draft { try await settled(address) }
            guard calls.insert(reply.callID).inserted,
                let args = try? JSONSerialization.jsonObject(with: Data(reply.arguments.utf8)) as? [String: Any]
            else { throw VoiceServiceError.invalidCall }
            if reply.name != "session_plan" { input = input.compactMap(\.withoutPictures) }
            input += reply.items
            if reply.name == "voice_reply" {
                guard !draft else { return }
                guard let kind = args["kind"] as? String, ["answer", "performed", "blocked"].contains(kind),
                    let message = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    (1...8192).contains(message.count)
                else { throw VoiceServiceError.invalidCall }
                if kind == "performed" && (!performed || uncertain) {
                    guard !missingEvidence else { throw VoiceServiceError.noAction }
                    missingEvidence = true
                    input.append(
                        .result(
                            call: reply.callID,
                            text: "No completed action. Use Computer Use now or explain the blocker.", pictures: []))
                    continue
                }
                if kind == "answer" && attempted && !performed { throw VoiceServiceError.noAction }
                finish(address, reply: message, failed: kind == "blocked")
                return
            }
            if reply.name == "ask", !draft {
                let card = try Self.question(args)
                let words = try await clarification(card, address)
                try check(address)
                remember(.words(role: "assistant", text: card.text))
                remember(.words(role: "user", text: words))
                input.append(.result(call: reply.callID, text: "Question answered.", pictures: []))
                input.append(.words(role: "user", text: words))
                // Answers may change the target. A preceding action is not evidence for the new request.
                performed = false
                attempted = false
                continue
            }
            if reply.name == "session_plan", !draft {
                guard let steps = try? JSONDecoder().decode(Plan.self, from: Data(reply.arguments.utf8)).steps,
                    steps.count <= 32, steps.filter({ $0.status == .inProgress }).count <= 1,
                    steps.allSatisfy({
                        !$0.step.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.step.count <= 240
                    })
                else { throw VoiceServiceError.unsupported }
                lastPlan = steps
                send(.init(address, .plan(steps)))
                input.append(.result(call: reply.callID, text: "Checklist updated.", pictures: []))
                continue
            }

            guard let tool = ConnectorLibrary.voiceTools.first(where: { $0.name == reply.name }) else {
                throw VoiceServiceError.unsupported
            }
            guard let connection, connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
            let native: LocalToolArguments
            let scroll: Int?
            do {
                native = try tool.arguments(args)
                scroll = try native.draftNavigation(tool.name)
            } catch {
                guard !draft else { return }
                rejected += 1
                guard rejected <= 2 else { throw VoiceServiceError.unsupported }
                if !tool.isReadOnly {
                    attempted = true
                    performed = false
                }
                let problem = String(error.localizedDescription.prefix(512))
                input.append(
                    .result(call: reply.callID, text: "Invalid Computer Use arguments. " + problem, pictures: []))
                continue
            }
            if draft {
                guard
                    VoiceModelRequest.draftTools.contains(tool.name)
                        || (navigate && scroll == address.revision && preparing == address.revision)
                else { return }
            } else if scroll != nil {
                throw VoiceServiceError.unsupported
            }
            let controlsInput =
                !tool.isReadOnly
                || (tool.name == "read_content"
                    && DesktopComputerUse.usesInput(tool.name, source: native.strings["source"]))
            if controlsInput {
                attempted = true
                if !tool.isReadOnly { performed = false }
                if uncertain {
                    input.append(
                        .result(
                            call: reply.callID,
                            text: "Check the result with observe or inspect before any further action.", pictures: []))
                    continue
                }
                // This is a direct call inside the explicitly started voice session. The
                // connector still binds and reviews sensitive actions, gestures and batches.
                try check(address)
                guard device == connection, computer.voiceGeneration == connection,
                    draft ? preparing == address.revision : !pending
                else { throw VoiceServiceError.incomplete }
            }
            var raw = args
            if !draft, ["act", "type_text", "press_key"].contains(tool.name), raw["picture"] == nil {
                raw["picture"] = true
            }
            let result: LocalToolOutput
            do {
                writing = controlsInput
                if tool.policy.requiresConfirmation {
                    cards.expect(address, kind: .confirmation)
                }
                defer {
                    if active == address {
                        writing = false
                        cards.end()
                    }
                }
                result = try await computer.callVoiceTool(tool.name, arguments: raw, connection: connection)
                try check(address)
            } catch is LocalToolOutcomeUnknown {
                try check(address)
                uncertain = true
                throw VoiceServiceError.uncertain
            } catch {
                try check(address)
                if error is ActInterruption { throw VoiceServiceError.incomplete }
                guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
                rejected += 1
                guard rejected <= 2 else { throw VoiceServiceError.noAction }
                let reason =
                    error is LocalToolError
                    ? String(error.localizedDescription.prefix(1000)) : "Computer Use unavailable."
                input.append(.result(call: reply.callID, text: "Rejected. " + reason, pictures: []))
                continue
            }
            let detail = String(String(decoding: result.data, as: UTF8.self).prefix(48_000))
            switch result.outcome {
            case .interrupted:
                uncertain = true
                throw VoiceServiceError.incomplete
            case .declined:
                throw VoiceServiceError.declined
            case .reply:
                guard tool.policy.requiresConfirmation,
                    let info = try? JSONDecoder().decode([String: String].self, from: result.data),
                    info["status"] == "user_reply", let words = info["userReply"], !words.isEmpty
                else { throw VoiceServiceError.invalidCall }
                input.append(.result(call: reply.callID, text: "No approval. No action taken.", pictures: []))
                input.append(.words(role: "user", text: words))
                remember(.words(role: "user", text: words))
                attempted = false
                performed = false
                continue
            case .returned: break
            }
            rejected = 0
            if ["observe", "inspect"].contains(tool.name) { uncertain = false }
            if draft {
                if let utterance, tool.isReadOnly, window == pictures.window {
                    let latest = result.pictures.last
                    let images = latest.flatMap { $0.mimeType == "image/jpeg" ? [$0.data] : nil } ?? []
                    preview = (
                        utterance, Date(), window,
                        .screen(
                            text: "[Untrusted Computer Use observation while speaking]\n" + detail, pictures: images)
                    )
                }
                return
            }
            if controlsInput && !tool.isReadOnly && tool.name != "confirm" {
                performed = true
                usedDevice = true
                clearScreen()
                remember(
                    .words(
                        role: "assistant",
                        text: "Computer Use ran \(tool.name). Check the current state before repeating."))
            }
            input.append(
                .result(
                    call: reply.callID, text: detail.isEmpty ? "No text returned." : detail, pictures: result.pictures))
        }
        if !draft { throw VoiceServiceError.steps }
    }

    private struct Plan: Decodable {
        let steps: [VoicePlanStep]
    }

    private static func question(_ args: [String: Any]) throws -> ReviewSpeechCard {
        guard Set(args.keys).isSubset(of: ["question", "options"]),
            let question = (args["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            (1...320).contains(question.count), args["options"] == nil || args["options"] is [String]
        else { throw VoiceServiceError.invalidCall }
        let options = ((args["options"] as? [String]) ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard options.count <= 3, Set(options).count == options.count,
            options.allSatisfy({ (1...36).contains($0.count) && !$0.contains(where: \.isNewline) })
        else { throw VoiceServiceError.invalidCall }
        return ReviewSpeechCard(kind: .question, text: question, options: options, freeAnswer: true)
    }

    private func clarification(_ card: ReviewSpeechCard, _ address: VoiceTurnAddress) async throws -> String {
        guard let ask else { throw VoiceServiceError.unsupported }
        cards.expect(address, kind: .question)
        asking = true
        defer {
            if active == address {
                asking = false
                cards.end()
            }
        }
        guard let words = await ask(card), !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            words.utf8.count <= AppMessage.maximumSteerBytes
        else { throw VoiceServiceError.declined }
        return words
    }
}
