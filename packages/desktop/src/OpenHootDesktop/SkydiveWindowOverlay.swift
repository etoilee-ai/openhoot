import AppKit

/// Marks the app's display-sized, click-through pointer animation. An ordinary
/// transparent panel (even one owned by OpenHoot) still counts as a cover.
@MainActor package protocol SkydivePointerFeedbackPanel: AnyObject {}

/// Mask occlusions and reject captures when a floating panel obscures the host.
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

    /// Compare only pixels visible at both instants. A floating accessory
    /// elsewhere in the window can move between observation and dispatch.
    func comparisonMasks(with earlier: Self) -> [CGRect]? {
        guard host == earlier.host, let masks, let previous = earlier.masks else { return nil }
        return masks == previous ? masks : previous + masks
    }

    func permits(_ fields: [String: Any]) -> Bool {
        let points = SkydiveObservedPoints(window: host, points: [])
        return masks != nil && !covers.contains { points.touches($0, in: fields) }
    }

    /// Quartz orders windows front-to-back. Mask all overlapping windows, but
    /// withhold the entire preview for a frontmost panel of the same process.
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
            // screen bounds here would mask the entire window until it fades.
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
}
