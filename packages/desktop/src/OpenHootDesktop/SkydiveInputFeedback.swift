import CoreGraphics
import Foundation
import OpenHootContracts

/// All coordinates below have already been translated into screen points. A
/// receipt describes only the first target, never the success of a whole batch.
struct SkydiveInputFeedback {
    struct Target {
        let point: CGPoint
        let plainClick: Bool

        init?(
            _ name: String, fields: [String: Any], window: SkydiveLiveFrames.Window,
            controls: [String: CGPoint] = [:]
        ) {
            let tool: String
            let args: [String: Any]
            if name == "desktop_batch" {
                guard let wire = fields["commands_json"] as? String,
                    let rows = try? JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [[String: Any]],
                    let first = rows.first, let command = first["command"] as? String,
                    let parameters = first["args"] as? [String: Any]
                else { return nil }
                tool = "desktop_" + command.replacingOccurrences(of: "-", with: "_")
                args = parameters
            } else {
                tool = name
                args = fields
            }
            let point: CGPoint
            if let xy = PointerGeometry.xy(args["xy"] ?? args["from_xy"]) {
                point = xy
            } else if let local = PointerGeometry.xy(args["window_xy"]),
                args["window_id"] as? String == "w-\(window.id)",
                let xy = PointerGeometry.absolute(local, in: window.bounds)
            {
                point = xy
            } else if let ref = args["ref_id"] as? String, let xy = controls[ref] {
                point = xy
            } else if tool == "desktop_drag", let pair = SkydiveDragPaths(args)?.points.first?.first {
                point = CGPoint(x: pair[0], y: pair[1])
            } else {
                return nil
            }
            guard window.bounds.contains(point) else { return nil }
            self.point = point
            plainClick =
                name == "desktop_mouse_click" && (args["button"] as? String ?? "left") == "left"
                && (args["count"] as? Int ?? 1) == 1
                && (args["modifiers"] == nil || (args["modifiers"] as? [String])?.isEmpty == true)
        }
    }

    /// A replacement image ID cannot turn the same spot into a new target.
    /// Wait for a post-receipt frame and require a completely unchanged window
    /// before rejecting a duplicate. A remote result panel may be the effect.
    private struct Click {
        let context: UUID
        let point: CGPoint
        let before: SkydiveFrameChange
        let returnedAt: ContinuousClock.Instant
    }
    private var click: Click?

    mutating func delivered(
        _ target: Target?, context: UUID?, before: SkydiveFrameChange?, at time: ContinuousClock.Instant
    ) {
        click = nil
        guard let target, target.plainClick, let context, let before else { return }
        click = Click(context: context, point: target.point, before: before, returnedAt: time)
    }

    mutating func repeats(
        _ target: Target, context: UUID, current: SkydiveFrameChange, capturedAt: ContinuousClock.Instant
    ) -> Bool {
        guard let click, click.context == context, current.unchanged(from: click.before) else {
            click = nil
            return false
        }
        return target.plainClick && capturedAt > click.returnedAt
            && abs(click.point.x - target.point.x) <= 4 && abs(click.point.y - target.point.y) <= 4
    }
}
