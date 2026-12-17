import Foundation
import OpenHootContracts

/// A single tentative RPC. The predictor has no desktop host. Losing a race
/// closes the mailbox immediately, even if the provider ignores cancellation.
@MainActor
final class SkydiveDraft {
    typealias Predictor = @MainActor (String) async throws -> SkydiveProposal?
    let words: String
    let surface: SkydiveScreenContext
    let reservation: UUID
    let expires: ContinuousClock.Instant
    private let responses: AsyncStream<SkydiveProposal>
    private let mailbox: AsyncStream<SkydiveProposal>.Continuation
    private let prediction: Task<Void, Never>
    private let timeout: Task<Void, Never>

    init(
        words: String, surface: SkydiveScreenContext, snapshot: SkydivePerception.Snapshot,
        input: String, predict: @escaping Predictor
    ) {
        self.words = words
        self.surface = surface
        reservation = snapshot.command
        // An old observation never gets a fresh lifetime by starting inference.
        expires = snapshot.expires
        (responses, mailbox) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        prediction = Task { [mailbox] in
            defer { mailbox.finish() }
            guard !Task.isCancelled, let proposal = try? await predict(input), !Task.isCancelled else { return }
            mailbox.yield(proposal)
        }
        timeout = Task { [mailbox, prediction, expires] in
            do { try await Task.sleep(until: expires, clock: .continuous) } catch { return }
            mailbox.finish()
            prediction.cancel()
        }
    }

    func discard() {
        timeout.cancel()
        mailbox.finish()
        prediction.cancel()
    }

    func matches(_ text: String, surface: SkydiveScreenContext?, snapshot: SkydivePerception.Snapshot?) -> Bool {
        !prediction.isCancelled && expires > .now && self.surface == surface
            && words.utf8.elementsEqual(text.utf8) && reservation == snapshot?.command
    }

    func firstCall() async -> SkydiveProposal? {
        var iterator = responses.makeAsyncIterator()
        return await iterator.next()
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
