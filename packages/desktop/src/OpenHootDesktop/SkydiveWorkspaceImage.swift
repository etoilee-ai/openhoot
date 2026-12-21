import Accelerate
import AppKit
import ImageIO
import OpenHootContracts

/// A document crop and a separately authorized native-window read have distinct
/// entry points. Neither uses a display image or guessed window margins.
@MainActor
enum SkydiveWorkspaceImage {
    typealias Window = SkydiveLiveFrames.Window

    struct Preview: Sendable {
        let png: Data
        let bounds: CGRect
        /// Rectangle of the image excluding scale labels, in top-left PNG pixel coordinates.
        let pixels: [Int]
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        var motionGrid: SkydiveFrameAlignment.Grid? = nil
    }

    /// Only the dimensions and byte count survive. Similar frames usually fit
    /// at the same scale. Try a larger step when its estimated area fits too.
    struct ReceiptSize: Sendable {
        let edge: Int
        let bytes: Int

        func startingIndex(in edges: [Int], limit: Int) -> Int {
            guard let index = edges.firstIndex(of: edge), index > 0, bytes > 0, bytes <= limit else { return 0 }
            let larger = edges[index - 1]
            return bytes * larger * larger <= limit * edge * edge ? index - 1 : index
        }
    }

    @concurrent static func nativePreview(
        _ frame: SkydiveLiveFrames.Frame, window: Window, masks: [CGRect], explicit: Bool = true,
        previous: ReceiptSize? = nil
    ) async -> Preview? {
        guard !Task.isCancelled, frame.pid == window.pid, frame.windowID == window.id,
            frame.bounds == window.bounds, !frame.bounds.isEmpty,
            abs(CGFloat(frame.image.width) / frame.bounds.width - CGFloat(frame.image.height) / frame.bounds.height)
                < 0.04
        else { return nil }
        return redraw(frame.image, bounds: window.bounds, explicit: explicit, masks: masks, previous: previous)
    }

    // Keep immutable AX identities local. Identical rectangles in separate tabs
    // must never authorize each other's pixels.
    struct Area: @unchecked Sendable, Equatable {
        let window: Window
        let node: AXUIElement
        let bounds: CGRect
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.window == rhs.window && lhs.bounds == rhs.bounds && CFEqual(lhs.node, rhs.node)
        }
    }

    static func document(in window: Window, anchor: SkydiveFocusContext.Anchor? = nil) async -> CGRect? {
        await area(in: window, anchor: anchor)?.bounds
    }

    /// Follow the hit's ancestry all the way to the focused window. In particular,
    /// a document can extend beyond its visible scroll viewport.
    @concurrent static func area(in window: Window, anchor: SkydiveFocusContext.Anchor? = nil) async
        -> Area?
    {
        let deadline = ContinuousClock.now + .milliseconds(150)
        func attributes(_ node: AXUIElement, _ names: [String]) -> [AnyObject]? {
            var owner: pid_t = 0
            var result: CFArray?
            guard !Task.isCancelled, .now < deadline, AXUIElementGetPid(node, &owner) == .success,
                owner == window.pid, AXUIElementSetMessagingTimeout(node, 0.03) == .success,
                AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &result) == .success,
                let values = result as? [AnyObject], values.count == names.count
            else { return nil }
            return values
        }
        func element(_ value: AnyObject) -> AXUIElement? {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        func frame(_ values: [AnyObject]) -> CGRect? {
            var origin = CGPoint.zero
            var size = CGSize.zero
            guard CFGetTypeID(values[2]) == AXValueGetTypeID(), CFGetTypeID(values[3]) == AXValueGetTypeID(),
                AXValueGetValue(values[2] as! AXValue, .cgPoint, &origin),
                AXValueGetValue(values[3] as! AXValue, .cgSize, &size),
                origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
                size.width > 0, size.height > 0
            else { return nil }
            return CGRect(origin: origin, size: size)
        }

        let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let system = AXUIElementCreateSystemWide()
        let app = AXUIElementCreateApplication(window.pid)
        let focusKeys =
            anchor == nil ? [kAXFocusedWindowAttribute] : [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]
        guard let owner = attributes(app, focusKeys), let focused = element(owner[0]) else { return nil }
        if let anchor {
            guard CFEqual(anchor.window, focused),
                let field = SkydiveFocusContext.focusedElement(in: app, batched: owner[1]),
                CFEqual(anchor.field, field),
                let state = attributes(
                    field, [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", "AXHidden"]),
                let role = state[0] as? String
            else { return nil }
            let info = SkydiveFocusContext.Role(
                role, subrole: state[1] as? String,
                protected: state[2] as? Bool == true, hidden: state[3] as? Bool == true)
            guard !info.secure, !info.hidden else { return nil }
        }
        var hit: AXUIElement?
        guard AXUIElementSetMessagingTimeout(system, 0.04) == .success,
            AXUIElementCopyElementAtPosition(system, Float(center.x), Float(center.y), &hit) == .success,
            var node = hit
        else { return nil }
        let keys = [
            kAXRoleAttribute, kAXParentAttribute, kAXPositionAttribute, kAXSizeAttribute,
            "AXProtectedContent", "AXHidden", kAXSubroleAttribute,
        ]
        var region: CGRect?
        var document: AXUIElement?
        for _ in 0..<64 {
            guard let values = attributes(node, keys), let role = values[0] as? String,
                values[4] as? Bool != true, values[5] as? Bool != true,
                values[6] as? String != "AXSecureTextField"
            else { return nil }
            if role == kAXWindowRole {
                guard CFEqual(node, focused), frame(values) == window.bounds, let document, let region,
                    region.contains(center), window.bounds.contains(region), region.minY > window.bounds.minY
                else { return nil }
                return Area(window: window, node: document, bounds: region)
            }
            // Some native editors expose their work area as a two-axis viewport
            // with no accessible children other than its scroll bars.
            if role == kAXScrollAreaRole, region == nil,
                let rect = frame(values), rect.contains(center), window.bounds.contains(rect),
                let children = attributes(node, [kAXChildrenAttribute])?.first as? [AnyObject], children.count == 2
            {
                var axes = Set<String>()
                for child in children {
                    guard let item = element(child),
                        let details = attributes(item, [kAXRoleAttribute, kAXOrientationAttribute]),
                        details[0] as? String == kAXScrollBarRole, let orientation = details[1] as? String
                    else { return nil }
                    axes.insert(orientation)
                }
                if axes == [kAXHorizontalOrientationValue, kAXVerticalOrientationValue] {
                    document = node
                    region = rect
                }
            }
            if role == "AXWebArea" || role == "AXDocument" || (role == kAXScrollAreaRole && region != nil) {
                guard let rect = frame(values), rect.contains(center) else { return nil }
                document = document ?? node
                region = region?.intersection(rect) ?? rect
            }
            guard let parent = element(values[1]), !CFEqual(parent, node) else { return nil }
            node = parent
        }
        return nil
    }

    nonisolated private static func containsDocument(_ bounds: CGRect, in window: Window) -> Bool {
        !bounds.isEmpty && window.bounds.contains(bounds)
            && bounds.contains(CGPoint(x: window.bounds.midX, y: window.bounds.midY))
            && bounds.minY > window.bounds.minY
    }

    @concurrent static func encode(_ png: Data, window: Window, bounds: CGRect) async -> Preview? {
        guard !Task.isCancelled, containsDocument(bounds, in: window),
            png.count <= SkydiveRequest.maximumScreenshotBytes,
            let source = CGImageSourceCreateWithData(png as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            height > 0, width > 0, width <= 48_000_000 / height,
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { return nil }
        return await encode(image, window: window, bounds: bounds)
    }

    private nonisolated static func contentImage(_ image: CGImage, window: Window) -> CGImage? {
        if Self.scale(image, size: window.bounds.size) != nil { return image }
        // agent-desktop 1.4.1 uses screencapture -l, which can include an
        // asymmetric shadow. Accept a crop only if both dimensions prove its scale.
        // A translucent border can extend by one pixel on either edge.
        // Prefer the opaque interior. Do not infer the size of a border or shadow.
        for opacity: UInt8 in [254, 192] {
            if let content = Self.content(image, opacity: opacity),
                Self.scale(content, size: window.bounds.size) != nil
            {
                return content
            }
        }
        return nil
    }

    private nonisolated static func scale(_ image: CGImage, size: CGSize) -> CGFloat? {
        for scale: CGFloat in [1, 2]
        where size.width * scale == CGFloat(image.width)
            && size.height * scale == CGFloat(image.height)
        {
            return scale
        }
        return nil
    }

    private nonisolated static func content(_ image: CGImage, opacity: UInt8) -> CGImage? {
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

    /// A one-shot MCP capture has already been decoded and checked by readImage.
    @concurrent static func encode(_ image: CGImage, window: Window, bounds: CGRect) async -> Preview? {
        guard !Task.isCancelled, containsDocument(bounds, in: window),
            let content = contentImage(image, window: window)
        else { return nil }
        let scale = CGFloat(content.width) / window.bounds.width
        let rect = bounds.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY)
            .applying(.init(scaleX: scale, y: scale))
        guard rect == rect.integral, let cropped = content.cropping(to: rect) else { return nil }
        return redraw(cropped, bounds: bounds, explicit: true)
    }

    @concurrent static func encode(
        _ frame: SkydiveLiveFrames.Frame, bounds: CGRect, explicit: Bool = false, previous: ReceiptSize? = nil
    ) async -> Preview? {
        guard let (cropped, visible) = documentCrop(frame, bounds: bounds) else { return nil }
        return redraw(cropped, bounds: visible, explicit: explicit, previous: previous)
    }

    nonisolated static func documentCrop(_ frame: SkydiveLiveFrames.Frame, bounds: CGRect) -> (CGImage, CGRect)? {
        let window = frame.bounds
        guard !Task.isCancelled, !window.isEmpty, !bounds.isEmpty, window.contains(bounds),
            bounds.contains(CGPoint(x: window.midX, y: window.midY)), bounds.minY > window.minY
        else { return nil }
        let width = CGFloat(frame.image.width)
        let height = CGFloat(frame.image.height)
        let scale = min(width / window.width, height / window.height)
        guard scale.isFinite, scale > 0 else { return nil }
        // The stream fits the window preserving its aspect ratio. Shrink the
        // crop inward for every possible alignment of a rounded edge pixel.
        let dx = max(0, width - window.width * scale)
        let dy = max(0, height - window.height * scale)
        guard dx <= 1, dy <= 1 else { return nil }
        let x = ceil((bounds.minX - window.minX) * scale + dx)
        let y = ceil((bounds.minY - window.minY) * scale + dy)
        let right = floor((bounds.maxX - window.minX) * scale)
        let bottom = floor((bounds.maxY - window.minY) * scale)
        guard right > x, bottom > y else { return nil }
        let pixels = CGRect(x: x, y: y, width: right - x, height: bottom - y)
        let visible = CGRect(
            x: window.minX + (x - dx / 2) / scale, y: window.minY + (y - dy / 2) / scale,
            width: pixels.width / scale, height: pixels.height / scale
        ).intersection(bounds)
        guard !visible.isEmpty, let cropped = frame.image.cropping(to: pixels) else { return nil }
        return (cropped, visible)
    }

    /// Round outwards and pad in the bitmap's own bottom-left pixel grid.
    /// Input validation must exclude exactly the pixels masked by redraw.
    nonisolated static func nativeMask(_ box: CGRect, bounds: CGRect, content: CGRect) -> CGRect {
        let sx = content.width / bounds.width
        let sy = content.height / bounds.height
        let rect = CGRect(
            x: content.minX + (box.minX - bounds.minX) * sx,
            y: content.minY + (bounds.maxY - box.maxY) * sy,
            width: box.width * sx, height: box.height * sy)
        return rect.integral.insetBy(dx: -2, dy: -2).intersection(content)
    }

    // Coalesce small shade differences before dropping a whole size tier.
    // Each channel moves by at most 4/255. Black masks and white stay exact.
    nonisolated private static let receiptShades: [UInt8] = (0...255).map { value in
        let level = (value * 31 + 127) / 255
        return UInt8((level * 255 + 15) / 31)
    }

    nonisolated private static func redraw(
        _ cropped: CGImage, bounds: CGRect, explicit: Bool, masks: [CGRect]? = nil, previous: ReceiptSize? = nil
    ) -> Preview? {
        // Explicit reads keep the same resolution and transfer budget regardless
        // of the capture source. Action receipts have to fit a single chunk.
        let edges = explicit ? [1280, 896, 640, 480] : [1024, 768, 512, 320, 256]
        let limit = explicit ? SkydiveRequest.maximumWorkspaceBytes : SkydiveRequest.screenshotChunkBytes
        // Redraw only the selected pixels into a fresh bitmap. No original PNG
        // metadata, thumbnails, transparent channels or sibling regions survive.
        let start = explicit ? 0 : previous?.startingIndex(in: edges, limit: limit) ?? 0
        for edge in edges.dropFirst(start) {
            guard !Task.isCancelled else { return nil }
            // Window previews start at the native origin. Keep one point per
            // image pixel where possible to avoid a second ruler/Retina offset.
            let pixels = masks == nil ? CGSize(width: cropped.width, height: cropped.height) : bounds.size
            let scale = SkydiveWorkspaceScale(pixels: pixels, edge: edge, rulers: masks == nil)
            let w = Int(scale.size.width)
            let h = Int(scale.size.height)
            let output = NSMutableData()
            guard
                let bitmap = CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                let writer = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
            else { return nil }
            scale.draw(in: bitmap)
            bitmap.interpolationQuality = .high
            bitmap.draw(cropped, in: scale.content)
            // The single-window stream never includes other windows. Also
            // conceal the pixels underneath them, in bottom-left bitmap space.
            if let masks, !masks.isEmpty {
                bitmap.setFillColor(CGColor(gray: 0, alpha: 1))
                for box in masks {
                    bitmap.fill(nativeMask(box, bounds: bounds, content: scale.content))
                }
            }
            var options: CFDictionary?
            if !explicit, max(w, h) > 512, w * h * 3 > limit, let bytes = bitmap.data {
                // The same lookup applies to every byte of this opaque RGBX
                // bitmap. Fixed PNG filtering avoids scanning each row five times.
                var source = vImage_Buffer(
                    data: bytes, height: vImagePixelCount(h), width: vImagePixelCount(w * 4),
                    rowBytes: bitmap.bytesPerRow)
                var destination = source
                if vImageTableLookUp_Planar8(&source, &destination, receiptShades, vImage_Flags(kvImageNoFlags))
                    == kvImageNoError
                {
                    options =
                        [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_NONE]]
                        as CFDictionary
                }
            }
            guard let preview = bitmap.makeImage() else { return nil }
            CGImageDestinationAddImage(writer, preview, options)
            if CGImageDestinationFinalize(writer), output.length <= limit {
                let area = scale.content
                return Preview(
                    png: output as Data, bounds: bounds,
                    pixels: [
                        Int(area.minX), h - Int(area.maxY), Int(area.width), Int(area.height),
                    ],
                    // A small explicit preview can double as the action receipt.
                    // Larger ones have a separate compact rendering with its own grid.
                    motionGrid: explicit && output.length > SkydiveRequest.screenshotChunkBytes
                        ? nil
                        : SkydiveFrameAlignment.Grid(
                            preview,
                            content: CGRect(
                                x: area.minX, y: CGFloat(h) - area.maxY, width: area.width, height: area.height))
                )
            }
        }
        return nil
    }
}
