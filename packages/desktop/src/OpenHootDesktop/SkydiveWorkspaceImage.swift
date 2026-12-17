import AppKit
import ImageIO
import OpenHootContracts

/// Optional model input for a validated front window. Never substitute a
/// display, an entire window or guessed margins when a document cannot be located.
@MainActor
enum SkydiveWorkspaceImage {
    typealias Window = SkydiveLiveFrames.Window

    struct Preview: Sendable {
        let png: Data
        let bounds: CGRect
        /// Rectangle of the image excluding scale labels, in top-left PNG pixel coordinates.
        let pixels: [Int]
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
    }

    static func crop(_ png: Data, window: Window) async -> Preview? {
        guard !Task.isCancelled, AXIsProcessTrusted(), window == SkydiveLiveFrames.front(),
            let bounds = await document(in: window),
            let encoded = await encode(png, window: window, bounds: bounds),
            await document(in: window) == bounds, !Task.isCancelled, window == SkydiveLiveFrames.front()
        else { return nil }
        return encoded
    }

    static func crop(
        _ frame: SkydiveLiveFrames.Frame, anchor: SkydiveFocusContext.Anchor, matching expected: Area? = nil
    ) async
        -> Preview?
    {
        let window = Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
        guard !Task.isCancelled, AXIsProcessTrusted(), window == SkydiveLiveFrames.front(),
            let area = await area(in: window, anchor: anchor), expected == nil || expected == area,
            let result = await encode(frame, bounds: area.bounds),
            await Self.area(in: window, anchor: anchor) == area,
            !Task.isCancelled, window == SkydiveLiveFrames.front()
        else { return nil }
        return result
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

    /// A one-shot MCP capture has already been decoded and checked by readImage.
    /// Use the very same pixels for recognition and the authorized document crop.
    @concurrent static func encode(_ image: CGImage, window: Window, bounds: CGRect) async -> Preview? {
        guard !Task.isCancelled, containsDocument(bounds, in: window),
            let content = SkydiveScreenshotEvidence.Source(window: window, display: nil).crop(image)
        else { return nil }
        let scale = CGFloat(content.image.width) / window.bounds.width
        let rect = bounds.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY)
            .applying(.init(scaleX: scale, y: scale))
        guard rect == rect.integral, let cropped = content.image.cropping(to: rect) else { return nil }
        return redraw(cropped, bounds: bounds, explicit: true)
    }

    @concurrent static func encode(_ frame: SkydiveLiveFrames.Frame, bounds: CGRect, explicit: Bool = false) async
        -> Preview?
    {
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
        return redraw(cropped, bounds: visible, explicit: explicit)
    }

    nonisolated private static func redraw(_ cropped: CGImage, bounds: CGRect, explicit: Bool) -> Preview? {
        // Explicit reads keep the same resolution and transfer budget regardless
        // of the capture source. Action receipts have to fit a single chunk.
        let edges = explicit ? [1280, 896, 640, 480] : [1024, 768, 512, 320, 256]
        let limit = explicit ? SkydiveRequest.maximumWorkspaceBytes : SkydiveRequest.screenshotChunkBytes
        // Redraw only the selected pixels into a fresh bitmap. No original PNG
        // metadata, thumbnails, transparent channels or sibling regions survive.
        for edge in edges {
            guard !Task.isCancelled else { return nil }
            let scale = SkydiveWorkspaceScale(
                bounds: bounds,
                pixels: CGSize(width: cropped.width, height: cropped.height), edge: edge)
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
            guard let preview = bitmap.makeImage() else { return nil }
            CGImageDestinationAddImage(writer, preview, nil)
            if CGImageDestinationFinalize(writer), output.length <= limit {
                let area = scale.content
                return Preview(
                    png: output as Data, bounds: bounds,
                    pixels: [
                        Int(area.minX), h - Int(area.maxY), Int(area.width), Int(area.height),
                    ])
            }
        }
        return nil
    }
}
