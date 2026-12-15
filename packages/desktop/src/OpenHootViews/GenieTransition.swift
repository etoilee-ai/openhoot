import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SpriteKit
import WebKit

/// A snapshot overlay shown for the length of a transition. The real WKWebView keeps its layout
/// and state.
/// SpriteKit's public warp mesh avoids private WindowServer APIs and screen recording.
@MainActor
package final class GenieTransition {
    /// Extra time after the animation's own length before a stalled SpriteKit run is abandoned.
    package static let watchdogMargin: TimeInterval = 1
    /// One overlay serves every transition. An SKView shows a gray frame where it stands when its
    /// surface is created or torn down, so the overlay is drawn once off screen (`warmUp`) and is
    /// afterwards only ordered in and out.
    private var surface: (panel: NSPanel, view: SKView)?
    private var request = UUID()
    /// Ends the transition on the wall clock: first if the snapshot stalls, then if SpriteKit does.
    private var timeout: Task<Void, Never>?
    private let displayAsleep: @MainActor (NSScreen) -> Bool
    private let attachOverlay: @MainActor (NSWindow, NSPanel) -> Void
    package private(set) var isRunning = false

    package init(
        displayAsleep: @escaping @MainActor (NSScreen) -> Bool = GenieTransition.isAsleep,
        attachOverlay: @escaping @MainActor (NSWindow, NSPanel) -> Void = { window, panel in
            window.addChildWindow(panel, ordered: .above)
            panel.orderFrontRegardless()
        }
    ) {
        self.displayAsleep = displayAsleep
        self.attachOverlay = attachOverlay
    }

    /// A sleeping display has no display link, so SpriteKit would never draw or advance the scene.
    package static func isAsleep(_ screen: NSScreen) -> Bool {
        guard
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                as? NSNumber
        else { return false }
        return CGDisplayIsAsleep(number.uint32Value) != 0
    }

    /// Draws the overlay once where no screen is, before any transition needs it.
    package func warmUp() {
        guard surface == nil else { return }
        overlay().panel.orderFrontRegardless()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !self.isRunning, case (let panel, let view)? = self.surface else {
                return
            }
            panel.orderOut(nil)
            view.isPaused = true
        }
    }

    package func cancel() {
        request = UUID()
        timeout?.cancel()
        timeout = nil
        if case (let panel, let view)? = surface {
            view.scene?.removeAllActions()
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            // Off screen now; the empty scene releases the snapshot.
            view.presentScene(Self.emptyScene(size: view.bounds.size))
            view.isPaused = true
        }
        isRunning = false
    }

    private func overlay() -> (panel: NSPanel, view: SKView) {
        if let surface { return surface }
        let screens = NSScreen.screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        let offscreen = CGRect(
            x: (screens.isNull ? 0 : screens.minX) - 2_000, y: 0, width: 64, height: 64)
        let panel = NSPanel(
            contentRect: offscreen, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier("result-genie-overlay")
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = SKView(frame: CGRect(origin: .zero, size: offscreen.size))
        view.allowsTransparency = true
        view.presentScene(Self.emptyScene(size: offscreen.size))
        panel.contentView = view
        surface = (panel, view)
        return (panel, view)
    }

    private static func emptyScene(size: CGSize) -> SKScene {
        let scene = SKScene(size: size)
        scene.backgroundColor = .clear
        return scene
    }

    /// `chrome` is an image of the window's top bar; the page snapshot fills the area below it.
    package func animate(
        window: NSWindow, webView: WKWebView?, chrome: NSImage? = nil, opening: Bool,
        aperture: CGRect? = nil, completion: @escaping () -> Void
    ) {
        cancel()
        // Nobody sees an animation on a sleeping display, and SpriteKit could not run it there.
        guard let screen = window.screen ?? NSScreen.main, let webView,
            window.frame.width > 0, window.frame.height > 0, !displayAsleep(screen)
        else {
            completion()
            return
        }
        isRunning = true
        let token = request
        let frame = window.frame
        let chromeHeight = min(chrome?.size.height ?? 0, frame.height - 1)
        window.contentView?.layoutSubtreeIfNeeded()
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(
            x: 0, y: 0, width: frame.width, height: frame.height - chromeHeight)
        configuration.afterScreenUpdates = true
        // A stalled WebKit process must never strand an invisible or unclosable window.
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self, self.request == token else { return }
            self.cancel()
            completion()
        }
        webView.takeSnapshot(with: configuration) { [weak self, weak window] image, _ in
            guard let self, let window, self.request == token else { return }
            self.timeout?.cancel()
            self.timeout = nil
            guard let image else {
                self.cancel()
                completion()
                return
            }
            self.present(
                image: image, chrome: chrome, frame: frame, screen: screen, opening: opening,
                aperture: aperture, window: window, completion: completion)
        }
    }

    private func present(
        image: NSImage, chrome: NSImage?, frame: CGRect, screen: NSScreen, opening: Bool,
        aperture: CGRect?, window: NSWindow, completion: @escaping () -> Void
    ) {
        let aperture = GenieGeometry.aperture(
            island: aperture, screen: screen.frame, safeTop: screen.safeAreaInsets.top,
            left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
        let geometry = GenieGeometry(window: frame, aperture: aperture)
        let bounds = frame.union(aperture).insetBy(dx: -24, dy: -24).intersection(screen.frame)
        let (panel, view) = overlay()
        panel.setFrame(bounds, display: false)
        // The snapshot and live page are one surface, including when the user unpins it.
        // A status-bar overlay would drop through other windows at the end of the animation.
        panel.level = window.level
        panel.isFloatingPanel = (window as? NSPanel)?.isFloatingPanel ?? false

        view.frame = CGRect(origin: .zero, size: bounds.size)
        // A screen may report no rate; 0 would stall the scene and make the closing wait infinite.
        let refreshRate = screen.maximumFramesPerSecond
        view.preferredFramesPerSecond = refreshRate > 0 ? min(120, refreshRate) : 60
        let scene = SKScene(size: bounds.size)
        scene.backgroundColor = .clear
        scene.scaleMode = .resizeFill
        let texture = SKTexture(image: Self.surfaceImage(image, chrome: chrome, size: frame.size))
        texture.filteringMode = .linear
        let sprite = SKSpriteNode(texture: texture, size: frame.size)
        sprite.anchorPoint = .zero
        sprite.position = CGPoint(x: frame.minX - bounds.minX, y: frame.minY - bounds.minY)
        let columns = 4
        let rows = 48
        func apply(_ progress: CGFloat) {
            let collapse = opening ? 1 - progress : progress
            var positions: [SIMD2<Float>] = []
            positions.reserveCapacity((columns + 1) * (rows + 1))
            for row in 0...rows {
                for column in 0...columns {
                    let point = geometry.point(
                        u: CGFloat(column) / CGFloat(columns), v: CGFloat(row) / CGFloat(rows),
                        collapse: collapse)
                    positions.append(
                        SIMD2(
                            Float((point.x - frame.minX) / frame.width),
                            Float((point.y - frame.minY) / frame.height)))
                }
            }
            sprite.warpGeometry = SKWarpGeometryGrid(
                columns: columns, rows: rows, destinationPositions: positions)
            sprite.alpha = min(1, (1 - collapse) / 0.06)
        }
        apply(0)
        scene.addChild(sprite)
        view.isPaused = false
        view.presentScene(scene)
        attachOverlay(window, panel)
        if opening { window.alphaValue = 0 }
        window.ignoresMouseEvents = true
        let duration = opening ? 0.56 : 0.46
        let animation = SKAction.customAction(withDuration: duration) { _, elapsed in
            apply(GenieGeometry.smooth(elapsed / duration))
        }
        let token = request
        var steps: [SKAction] = []
        let settle = 2.0 / Double(view.preferredFramesPerSecond)
        let handoff = 0.08
        if !opening {
            // Let the full-size snapshot draw before hiding the live page underneath it.
            steps.append(.wait(forDuration: settle))
            steps.append(.run { window.alphaValue = 0 })
        }
        steps.append(animation)
        if opening {
            steps.append(
                .run {
                    // Keep the snapshot in place while AppKit/WebKit composite the live surface.
                    // The owner still treats this as a transition, so it cannot resize mid-handoff.
                    window.alphaValue = 1
                    window.displayIfNeeded()
                })
            steps.append(.fadeOut(withDuration: handoff))
        }
        steps.append(.run { [weak self] in self?.finish(token, completion) })
        // Run on the scene so cancel() also removes the handoff and completion actions.
        scene.run(.sequence(steps))
        // SpriteKit stops advancing the scene when it has no display link, for instance once the
        // display sleeps. Without this the overlay stays up and the window stays invisible and
        // unclickable until the App quits.
        let budget = (opening ? duration + handoff : settle + duration) + Self.watchdogMargin
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finish(token, completion)
        }
    }

    /// Hands the window back to its owner and removes the overlay, once per transition.
    private func finish(_ token: UUID, _ completion: () -> Void) {
        guard request == token else { return }
        completion()
        // Completion may synchronously start a new transition; never cancel its overlay.
        if request == token { cancel() }
    }

    private static func surfaceImage(_ image: NSImage, chrome: NSImage?, size: CGSize) -> NSImage {
        let result = NSImage(size: size)
        result.lockFocus()
        let rect = CGRect(origin: .zero, size: size)
        let clip = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
        clip.addClip()
        ResultPanelAppearance.backgroundColor.setFill()
        NSBezierPath(rect: rect).fill()
        let chromeHeight = min(chrome?.size.height ?? 0, size.height - 1)
        let page = CGRect(x: 0, y: 0, width: size.width, height: size.height - chromeHeight)
        image.draw(in: page, from: .zero, operation: .sourceOver, fraction: 1)
        chrome?.draw(
            in: CGRect(x: 0, y: page.maxY, width: size.width, height: chromeHeight), from: .zero,
            operation: .sourceOver, fraction: 1)
        let inset = ResultPanelAppearance.borderWidth / 2
        let border = NSBezierPath(
            roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: 18 - inset,
            yRadius: 18 - inset)
        border.lineWidth = ResultPanelAppearance.borderWidth
        ResultPanelAppearance.borderColor.setStroke()
        border.stroke()
        result.unlockFocus()
        return result
    }
}
