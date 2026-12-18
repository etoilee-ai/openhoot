import AppKit
import Carbon.HIToolbox
import OpenHootContracts

/// Publish focus and nearby controls independently of explicit workspace reads.
@MainActor
package final class SkydiveLiveObserver {
    private let frames = SkydiveLiveFrames()
    private var monitor: Task<Void, Never>?
    private var activation: NSObjectProtocol?
    private var pause: Task<Void, Never>?
    private var scanning: Task<Void, Never>?
    private var nearby: Nearby?
    private var catalog: Task<Void, Never>?
    private var nextCatalog = ContinuousClock.Instant.now
    private var focus: SkydiveFocusContext.Info?
    private var world: SkydiveWorldState?
    private var interfaceChanged = false
    private var appVersion: String?
    package var learningEnabled = false {
        didSet {
            guard oldValue != learningEnabled, monitor != nil else { return }
            invalidateFocus(wake: true)
            monitorDemonstrations()
        }
    }
    package var agentActive = false {
        didSet {
            if agentActive {
                activatedField = nil
                edit = nil
                prepareFrame()
            }
        }
    }
    /// Spans model inference and gaps between inputs. Unlike agentActive,
    /// this does not suppress physical input observation for the whole turn.
    package var commandActive = false {
        didSet {
            guard oldValue != commandActive else { return }
            if commandActive {
                pause?.cancel()
                prepareFrame()
            } else {
                endFeedback()
            }
        }
    }
    private var clicks: Any?
    private var identityTask: Task<Void, Never>?
    private var identity: SkydiveSurfaceIdentity?
    private var windowScope = UUID()
    private var inventory: SkydiveSurfaceInventory?
    private var inventoryWindow: SkydiveLiveFrames.Window?
    private var inventoryTask: Task<Void, Never>?
    private var visualInventory: SkydiveVisualInventory?
    private var visualScan: Task<Void, Never>?
    private var nextVisualScan = ContinuousClock.Instant.now
    private var hasVisualPage = false
    private var menu: [SkydiveAffordance]?
    private var nextMenuScan = ContinuousClock.Instant.now
    private var demonstration: SkydiveAffordance?
    private struct Edit {
        let id = UUID()
        let field: SkydiveFocusContext.Anchor
        let command: SkydiveAffordance
        let expires = ContinuousClock.now + .seconds(8)
        var wasEmpty = false
    }
    private var edit: Edit?
    private var activatedField: SkydiveSurfaceInventory.Activation?
    private var edited: SkydiveAffordance?
    private var activeUntil = ContinuousClock.Instant.now
    private var speechPreview = false
    private var contextID = UUID()
    private var contextSince = ContinuousClock.Instant.now
    private var invalidatedAt = ContinuousClock.Instant.now
    private var refresh: (() -> Void)?
    private var visual = false
    private var preparePreviews = false
    private var shareNativeWindow = false
    private let preparation = SkydiveFramePreparation()
    private var prepared: PreparedFrame?
    private var preparedText: PreparedText?
    private var feedbackUntil = ContinuousClock.Instant.now
    package private(set) var current: SkydiveScreenContext?

    /// A control label is a short-lived observation. Changes to this list do
    /// not change the identity of a focused field or grant an actionable ID.
    struct Nearby {
        let context: UUID
        let controls: [String]
        let sampled: ContinuousClock.Instant
        var roles: [String]?

        func fresh(for id: UUID, now: ContinuousClock.Instant = .now) -> Bool {
            context == id && now - sampled < .milliseconds(1400)
        }

        func due(for id: UUID, speaking: Bool, now: ContinuousClock.Instant = .now) -> Bool {
            context != id || now - sampled >= .milliseconds(speaking ? 240 : 900)
        }
    }

    package func start(
        session: UUID, epoch: UInt64, visual: Bool, preparePreviews: Bool = false, shareNativeWindow: Bool = false,
        send: @escaping (SkydiveRequest) -> Void
    ) {
        speechPreview = false
        guard monitor == nil else { return }
        self.visual = visual
        self.preparePreviews = visual && preparePreviews
        self.shareNativeWindow = self.preparePreviews && shareNativeWindow
        if self.preparePreviews { frames.onChange = { [weak self] in self?.prepareFrame() } }
        var heartbeat = ContinuousClock.now
        let publish = { [weak self] in
            guard let self else { return }
            let next = snapshot()
            // Keep the helper's two-second lease alive, but forward meaningful
            // changes immediately without repeating every idle poll.
            guard next != current || .now >= heartbeat else { return }
            heartbeat = .now + .milliseconds(800)
            current = next
            send(.context(session, epoch: epoch, value: current))
        }
        refresh = publish
        monitorDemonstrations()
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateFocus(wake: true) }
        }
        monitor = Task { [weak self] in
            var nextEventSample = ContinuousClock.now
            while !Task.isCancelled, self != nil {
                // Coalesce notifications from rapid edits and layout animations.
                // Never lose a change that arrived in the middle of a focus read.
                let changed = self?.interfaceChanged == true
                if changed {
                    if .now < nextEventSample {
                        try? await Task.sleep(until: nextEventSample, clock: .continuous)
                    }
                    guard !Task.isCancelled else { return }
                    self?.interfaceChanged = false
                    nextEventSample = .now + .milliseconds(80)
                }
                // Publish a cheap focus sample before doing a broader scan.
                let before = self?.contextID
                if let activation = self?.activatedField, .now - activation.time >= .seconds(2) {
                    self?.activatedField = nil
                }
                if let edit = self?.edit, .now >= edit.expires { self?.edit = nil }
                let watch = self?.edit
                let info = await SkydiveFocusContext.read(
                    includeNearby: false, learning: self?.learningEnabled == true, watching: watch?.field,
                    checkWindow: self?.preparePreviews == true)
                guard let self, !Task.isCancelled else { return }
                guard before == contextID else { continue }
                update(info)
                if let prepared, prepared.expires <= .now { self.prepared = nil }
                if let preparedText, preparedText.expires <= .now { self.preparedText = nil }
                if let watch, edit?.id == watch.id { observeEdit(watch, focus: info) }
                publish()
                edited = nil
                let active = .now < activeUntil || commandActive || agentActive
                scanNearby(active: active, changed: changed)
                if let focus, focus.menuWindow != nil { discover(focus) }
                if visual, let info = focus, !info.secure,
                    info.anchor != nil || (info.menuWindow != nil && identity?.browser == false)
                {
                    frames.start(pid: info.pid)
                    scanVisuals(info)
                    prepareFrame()
                } else {
                    frames.stop()
                }
                if interfaceChanged { continue }
                let timer = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(active ? 120 : 360)) }
                pause = timer
                await timer.value
            }
        }
    }

    private func invalidateFocus(wake: Bool) {
        guard monitor != nil else { return }
        update(nil)
        frames.stop()
        refresh?()
        if wake { pause?.cancel() }
    }

    private func scanNearby(active: Bool, changed: Bool) {
        let id = contextID
        guard scanning == nil, focus?.anchor != nil,
            (active && changed) || nearby?.due(for: id, speaking: active || changed) != false
        else { return }
        scanning = Task { [weak self] in
            let sample = await SkydiveFocusContext.read(includeNearby: true, learning: self?.learningEnabled == true)
            guard let self, !Task.isCancelled, id == contextID else { return }
            scanning = nil
            guard let sample, let original = focus?.anchor, let latest = sample.anchor,
                sample.pid == focus?.pid, CFEqual(original.window, latest.window), !sample.secure
            else {
                // A slow tree read may have raced a window or secure-field
                // change. Reacquire focus instead of reusing the last controls.
                // Do not enter a tight polling loop on an unresponsive AX app.
                invalidateFocus(wake: sample?.anchor != nil)
                return
            }
            // The scan revalidated the new field on the very same window.
            // Publish the new focus directly, without a spurious nil in between.
            update(sample)
            nearby = Nearby(context: contextID, controls: sample.controls, sampled: .now, roles: sample.controlRoles)
            refresh?()
            discover(sample)
        }
    }

    private func monitorDemonstrations() {
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        guard learningEnabled else { return }
        clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard event.clickCount == 1, let raw = event.cgEvent,
                raw.getIntegerValueField(.eventSourceUnixProcessID) == 0,
                CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown) < 0.2
            else { return }
            let point = raw.location
            MainActor.assumeIsolated { self?.observeClick(at: point) }
        }
    }

    /// Both physical observations and the desktop's actual pointer events use
    /// the same current-window check. This is never a source of click targets.
    package func observedClick(at point: CGPoint) -> SkydiveAffordance? {
        guard learningEnabled, monitor != nil, let surface = current?.knowledge, !surface.transient,
            surface.windowID == windowScope,
            let pid = focus?.pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            let window = SkydiveLiveFrames.front(), window.pid == pid, window.bounds.contains(point)
        else { return nil }
        if window == inventoryWindow, let command = inventory?.demonstration(at: point) { return command }
        guard visual, let visualInventory, visualInventory.window == window, let frame = frames.latest()
        else { return nil }
        return visualInventory.hit(at: point, frame: frame)
    }

    private func observeClick(at point: CGPoint) {
        edit = nil
        activatedField = nil
        guard !agentActive, let command = observedClick(at: point), let surface = current?.knowledge else { return }
        if let hit = inventory?.hits.first(where: { $0.command == command && $0.bounds.contains(point) }),
            let field = hit.field
        {
            edit = Edit(field: field, command: command)
        } else if !["searchfield", "textfield"].contains(command.role) {
            activatedField = .init(source: surface, time: .now)
        }
        demonstration = command
        refresh?()
        demonstration = nil
        pause?.cancel()
    }

    private func observeEdit(_ watch: Edit, focus: SkydiveFocusContext.Info?) {
        guard let focus, focus.anchor == watch.field,
            focus.focus?.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) == watch.command.label
        else {
            if watch.wasEmpty { edit = nil }
            return
        }
        guard let hasText = focus.monitoredFieldHasText else { return }
        if hasText {
            edit = nil
            if watch.wasEmpty { edited = watch.command }
        } else {
            edit?.wasEmpty = true
        }
    }

    private func observeActivation() {
        guard let activatedField, let field = focus?.anchor, let surface = current?.knowledge,
            let hits = inventory?.hits.filter({ $0.field == field }), hits.count == 1,
            let command = hits.first?.command, activatedField.accepts(command, in: surface)
        else { return }
        self.activatedField = nil
        edit = Edit(field: field, command: command)
        pause?.cancel()
    }

    private func scanVisuals(_ info: SkydiveFocusContext.Info) {
        guard learningEnabled, visual, let identity, let inventory, visualScan == nil, .now >= nextVisualScan
        else { return }
        guard let frame = frames.latest(), frame.pid == info.pid, frame.capturedAt > contextSince else {
            if visualInventory != nil {
                visualInventory = nil
                refresh?()
            }
            return
        }
        nextVisualScan = .now + .milliseconds(700)
        guard visualInventory?.matches(frame) != true else { return }
        let id = contextID
        visualScan = Task(priority: .utility) { [weak self] in
            let result = await SkydiveVisualInventory.capture(
                frame: frame, focus: info, browser: identity.browser, inventory: inventory)
            guard let self, !Task.isCancelled, contextID == id else { return }
            visualScan = nil
            guard learningEnabled, visual, let result, let inventory = self.inventory,
                result.compatible(with: inventory),
                AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
                let latest = frames.latest(), result.matches(latest), SkydiveLiveFrames.isFront(result.window)
            else {
                visualInventory = nil
                refresh?()
                return
            }
            visualInventory = result
            if info.menuWindow != nil, !result.hits.isEmpty { hasVisualPage = true }
            refresh?()
        }
    }

    private func discover(_ info: SkydiveFocusContext.Info) {
        guard learningEnabled, let identity, inventoryTask == nil else { return }
        if info.menuWindow != nil {
            guard !identity.browser, inventory?.commands.isEmpty != false, .now >= nextMenuScan else { return }
            nextMenuScan = .now + .seconds(2)
        } else {
            guard info.location != nil, inventory.map({ .now - $0.sampled >= .milliseconds(800) }) ?? true
            else { return }
        }
        let id = contextID
        inventoryTask = Task(priority: .utility) { [weak self, menu, visual] in
            let result = await SkydiveSurfaceInventory.capture(
                info, browser: identity.browser, menu: menu, visual: visual)
            guard let self, !Task.isCancelled, contextID == id else { return }
            inventoryTask = nil
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == info.pid,
                AXIsProcessTrusted(), !IsSecureEventInputEnabled()
            else { return }
            inventory = result
            inventoryWindow = result?.hits.isEmpty == false ? SkydiveLiveFrames.front() : nil
            if let visualInventory, result.map({ visualInventory.compatible(with: $0) }) != true {
                self.visualInventory = nil
                nextVisualScan = .now
            }
            if self.menu == nil, let items = result?.commands.filter({ $0.region == "menu" }), !items.isEmpty {
                self.menu = items
            }
            refresh?()
            observeActivation()
            scanVisuals(info)
        }
    }

    // The microphone level is a wake-up hint only. It never authorizes a tool or a write.
    package func heard() {
        guard monitor != nil else { return }
        if .now >= activeUntil { pause?.cancel() }
        activeUntil = .now + .milliseconds(700)
    }

    package func preview(_ speech: String) {
        let started = !speechPreview && !speech.isEmpty
        speechPreview = !speech.isEmpty
        guard speechPreview, monitor != nil else { return }
        heard()
        if started { pause?.cancel() }
        prepareFrame()
        guard .now >= nextCatalog, Self.mayLaunch(speech) else { return }
        nextCatalog = .now + .seconds(25)
        catalog = Task(priority: .utility) { await SkydiveApplications.prepareCatalog() }
    }

    nonisolated static func mayLaunch(_ speech: String) -> Bool {
        speech.prefix(64).contains(#/(?:打开|切换到|启动|唤起|(?i:\b(?:open|launch|switch)\b))/#)
    }

    package func stop() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        agentActive = false
        commandActive = false
        feedbackUntil = .now
        pause?.cancel()
        pause = nil
        catalog?.cancel()
        catalog = nil
        nextCatalog = .now
        speechPreview = false
        monitor?.cancel()
        monitor = nil
        refresh = nil
        update(nil)
        current = nil
        frames.onChange = nil
        frames.stop()
        activeUntil = .now
        visual = false
        preparePreviews = false
        shareNativeWindow = false
    }

    private func update(_ info: SkydiveFocusContext.Info?) {
        let safe = info?.secure == false ? info : nil
        let pid = safe?.anchor == nil ? nil : safe?.pid
        if world?.pid != pid {
            world?.stop()
            interfaceChanged = false
            world = pid.map { pid in
                SkydiveWorldState(pid: pid) { [weak self] in
                    guard let self, world?.pid == pid, !interfaceChanged else { return }
                    interfaceChanged = true
                    pause?.cancel()
                }
            }
        }
        if safe?.pid != focus?.pid {
            identityTask?.cancel()
            identityTask = nil
            identity = nil
            menu = nil
            nextMenuScan = .now
            if learningEnabled || preparePreviews, let safe, let bundle = safe.bundle {
                let pid = safe.pid
                identityTask = Task(priority: .utility) { [weak self] in
                    let inspected = await SkydiveSurfaceIdentity.inspect(pid: pid, bundle: bundle)
                    guard let self, !Task.isCancelled, let focus, focus.pid == pid, let inspected else { return }
                    identity = inspected
                    if focus.menuWindow != nil { pause?.cancel() }
                    refresh?()
                    discover(focus)
                }
            }
            appVersion = safe.flatMap { current in
                guard let app = NSRunningApplication(processIdentifier: current.pid),
                    app.bundleIdentifier == current.bundle, let url = app.bundleURL
                else { return nil }
                return Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            }
        }
        if let safe, focus?.sameFocus(as: safe) == true {
            focus = safe
            return
        }
        let sameWindow = focus?.window.flatMap { old in safe?.window.map { CFEqual(old, $0) } } == true
        if !sameWindow {
            windowScope = UUID()
            hasVisualPage = false
        }
        if !sameWindow || focus?.location != safe?.location { edit = nil }
        if !sameWindow || (focus?.menuWindow == nil && focus?.location != safe?.location) { activatedField = nil }
        visualScan?.cancel()
        visualScan = nil
        visualInventory = nil
        nextVisualScan = .now
        inventoryTask?.cancel()
        inventoryTask = nil
        inventory = nil
        inventoryWindow = nil
        contextID = UUID()
        contextSince = .now
        clearPreparation()
        scanning?.cancel()
        scanning = nil
        nearby = nil
        focus = safe
    }

    func matches(_ id: UUID) async -> Bool {
        guard id == contextID, let focus, focus.anchor != nil,
            let latest = await SkydiveFocusContext.read(includeNearby: false, learning: learningEnabled)
        else { return false }
        return id == contextID && focus.sameFocus(as: latest)
    }

    /// Publish an intentional focus transition before the plan's new refs reach the helper.
    /// An activation or another sample racing this read always wins.
    func refreshPlanFocus(in window: SkydiveLiveFrames.Window) async -> Bool {
        let before = contextID
        guard monitor != nil,
            let info = await SkydiveFocusContext.read(
                includeNearby: false, learning: learningEnabled, watching: nil, checkWindow: preparePreviews),
            !Task.isCancelled, monitor != nil, !info.secure, info.pid == window.pid,
            SkydiveLiveFrames.isFront(window)
        else { return false }
        if before != contextID { return focus?.sameFocus(as: info) == true }
        update(info)
        refresh?()
        return current != nil
    }

    func waitForPlan(
        _ condition: SkydivePlanWait, in window: SkydiveLiveFrames.Window,
        isCurrent: SkydiveDesktop.CurrentTurn
    ) async -> Int? {
        if world == nil, isCurrent() {
            guard await refreshPlanFocus(in: window) else { return nil }
        }
        guard let source = world else { return nil }
        return await source.wait(condition, in: window, focus: focus) {
            source === self.world && isCurrent()
        }
    }

    /// A draft can pay the cost of locating and encoding a document, but cannot
    /// publish pixels, assign a pointer target or trigger a new capture.
    struct PreparedFrame {
        let context: UUID
        let area: SkydiveWorkspaceImage.Area
        let capturedAt: ContinuousClock.Instant
        let imageID: ObjectIdentifier
        let expires: ContinuousClock.Instant
        let preview: SkydiveWorkspaceImage.Preview

        // Each published preview gets an independent frame ID. Reusing the
        // encoding must never resurrect a retired pointer target.
        func publish() -> SkydiveWorkspaceImage.Preview {
            .init(png: preview.png, bounds: preview.bounds, pixels: preview.pixels)
        }

        func matches(
            _ frame: SkydiveLiveFrames.Frame, context: UUID, area: SkydiveWorkspaceImage.Area,
            now: ContinuousClock.Instant = .now
        ) -> Bool {
            self.context == context && self.area == area && capturedAt == frame.capturedAt && now < expires
                && imageID == ObjectIdentifier(frame.image)
                && area.window.pid == frame.pid && area.window.id == frame.windowID
                && area.window.bounds == frame.bounds
        }
    }

    private func clearPreparation() {
        preparation.reset()
        prepared = nil
        preparedText = nil
    }

    /// Preprocess the latest changed frame while the model is choosing the
    /// next action. No target is registered and no content leaves the Mac here.
    package func prepareFeedback() {
        guard monitor != nil, preparePreviews else { return }
        feedbackUntil = .now + .seconds(2)
        prepareFrame()
    }

    /// The input dispatcher consumes point evidence before sending an event.
    /// A heartbeat after that event cannot make the previous image actionable.
    func invalidateSample() { invalidatedAt = .now }

    func endFeedback() {
        feedbackUntil = .now
        if !speechPreview && !commandActive { clearPreparation() }
    }

    struct PreparedText {
        let context: UUID
        let window: SkydiveLiveFrames.Window
        let capturedAt: ContinuousClock.Instant
        let imageID: ObjectIdentifier
        let expires: ContinuousClock.Instant
        let text: SkydiveWindowText
        var bands: SkydiveLiveText.Bands?

        func previous(in window: SkydiveLiveFrames.Window, context: UUID) -> SkydiveLiveText? {
            guard self.context == context, self.window == window, expires > .now else { return nil }
            return SkydiveLiveText(text: text, bands: bands)
        }

        func matches(_ frame: SkydiveLiveFrames.Frame, context: UUID, now: ContinuousClock.Instant = .now) -> Bool {
            self.context == context && now < expires && capturedAt == frame.capturedAt
                && imageID == ObjectIdentifier(frame.image) && window.pid == frame.pid
                && window.id == frame.windowID && window.bounds == frame.bounds
        }
    }

    private func prepareFrame() {
        guard monitor != nil, preparePreviews, preparation.ready,
            commandActive || agentActive || (speechPreview && .now < activeUntil) || .now < feedbackUntil,
            let focus, !focus.secure, AXIsProcessTrusted(),
            focus.anchor != nil || (commandActive && focus.menuWindow != nil && identity?.browser == false),
            let frame = frames.latest(), frame.pid == focus.pid, frame.capturedAt > contextSince
        else { return }
        let id = contextID
        preparation.submit(frame, context: id) { [weak self] in
            let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
            // A native toolkit can report only its window. Precompute local
            // text then, but never infer a shareable document from a window.
            var area: SkydiveWorkspaceImage.Area?
            if let anchor = focus.anchor {
                area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor)
            } else {
                guard SkydiveLiveFrames.focusedWindowBounds(pid: frame.pid) == window.bounds else { return }
            }
            guard !Task.isCancelled, self?.contextID == id, AXIsProcessTrusted(),
                self?.frames.latest()?.image === frame.image
            else { return }
            guard let area else {
                let previous = self?.preparedText?.previous(in: window, context: id)
                guard let result = try? await SkydiveLiveText.read(frame, previous: previous),
                    !Task.isCancelled, self?.contextID == id, AXIsProcessTrusted(),
                    self?.frames.latest()?.image === frame.image
                else { return }
                self?.prepared = nil
                self?.preparedText = PreparedText(
                    context: id, window: window, capturedAt: frame.capturedAt, imageID: ObjectIdentifier(frame.image),
                    expires: .now + .seconds(3), text: result.text, bands: result.bands)
                return
            }
            guard let image = await SkydiveWorkspaceImage.encode(frame, bounds: area.bounds, explicit: true),
                !Task.isCancelled, self?.contextID == id, AXIsProcessTrusted(),
                self?.frames.latest()?.image === frame.image
            else { return }
            self?.preparedText = nil
            let expires = ContinuousClock.now + .seconds(3)
            self?.prepared = PreparedFrame(
                context: id, area: area, capturedAt: frame.capturedAt, imageID: ObjectIdentifier(frame.image),
                expires: expires, preview: image)
        }
    }

    private func encodeRead(
        _ frame: SkydiveLiveFrames.Frame, area: SkydiveWorkspaceImage.Area
    ) async -> SkydiveWorkspaceImage.Preview? {
        if let prepared, prepared.matches(frame, context: contextID, area: area) {
            return prepared.publish()
        }
        return await SkydiveWorkspaceImage.encode(frame, bounds: area.bounds, explicit: true)
    }

    /// Retain only hashes across a native input. An idle stream can provide a
    /// valid baseline, but its old pixels say nothing about a subsequent action.
    struct InputBaseline: Sendable {
        let context: UUID
        let before: SkydiveFrameChange
        let boundary: ContinuousClock.Instant

        @concurrent static func measure(_ frame: SkydiveLiveFrames.Frame) async -> SkydiveFrameChange? {
            guard !Task.isCancelled else { return nil }
            let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
            return SkydiveFrameChange(window: window, region: frame.bounds, image: frame.image)
        }

        @concurrent func change(in frame: SkydiveLiveFrames.Frame, context: UUID) async -> String? {
            guard self.context == context, frame.capturedAt > boundary else { return nil }
            return await Self.measure(frame)?.difference(from: before)
        }
    }

    func inputBaseline() async -> InputBaseline? {
        let id = contextID
        guard visual, focus?.anchor != nil, let frame = frames.latest(), frame.pid == focus?.pid,
            let before = await InputBaseline.measure(frame), id == contextID, valid(frame)
        else { return nil }
        return InputBaseline(context: id, before: before, boundary: .now)
    }

    func inputChange(since baseline: InputBaseline?) async -> String? {
        guard let baseline, visual, baseline.context == contextID, let frame = frames.latest(),
            let change = await baseline.change(in: frame, context: contextID),
            baseline.context == contextID, valid(frame)
        else { return nil }
        return change
    }

    package struct PreviewOrigin: Sendable {
        let id: UUID
        let window: SkydiveLiveFrames.Window
        let area: SkydiveWorkspaceImage.Area?
        let title: String?
    }

    package func previewOrigin(for action: SkydiveAction) async -> PreviewOrigin? {
        let id = contextID
        guard monitor != nil, visual, action.target != "desktop_snapshot", action.supportsPreview,
            let focus, !focus.secure, let window = SkydiveLiveFrames.front(), window.pid == focus.pid
        else { return nil }
        guard let anchor = focus.anchor else {
            guard permitsNativePreview(window) else { return nil }
            return PreviewOrigin(id: id, window: window, area: nil, title: focus.title)
        }
        guard let area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor),
            id == contextID, window == SkydiveLiveFrames.front()
        else { return nil }
        return PreviewOrigin(id: id, window: window, area: area, title: focus.title)
    }

    /// An explicit read needs confirmation from the stream after the document
    /// was located. A quiet stream can confirm unchanged pixels with an idle
    /// heartbeat, but cannot carry them across a change of focus.
    func screenshot(in window: SkydiveLiveFrames.Window, textOnly: Bool = false) async -> SkydiveScreenshot.LiveRead
        .Sample?
    {
        let id = contextID
        guard monitor != nil, visual, !Task.isCancelled, let focus, !focus.secure, focus.pid == window.pid
        else { return nil }
        guard let anchor = focus.anchor else {
            return await explicitWindowText(in: window, focus: focus, id: id, textOnly: textOnly)
        }
        guard !textOnly else { return nil }
        let area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor)
        guard id == contextID, let read = await frames.read(in: window, since: max(invalidatedAt, contextSince)),
            id == contextID, read.frame.capturedAt > invalidatedAt
        else { return nil }
        let frame = read.frame
        await preparation.join(frame, context: id)
        guard id == contextID, frames.current(read)
        else { return nil }
        guard let area else {
            // The caller explicitly requested this window. Keep its pixels local.
            guard await matches(id), frames.current(read), frame.capturedAt > invalidatedAt else { return nil }
            let text = preparedText.flatMap { $0.matches(frame, context: id) ? $0.text : nil }
            return .localText(frame, prepared: text)
        }
        guard let image = await encodeRead(frame, area: area),
            await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == area,
            id == contextID, frames.current(read), frame.capturedAt > invalidatedAt
        else { return nil }
        return .document(image)
    }

    func permitsNativePreview(_ window: SkydiveLiveFrames.Window, input: [String: Any] = [:]) -> Bool {
        shareNativeWindow && commandActive && focus?.pid == window.pid && focus?.menuWindow != nil
            && focus?.anchor == nil && focus?.secure == false && identity?.browser == false
            && SkydiveWindowOverlay.current(in: window)?.permits(input) == true
    }

    func previewBounds(_ target: SkydiveFrameTarget) async -> CGRect? {
        if target.screen == target.window.bounds {
            return permitsNativePreview(target.window) ? target.window.bounds : nil
        }
        return await SkydiveWorkspaceImage.document(in: target.window)
    }

    /// Missing AX focus never grants image sharing. Only an explicitly enabled
    /// foreground window, rechecked on both sides of encoding, can supply pixels.
    private func explicitWindowText(
        in window: SkydiveLiveFrames.Window, focus: SkydiveFocusContext.Info, id: UUID, textOnly: Bool
    ) async -> SkydiveScreenshot.LiveRead.Sample? {
        guard preparePreviews, !focus.secure, focus.anchor == nil, focus.menuWindow != nil, identity?.browser == false,
            let read = await frames.read(in: window, since: max(invalidatedAt, contextSince)),
            contextID == id, read.frame.capturedAt > invalidatedAt,
            let before = await SkydiveFocusContext.read(
                includeNearby: false, learning: false, watching: nil, checkWindow: true),
            id == contextID, focus.sameFocus(as: before), frames.current(read),
            let layers = SkydiveWindowOverlay.current(in: window)
        else { return nil }
        if !textOnly, shareNativeWindow, commandActive, let masks = layers.masks,
            let preview = await SkydiveWorkspaceImage.nativePreview(read.frame, window: window, masks: masks),
            let after = await SkydiveFocusContext.read(
                includeNearby: false, learning: false, watching: nil, checkWindow: true),
            id == contextID, focus.sameFocus(as: after), !after.secure, frames.current(read),
            read.frame.capturedAt > invalidatedAt, shareNativeWindow, commandActive,
            SkydiveWindowOverlay.current(in: window) == layers
        {
            return .document(preview)
        }
        async let floating = layers.recognize()
        await preparation.join(read.frame, context: id)
        guard !Task.isCancelled, id == contextID else { return nil }
        let previous = preparedText?.previous(in: window, context: id)
        let result: SkydiveLiveText
        if let previous, preparedText?.matches(read.frame, context: id) == true {
            result = previous
        } else {
            guard let fresh = try? await SkydiveLiveText.read(read.frame, previous: previous) else { return nil }
            result = fresh
        }
        let panel = await floating
        guard
            let latest = await SkydiveFocusContext.read(
                includeNearby: false, learning: false, watching: nil, checkWindow: true),
            !Task.isCancelled, id == contextID, focus.sameFocus(as: latest)
        else { return nil }
        let visible: SkydiveWindowText
        if frames.current(read) {
            visible = result.text
        } else {
            guard let newer = frames.latest(),
                SkydiveLiveFrames.Read.usable(newer, in: window, since: read.frame.capturedAt),
                let stable = await layers.unchangedText(from: result, on: newer),
                frames.latest()?.image === newer.image
            else { return nil }
            visible = stable
        }
        guard id == contextID, SkydiveWindowOverlay.current(in: window) == layers,
            SkydiveLiveFrames.Read.usable(read.frame, in: window, since: max(invalidatedAt, contextSince)),
            let text = layers.merge(visible, with: panel)
        else { return nil }
        if preparedText.map({ $0.capturedAt < read.frame.capturedAt }) ?? true {
            preparedText = PreparedText(
                context: id, window: window, capturedAt: read.frame.capturedAt,
                imageID: ObjectIdentifier(read.frame.image), expires: .now + .seconds(3),
                text: result.text, bands: result.bands)
        }
        return .localText(read.frame, prepared: text)
    }

    /// Reuse only a complete frame that belongs to this focus. Idle heartbeats
    /// confirm stream health but never advance the timestamp of the image.
    package func workspacePreview(
        since: ContinuousClock.Instant?, returnedAt: ContinuousClock.Instant? = nil,
        origin: PreviewOrigin? = nil
    ) async -> SkydiveActionPreview? {
        guard monitor != nil, visual, !Task.isCancelled else { return nil }
        let candidate: SkydiveLiveFrames.Frame?
        var located: SkydiveWorkspaceImage.Area?
        let initialFocus = contextID
        if let returnedAt, let since, returnedAt >= since {
            // Locate the original document while the stream collects the next
            // frame. This work counts against the same one-frame wait budget.
            candidate = await frames.feedback(after: returnedAt, for: .action) { window in
                guard let origin else { return true }
                if origin.area == nil { return window == origin.window && contextID == origin.id }
                guard window == origin.window, let focus, !focus.secure, let anchor = focus.anchor,
                    window.pid == focus.pid, AXIsProcessTrusted(), window == SkydiveLiveFrames.front()
                else { return false }
                located = await SkydiveWorkspaceImage.area(in: window, anchor: anchor)
                return located == nil || located == origin.area
            }
            // A click can move focus within a document. Only a new focus
            // warrants locating the area again with the new AX anchor.
            if origin?.area != nil, initialFocus == contextID, located == nil { return nil }
        } else {
            candidate = frames.latest()
        }
        let id = contextID
        guard let frame = candidate, let focus, !focus.secure,
            frame.pid == focus.pid, origin == nil || origin?.title == focus.title,
            frame.capturedAt > (origin == nil ? max(contextSince, since ?? contextSince) : since ?? contextSince)
        else { return nil }
        let preview: SkydiveWorkspaceImage.Preview
        if let anchor = focus.anchor {
            guard
                let document = await receiptPreview(
                    frame, anchor: anchor, since: since, origin: origin, located: initialFocus == id ? located : nil)
            else { return nil }
            preview = document
        } else {
            let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
            guard shareNativeWindow, commandActive, focus.menuWindow != nil, identity?.browser == false,
                since == nil || (origin?.window == window && origin?.area == nil && origin?.id == id),
                frame.capturedAt > max(invalidatedAt, contextSince),
                let layers = SkydiveWindowOverlay.current(in: window), let masks = layers.masks,
                let native = await SkydiveWorkspaceImage.nativePreview(
                    frame, window: window, masks: masks, explicit: false),
                let latest = await SkydiveFocusContext.read(
                    includeNearby: false, learning: false, watching: nil, checkWindow: true),
                !latest.secure, focus.sameFocus(as: latest), shareNativeWindow, commandActive,
                SkydiveWindowOverlay.current(in: window) == layers
            else { return nil }
            preview = native
        }
        guard contextID == id, !Task.isCancelled, valid(frame) else { return nil }
        let bounds = preview.bounds
        return SkydiveActionPreview(
            png: preview.png, context: id, window: frame.windowID,
            bounds: [bounds.minX, bounds.minY, bounds.width, bounds.height], frameID: preview.id,
            pixelBounds: preview.pixels,
            captureOffsetMS: returnedAt.map { Int(floor((frame.capturedAt - $0) / .milliseconds(1))) },
            inputContext: origin?.id == id ? nil : origin?.id)
    }

    private func receiptPreview(
        _ frame: SkydiveLiveFrames.Frame, anchor: SkydiveFocusContext.Anchor, since: ContinuousClock.Instant?,
        origin: PreviewOrigin?, located: SkydiveWorkspaceImage.Area?
    ) async -> SkydiveWorkspaceImage.Preview? {
        let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
        guard !Task.isCancelled, AXIsProcessTrusted(), window == SkydiveLiveFrames.front() else { return nil }
        let document = if let located { located } else { await SkydiveWorkspaceImage.area(in: window, anchor: anchor) }
        guard let document, document.window == window, origin == nil || origin?.area == document else { return nil }
        // A snapshot should never wait for native-window OCR. Only a validated
        // document can use a prepared encoding, never to verify a write.
        if since == nil, origin == nil {
            await preparation.join(frame, context: contextID)
            if let prepared, prepared.preview.png.count <= SkydiveRequest.screenshotChunkBytes,
                prepared.matches(frame, context: contextID, area: document), frames.latest()?.image === frame.image,
                await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == document,
                frames.latest()?.image === frame.image
            {
                return prepared.publish()
            }
        }
        guard let result = await SkydiveWorkspaceImage.encode(frame, bounds: document.bounds),
            await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == document,
            !Task.isCancelled, window == SkydiveLiveFrames.front()
        else { return nil }
        return result
    }

    private func snapshot() -> SkydiveScreenContext? {
        guard let focus else { return nil }
        let sample = nearby.flatMap { $0.fresh(for: contextID) ? $0 : nil }
        let knowledge = identity.flatMap { app -> SkydiveSurfaceInfo? in
            guard learningEnabled else { return nil }
            let native = inventory?.commands ?? []
            var controls = native.filter { $0.region != "menu" }
            if let edited, !controls.contains(edited) { controls.insert(edited, at: 0) }
            if let visualInventory {
                controls.append(contentsOf: visualInventory.hits.map(\.command))
            }
            controls.append(contentsOf: native.filter { $0.region == "menu" })
            if focus.menuWindow != nil, !app.browser, hasVisualPage || !controls.isEmpty {
                return SkydiveSurfaceInfo(
                    scope: app.app, name: String(focus.app.prefix(72)),
                    page: hasVisualPage ? SkydiveSurfaceInfo.visualPage : SkydiveSurfaceInfo.menuPage,
                    revision: String((appVersion ?? "").prefix(96)), kind: .desktop, controls: controls,
                    demonstration: demonstration, windowID: windowScope)
            }
            return focus.location?.info(
                app: app, name: focus.app, version: appVersion ?? "", window: windowScope,
                controls: controls, demonstration: demonstration, edited: edited)
        }
        return SkydiveScreenContext(
            id: contextID, app: focus.app, bundle: focus.bundle,
            title: focus.title, focus: focus.focus,
            controls: sample?.controls ?? focus.controls, controlRoles: sample?.roles, appVersion: appVersion,
            knowledge: knowledge)
    }

    private func valid(_ frame: SkydiveLiveFrames.Frame) -> Bool {
        guard visual, frame.pid == focus?.pid, let fresh = frames.latest() else { return false }
        return fresh.pid == frame.pid && fresh.windowID == frame.windowID && fresh.bounds == frame.bounds
            && (fresh.capturedAt == frame.capturedAt || .now - frame.capturedAt < .milliseconds(750))
    }
}
