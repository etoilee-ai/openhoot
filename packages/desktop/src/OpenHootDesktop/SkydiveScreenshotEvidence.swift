import CoreGraphics
import Foundation
import OpenHootContracts

/// Coordinates supplied by a foreground accessibility snapshot.
struct SkydiveObservedPoints: Sendable {
    typealias Window = SkydiveLiveFrames.Window
    let window: Window
    private struct Position: Hashable, Sendable {
        let x: Double
        let y: Double
        let windowID: String?
    }
    private let points: Set<Position>
    init(window: Window, points: [CGPoint], capturedAt: ContinuousClock.Instant = .now) {
        self.window = window
        self.points = Set(
            points.flatMap { point -> [Position] in
                [
                    Position(x: point.x, y: point.y, windowID: nil),
                    Position(
                        x: point.x - window.bounds.minX, y: point.y - window.bounds.minY, windowID: "w-\(window.id)"),
                ]
            })
        self.capturedAt = capturedAt
    }

    /// A native pointer batch can use distinct AX points on one verified surface.
    /// Screen captures have stricter lifetime rules. Changing windows or mixing
    /// non-pointer operations requires a new observation.
    func allowsControlInput(_ fields: [String: Any], front: () -> Window?) -> Bool {
        if let raw = fields["commands_json"] as? String,
            let batch = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]],
            batch.allSatisfy({
                ["mouse-click", "mouse-move", "mouse-down", "mouse-up", "drag"].contains($0["command"] as? String ?? "")
            })
        {
            let coordinates = batch.flatMap { Self.positions(in: $0["args"] as? [String: Any] ?? [:]) }
            guard !coordinates.isEmpty else { return true }
            guard front() == window else { return false }
            if coordinates.contains(where: points.contains), !fresh(in: window) { return false }
            return coordinates.allSatisfy { point in
                if let id = point.windowID {
                    return id == "w-\(window.id)"
                        && CGRect(origin: .zero, size: window.bounds.size).contains(CGPoint(x: point.x, y: point.y))
                }
                return window.bounds.contains(CGPoint(x: point.x, y: point.y))
            }
        }
        return allows(fields) { fresh(in: front()) }
    }

    func allows(_ fields: [String: Any], validate: () -> Bool) -> Bool {
        if let raw = fields["commands_json"] as? String,
            let batch = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]]
        {
            // Only the first action can refer to this frame. There is no way
            // to revalidate its geometry between operations in a native batch.
            let matches = batch.indices.filter { references(batch[$0]["args"] as? [String: Any] ?? [:]) }
            if matches.isEmpty { return true }
            guard matches == [0] else { return false }
        } else if !references(fields) {
            return true
        }
        return validate()
    }

    private let capturedAt: ContinuousClock.Instant
    private var invalidated = false

    mutating func invalidate() { invalidated = true }

    static let lifetime = Duration.seconds(12)

    func fresh(in front: Window?, now: ContinuousClock.Instant = .now) -> Bool {
        !invalidated && now < capturedAt + Self.lifetime && window == front
    }

    /// Keep unrelated native coordinates usable. A point copied out of this frame
    /// cannot be reused after an edit, focus change, move, resize or expiry.
    func references(_ fields: [String: Any]) -> Bool {
        Self.positions(in: fields).contains { points.contains($0) }
    }

    /// Once an image is visible, a bare xy can fit both the PNG and the screen.
    /// Only explicitly window-relative or observed screen points have a known space.
    static func hasUnboundPointer(
        _ tool: String, fields: [String: Any], window: Window, sources: [SkydiveObservedPoints?]
    ) -> Bool {
        guard SkydiveActionPreview.pixelTools.contains(tool) else { return false }
        let fresh = sources.compactMap { $0 }.filter { $0.fresh(in: window) }
        func unbound(_ args: [String: Any]) -> Bool {
            positions(in: args).contains { point in
                point.windowID == nil && !fresh.contains { $0.points.contains(point) }
            }
        }
        guard tool == "desktop_batch" else { return unbound(fields) }
        guard let raw = fields["commands_json"] as? String,
            let rows = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]]
        else { return true }
        return rows.contains { row in
            guard let command = row["command"] as? String, ["mouse-click", "mouse-move", "drag"].contains(command),
                let args = row["args"] as? [String: Any]
            else { return false }
            return unbound(args)
        }
    }

    /// The model can aim beside a label, so protect the entire former panel.
    func touches(_ panel: Window, in fields: [String: Any]) -> Bool {
        func touches(_ args: [String: Any]) -> Bool {
            if args["window_id"] as? String == "w-\(panel.id)" { return true }
            return Self.positions(in: args).contains { point in
                if let id = point.windowID {
                    return id == "w-\(window.id)"
                        && panel.bounds.contains(
                            CGPoint(x: window.bounds.minX + point.x, y: window.bounds.minY + point.y))
                }
                return panel.bounds.contains(CGPoint(x: point.x, y: point.y))
            }
        }
        if touches(fields) { return true }
        guard let raw = fields["commands_json"] as? String,
            let batch = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]]
        else { return false }
        return batch.contains { touches($0["args"] as? [String: Any] ?? [:]) }
    }

    /// A crop certifies one window, including for raw points that have no AX label.
    /// Reject the entire proposal before the first input if any point misses.
    static func insideWindow(_ window: Window, fields: [String: Any], front: () -> Window?) -> Bool {
        func checked(_ args: [String: Any]) -> [Position]? {
            let points = positions(in: args)
            if args["paths"] != nil { return points.isEmpty ? nil : points }
            let specified = coordinateKeys.filter { args[$0] != nil }
            // A malformed value cannot disappear and turn into an untargeted action.
            guard specified.count + (args["x"] != nil || args["y"] != nil ? 1 : 0) == points.count else { return nil }
            if args["window_xy"] != nil {
                guard specified.count == 1, args["window_id"] as? String == "w-\(window.id)" else { return nil }
            } else if !points.isEmpty, args["window_id"] != nil {
                return nil
            }
            return points
        }
        guard var points = checked(fields) else { return false }
        if let raw = fields["commands_json"] as? String {
            guard let entries = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]] else {
                return false
            }
            for entry in entries {
                guard let args = (entry["args"] ?? [String: Any]()) as? [String: Any],
                    let next = checked(args)
                else { return false }
                points += next
            }
        }
        guard !points.isEmpty else { return true }
        guard front() == window else { return false }
        return points.allSatisfy { point in
            let p = CGPoint(x: point.x, y: point.y)
            if let id = point.windowID {
                return id == "w-\(window.id)" && CGRect(origin: .zero, size: window.bounds.size).contains(p)
            }
            return window.bounds.contains(p)
        }
    }

    private static let coordinateKeys = ["xy", "from_xy", "to_xy", "window_xy"]

    private static func positions(in fields: [String: Any]) -> [Position] {
        if let paths = SkydiveDragPaths(fields) {
            return paths.points.flatMap { $0.map { Position(x: $0[0], y: $0[1], windowID: nil) } }
        }
        var points = coordinateKeys.compactMap { key -> Position? in
            guard let point = PointerGeometry.xy(fields[key]) else { return nil }
            let window = key == "window_xy" ? fields["window_id"] as? String : nil
            guard key != "window_xy" || window != nil else { return nil }
            return Position(x: point.x, y: point.y, windowID: window)
        }
        if let point = PointerGeometry.point(fields) {
            points.append(.init(x: point.x, y: point.y, windowID: nil))
        }
        return points
    }

}
