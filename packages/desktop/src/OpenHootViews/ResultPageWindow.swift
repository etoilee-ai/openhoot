import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI
import WebKit

@MainActor
package enum ResultPanelAppearance {
    package static let backgroundColor = NSColor(MainTheme.panel)
    package static let borderWidth: CGFloat = 1
    package static let borderColor = NSColor(MainTheme.strongLine)
}

/// One borderless window holds every result page as a tab. It unfolds from the island when its
/// first tab has content, follows the shown page's height, and folds back when its tabs close.
/// A new result's page that arrives while the person is typing in another app waits out of sight
/// until it is complete; see `ResultPageStep`.
@MainActor
package final class ResultPageWindow: NSObject, NSWindowDelegate {
    private final class Page {
        let session: ResultPageSession
        var measuredHeight: CGFloat = 0
        /// A new result or a reopen asked to see the page; it gets a tab once it has content.
        var requested = false
        var reported = false
        /// A new result's page, which waits while the person types; false once they open it.
        var mayWait = false
        /// Arrived while the person was typing: out of sight or a background tab until complete.
        var waiting = false
        init(session: ResultPageSession) { self.session = session }
    }

    private var pages: [TaskResultID: Page] = [:]
    private let state = ResultTabsState()
    private var panel: BorderlessResultPanel?
    private var transitionID = UUID()
    private let genie: GenieTransition
    private var isTransitioning = false
    /// The window shows its tabs or is unfolding; false while it folds away and once it is gone.
    private var windowOpen = false
    private var targetHeight: CGFloat = 0
    private var visibleFrame: NSRect?
    /// Dimensions the user dragged; a width-only drag keeps the height following the content.
    /// Saved on every drag and restored whenever the window opens, in this or a later App run.
    private var userWidth: CGFloat?
    private var userHeight: CGFloat?
    private var resizeStart: NSRect?
    private var container: ResultPanelContentView?
    private let aperture: () -> CGRect?
    private let reduceMotion: () -> Bool
    /// The person is typing in another app: a new page must not take the screen.
    private let userIsActive: () -> Bool
    /// A page is visible for the first time: the island may now announce its completion.
    package var onPresented: ((TaskResultID) -> Void)?
    /// A new page waits out of sight while the person types: its task completes without it.
    package var onHeldBack: ((TaskResultID) -> Void)?
    /// A page that waited out of sight is complete while the person still types.
    package var onPageReady: ((TaskResultID) -> Void)?
    package var onPresentationFailed: ((TaskResultID) -> Void)?
    /// A tab or the whole window closed.
    package var onClose: (() -> Void)?
    /// The user rated a page's task revision.
    package var onFeedback: ((TaskResultID, TaskFeedbackChoice) -> Void)?

    package var isVisible: Bool { windowOpen || isTransitioning || panel?.isVisible == true }
    /// The page has or awaits a tab, or is in the window that is folding away.
    package func isOpen(_ id: TaskResultID) -> Bool {
        pages[id]?.requested == true || (isTransitioning && state.tabs.order.contains(id))
    }
    private var activePage: Page? { state.tabs.active.flatMap { pages[$0] } }
    private var pageView: WKWebView? { activePage?.session.loader?.renderer.webView }

    package init(
        aperture: @escaping () -> CGRect? = { nil },
        reduceMotion: @escaping () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        userIsActive: @escaping () -> Bool = { false },
        transition: GenieTransition = GenieTransition()
    ) {
        genie = transition
        self.aperture = aperture
        self.reduceMotion = reduceMotion
        self.userIsActive = userIsActive
        super.init()
    }

    /// Registers a page before its session starts, so its renderer reports heights here.
    package func add(_ session: ResultPageSession) {
        let id = session.id
        guard pages[id] == nil else { return }
        pages[id] = Page(session: session)
        state.feedback[id] = session.task.feedback
        session.onRenderer = { [weak self] renderer in
            renderer.webView.underPageBackgroundColor = ResultPanelAppearance.backgroundColor
            renderer.onContentHeight = { [weak self] _, height in
                self?.contentChanged(id, CGFloat(height))
            }
        }
        // A failed page is silent: the text result is the whole result. A page that never
        // appeared gets no tab; one the user already sees keeps what arrived until they close it.
        session.onProblem = { [weak self] in
            guard let self, let page = self.pages[id] else { return }
            self.onPresentationFailed?(id)
            if !page.reported { self.close(id, animated: false) }
        }
    }

    /// Forgets a page that is not open; its session belongs to the caller.
    package func remove(_ id: TaskResultID) {
        guard let page = pages[id] else { return }
        page.requested = false
        if state.tabs.order.contains(id) {
            state.tabs.close(id)
            if state.tabs.order.isEmpty { dismiss(animated: false) }
        }
        state.unseen.remove(id)
        pages[id] = nil
        state.feedback[id] = nil
        syncMounted()
    }

    /// Shows the page's tab, or opens one as soon as the page has content. `byUser` is an open
    /// from the island or the tasks page; a new result's page is not, and may wait while the person
    /// types.
    package func show(_ id: TaskResultID, byUser: Bool = false) {
        guard let page = pages[id] else { return }
        // A page that failed before it appeared is never shown, not even when reopened.
        guard !page.session.failed || page.reported else { return }
        prepare()
        if byUser {
            page.mayWait = false
            page.waiting = false
        } else if !page.requested && !page.reported {
            page.mayWait = true
        }
        page.requested = true
        syncMounted()
        if windowOpen, state.tabs.order.contains(id) {
            select(id)
            refreshScreenLimit()
            if let panel { bringToFront(panel) }
            return
        }
        let height = CGFloat(page.session.loader?.renderer.contentHeight ?? 0)
        if height > 0 { contentChanged(id, height) }
    }

    package func select(_ id: TaskResultID) {
        guard state.tabs.order.contains(id) else { return }
        state.tabs.select(id)
        shownPageChanged()
    }

    /// A page finished loading. One that waited while the person typed shows now, unless they
    /// are still typing; one whose tab they closed meanwhile stays closed.
    package func loadingFinished(_ id: TaskResultID) {
        guard let page = pages[id], page.waiting, !page.session.failed else { return }
        page.waiting = false
        let hasTab = windowOpen && state.tabs.order.contains(id)
        guard hasTab || page.requested else { return }
        switch ResultPageStep.completed(windowOpen: windowOpen, typing: userIsActive()) {
        case .show:
            if hasTab {
                select(id)
                if let panel { bringToFront(panel) }
            } else {
                present(id)
            }
        case .markUnseen:
            state.tabs.append(id)
            if state.tabs.active != id { state.unseen.insert(id) }
            syncMounted()
            reportPresentation()
        default:
            page.requested = false
            syncMounted()
            onPageReady?(id)
        }
    }

    /// Closes one tab; the last one closes the window. The page's session keeps running.
    package func close(_ id: TaskResultID, animated: Bool = true) {
        guard let page = pages[id] else { return }
        page.requested = false
        guard state.tabs.order.contains(id), windowOpen else {
            syncMounted()
            return
        }
        if state.tabs.order.count == 1 {
            dismiss(animated: animated)
            return
        }
        state.tabs.close(id)
        state.unseen.remove(id)
        syncMounted()
        shownPageChanged(animated: animated)
        onClose?()
    }

    /// Closes the window and every tab in it. Pages still waiting for content keep their request
    /// and open the window again when it arrives.
    package func closeAll(animated: Bool = true) {
        for id in state.tabs.order { pages[id]?.requested = false }
        dismiss(animated: animated)
    }

    private func cycle(by offset: Int) {
        guard state.tabs.order.count > 1 else { return }
        state.tabs.cycle(by: offset)
        shownPageChanged()
    }

    private func contentChanged(_ id: TaskResultID, _ height: CGFloat) {
        guard let page = pages[id], height.isFinite, !page.session.failed else { return }
        let hasTab = windowOpen && state.tabs.order.contains(id)
        // A page restarting its stream keeps its tab and the window keeps its size meanwhile.
        if hasTab && height <= 0 { return }
        page.measuredHeight = height
        if hasTab {
            if state.tabs.active == id { resizeToContent(animated: true) }
        } else if page.requested && !page.waiting && height > 0 {
            arrive(id)
        }
    }

    /// The page has its first content. A new result's page waits while the person types.
    private func arrive(_ id: TaskResultID) {
        guard let page = pages[id] else { return }
        let typing = page.mayWait && userIsActive()
        switch ResultPageStep.arriving(windowOpen: windowOpen, typing: typing) {
        case .show: return present(id)
        case .addBackground:
            page.waiting = true
            state.tabs.append(id)
            syncMounted()
            reportPresentation()
        default:
            page.waiting = true
            onHeldBack?(id)
        }
        // Complete before its first content was measured: it is decided at once.
        if !page.session.loading { loadingFinished(id) }
    }

    /// The page has content: it opens as the last tab and is shown, unfolding the window if needed.
    private func present(_ id: TaskResultID) {
        guard let window = panel else { return }
        if windowOpen {
            state.tabs.open(id)
            syncMounted()
            bringToFront(window)
            shownPageChanged()
            return
        }
        genie.cancel()
        isTransitioning = false
        window.orderOut(nil)
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        windowOpen = true
        transitionID = UUID()
        state.tabs = ResultTabs()
        state.unseen = []
        state.tabs.open(id)
        syncMounted()
        restoreUserSize()
        configureViewport(for: preferredScreen)
        if let frame = visibleFrame {
            window.setFrame(
                ResultWindowLayout(visibleFrame: frame).frame(
                    contentHeight: 0, centeredAt: CGPoint(x: frame.midX, y: frame.midY),
                    userWidth: userWidth),
                display: false)
        }
        targetHeight = 0
        syncTitle()
        resizeToContent(animated: true)
    }

    /// Every way a tab comes into view, by click, keyboard or closing its neighbour, marks it seen.
    private func shownPageChanged(animated: Bool = true) {
        if let active = state.tabs.active { state.unseen.remove(active) }
        syncTitle()
        resizeToContent(animated: animated)
        panel?.makeFirstResponder(pageView)
    }

    private func syncMounted() {
        let open = Set(state.tabs.order)
        state.mounted = pages.values
            .filter { $0.requested || open.contains($0.session.id) }
            .map(\.session)
            .sorted { $0.task.startedAt < $1.task.startedAt }
    }

    private func syncTitle() {
        panel?.title = activePage?.session.task.title ?? ""
    }

    /// Every tab the user can see is a presented page; the island announces each one once.
    private func reportPresentation() {
        guard windowOpen, !isTransitioning, let window = panel, window.isVisible,
            window.alphaValue == 1
        else { return }
        for id in state.tabs.order {
            guard let page = pages[id], !page.reported, !page.session.failed else { continue }
            page.reported = true
            onPresented?(id)
        }
    }

    private var preferredScreen: NSScreen? {
        if let anchor = aperture(),
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) })
        {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func prepare() {
        guard panel == nil else { return }
        // Appearing never activates OpenHoot (`bringToFront`), but clicking the page does, like any
        // window the person picks: macOS then gives the keyboard back to the page when they return
        // from another Space. Closing it hands focus to the app in front (`finishClosing`).
        let window = BorderlessResultPanel(frame: NSRect(x: 0, y: 0, width: 800, height: 0))
        window.delegate = self
        window.onDismiss = { [weak self] in self?.closeAll() }
        window.onCloseTab = { [weak self] in
            guard let self, let id = self.state.tabs.active else { return }
            self.close(id)
        }
        window.onCycle = { [weak self] offset in self?.cycle(by: offset) }
        let content = ResultPanelContentView(frame: .zero)
        content.onResize = { [weak self] edges, phase in self?.userResize(edges, phase) }
        window.contentView = content
        container = content
        panel = window
        install()
        configureViewport(for: preferredScreen)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private var actions: ResultTabActions {
        ResultTabActions(
            select: { [weak self] in self?.select($0) },
            close: { [weak self] in self?.close($0) },
            closeAll: { [weak self] in self?.closeAll() },
            copyImage: { [weak self] in await self?.copyImage() ?? false },
            rate: { [weak self] in self?.onFeedback?($0, $1) })
    }

    /// The core saved a rating for a task revision; its page shows it if the window has one.
    package func feedbackChanged(_ task: TaskSnapshot) {
        for id in pages.keys where id.taskID == task.id && id.revision == task.revision {
            state.feedback[id] = task.feedback
        }
    }

    /// Copies the shown page, top to bottom, as one image. False when no image could be made.
    private func copyImage() async -> Bool {
        guard let webView = pageView else { return false }
        let scale = panel?.backingScaleFactor ?? 2
        guard let image = try? await ResultPageImage.render(webView, scale: scale) else {
            return false
        }
        return ImagePasteboard.copy(image)
    }

    private func install() {
        guard let container else { return }
        let host = NSHostingView(
            rootView: ResultTabsView(state: state, actions: actions).preferredColorScheme(.light))
        host.sizingOptions = []
        host.wantsLayer = true
        host.layer?.cornerRadius = 18
        host.layer?.masksToBounds = true
        host.layer?.backgroundColor = ResultPanelAppearance.backgroundColor.cgColor
        host.layer?.borderWidth = ResultPanelAppearance.borderWidth
        host.layer?.borderColor = ResultPanelAppearance.borderColor.cgColor
        container.setContent(host)
    }

    /// The tab bar as the opening and closing animations draw it above the page snapshot.
    private func chromeImage(width: CGFloat) -> NSImage? {
        let renderer = ImageRenderer(
            content: ResultTabBar(state: state, actions: actions, snapshot: true)
                .frame(width: width, height: ResultTabMetrics.barHeight)
                .environment(\.colorScheme, .light))
        renderer.scale = panel?.backingScaleFactor ?? 2
        return renderer.nsImage
    }

    private func configureViewport(for screen: NSScreen?) {
        guard let screen, let window = panel else { return }
        visibleFrame = screen.visibleFrame
        let layout = ResultWindowLayout(visibleFrame: screen.visibleFrame)
        state.viewportHeight = max(0, layout.maximumHeight - ResultTabMetrics.barHeight)
        window.maxSize = screen.visibleFrame.size
    }

    package func windowDidChangeScreen(_ notification: Notification) { refreshScreenLimit() }
    @objc private func screenParametersChanged(_ notification: Notification) {
        refreshScreenLimit()
    }

    private func refreshScreenLimit() {
        guard let window = panel, let screen = window.screen ?? preferredScreen,
            screen.visibleFrame != visibleFrame
        else { return }
        configureViewport(for: screen)
        if isTransitioning {
            genie.cancel()
            isTransitioning = false
            transitionID = UUID()
            window.ignoresMouseEvents = false
            if windowOpen {
                window.alphaValue = 1
                reportPresentation()
            } else {
                finishClosing(window)
            }
        }
        resizeToContent(animated: false)
    }

    private func resizeToContent(animated: Bool) {
        guard windowOpen, !isTransitioning, resizeStart == nil, let window = panel,
            let visibleFrame, let page = activePage, page.measuredHeight > 0
        else {
            return
        }
        let frame = ResultWindowLayout(visibleFrame: visibleFrame).frame(
            contentHeight: ResultTabMetrics.barHeight + page.measuredHeight,
            centeredAt: CGPoint(x: window.frame.midX, y: window.frame.midY),
            userWidth: userWidth, userHeight: userHeight
        )
        let height = frame.height
        if window.isVisible && window.alphaValue == 1 { reportPresentation() }
        guard
            abs(height - targetHeight) >= 1 || abs(frame.width - window.frame.width) >= 1
                || (!animated && frame != window.frame)
        else { return }
        targetHeight = height
        let firstReveal = !window.isVisible
        if firstReveal {
            window.setFrame(frame, display: true)
            window.alphaValue = reduceMotion() ? 1 : 0
            bringToFront(window)
            window.makeFirstResponder(pageView)
            guard animated, !reduceMotion() else {
                window.alphaValue = 1
                reportPresentation()
                return
            }
            isTransitioning = true
            let token = transitionID
            genie.animate(
                window: window, webView: pageView, chrome: chromeImage(width: frame.width),
                opening: true, aperture: aperture()
            ) { [weak self] in
                guard let self, self.transitionID == token, self.windowOpen else { return }
                self.isTransitioning = false
                window.alphaValue = 1
                window.ignoresMouseEvents = false
                self.reportPresentation()  // The live page is visible before the island announces completion.
                self.resizeToContent(animated: true)
            }
            return
        }
        guard animated, !reduceMotion() else {
            window.setFrame(frame, display: true)
            window.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
            window.animator().alphaValue = 1
        }
    }

    /// In front without activating OpenHoot or taking focus from the user's app; the next window the
    /// person brings forward covers it. It becomes key only while OpenHoot is already active;
    /// otherwise the first click on the page activates OpenHoot and makes it key.
    private func bringToFront(_ window: NSWindow) {
        window.orderFrontRegardless()
        if NSApp.isActive { window.makeKey() }
    }

    private func userResize(_ edges: ResultResizeEdges, _ phase: ResultResizePhase) {
        guard let window = panel, let visibleFrame else { return }
        switch phase {
        case .began:
            guard windowOpen, !isTransitioning, window.isVisible else { return }
            resizeStart = window.frame
        case .changed(let delta):
            guard let start = resizeStart else { return }
            let frame = ResultWindowLayout(visibleFrame: visibleFrame).resized(
                start, edges: edges, by: delta)
            if edges.changesWidth { userWidth = frame.width }
            if edges.changesHeight {
                userHeight = frame.height
                state.fillsWindow = true
            }
            targetHeight = frame.height
            window.setFrame(frame, display: true)
        case .ended:
            guard resizeStart != nil else { return }
            resizeStart = nil
            AppPreferences.saveResultWindowSize(
                ResultWindowSize(width: userWidth, height: userHeight))
            // A width-only drag reflows the page; its height follows the new content height.
            resizeToContent(animated: true)
        }
    }

    /// The last size the user dragged the window to, possibly in an earlier App run. The layout
    /// keeps it within the current screen without changing the saved size.
    private func restoreUserSize() {
        let size = AppPreferences.resultWindowSize()
        userWidth = size.width
        userHeight = size.height
        state.fillsWindow = size.height != nil
    }

    private func dismiss(animated: Bool) {
        guard let window = panel else { return }
        windowOpen = false
        resizeStart = nil
        targetHeight = 0
        transitionID = UUID()
        let token = transitionID
        let wasTransitioning = isTransitioning
        genie.cancel()
        isTransitioning = false
        guard animated, window.isVisible, !wasTransitioning, !reduceMotion() else {
            finishClosing(window)
            return
        }
        isTransitioning = true
        genie.animate(
            window: window, webView: pageView, chrome: chromeImage(width: window.frame.width),
            opening: false, aperture: aperture()
        ) { [weak self] in
            guard let self, self.transitionID == token else { return }
            self.isTransitioning = false
            self.finishClosing(window)
        }
    }

    private func finishClosing(_ window: NSWindow) {
        // The page had the keyboard: it goes to the window now in front. Otherwise AppKit makes the
        // main window key and brings it forward over the app the person was in.
        if NSApp.isActive, window.isKeyWindow, let app = FocusHandoff.appBeneath(window) {
            FocusHandoff.activate(app)
        }
        window.orderOut(nil)
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        state.tabs.closeAll()
        state.unseen = []
        syncMounted()
        syncTitle()
        onClose?()
    }
}

final class BorderlessResultPanel: NSPanel {
    var onDismiss: (() -> Void)?
    var onCloseTab: (() -> Void)?
    var onCycle: ((Int) -> Void)?

    convenience init(frame: NSRect) {
        self.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        minSize = .zero
        contentMinSize = .zero
        identifier = NSUserInterfaceItemIdentifier("result-pages")
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // An ordinary window: once the person brings another window forward, it covers the page.
        isFloatingPanel = false
        level = .normal
        collectionBehavior = [.fullScreenAuxiliary]
        appearance = NSAppearance(named: .aqua)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    /// The page is also the main window while it has the keyboard, so reactivating OpenHoot, as when
    /// returning to its Space, brings forward only the page and not the main window behind it.
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
    override func performClose(_ sender: Any?) { onDismiss?() }
    /// ⌘W closes the shown tab; ⌃Tab, ⌃⇧Tab, ⌘⇧] and ⌘⇧[ move between tabs.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "w" {
            onCloseTab?()
            return true
        }
        if event.keyCode == 48, flags.subtracting(.shift) == .control {
            onCycle?(flags.contains(.shift) ? -1 : 1)
            return true
        }
        if flags == [.command, .shift], key == "]" || key == "}" || key == "[" || key == "{" {
            onCycle?(key == "]" || key == "}" ? 1 : -1)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDismiss?() } else { super.keyDown(with: event) }
    }
}
