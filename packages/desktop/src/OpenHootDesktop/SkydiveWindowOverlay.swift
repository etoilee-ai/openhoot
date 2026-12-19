import AppKit
import ScreenCaptureKit

/// Marks the app's display-sized, click-through pointer animation. An ordinary
/// transparent panel (even one owned by OpenHoot) still counts as a cover.
@MainActor package protocol SkydivePointerFeedbackPanel: AnyObject {}

/// A nonactivating panel can own the visible controls while AX still reports
/// the main window. Only an explicit, validated native-window read uses this.
struct SkydiveWindowOverlay: Sendable, Equatable {
    typealias Window = SkydiveLiveFrames.Window
    let host: Window
    let panel: Window?
    private let covers: [Window]

    var masks: [CGRect]? {
        guard panel == nil, covers.count < 32, !covers.contains(where: { $0.bounds.contains(host.bounds) }) else {
            return nil
        }
        return covers.map { host.bounds.intersection($0.bounds) }
    }

    func permits(_ fields: [String: Any]) -> Bool {
        let points = SkydiveObservedPoints(window: host, points: [])
        return masks != nil && !covers.contains { points.touches($0, in: fields) }
    }

    /// Quartz orders windows front-to-back. Mask all overlapping windows, but
    /// only read the first unobscured floating panel owned by the same process.
    init?(
        host: Window, windows: [[String: Any]], focused: CGRect?,
        isPointerPanel: (CGWindowID) -> Bool = { _ in false }
    ) {
        guard focused == host.bounds, host.isFront(through: windows, focus: { focused }) else { return nil }
        var panel: Window?
        var covers = [Window]()
        for row in windows.dropLast() {
            // Quartz lists the hardware pointer as a floating window. It does
            // not intercept clicks, and both capture paths exclude its pixels.
            if row[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.cursorWindow)) { continue }
            guard row[kCGWindowIsOnscreen as String] as? Bool == true,
                let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0
            else { continue }
            guard let rect = row[kCGWindowBounds as String] as? [String: CGFloat],
                let box = CGRect(dictionaryRepresentation: rect as CFDictionary),
                [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite)
            else { return nil }
            guard !box.isEmpty, box.intersects(host.bounds) else { continue }
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                let id = row[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID, id != host.id
            else { return nil }
            // The window-only stream excludes the pointer. Including its full
            // screen bounds here would erase all OCR labels until it fades.
            if pid == getpid(), isPointerPanel(id) { continue }
            let window = Window(pid: pid, id: id, bounds: box)
            if panel == nil, pid == host.pid, alpha >= 0.95,
                row[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.floatingWindow)),
                Self.isPanel(box, inside: host.bounds), !covers.contains(where: { $0.bounds.intersects(box) })
            {
                panel = window
            }
            covers.append(window)
        }
        self.host = host
        self.panel = panel
        self.covers = covers
    }

    private static func isPanel(_ box: CGRect, inside host: CGRect) -> Bool {
        let overlap = host.intersection(box)
        let margin = min(64, host.height * 0.1)
        return box.width >= 48 && box.height >= 24 && box.minX >= host.minX && box.maxX <= host.maxX
            && box.minY >= host.minY - margin && box.maxY <= host.maxY + margin
            && overlap.height >= box.height * 0.85 && !box.contains(host)
    }

    @MainActor static func current(in host: Window) -> Self? {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(),
            SkydiveLiveFrames.front() == host,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenAboveWindow, .optionIncludingWindow, .excludeDesktopElements], host.id)
                as? [[String: Any]]
        else { return nil }
        return Self(host: host, windows: windows, focused: SkydiveLiveFrames.focusedWindowBounds(pid: host.pid)) { id in
            isPointerFeedback(NSApp?.window(withWindowNumber: Int(id)))
        }
    }

    @MainActor static func isPointerFeedback(_ window: NSWindow?) -> Bool {
        guard let panel = window as? NSPanel, panel is any SkydivePointerFeedbackPanel else { return false }
        return panel.level == .popUpMenu && panel.ignoresMouseEvents && !panel.isOpaque
            && !panel.canBecomeKey && !panel.canBecomeMain
    }

    /// Single-window pixels never enter the live stream, a tool result or a cache.
    @MainActor private func panelImage() async -> CGImage? {
        guard let panel, !Task.isCancelled,
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
            let source = content.windows.first(where: {
                $0.windowID == panel.id && $0.owningApplication?.processID == host.pid
                    && $0.windowLayer == Int(CGWindowLevelForKey(.floatingWindow))
                    && $0.isOnScreen && $0.frame == panel.bounds
            }),
            Self.current(in: host) == self
        else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let config = panel.configuration(scale: CGFloat(filter.pointPixelScale))
        let image: CGImage? = await withCheckedContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                continuation.resume(returning: error == nil ? image : nil)
            }
        }
        guard let image, config.width == image.width, config.height == image.height, Self.current(in: host) == self
        else { return nil }
        return image
    }

    @MainActor func recognize() async -> SkydiveWindowText? {
        guard let panel, let image = await panelImage() else { return nil }
        return try? await SkydiveWindowText.read(image: image, size: panel.bounds.size, hints: [], confidence: 0.45)
    }

    /// A blinking caret can advance the stream during recognition. Keep only
    /// rows proven unchanged on a newer frame, retaining the older timestamp.
    @concurrent func unchangedText(
        from result: SkydiveLiveText, on newer: SkydiveLiveFrames.Frame
    ) async -> SkydiveWindowText? {
        guard !Task.isCancelled, newer.pid == host.pid, newer.windowID == host.id, newer.bounds == host.bounds,
            result.text.size == host.bounds.size, let previous = result.bands,
            let bands = SkydiveLiveText.Bands(newer.image)
        else { return nil }
        guard let changed = bands.crop(since: previous, text: result.text) else {
            // The independent panel can still supply its own visible controls.
            return panel == nil ? nil : .init(size: host.bounds.size, labels: [])
        }
        guard !changed.isEmpty else { return result.text }
        let scale = host.bounds.height / CGFloat(newer.image.height)
        let labels = result.text.labels.filter { label in
            label.rect.maxY <= changed.minY * scale || label.rect.minY >= changed.maxY * scale
        }
        return .init(size: host.bounds.size, labels: labels)
    }

    func merge(_ base: SkydiveWindowText, with floating: SkydiveWindowText?) -> SkydiveWindowText? {
        guard base.size == host.bounds.size else { return nil }
        var labels = [SkydiveWindowText.Label]()
        if let panel, let floating {
            guard floating.size == panel.bounds.size else { return nil }
            for label in floating.labels {
                let global = label.rect.offsetBy(dx: panel.bounds.minX, dy: panel.bounds.minY)
                guard panel.bounds.contains(global), host.bounds.contains(global) else { continue }
                labels.append(
                    .init(
                        text: label.text, rect: global.offsetBy(dx: -host.bounds.minX, dy: -host.bounds.minY)))
            }
        }
        labels.append(
            contentsOf: base.labels.filter { label in
                let global = label.rect.offsetBy(dx: host.bounds.minX, dy: host.bounds.minY)
                return host.bounds.contains(global) && !covers.contains { $0.bounds.intersects(global) }
            })
        return .init(size: base.size, labels: labels, overlay: panel)
    }
}
