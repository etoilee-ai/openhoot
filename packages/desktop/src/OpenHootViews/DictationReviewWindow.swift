import AppKit
import OpenHootDesktop

final class DictationReviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DictationReviewWindow: DictationReviewSurface {
    private var panel: DictationReviewPanel?
    private let shortcut = DictationReviewShortcut()
    private var overlay: DictationReviewPanel?
    private var hovered: Int?
    private var previewing = false
    private var fade: Task<Void, Never>?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    static func frame(size: CGSize, anchor: CGRect?, in area: CGRect) -> CGRect {
        let safe = area.insetBy(dx: 8, dy: 8)
        let x = anchor?.minX ?? (area.midX - size.width / 2)
        var y = area.minY + 20
        if let anchor {
            y = anchor.maxY + 7
            if y + size.height > safe.maxY { y = anchor.minY - size.height - 7 }
        }
        return CGRect(
            x: max(safe.minX, min(x, safe.maxX - size.width)).rounded(),
            y: max(safe.minY, min(y, safe.maxY - size.height)).rounded(),
            width: size.width, height: size.height)
    }

    func show(
        _ content: DictationCorrectionStrip.Content, at anchor: CGRect?, targetPID: pid_t?,
        clicked: @escaping (DictationCorrectionStrip.Action) -> Void, dismissed: @escaping @MainActor () -> Void
    ) {
        disarm()
        let screens = NSScreen.screens
        let point = anchor.map { CGPoint(x: $0.minX, y: $0.midY) } ?? NSEvent.mouseLocation
        guard let area = (screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame else {
            return dismissed()
        }
        let tabEnabled: Bool
        if case .review(_, copy: false) = content, let targetPID {
            tabEnabled = shortcut.start(
                targetPID: targetPID, unavailable: dismissed,
                approve: { [weak self] in
                    guard self?.panel?.isVisible == true else { return }
                    clicked(.approve)
                })
        } else {
            tabEnabled = false
        }
        // Removing a suggestion must not send the user back to the first page.
        let previous = panel?.contentView as? DictationCorrectionStrip
        let strip = DictationCorrectionStrip(
            content, maxWidth: min(760, area.width - 16),
            scrollOffset: previous?.scroll?.documentVisibleRect.minX ?? 0, tabEnabled: tabEnabled,
            hovered: { [weak self] id in
                self?.hovered = id
                (self?.overlay?.contentView as? DictationWordHighlights)?.hovered = id
            }, clicked: clicked)
        let frame = Self.frame(size: strip.frame.size, anchor: anchor, in: area)
        let window: DictationReviewPanel
        if let panel {
            window = panel
        } else {
            window = DictationReviewPanel(
                contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.becomesKeyOnlyIfNeeded = true
            window.acceptsMouseMovedEvents = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.isMovable = false
            window.animationBehavior = .none
            window.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
            window.level = .floating
            panel = window
            _ = observeInput(dismissed: dismissed)
        }
        previewing = if case .preview = content { true } else { false }
        // During the preview, a click belongs to the editor and cancels the pending write.
        window.ignoresMouseEvents = previewing
        window.setFrame(frame, display: false)
        window.contentView = strip
        window.invalidateShadow()
        window.orderFrontRegardless()
        if !window.isVisible { dismissed() }
    }

    /// The overlay has no editor privileges. Draw only verified word rectangles on
    /// the same display and let every mouse event pass through to the original app.
    func highlight(_ frames: [Int: CGRect], applied: Bool) {
        clearOverlay()
        guard let panel, panel.isVisible else { return }
        let screen = panel.screen?.frame
        let visible = frames.filter { _, frame in
            !frame.isEmpty && screen?.contains(frame) == true && !panel.frame.intersects(frame)
        }
        if !applied {
            (panel.contentView as? DictationCorrectionStrip)?.markUnlocatedWords(except: Set(visible.keys))
        }
        guard !visible.isEmpty else { return }
        let rect = visible.values.reduce(CGRect.null) { $0.union($1) }.integral
        let view = DictationWordHighlights(
            frame: CGRect(origin: .zero, size: rect.size),
            words: visible.mapValues { $0.offsetBy(dx: -rect.minX, dy: -rect.minY) }, applied: applied)
        view.hovered = hovered
        let window = DictationReviewPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        window.level = panel.level
        window.contentView = view
        window.setAccessibilityElement(false)
        overlay = window
        let animateIn = previewing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animateIn { window.alphaValue = 0.2 }
        window.order(.below, relativeTo: panel.windowNumber)
        guard window.isVisible else {
            clearOverlay()
            (panel.contentView as? DictationCorrectionStrip)?.markUnlocatedWords(except: [])
            return
        }
        if animateIn {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                window.animator().alphaValue = 1
            }
        }
        guard applied else { return }
        fade = Task { [weak self, weak window] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let window else { return }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                // Keep the AppKit closure on the main actor even on older SDKs.
                await withCheckedContinuation { finished in
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.38
                        window.animator().alphaValue = 0
                    } completionHandler: {
                        finished.resume()
                    }
                }
            } else {
                try? await Task.sleep(for: .milliseconds(380))
            }
            guard !Task.isCancelled, self?.overlay === window else { return }
            self?.clearOverlay()
        }
    }

    private func clearOverlay() {
        fade?.cancel()
        fade = nil
        overlay?.orderOut(nil)
        overlay = nil
    }

    func disarm() {
        shortcut.stop()
        hovered = nil
        clearOverlay()
    }

    /// Automatic review starts monitoring before the panel exists. Never intercept
    /// input. Only an explicitly armed manual shortcut belongs to the strip.
    func observeInput(dismissed: @escaping @MainActor () -> Void) -> Bool {
        if !observers.isEmpty { return monitors.count == 2 }
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                guard !DictationEditor.isReplacement(event), self?.shortcut.owns(event) != true else { return }
                dismissed()
            })
        {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                if let self, self.panel == nil || event.window !== self.panel, !self.shortcut.owns(event) {
                    dismissed()
                }
                return event
            })
        {
            monitors.append(local)
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in Self.focusChanges {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, Self.shouldDismiss(for: name, hasPanel: self.panel != nil) else { return }
                        dismissed()
                    }
                })
        }
        return monitors.count == 2
    }

    static let focusChanges = [
        NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
        NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification,
    ]

    // A transient activation can happen while waiting. The editor verifies the draft before showing a strip.
    static func shouldDismiss(for name: Notification.Name, hasPanel: Bool) -> Bool {
        switch name {
        case NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification: hasPanel
        default: true
        }
    }

    func hide() {
        disarm()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

/// Only color is drawn here. The editor remains responsible for the original glyphs.
final class DictationWordHighlights: NSView {
    let words: [Int: CGRect]
    let applied: Bool
    var hovered: Int? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }

    init(frame: CGRect, words: [Int: CGRect], applied: Bool) {
        self.words = words
        self.applied = applied
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let green = NSColor(srgbRed: 0.08, green: 0.78, blue: 0.47, alpha: 1)
        for (id, rect) in words where rect.intersects(dirtyRect) {
            let selected = id == hovered
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            green.withAlphaComponent(applied ? 0.34 : selected ? 0.32 : 0.18).setFill()
            path.fill()
            guard !applied else { continue }
            let width: CGFloat = selected ? 1.5 : 1
            guard min(rect.width, rect.height) > width else { continue }
            let edge = rect.insetBy(dx: width / 2, dy: width / 2)
            let outline = NSBezierPath(roundedRect: edge, xRadius: 3, yRadius: 3)
            outline.lineWidth = width
            NSColor(srgbRed: 0.04, green: 0.68, blue: 0.41, alpha: selected ? 1 : 0.72).setStroke()
            outline.stroke()
        }
    }
}
