import Foundation
import OpenHootConfiguration
import OpenHootContracts

/// A card can consume one utterance from the current microphone. Visibility alone never
/// opens a microphone, authorizes a tool, or lets another turn inherit a decision.
@MainActor
package final class VoiceCardListener {
    private struct Binding {
        let id: UUID
        // Even reopening the same card on the same microphone is a new listening window.
        let token = UUID()
        let address: VoiceTurnAddress
        let mic: String
        let card: ReviewSpeechCard
        var armed = false
        var consumed = false
    }

    private let model: any VoiceModel
    private let modelWait: VoiceModelWait
    private var finishWait: VoiceModelWait.Finish?
    private let send: (VoiceResponse) -> Void
    private var expected: (VoiceTurnAddress, ReviewSpeechCard.Kind)?
    private var binding: Binding?
    private var judging: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    package var onState: ((UUID, SpokenReplyState) -> Void)?
    package var onDecision: ((UUID, ReviewSpeechDecision, String) -> Void)?

    init(model: any VoiceModel, send: @escaping (VoiceResponse) -> Void, modelWait: VoiceModelWait) {
        self.model = model
        self.modelWait = modelWait
        self.send = send
    }

    func expect(_ address: VoiceTurnAddress, kind: ReviewSpeechCard.Kind) {
        end()
        expected = (address, kind)
    }

    func end() {
        expected = nil
        detach()
    }

    private func detach() {
        finishWait?()
        finishWait = nil
        judging?.cancel()
        judging = nil
        timer?.cancel()
        timer = nil
        guard let old = binding else { return }
        binding = nil
        if !old.consumed { send(.init(old.address, .stopListening(card: old.token))) }
        onState?(old.id, .unavailable)
    }

    /// The queue supplies the visible card and the local capture supplies the mic ID.
    /// Wait for the helper to bind them before showing a listening indicator.
    package func present(_ id: UUID?, card: ReviewSpeechCard?, captureID: String?) {
        if let binding, binding.id == id, binding.mic == captureID, binding.card == card { return }
        detach()
        guard let (address, kind) = expected, let id, let card, card.kind == kind, let mic = captureID else { return }
        let live = Binding(id: id, address: address, mic: mic, card: card)
        binding = live
        onState?(id, .preparing)
        send(.init(address, .listen(card: live.token, captureID: mic)))
    }

    func update(_ state: VoiceSessionState) {
        guard let b = binding else { return }
        guard b.mic == state.captureID, b.address.session == state.id, b.address.revision == state.revision,
            state.notice != .conversationLost, !(state.speaking && b.consumed)
        else { return detach() }
        if !b.armed, state.replyCardID == b.token {
            binding?.armed = true
            onState?(b.id, .listening)
        }
    }

    /// The island receives the helper's snapshot before the local voice model does.
    /// Even a momentary hold retires the native ticket. Read both flags from one
    /// snapshot, so the start of a spoken answer cannot appear to be a correction.
    package func requiresInputHold(in snapshot: CoreState, visible: UUID?) -> Bool {
        guard snapshot.voicePending == true else { return false }
        guard let state = snapshot.voiceSession, let binding, state.speaking, state.pending == 0,
            state.notice != .conversationLost, state.replyCardID == binding.token,
            state.id == binding.address.session, state.revision == binding.address.revision
        else { return true }
        return !listening(to: visible, captureID: state.captureID)
    }

    private func listening(to id: UUID?, captureID: String?) -> Bool {
        guard let b = binding else { return false }
        return b.id == id && b.mic == captureID && b.armed && !b.consumed
    }

    package func partial(_ transcript: DictationTranscript) {
        guard let b = binding, listening(to: b.id, captureID: transcript.id) else { return }
        let empty = transcript.text.isEmpty && transcript.unconfirmed.isEmpty
        onState?(b.id, empty ? .listening : .hearing(transcript.text, tentative: transcript.unconfirmed))
    }

    func receive(_ address: VoiceTurnAddress, card id: UUID, captureID: String, text: String) {
        guard let b = binding, b.address == address, b.token == id, listening(to: b.id, captureID: captureID),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= AppMessage.maximumSteerBytes
        else { return }
        binding?.consumed = true
        // A clarification goes straight to the suspended turn. Only a visible native
        // confirmation needs the original reply policy and an isolated model decision.
        guard b.card.kind == .confirmation else { return deliver(.answer, text, for: b) }
        guard text.utf8.count <= 1024, b.card.text.count <= ReplyJudgePolicy.maximumCardCharacters else {
            return deliver(.answer, text, for: b)
        }
        onState?(b.id, .judging(text))
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.deliver(.answer, text, for: b)
        }
        judging = Task { [weak self, model] in
            let decision: ReviewSpeechDecision
            do {
                try Task.checkCancellation()
                let policy = try ReplyJudgePolicy.load()
                let input = try ReplyJudgePolicy.message(b.card, heard: text)
                let request = VoiceModelRequest(
                    input: [.words(role: "user", text: input)], draft: nil, canNavigate: false, judge: policy.prompt)
                self?.finishWait = self?.modelWait.begin()
                let reply = try await model.respond(request) { _ in }
                decision =
                    reply.name == policy.prompt.name
                    ? ReplyJudgePolicy.decision(reply.arguments, for: b.card) : .answer
            } catch {
                decision = .answer
            }
            guard !Task.isCancelled else { return }
            self?.deliver(decision, text, for: b)
        }
    }

    private func deliver(_ decision: ReviewSpeechDecision, _ text: String, for b: Binding) {
        guard binding?.token == b.token,
            binding?.consumed == true
        else { return }
        finishWait?()
        finishWait = nil
        timer?.cancel()
        timer = nil
        judging?.cancel()
        judging = nil
        binding = nil
        onState?(b.id, .heard(text))
        onDecision?(b.id, decision, text)
    }
}
