import CoreGraphics
import Foundation
import OpenHootContracts

/// Geometry, never the pixels. A model can address the exact image it received.
/// A stale ID must not silently turn image pixels into global screen points.
struct SkydiveFrameTarget {
    typealias Object = [String: Any]
    let id: String
    let window: SkydiveLiveFrames.Window
    let context: UUID?
    let screen: CGRect
    let pixels: CGRect
    private let expires: ContinuousClock.Instant

    init?(
        id: String, window: SkydiveLiveFrames.Window, context: UUID?, screen: CGRect, pixels: [Int],
        now: ContinuousClock.Instant = .now
    ) {
        guard SkydiveActionPreview.validID(id), pixels.count == 4, pixels.allSatisfy({ (0...1280).contains($0) }),
            pixels[2] > 0, pixels[3] > 0, pixels[0] + pixels[2] <= 1280, pixels[1] + pixels[3] <= 1280,
            window.bounds.contains(screen), !screen.isEmpty
        else { return nil }
        self.id = id
        self.window = window
        self.context = context
        self.screen = screen
        self.pixels = CGRect(x: pixels[0], y: pixels[1], width: pixels[2], height: pixels[3])
        expires = now + .seconds(12)
    }

    func current(
        _ id: String, front: SkydiveLiveFrames.Window?, context: UUID?,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        id == self.id && front == window && self.context == context && now < expires
    }

    func translate(_ name: String, fields: Object) -> Object? {
        transform(name, fields: fields, imagePixels: true)
    }

    /// Inputs without a frame ID are already in screen points. They can also
    /// be backed by this observation, but never interpreted as pixels.
    func covers(_ name: String, fields: Object, document: CGRect) -> Bool {
        guard document.contains(screen), document.width - screen.width < 3,
            document.height - screen.height < 3
        else { return false }
        return transform(name, fields: fields, imagePixels: false) != nil
    }

    private func transform(_ name: String, fields: Object, imagePixels: Bool) -> Object? {
        guard name == "desktop_batch" else { return pointer(name, fields: fields, imagePixels: imagePixels) }
        guard let raw = fields["commands_json"] as? String,
            var entries = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Object],
            (1...64).contains(entries.count)
        else { return nil }
        var observingResult = false
        for index in entries.indices {
            guard let command = entries[index]["command"] as? String else { return nil }
            // Bound image geometry is never reused after a wait. A terminal
            // condition can still check the effect of the last pointer action.
            if index > 0, command == "wait", let args = entries[index]["args"] as? Object,
                args["ms"] == nil, args["notification"] == nil,
                let timeout = args["timeout"] as? Int, (1...5000).contains(timeout)
            {
                observingResult = true
                continue
            }
            // The last operation may observe the result. No later pointer
            // operation can consume a reference from that new observation.
            if index > 0, index == entries.count - 1, command == "snapshot" || command == "find" { continue }
            guard !observingResult, let args = entries[index]["args"] as? Object,
                let mapped = pointer(
                    "desktop_" + command.replacingOccurrences(of: "-", with: "_"),
                    fields: args, imagePixels: imagePixels)
            else { return nil }
            if imagePixels { entries[index]["args"] = mapped }
        }
        guard imagePixels else { return fields }
        guard
            let bytes = try? JSONSerialization.data(
                withJSONObject: entries, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        var result = fields
        result["commands_json"] = String(decoding: bytes, as: UTF8.self)
        return result
    }

    private func pointer(_ name: String, fields: Object, imagePixels: Bool) -> Object? {
        guard SkydiveActionPreview.pixelTools.contains(name), name != "desktop_batch",
            fields["ref_id"] == nil, fields["from"] == nil, fields["to"] == nil
        else { return nil }
        if fields["window_xy"] != nil || fields["window_id"] != nil {
            guard !imagePixels, name == "desktop_mouse_click", fields["xy"] == nil,
                fields["window_id"] as? String == "w-\(window.id)",
                let local = PointerGeometry.xy(fields["window_xy"]),
                let absolute = PointerGeometry.absolute(local, in: window.bounds), screen.contains(absolute)
            else { return nil }
            return fields
        }
        func project(_ input: CGPoint) -> CGPoint? {
            if imagePixels { return screenPoint(input) }
            return screen.contains(input) ? input : nil
        }
        var result = fields
        if fields["paths"] != nil {
            guard name == "desktop_drag", let drag = SkydiveDragPaths(fields) else { return nil }
            var mapped = [[[Double]]]()
            for path in drag.points {
                var next = [[Double]]()
                for pair in path {
                    guard let point = project(CGPoint(x: pair[0], y: pair[1])) else { return nil }
                    if imagePixels { next.append([point.x, point.y]) }
                }
                if imagePixels { mapped.append(next) }
            }
            if imagePixels { result["paths"] = mapped }
            return result
        }
        for key in name == "desktop_drag" ? ["from_xy", "to_xy"] : ["xy"] {
            guard let input = PointerGeometry.xy(fields[key]), let point = project(input) else { return nil }
            if imagePixels { result[key] = "\(point.x),\(point.y)" }
        }
        return result
    }

    private func screenPoint(_ point: CGPoint) -> CGPoint? {
        guard pixels.contains(point) else { return nil }
        let x = screen.minX + (point.x - pixels.minX) * screen.width / pixels.width
        let y = screen.minY + (point.y - pixels.minY) * screen.height / pixels.height
        let mapped = CGPoint(x: x, y: y)
        return screen.contains(mapped) ? mapped : nil
    }
}
