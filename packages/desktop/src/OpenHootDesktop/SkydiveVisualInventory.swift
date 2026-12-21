import ApplicationServices
import Foundation
import OpenHootContracts

/// Local, read-only evidence for toolbar actions that lack a usable AX node.
/// Hits live only while the masked toolbar still matches. Neither arbitrary
/// OCR output nor exact pixel locations can enter the guide.
struct SkydiveVisualInventory: Sendable {
    typealias Hit = SkydiveSurfaceInventory.Hit
    typealias Frame = SkydiveLiveFrames.Frame
    let window: SkydiveLiveFrames.Window
    let capturedAt: ContinuousClock.Instant
    let hits: [Hit]
    let region: CGRect
    let excluding: [CGRect]
    let signature: Int

    func compatible(with inventory: SkydiveSurfaceInventory) -> Bool {
        excluding.filter { $0.intersects(region) }
            == (inventory.inputBounds + inventory.hits.map(\.bounds)).filter { $0.intersects(region) }
    }

    func matches(_ frame: Frame) -> Bool {
        guard frame.capturedAt >= capturedAt, frame.pid == window.pid, frame.windowID == window.id,
            frame.bounds == window.bounds
        else { return false }
        // Body animation and caret blinking must not invalidate an unchanged
        // toolbar or force a second recognition pass.
        return frame.capturedAt == capturedAt
            || Self.sample(frame.image, bounds: frame.bounds, region: region, excluding: excluding)?.signature
                == signature
    }

    func hit(at point: CGPoint, frame: Frame) -> SkydiveAffordance? {
        guard matches(frame) else { return nil }
        let matches = hits.filter { $0.bounds.contains(point) }
        guard matches.count == 1 else { return nil }
        return matches.first?.command
    }

    @concurrent static func capture(
        frame: Frame, focus: SkydiveFocusContext.Info, browser: Bool, inventory: SkydiveSurfaceInventory
    ) async -> Self? {
        let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
        guard let region = toolbar(in: window, focus: focus, browser: browser) else { return nil }
        let excluding = inventory.inputBounds + inventory.hits.map(\.bounds)
        guard let strip = sample(frame.image, bounds: frame.bounds, region: region, excluding: excluding),
            let hits = await recognize(
                strip.image, bounds: frame.bounds, region: region, controls: inventory.commands,
                excluding: excluding)
        else { return nil }
        guard !Task.isCancelled, toolbar(in: window, focus: focus, browser: browser) == region else { return nil }
        return Self(
            window: window, capturedAt: frame.capturedAt, hits: hits, region: region,
            excluding: excluding, signature: strip.signature)
    }

    /// In a browser, inspect only the top of the attested web area, never the
    /// browser toolbar. A native no-focus window is eligible only after the
    /// same strict privacy checks as native menu discovery.
    private static func toolbar(
        in window: SkydiveLiveFrames.Window, focus: SkydiveFocusContext.Info, browser: Bool
    ) -> CGRect? {
        guard !focus.secure, !Task.isCancelled, window.pid == focus.pid, AXIsProcessTrusted() else { return nil }
        let base = SkydiveFocusContext.Info(pid: focus.pid, app: focus.app, bundle: focus.bundle)
        let reader = SkydiveFocusContext.Reader(app: base, deadline: .now + .milliseconds(80))
        let area: CGRect
        if let noFocus = focus.menuWindow {
            guard !browser, reader.read(includeNearby: false, learning: true)?.menuWindow == noFocus,
                reader.frameBounds(noFocus.window) == window.bounds
            else { return nil }
            area = window.bounds
        } else {
            guard let anchor = focus.anchor, let location = focus.location,
                let source = reader.surfaceRoot(app: AXUIElementCreateApplication(focus.pid), anchor: anchor),
                source.address == location, reader.frameBounds(anchor.window) == window.bounds
            else { return nil }
            if browser {
                guard location.site != nil, location.attested,
                    let page = reader.frameBounds(source.root), page.minY > window.bounds.minY,
                    window.bounds.contains(CGPoint(x: page.midX, y: page.minY))
                else { return nil }
                area = page.intersection(window.bounds)
            } else {
                guard location.site == nil else { return nil }
                area = window.bounds
            }
        }
        guard area.width >= 180, area.height >= 160 else { return nil }
        return CGRect(x: area.minX, y: area.minY, width: area.width, height: min(72, area.height * 0.25))
    }

    /// Only the header strip is ever passed to Vision. All non-command text
    /// is discarded before constructing a hit.
    @concurrent static func detect(
        image: CGImage, bounds: CGRect, region: CGRect, controls: [SkydiveAffordance], excluding: [CGRect] = []
    ) async -> [Hit] {
        guard let strip = sample(image, bounds: bounds, region: region, excluding: excluding)
        else { return [] }
        return await recognize(strip.image, bounds: bounds, region: region, controls: controls, excluding: excluding)
            ?? []
    }

    private static func recognize(
        _ strip: CGImage, bounds: CGRect, region: CGRect, controls: [SkydiveAffordance],
        excluding: [CGRect]
    ) async -> [Hit]? {
        guard
            let text = try? await SkydiveWindowText.read(image: strip, size: region.size, hints: [], confidence: 0.82),
            !Task.isCancelled
        else { return nil }
        return identify(
            text.labels, image: strip, region: region, bounds: bounds, controls: controls, excluding: excluding)
    }

    /// Hide known inputs and native controls before OCR, including fields with
    /// no placeholder. AX rectangles use a top-left origin in screen points.
    static func sample(_ source: CGImage, bounds: CGRect, region: CGRect, excluding: [CGRect])
        -> (image: CGImage, signature: Int)?
    {
        guard !Task.isCancelled, !bounds.isEmpty, bounds.contains(region), !region.isEmpty, region.height <= 72,
            !excluding.contains(where: { $0.contains(region) }),
            let image = crop(source, bounds: bounds, rect: region),
            let bitmap = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let bytes = bitmap.data
        else { return nil }
        let sx = CGFloat(image.width) / region.width
        let sy = CGFloat(image.height) / region.height
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        bitmap.setFillColor(gray: 0, alpha: 1)
        for box in excluding where box.intersects(region) {
            let clipped = box.intersection(region)
            bitmap.fill(
                CGRect(
                    x: (clipped.minX - region.minX) * sx, y: (region.maxY - clipped.maxY) * sy,
                    width: clipped.width * sx, height: clipped.height * sy
                ).integral)
        }
        guard let masked = bitmap.makeImage() else { return nil }
        // Process-local hash. Skip row padding and never put the strip, masks
        // or their digest into a control, a prompt or persistent storage.
        var hash = Hasher()
        hash.combine(bitmap.width)
        hash.combine(bitmap.height)
        for row in 0..<bitmap.height {
            hash.combine(
                bytes: UnsafeRawBufferPointer(
                    start: bytes.advanced(by: row * bitmap.bytesPerRow),
                    count: bitmap.width))
        }
        return (masked, hash.finalize())
    }

    // A closed vocabulary covers generic actions in the two supported OCR
    // languages. App-specific names must already be known from native shortcuts.
    private static let commands: Set<String> = [
        "search", "navigation", "settings", "help", "filter", "sort", "edit", "view", "create", "share", "export",
        "importdata", "select", "format", "history", "account", "tools", "zoom", "undo", "redo", "open", "save",
        "close", "preferences",
        "add", "new", "find", "import", "搜索", "查找", "添加", "新建", "导航", "设置", "帮助", "筛选", "排序",
        "编辑", "查看", "创建", "分享", "导出", "导入", "选择", "格式", "历史", "工具", "缩放", "撤销", "重做",
        "打开", "保存", "关闭", "偏好设置",
    ]

    static func identify(
        _ labels: [SkydiveWindowText.Label], image: CGImage, region: CGRect, bounds: CGRect,
        controls: [SkydiveAffordance], excluding: [CGRect] = []
    ) -> [Hit] {
        guard !bounds.isEmpty, bounds.contains(region), !region.isEmpty, region.height <= 72 else { return [] }
        let menu = Set(controls.filter { $0.region == "menu" && $0.shortcut != nil }.map(\.label))
        let local = CGRect(origin: .zero, size: region.size)
        let candidates = labels.compactMap { label -> Hit? in
            let text = label.text
            let box = label.rect.offsetBy(dx: region.minX, dy: region.minY)
            let hit = box.insetBy(dx: -4, dy: -4).intersection(region)
            guard commands.contains(text.lowercased()) || menu.contains(text),
                SkydiveSurfaceInventory.command(role: "button", label: text, region: "toolbar") != nil,
                !controls.contains(where: { $0.region != "menu" && $0.label == text }),
                !excluding.contains(where: { $0.intersects(hit) }),
                local.contains(label.rect), (7...34).contains(label.rect.height), (6...200).contains(label.rect.width),
                let patch = crop(image, bounds: local, rect: label.rect), let fingerprint = fingerprint(patch)
            else { return nil }
            let cue = SkydiveVisualCue(
                column: Int((box.midX - bounds.minX) * 8 / bounds.width),
                row: Int((box.midY - bounds.minY) * 8 / bounds.height), fingerprint: fingerprint)
            guard let command = SkydiveAffordance(role: "button", label: text, region: "visual", visual: cue)
            else { return nil }
            return Hit(command: command, bounds: hit)
        }
        let groups = Dictionary(grouping: candidates, by: { $0.command.label.lowercased() })
        return Array(candidates.filter { groups[$0.command.label.lowercased()]?.count == 1 }.prefix(12))
    }

    private static func crop(_ image: CGImage, bounds: CGRect, rect: CGRect) -> CGImage? {
        let sx = CGFloat(image.width) / bounds.width
        let sy = CGFloat(image.height) / bounds.height
        guard sx > 0, sy > 0, abs(sx - sy) < 0.04 else { return nil }
        return image.cropping(
            to: CGRect(
                x: (rect.minX - bounds.minX) * sx, y: (rect.minY - bounds.minY) * sy,
                width: rect.width * sx, height: rect.height * sy
            ).integral)
    }

    /// A 64-bit gradient fingerprint of the recognized glyphs. Never fingerprint
    /// a text input, a surrounding neighborhood, or an entire window.
    private static func fingerprint(_ image: CGImage) -> String? {
        guard
            let sample = CGContext(
                data: nil, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let bytes = sample.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        sample.interpolationQuality = .high
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        var bits: UInt64 = 0
        for row in 0..<8 {
            for column in 0..<8 {
                let index = row * sample.bytesPerRow + column
                bits = (bits << 1) | (bytes[index] > bytes[index + 1] ? 1 : 0)
            }
        }
        guard bits != 0, bits != UInt64.max else { return nil }
        return String(format: "%016llx", bits)
    }
}
