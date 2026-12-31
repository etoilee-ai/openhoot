import AppKit
import Observation
import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

@MainActor
package final class MeetingReminderController {
    private let windows: MeetingWindows
    private let available: () -> Bool
    private let settings: () -> Void
    private let present: (NSPanel) -> Void
    private let clock: () -> TimeInterval
    private var invitations = true
    private var autoEnd = true
    private var end: MeetingEnd?
    private(set) var endPanel: MeetingEndPanel?
    package var trackingOwner: String? { end?.owner }
    package var tracking: Bool { autoEnd && end != nil }
    package var needsObservations: Bool { end == nil ? invitations : autoEnd }
    package var onRecordingChange: (() -> Void)?
    private var state = MeetingReminder()
    private var timeout: Task<Void, Never>?
    private(set) var panel: MeetingReminderPanel?
    package var dictationBarFrame: CGRect? {
        didSet { panel?.dictationBarFrame = dictationBarFrame }
    }

    package init(
        windows: MeetingWindows, available: @escaping () -> Bool, settings: @escaping () -> Void,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        present: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() }
    ) {
        self.clock = clock
        self.windows = windows
        self.available = available
        self.settings = settings
        self.present = present
        // Like sleep, a recording consumes all current calls, even if it ends before the next poll.
        windows.onRecordingStart = { [weak self] owner in
            guard let self else { return }
            state.sleep()
            hide()
            end = MeetingEnd(owner: owner, at: clock())
            onRecordingChange?()
        }
        windows.onRecordingStop = { [weak self] in
            guard let self else { return }
            end = nil
            hideEnd()
            onRecordingChange?()
        }
    }

    private var canOffer: Bool {
        windows.canStartNewMeeting && available()
    }

    package func configure(invitations: Bool, autoEnd: Bool) {
        if self.invitations && !invitations { disable() }
        if self.autoEnd && !autoEnd {
            end?.suspend()
            hideEnd()
        }
        self.invitations = invitations
        self.autoEnd = autoEnd
    }

    package func observe(_ snapshot: CallSnapshot?, at now: TimeInterval) {
        if invitations {
            if let snapshot {
                sample(snapshot.eligible, at: now, preferred: snapshot.live)
            } else {
                state.unavailable()
            }
        }
        guard tracking, let session = windows.session, session.phase == .recording else { return }
        if end?.sample(snapshot, activity: session.activity, at: now) == true {
            session.stop()
            return
        }
        if let warning = end?.warning, let endPanel, endPanel.warning.id == warning.id {
            if warning != endPanel.warning { endPanel.warning = warning }
            return
        }
        hideEnd()
        guard let warning = end?.warning else { return }
        let panel = MeetingEndPanel(warning: warning, clock: clock)
        panel.dictationBarFrame = windows.pill?.frame
        endPanel = panel
        panel.onPause = { [weak self, weak panel] paused in
            guard let self, end?.warning?.id == warning.id else { return }
            end?.pause(paused, at: clock())
            if let current = end?.warning { panel?.warning = current }
        }
        panel.action = { [weak self, weak session] action in
            guard let self, let session, session === windows.session, session.phase == .recording,
                end?.warning?.id == warning.id
            else { return }
            switch action {
            case .stop: session.stop()
            case .keep:
                end?.keepRecording()
                hideEnd()
            }
        }
        panel.install()
        present(panel)
    }

    private func hideEnd() {
        endPanel?.dismiss()
        endPanel = nil
    }

    func sample(
        _ owners: Set<String>, at now: TimeInterval = ProcessInfo.processInfo.systemUptime, preferred: Set<String> = []
    ) {
        state.sample(
            owners, at: now, available: !owners.isEmpty && canOffer,
            recording: windows.session?.hasLiveRecording == true, preferred: preferred)
        guard state.offer?.id != panel?.offer.id else { return }
        hide()
        guard let offer = state.offer else { return }
        let panel = MeetingReminderPanel(offer: offer, agent: windows.summaries.agent)
        panel.dictationBarFrame = dictationBarFrame
        self.panel = panel
        panel.action = { [weak self] in self?.perform($0, id: offer.id) }
        panel.onPause = { [weak self] in self?.pause($0, id: offer.id) }
        panel.install()
        present(panel)
        scheduleTimeout()
        followAvailability(id: offer.id)
    }

    private func followAvailability(id: UUID) {
        let ready = withObservationTracking {
            canOffer
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.state.offer?.id == id else { return }
                self.followAvailability(id: id)
            }
        }
        if !ready {
            state.dismiss(id: id)
            hide()
        }
    }

    package func sleep() {
        end?.suspend()
        hideEnd()
        state.sleep()
        hide()
    }

    package func disable() {
        state = MeetingReminder()
        hide()
    }

    private func hide() {
        timeout?.cancel()
        timeout = nil
        let old = panel
        panel = nil
        old?.dismiss()
    }

    private func pause(_ paused: Bool, id: UUID) {
        guard state.offer?.id == id else { return }
        state.pause(paused, id: id, at: clock())
        guard let offer = state.offer else { return hide() }
        panel?.offer = offer
        scheduleTimeout()
    }

    private func scheduleTimeout() {
        timeout?.cancel()
        guard let offer = state.offer, !offer.paused else { return }
        let remaining = offer.remaining(at: clock())
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.perform(.close, id: offer.id)
        }
    }

    private func perform(_ action: MeetingReminderCard.Action, id: UUID) {
        guard let offer = state.offer, offer.id == id else { return }
        let now = clock()
        guard offer.remaining(at: now) > 0, canOffer else {
            state.dismiss(id: id)
            return hide()
        }
        if action == .menu {
            panel?.showMenu()
            return
        }
        if action == .focus {
            panel?.makeKey()
            return
        }
        if action == .snooze {
            state.snooze(id: id, at: now)
        } else {
            state.dismiss(id: id)
        }
        let disclosedAgent = panel?.agent
        hide()
        switch action {
        case .start: windows.start(disclosing: disclosedAgent, owner: offer.owner)
        case .settings: settings()
        default: break
        }
    }
}

final class MeetingReminderPanel: MeetingPromptPanel {
    var action: ((MeetingReminderCard.Action) -> Void)?
    var offer: MeetingReminder.Offer {
        didSet { host?.rootView = AnyView(card) }
    }
    private let icon: NSImage?
    let agent: ExecutorsSnapshot.ID?

    init(offer: MeetingReminder.Offer, agent: ExecutorsSnapshot.ID?) {
        self.offer = offer
        self.agent = agent
        icon = NSRunningApplication.runningApplications(withBundleIdentifier: offer.owner).first?.icon
        super.init()
    }

    func install() { install(AnyView(card)) }

    override func dismiss() {
        action = nil
        super.dismiss()
    }

    private var card: MeetingReminderCard {
        MeetingReminderCard(
            offer: offer, icon: icon, language: AppPreferences.language(), agent: agent,
            action: { [weak self] in self?.action?($0) },
            focusChanged: { [weak self] focused in
                self?.accessibleFocus = focused
            })
    }

    override func cancelOperation(_ sender: Any?) { action?(.close) }
    override func performClose(_ sender: Any?) { action?(.close) }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 53: action?(.close)
        case 36, 49, 76: if !event.isARepeat { action?(.start) }
        case 126: action?(.menu)
        default: super.keyDown(with: event)
        }
    }

    func options() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(
            withTitle: L10n.text("2 分钟后提醒我", "Snooze for 2 min"),
            action: #selector(snooze), keyEquivalent: ""
        ).target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: L10n.text("通知设置", "Notification settings"),
            action: #selector(settings), keyEquivalent: ""
        ).target = self
        return menu
    }

    func showMenu() {
        guard trackingMenu == nil else { return }
        let menu = options()
        trackingMenu = menu
        updatePause()
        let point = NSPoint(x: frame.maxX - menu.size.width - 22, y: frame.maxY + menu.size.height)
        menu.popUp(positioning: nil, at: point, in: nil)
        trackingMenu = nil
        hovering = frame.contains(NSEvent.mouseLocation)
        updatePause()
    }

    @objc private func snooze() { action?(.snooze) }
    @objc private func settings() { action?(.settings) }
}

class MeetingPromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onPause: ((Bool) -> Void)?
    private(set) var host: NSHostingView<AnyView>?
    fileprivate var hovering = false
    var accessibleFocus = false { didSet { updatePause() } }
    fileprivate var trackingMenu: NSMenu?
    private var paused = false
    var dictationBarFrame: CGRect? {
        didSet {
            if host != nil, let screen { position(in: screen.visibleFrame) }
        }
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        canHide = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    static func placement(in area: CGRect, avoiding bar: CGRect? = nil) -> CGRect {
        let width = min(432, area.width)
        let height: CGFloat = width < 336 ? 136 : 96
        var frame = CGRect(
            x: area.midX - width / 2, y: area.minY + DictationBarController.margin, width: width, height: height)
        if let bar, frame.intersects(bar) { frame.origin.y = bar.maxY + 6 }
        frame.origin.y = min(frame.minY, area.maxY - height)
        return frame
    }

    func install(_ content: AnyView) {
        reposition()
        let host = ReminderHost(rootView: content)
        host.sizingOptions = []
        self.host = host
        contentView = host
        host.addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil))
        NotificationCenter.default.addObserver(
            self, selector: #selector(reposition(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(reposition(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                animator().alphaValue = 1
            }
        }
    }

    @objc private func reposition(_ notification: Notification? = nil) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let screen { position(in: screen.visibleFrame) }
    }

    private func position(in area: CGRect) {
        setFrame(Self.placement(in: area, avoiding: dictationBarFrame), display: false)
    }

    func dismiss() {
        onPause = nil
        trackingMenu?.cancelTracking()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        orderOut(nil)
    }

    override func becomeKey() {
        super.becomeKey()
        updatePause()
    }

    override func resignKey() {
        super.resignKey()
        updatePause()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updatePause()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updatePause()
    }

    fileprivate func updatePause() {
        let paused = hovering || isKeyWindow || accessibleFocus || trackingMenu != nil
        guard self.paused != paused else { return }
        self.paused = paused
        onPause?(paused)
    }

}

private final class ReminderHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}
