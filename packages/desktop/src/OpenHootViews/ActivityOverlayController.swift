import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

package final class ActivityOverlayPanel: NSPanel, GestureIslandPanel {
    weak var overlay: ActivityOverlayModel?

    // The borderless window reserves space for the largest expanded sheet. Only
    // its top strip is occupied when collapsed, including any live transcript.
    package var gestureOccupiedHeight: CGFloat? {
        guard let overlay, !reviewing, !overlay.open, !overlay.confirmingConnectorAction,
            !overlay.menuOpen, !isKeyWindow
        else { return nil }
        return overlay.geometry.topInset + overlay.layout.height + 8
    }

    var reviewing = false
    private var interactedWithDraft = false
    var containsDraft: ((CGPoint) -> Bool)?
    var onDraftFocus: ((Bool) -> Void)?

    package override var canBecomeKey: Bool { reviewing && interactedWithDraft }

    func resetDraftFocus() {
        interactedWithDraft = false
        if isKeyWindow { resignKey() }
        onDraftFocus?(false)
    }

    package override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, reviewing,
            containsDraft?(convertPoint(toScreen: event.locationInWindow)) == true
        {
            interactedWithDraft = true
            makeKey()
        }
        super.sendEvent(event)
    }

    package override func becomeKey() {
        super.becomeKey()
        onDraftFocus?(canBecomeKey)
    }

    package override func resignKey() {
        super.resignKey()
        interactedWithDraft = false
        onDraftFocus?(false)
    }
    package override var canBecomeMain: Bool { false }
}

/// A fixed transparent canvas hung from the top of the screen; only the SwiftUI shape inside it animates.
@MainActor
package final class ActivityOverlayController {
    private let model: ActivityOverlayModel
    private let panel: ActivityOverlayPanel
    private let forcePill: Bool
    private let actions: ConnectorActionQueue
    private var pointerTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var menuMonitor: Any?
    private var pointerMonitors: [Any] = []
    /// The frame of the display the island hangs from.
    private var display: CGRect?
    /// Builds the hidden menu that a right-click on the island opens.
    package var menu: (() -> NSMenu)?

    package init(
        model: ActivityOverlayModel, meter: LevelMeter, forcePill: Bool,
        forceReduceMotion: Bool = false, actions: ConnectorActionQueue = ConnectorActionQueue()
    ) {
        self.actions = actions
        self.model = model
        self.forcePill = forcePill
        panel = ActivityOverlayPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.overlay = model
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above the menu bar (level 24), so the island can draw over it and beside the notch.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        // Hiding the App returns focus elsewhere; the global island must remain visible.
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        let host = NSHostingView(
            rootView: ActivityOverlayView(model: model, meter: meter, actions: actions)
                .environment(\.forceReduceMotion, forceReduceMotion))
        // Otherwise the hosting view resizes the window to the content on every frame of a spring.
        host.sizingOptions = []
        panel.contentView = host
        panel.containsDraft = { [weak model] point in
            guard let model, model.confirmingConnectorAction else { return false }
            return model.contains(point) && point.y < model.geometry.topY - model.geometry.topInset - model.headerHeight
        }
        panel.onDraftFocus = { [weak actions] in actions?.keyboardEnabled = $0 }
        actions.onReviewChange = { [weak self] in
            guard let self else { return }
            let shown = self.actions.collapsed ? nil : self.actions.review
            self.panel.resetDraftFocus()
            self.panel.reviewing = shown != nil
            // Mount at the header before the first measurement, without
            // flashing a full-height card for a one-line clarification.
            self.model.connectorReviewHeight = shown.map { review in
                self.model.voiceActive && review.content.reply != nil ? 0 : review.content.height
            }
            self.model.connectorReviewFolded = self.actions.review != nil && self.actions.collapsed
            self.trackPointer()
        }
        model.onUnfoldConnectorReview = { [weak actions] in actions?.expand() }
    }

    /// A launch from a saved session may show the island before the App unlocks, so this runs more than
    /// once; the observers and the pointer timer are set up only the first time.
    package func show() {
        layout(remeasure: true)
        panel.orderFrontRegardless()
        updateVisibility()
        guard pointerTimer == nil else { return }
        // A menu that opens from the island, such as the reasons under "not useful", keeps the sheet
        // open while the pointer is on the menu.
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.model.contains(NSEvent.mouseLocation) else { return }
                    self.model.menuOpen = true
                }
            })
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.menuOpen = false }
            })
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisibility() }
            })
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                queue: .main
            ) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.layout(remeasure: true) }
            })
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    // A hidden island stays hidden on every Space.
                    guard let self, self.panel.isVisible else { return }
                    self.panel.orderFrontRegardless()
                }
            })
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackPointer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
        // The timer notices the island changing under a resting pointer; these answer a moving one at
        // once, so the island starts to open in the frame the pointer arrives and lets go as it leaves.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: moves,
            handler: { [weak self] _ in
                MainActor.assumeIsolated { self?.trackPointer() }
            })
        {
            pointerMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: moves,
            handler: { [weak self] event in
                MainActor.assumeIsolated { self?.trackPointer() }
                return event
            })
        {
            pointerMonitors.append(local)
        }
        // Right-clicks only reach the panel while the pointer is on the island, see `trackPointer`.
        menuMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) {
            [weak self] event in
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { self?.showMenu(for: event) ?? false }
            return handled ? nil : event
        }
    }

    package func hide() {
        model.islandVisible = false
        actions.setIslandVisible(false)
        actions.dismiss()
        panel.orderOut(nil)
    }

    private func updateVisibility() {
        let visible = panel.isVisible && panel.occlusionState.contains(.visible)
        model.islandVisible = visible
        actions.setIslandVisible(visible)
    }

    private func showMenu(for event: NSEvent) -> Bool {
        guard actions.review == nil, event.window === panel, let view = panel.contentView, let menu = menu?() else {
            return false
        }
        model.menuOpen = true
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        model.menuOpen = false
        return true
    }

    /// Hangs the island from the display under the pointer: around its notch, or as a stand-in pill on
    /// a display without one. `remeasure` lays it out again on the same display after its parameters
    /// change.
    private func layout(remeasure: Bool = false) {
        let screens = NSScreen.screens
        guard
            let frame = NotchGeometry.display(
                under: NSEvent.mouseLocation, among: screens.map(\.frame), current: display),
            remeasure || frame != display,
            let screen = screens.first(where: { $0.frame == frame })
        else { return }
        display = frame
        let geometry = NotchGeometry.of(screen, forcePill: forcePill)
        if model.geometry != geometry { model.geometry = geometry }
        let size = geometry.canvasSize
        panel.setFrame(
            NSRect(
                x: geometry.centerX - size.width / 2, y: geometry.topY - size.height,
                width: size.width,
                height: size.height), display: true)
    }

    /// The island follows the pointer to another display first. The canvas is larger than the island,
    /// so it takes mouse events only while the pointer is on the island itself; everywhere else clicks
    /// go to the menu bar and the windows underneath.
    private func trackPointer() {
        layout()
        let point = NSEvent.mouseLocation
        let takesClicks = model.contains(point)
        if panel.ignoresMouseEvents == takesClicks { panel.ignoresMouseEvents = !takesClicks }
        model.pointer(inside: takesClicks || model.canRevealAtTopEdge(point))
        model.pointer(at: point)
    }
}
