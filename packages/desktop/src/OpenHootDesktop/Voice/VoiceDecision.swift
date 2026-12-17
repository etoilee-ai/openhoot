import Foundation
import OpenHootConnectorContracts

/// Reports a meaningful change to the currently bound view. The observer has
/// no authority to post an input, pick a direction or start a second session.
@MainActor
protocol VoiceFrameObserver: AnyObject, Sendable {
    func changed(since view: LocalToolPicture.View) async -> Bool
}

/// A new decision needs a persistent change in the interaction area. Ignore
/// a briefly painted transition, sidebars and unrelated single-pixel noise.
struct VoiceSceneChange {
    private var changedSince: ContinuousClock.Instant?

    mutating func changed(
        from original: WindowSignal, to current: WindowSignal, in area: SteeringRegion,
        at time: ContinuousClock.Instant = .now
    ) -> Bool {
        guard current.invalidates(original, in: area) else {
            changedSince = nil
            return false
        }
        if changedSince == nil { changedSince = time }
        return sustained(at: time)
    }

    /// A static picture may be followed only by idle notifications.
    /// Advance the debounce clock without scanning identical pixels again.
    func sustained(at time: ContinuousClock.Instant = .now) -> Bool {
        guard let changedSince else { return false }
        return time - changedSince >= .milliseconds(50)
    }
}

/// One speculative result competes with a read-only window observation.
/// Only the harness can commit the winning result. A late result cannot
/// emit progress, extend a stale conversation branch or post a command.
@MainActor
enum VoiceDecision {
    private enum Result: Sendable {
        case answer(VoiceCompletion)
        case changed
        case unobserved
    }

    enum Refresh: String {
        case changed = "Scene changed during observation."
        case context = "Use the full window to reassess the next action."
        case completion = "Check completion and result against the full window."
    }

    enum Outcome {
        case command(VoiceCompletion)
        case observe(Refresh)
    }

    static func next(
        request: VoiceModelRequest, model: any VoiceModel, predictions: VoicePredictions,
        observer: (any VoiceFrameObserver)?,
        progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> Outcome {
        let flight = VoiceFlight()
        var tracked = request
        tracked.flight = flight
        defer { predictions.withdraw(flight) }
        guard let reply = try await predict(tracked, model, predictions, observer, progress) else {
            return .observe(.changed)
        }
        try Task.checkCancellation()
        guard !flight.retired else { throw CancellationError() }
        flight.resolve(accepted: true)
        guard request.step != nil else { return .command(reply) }
        switch reply.name {
        case "steer": return .command(reply)
        case "inspect":
            guard let args = try? JSONSerialization.jsonObject(with: Data(reply.arguments.utf8)) as? [String: Any],
                args.isEmpty
            else { throw VoiceServiceError.invalidCall }
            return .observe(.context)
        case "voice_reply": return request.focus == nil ? .command(reply) : .observe(.completion)
        default: throw VoiceServiceError.invalidCall
        }
    }

    private static func predict(
        _ request: VoiceModelRequest, _ model: any VoiceModel, _ predictions: VoicePredictions,
        _ observer: (any VoiceFrameObserver)?,
        _ progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion? {
        guard let observer, request.step != nil || request.reviewingWindow, let view = request.surface?.view else {
            return try await predictions.respond(request, model: model, progress: progress)
        }
        return try await withThrowingTaskGroup(of: Result.self) { group in
            group.addTask { @Sendable [request, model] in
                try Task.checkCancellation()
                // Directional predictions have no user-facing progress. Even a
                // completed result stays private until freshness is established.
                return .answer(try await predictions.respond(request, model: model) { _ in })
            }
            group.addTask { @Sendable [observer, view] in
                await observer.changed(since: view) ? .changed : .unobserved
            }
            defer { group.cancelAll() }
            while let result = try await group.next() {
                try Task.checkCancellation()
                switch result {
                case .changed:
                    if let flight = request.flight { predictions.withdraw(flight) }
                    return nil
                case .answer(let answer): return answer
                case .unobserved: continue
                }
            }
            throw CancellationError()
        }
    }
}

extension VoiceHarness {
    /// Resolve the model vocabulary at a single boundary. Local view IDs are
    /// available here only via the immediate observation attached by the app.
    static func bindDirection(
        _ arguments: inout [String: Any], to request: VoiceModelRequest
    ) throws -> SteeringRegion? {
        let region: SteeringRegion?
        if request.step == nil {
            guard let value = arguments["region"] as? String else {
                throw LocalToolError("Identify the interactive area from the latest image first.")
            }
            region = try SteeringRegion(value)
        } else {
            region = nil
        }
        guard arguments.count == (request.step == nil ? 2 : 1), let direction = arguments["direction"] as? String,
            let view = request.surface?.view, let window = view.window, window != 0,
            (request.step?.available ?? VoiceSteering.Step.directions).contains(direction)
        else {
            throw LocalToolError("Inspect first. Choose one effective direction from the new picture.")
        }
        arguments["view"] = view.id
        return region
    }
}
