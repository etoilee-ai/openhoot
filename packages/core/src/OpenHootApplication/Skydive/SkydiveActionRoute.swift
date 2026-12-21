import Foundation
import OpenHootContracts

/// The decision owns the intended sequence. Only the current eye report may
/// supply a point, and every physical input still goes through the same hand.
@MainActor
final class SkydiveActionRoute {
    typealias Receipt = (text: String, frame: Int?, failed: Bool)
    // A relocation spends the original authorization. Block that track on
    // its replacement view only. A fresh observation can justify a new
    // decision even when the layout and labels have not changed.
    private var blocked: (identity: UUID, through: Int)?
    private var revision: UUID?
    private var instruction = 0
    private var verifiedView: (frame: Int, displaced: Bool)?
    private(set) var needsInventory = false

    func received(_ frame: SkydiveActionPreview?, number: Int, displaced: Bool, afterInput: Bool) {
        guard let frame, frame.valid, frame.frameID != nil, frame.inputContext == nil,
            frame.transitioning != true, frame.motionSinceFrameID == nil, displaced || afterInput
        else { return }
        verifiedView = (number, displaced)
    }

    func run(
        key: String, data: Data, next: SkydiveQueuedStep, surface: UUID?, revision: UUID?, instruction: Int,
        vision: SkydiveVision, signals: SkydiveSignals?, current: () -> Bool,
        status: (String) -> Void, dispatch: SkydiveHost
    ) async throws -> Receipt {
        let name = "desktop_mouse_click"
        guard let surface, var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return try await dispatch(key, name, data, next)
        }
        if self.revision != revision || self.instruction != instruction {
            self.instruction = instruction
            self.revision = revision
            blocked = nil
        }
        var pending = [String]()
        var existingDestination = false
        var arguments = data
        if let conditions = fields.removeValue(forKey: "then_visible") {
            guard next == .none, let labels = conditions as? [String], (1...4).contains(labels.count),
                Set(labels).count == labels.count,
                labels.allSatisfy({
                    (1...80).contains($0.count) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }),
                Set(fields.keys) == ["point_id"], fields["point_id"] is String
            else {
                return ("Not executed. Use one point_id and one to four distinct then_visible labels alone.", nil, true)
            }
            pending = labels
            arguments = try JSONSerialization.data(withJSONObject: fields)
            // An incomplete list cannot prove absence or uniqueness.
            if vision.contains(label: labels[0], surface: surface) == nil {
                await signals?.eye.finishInventory()
            }
            // The first click is unconditional. If a continuation already
            // exists it cannot qualify as a newly appearing destination.
            // Return fresh evidence from the first click without asking for
            // the same click a second time.
            if let id = fields["point_id"] as? String, let target = vision.binding(pointID: id, surface: surface),
                current(), !labels.contains(target.label),
                labels.contains(where: { vision.contains(label: $0, surface: surface) == true })
            {
                existingDestination = true
                pending.removeAll()
            }
        }
        var call = key
        var sent = 0
        var rebound = false
        defer { needsInventory = false }
        while true {
            try Task.checkCancellation()
            let target: SkydiveVision.Binding?
            if let id = fields["point_id"] as? String {
                target = vision.binding(pointID: id, surface: surface)
            } else if let xy = fields["xy"] as? String, let id = fields["frame_id"] as? String {
                target = vision.binding(xy: xy, frameID: id, surface: surface)
            } else {
                target = nil
            }
            if let target, let blocked, target.identity == blocked.identity, target.frame <= blocked.through, current()
            {
                status("[reassess] Same obstacle. Change the approach.")
                return (
                    "Not executed. Same preflight obstacle on this target. Change method or resolve the obstruction. No effect to verify.",
                    target.frame, true
                )
            }
            if !pending.isEmpty {
                guard current(), let target, !pending.contains(target.label),
                    pending.allSatisfy({ vision.contains(label: $0, surface: surface) == false })
                else {
                    status("[reassess] Condition unmet. Remaining actions skipped.")
                    return (
                        "Route dispatched \(sent) inputs. Remaining steps skipped. Need a unique target and new destinations.",
                        nil, true
                    )
                }
            }
            if sent > 0 || rebound {
                guard current() else { return ("Route expired. Do not repeat dispatched inputs.", nil, true) }
            }
            needsInventory = !pending.isEmpty
            verifiedView = nil
            var result = try await dispatch(call, name, arguments, next)
            guard current() else { return result }
            if result.failed, let target, let view = verifiedView, view.displaced, view.frame == result.frame {
                let plain = Set(fields.keys) == ["point_id"] || Set(fields.keys) == ["xy", "frame_id"]
                if !rebound, plain, next == .none, let fresh = vision.rebind(target, surface: surface),
                    fresh.frame == view.frame
                {
                    // Preflight certified zero delivery. The authorization can
                    // move once to a continuous track, never to a guessed point.
                    status("[ready] Target relocated. Using the current view.")
                    fields = ["point_id": fresh.pointID]
                    arguments = try JSONSerialization.data(withJSONObject: fields)
                    call = "native-" + UUID().uuidString
                    rebound = true
                    continue
                }
                blocked = (target.identity, rebound ? view.frame : target.frame)
                status("[reassess] Input was not sent. Checking the target again.")
                if rebound {
                    signals?.reflection.challenge(
                        .failed, key: target.label,
                        evidence: "A relocated target also failed preflight. Neither attempt sent input.",
                        frame: view.frame)
                }
            }
            if !result.failed {
                sent += 1
                blocked = nil
            }
            guard let label = pending.first else {
                if existingDestination, !result.failed {
                    result.text +=
                        "\nOnly the initial click was dispatched. An existing control cannot satisfy then_visible. Reassess the current view."
                }
                if sent > 1 || (sent > 0 && result.failed) {
                    result.text = "Route dispatched \(sent) inputs. Do not replay them. Last receipt:\n" + result.text
                    status(
                        result.failed
                            ? "[reassess] Condition unmet. Remaining actions skipped."
                            : "[progress] Conditional actions dispatched. Checking the result.")
                }
                return result
            }
            guard !result.failed, let view = verifiedView, !view.displaced, view.frame == result.frame,
                let fresh = vision.binding(label: label, surface: surface), fresh.frame == view.frame,
                fresh.frame > (target?.frame ?? Int.max)
            else {
                status("[reassess] Condition unmet. Remaining actions skipped.")
                if !result.failed {
                    signals?.reflection.challenge(
                        .contradiction, key: label,
                        evidence:
                            "The expected next control was not uniquely available after input. The remaining steps did not run.",
                        frame: result.frame)
                }
                return (
                    "Route dispatched \(sent) inputs. Condition unconfirmed. Remaining steps skipped. Reassess without replay.\n"
                        + result.text, result.frame, true
                )
            }
            signals?.reflection.advanced()
            status("[ready] Condition met. Running the next action.")
            pending.removeFirst()
            fields = ["point_id": fresh.pointID]
            arguments = try JSONSerialization.data(withJSONObject: fields)
            call = "native-" + UUID().uuidString
            rebound = false
        }
    }
}
