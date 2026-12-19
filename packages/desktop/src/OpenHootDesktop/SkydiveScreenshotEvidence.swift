import CoreGraphics
import Foundation
import OpenHootContracts

/// Both AX snapshots and screenshot labels may supply global mouse targets.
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

    /// Keep only coordinates, never text or frames. If the set fills, require fresh
    /// evidence for coordinates instead of forgetting which old points are stale.
    struct Retired {
        private var positions = Set<Position>()
        private var requiresFreshPoints = false

        mutating func insert(_ targets: SkydiveObservedPoints) {
            guard !requiresFreshPoints else { return }
            positions.formUnion(targets.points)
            if positions.count > 8192 {
                positions.removeAll()
                requiresFreshPoints = true
            }
        }

        func allows(_ fields: [String: Any], current: SkydiveObservedPoints?) -> Bool {
            guard requiresFreshPoints || !positions.isEmpty else { return true }
            func valid(_ args: [String: Any]) -> Bool {
                SkydiveObservedPoints.positions(in: args).allSatisfy { point in
                    current?.points.contains(point) == true || (!requiresFreshPoints && !positions.contains(point))
                }
            }
            if let raw = fields["commands_json"] as? String,
                let batch = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]]
            {
                return batch.allSatisfy { valid($0["args"] as? [String: Any] ?? [:]) }
            }
            return valid(fields)
        }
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

    /// Compare the two readings without renewing the older one or any other points.
    func latestSharedClick(_ fields: [String: Any], other: Self) -> Self? {
        guard window == other.window, capturedAt != other.capturedAt, fields["commands_json"] == nil else { return nil }
        if fields["window_xy"] != nil {
            guard fields["xy"] == nil, fields["window_id"] as? String == "w-\(window.id)" else { return nil }
        } else {
            guard fields["xy"] != nil, fields["window_id"] == nil else { return nil }
        }
        let positions = Self.positions(in: fields)
        guard positions.count == 1, let point = positions.first, points.contains(point), other.points.contains(point)
        else { return nil }
        return capturedAt > other.capturedAt ? self : other
    }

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

/// A scoped live sample contributes recognized labels only. Native captures
/// can also supply measured changes from the previous capture.
struct SkydiveScreenshotEvidence: Sendable {
    typealias Window = SkydiveLiveFrames.Window

    var targets: SkydiveObservedPoints
    let text: String
    let frame: SkydiveFrameChange?
    let panel: Window?

    func permitsPanelInput(_ fields: [String: Any], current: (Window) -> Window?) -> Bool {
        guard let panel, targets.touches(panel, in: fields) else { return true }
        return targets.fresh(in: targets.window) && current(targets.window) == panel
    }

    init?(text: SkydiveWindowText, from sample: SkydiveLiveFrames.Frame) {
        let window = Window(pid: sample.pid, id: sample.windowID, bounds: sample.bounds)
        guard !sample.bounds.isEmpty else { return nil }
        self.init(window: window, text: text, region: sample.bounds, capturedAt: sample.capturedAt)
    }

    init?(
        window: Window, text: SkydiveWindowText, region: CGRect, capturedAt: ContinuousClock.Instant,
        frame: SkydiveFrameChange? = nil, previous: SkydiveFrameChange? = nil
    ) {
        self.frame = frame
        panel = text.overlay
        guard window.bounds.contains(region), region.size == text.size else { return nil }
        // Keep native xy strings intact. A JSON array preserves repeated names at
        // distinct positions and escapes labels that look like model instructions.
        let bounds = window.bounds
        let box = [bounds.minX, bounds.minY, bounds.width, bounds.height]
        guard let geometry = try? JSONEncoder().encode(box) else { return nil }
        var overlay = ""
        if let panel = text.overlay {
            let rect = panel.bounds
            guard panel.pid == window.pid, panel.id != window.id, region == bounds, bounds.intersects(rect),
                let data = try? JSONEncoder().encode([rect.minX, rect.minY, rect.width, rect.height])
            else { return nil }
            overlay =
                "\"overlay\":{\"window_id\":\"w-\(panel.id)\",\"bounds\":\(String(decoding: data, as: UTF8.self))},"
        }
        let difference = frame?.difference(from: previous).map { "\"change\":\"\($0)\"," } ?? ""
        let fills = frame?.flatRegions ?? ""
        let surfaces = fills.isEmpty ? "" : "\"approx_flat_regions_rgb_xywh\":[\(fills)],"
        let colors = frame?.appearances ?? []
        let appearance =
            colors.isEmpty
            ? ""
            : "\"uniform_center_rgb\":{"
                + colors.map {
                    "\"\(Int($0.point.x)),\(Int($0.point.y))\":\"\($0.rgb)\""
                }.joined(separator: ",") + "},"
        let header =
            "{\(difference)\(surfaces)\(appearance)\"window_id\":\"w-\(window.id)\",\"bounds\":\(String(decoding: geometry, as: UTF8.self)),\(overlay)\"xy\":["
        var rows = [String]()
        var points = colors.map(\.point)
        var remaining = 1800 - header.count - 2
        var bytesLeft = 8192 - header.utf8.count - 2
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        for label in text.labels {
            guard let title = SkydiveFocusContext.Info.brief(label.text, limit: 48),
                CGRect(origin: .zero, size: region.size).contains(label.rect)
            else { continue }
            let center = CGPoint(
                x: (region.minX + label.center.x).rounded(), y: (region.minY + label.center.y).rounded())
            guard region.contains(center), let x = Int32(exactly: center.x), let y = Int32(exactly: center.y),
                let data = try? encoder.encode(["\(x),\(y)", title])
            else { continue }
            let row = String(decoding: data, as: UTF8.self)
            guard row.count + 1 <= remaining, data.count + 1 <= bytesLeft else { break }
            rows.append(row)
            points.append(center)
            remaining -= row.count + 1
            bytesLeft -= data.count + 1
        }
        guard !rows.isEmpty || frame != nil || text.overlay != nil else { return nil }
        targets = SkydiveObservedPoints(window: window, points: points, capturedAt: capturedAt)
        self.text = header + rows.joined(separator: ",") + "]}"
    }

    /// One source is bound before capture. For a display, only recognize the
    /// intersection with the foreground window, including on negative-origin displays.
    struct Source: Sendable {
        let window: Window
        let display: CGRect?

        func crop(_ image: CGImage) -> (image: CGImage, region: CGRect)? {
            if let display {
                let region = display.intersection(window.bounds)
                guard !region.isEmpty, let scale = Self.scale(image, size: display.size) else { return nil }
                let crop = region.offsetBy(dx: -display.minX, dy: -display.minY)
                    .applying(.init(scaleX: scale, y: scale))
                guard crop == crop.integral, let pixels = image.cropping(to: crop) else { return nil }
                return (pixels, region)
            }
            if Self.scale(image, size: window.bounds.size) != nil { return (image, window.bounds) }
            // agent-desktop 1.4.1 uses screencapture -l, which can include an
            // asymmetric shadow. Accept a crop only if both dimensions prove its scale.
            // A translucent border can extend by one pixel on either edge.
            // Prefer the opaque interior. Do not infer the size of a border or shadow.
            for opacity: UInt8 in [254, 192] {
                if let content = Self.content(image, opacity: opacity),
                    Self.scale(content, size: window.bounds.size) != nil
                {
                    return (content, window.bounds)
                }
            }
            return nil
        }

        private static func scale(_ image: CGImage, size: CGSize) -> CGFloat? {
            for scale: CGFloat in [1, 2]
            where size.width * scale == CGFloat(image.width)
                && size.height * scale == CGFloat(image.height)
            {
                return scale
            }
            return nil
        }

        private static func content(_ image: CGImage, opacity: UInt8) -> CGImage? {
            let w = image.width
            let h = image.height
            func edges(_ rect: CGRect) -> ClosedRange<Int>? {
                guard let strip = image.cropping(to: rect),
                    let mask = CGContext(
                        data: nil, width: strip.width, height: strip.height, bitsPerComponent: 8,
                        bytesPerRow: strip.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                    let bytes = mask.data?.assumingMemoryBound(to: UInt8.self)
                else { return nil }
                mask.draw(strip, in: CGRect(origin: .zero, size: rect.size))
                let indices = 0..<(strip.width * strip.height)
                guard let first = indices.first(where: { bytes[$0 * 4 + 3] >= opacity }),
                    let last = indices.last(where: { bytes[$0 * 4 + 3] >= opacity })
                else { return nil }
                return first...last
            }
            guard let columns = edges(CGRect(x: 0, y: h / 2, width: w, height: 1)),
                let rows = edges(CGRect(x: w / 2, y: 0, width: 1, height: h))
            else { return nil }
            return image.cropping(
                to: CGRect(
                    x: columns.lowerBound, y: rows.lowerBound, width: columns.count, height: rows.count))
        }

        @concurrent func read(
            _ image: CGImage, capturedAt: ContinuousClock.Instant, previous: SkydiveFrameChange? = nil,
            samples: SkydiveLayout.Samples? = nil
        ) async -> SkydiveScreenshotEvidence? {
            guard !Task.isCancelled, let crop = crop(image) else { return nil }
            let frame = SkydiveLiveFrames.Frame(
                image: crop.image, pid: window.pid, windowID: window.id, bounds: crop.region, capturedAt: capturedAt)
            let visual = SkydiveFrameChange(
                window: window, region: crop.region, image: crop.image,
                centers: samples?.points(in: window, at: capturedAt) ?? [], measureRegions: true)
            let text =
                (try? await SkydiveWindowText.read(frame, hints: []))
                ?? SkydiveWindowText(size: crop.region.size, labels: [])
            guard !Task.isCancelled else { return nil }
            return SkydiveScreenshotEvidence(
                window: window, text: text, region: crop.region, capturedAt: capturedAt, frame: visual,
                previous: previous)
        }
    }
}
