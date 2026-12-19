import Foundation
import OpenHootContracts

/// A single tentative RPC. The predictor has no desktop host. Losing a race
/// closes the mailbox immediately, even if the provider ignores cancellation.
@MainActor
final class SkydiveDraft {
    typealias Predictor = @MainActor (String) async throws -> SkydiveProposal?
    let words: String
    let slot: SkydiveSpeechSlot?
    let surface: SkydiveScreenContext
    let reservation: UUID
    let evidence: SkydivePerception.Snapshot
    let expires: ContinuousClock.Instant
    private let started = ContinuousClock.now
    private let responses: AsyncStream<SkydiveProposal>
    private let mailbox: AsyncStream<SkydiveProposal>.Continuation
    private let prediction: Task<Void, Never>
    private let timeout: Task<Void, Never>
    private let trace: SkydiveWorkTrace

    init(
        words: String, surface: SkydiveScreenContext, snapshot: SkydivePerception.Snapshot,
        input: String, slot: SkydiveSpeechSlot? = nil, report: @escaping SkydiveWorkTrace.Report = { _ in },
        predict: @escaping Predictor
    ) {
        self.words = words
        self.slot = slot
        self.surface = surface
        reservation = snapshot.command
        evidence = snapshot
        // An old observation never gets a fresh lifetime by starting inference.
        expires = snapshot.expires
        (responses, mailbox) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        trace = SkydiveWorkTrace(.prediction, detail: surface.app, report: report)
        prediction = Task { [mailbox, trace] in
            defer { mailbox.finish() }
            guard !Task.isCancelled else { return }
            do {
                guard let proposal = try await predict(input), !Task.isCancelled else {
                    trace.update(.discarded, detail: "no_proposal")
                    return
                }
                trace.update(.ready)
                mailbox.yield(proposal)
            } catch {
                trace.update(Task.isCancelled ? .discarded : .failed)
            }
        }
        timeout = Task { [mailbox, prediction, expires, trace] in
            do { try await Task.sleep(until: expires, clock: .continuous) } catch { return }
            trace.update(.discarded, detail: "timeout")
            mailbox.finish()
            prediction.cancel()
        }
    }

    func adopt(_ tool: String) {
        trace.update(.used, detail: tool)
    }

    func discard(_ reason: String? = nil) {
        trace.update(.discarded, detail: reason)
        timeout.cancel()
        mailbox.finish()
        prediction.cancel()
    }

    func matches(_ text: String, surface: SkydiveScreenContext?, snapshot: SkydivePerception.Snapshot?) -> Bool {
        !prediction.isCancelled && expires > .now && evidence.usable(on: surface)
            && (slot?.accepts(text, final: true) ?? words.utf8.elementsEqual(text.utf8))
            && reservation == snapshot?.command
    }

    static func sealed(_ words: String) -> Bool {
        words.last.map { ".。!?！？".contains($0) } == true
    }

    // The budget includes time already spent while the user was speaking.
    // A late, still-open fragment gets only a brief handoff. A fully formed
    // or already advanced prediction can complete inside its original lease.
    static func allowance(lead: Duration, complete: Bool) -> Duration {
        if !complete && lead < .milliseconds(180) { return .milliseconds(75) }
        return max(.zero, .milliseconds(1500) - lead)
    }

    func firstCall(for request: String) async -> SkydiveProposal? {
        let remaining = Self.allowance(lead: .now - started, complete: slot != nil || Self.sealed(words))
        let handoff = Task { [mailbox, prediction, trace] in
            do { try await Task.sleep(for: remaining) } catch { return }
            trace.update(.discarded, detail: "timeout")
            mailbox.finish()
            prediction.cancel()
        }
        defer { handoff.cancel() }
        var iterator = responses.makeAsyncIterator()
        guard let proposal = await iterator.next() else { return nil }
        if let slot { return slot.bind(proposal, to: request) }
        return proposal
    }

    /// Only transfer calls grounded in the adopted control list. The normal
    /// planner handles unbound input, new targets, and other native tools.
    static func grounded(_ action: SkydiveAction, references: Set<String>) -> Bool {
        typealias Object = [String: Any]
        guard let data = action.arguments, let args = try? JSONSerialization.jsonObject(with: data) as? Object
        else { return false }
        if action.target == "desktop_launch" { return args.keys.allSatisfy { $0 == "app" } }
        func bound(_ fields: Object) -> Bool {
            guard let ref = fields["ref_id"] as? String, references.contains(ref) else { return false }
            return fields["app"] == nil && fields["window_id"] == nil && fields["xy"] == nil
        }
        if action.target != "desktop_batch" { return SkydiveProposal.tools.contains(action.target) && bound(args) }
        guard let encoded = args["commands_json"] as? String,
            let steps = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [Object]
        else { return false }
        var hasInput = false
        for step in steps {
            guard let command = step["command"] as? String,
                let fields = (step["args"] ?? Object()) as? Object, fields["app"] == nil, fields["window_id"] == nil
            else { return false }
            if command == "snapshot" || command == "find" || command == "wait" { continue }
            guard bound(fields) else { return false }
            hasInput = true
        }
        return hasInput
    }
}
