import AppKit
import Carbon.HIToolbox
import OpenHootContracts

/// Publish focus and nearby controls independently of explicit workspace reads.
@MainActor
package final class SkydiveLiveObserver {
    let web = SkydiveWebObserver()

    /// Connect the optional local transport before a browser activation. Nothing
    /// is read until a listening session identifies a focused web document.
    package func connectBrowser() {
        web.changed = { [weak self] in
            guard let self, monitor != nil else { return }
            sceneRevision &+= 1
            pause?.cancel()
            refresh?()
        }
        web.start()
    }

    private var observingWeb: Bool {
        web.hasPeers && web.connected(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }
    private let frames = SkydiveLiveFrames()
    /// Invalidate speculative targets on real changes, not idle heartbeats.
    private(set) var sceneRevision: UInt64 = 0
    private var change: SkydiveScreenContext.Change?
    private var published: PublishedPreview? {
        didSet {
            pointReference = nil
            stopScene()
        }
    }
    private var scene: SceneObservation?
    // Share the already-authorized encoding only while its click target is
    // current. Never put it in the history that survives a write.
    private var pointReference: SkydiveWorkspaceImage.Preview?
    private var lastPreview: PublishedPreview?
    var motionBaseline: (id: String, grid: SkydiveFrameAlignment.Grid, time: ContinuousClock.Instant)? {
        guard let lastPreview, let grid = lastPreview.motionGrid, let time = lastPreview.sample.capturedAt
        else { return nil }
        return (lastPreview.id, grid, time)
    }
    private var monitor: Task<Void, Never>?
    private var activation: NSObjectProtocol?
    private var pause: Task<Void, Never>?
    private var scanning: Task<Void, Never>?
    private var nearby: Nearby?
    private var catalog: Task<Void, Never>?
    private var nextCatalog = ContinuousClock.Instant.now
    private var focus: SkydiveFocusContext.Info?
    private var world: SkydiveWorldState?
    private var commandRevision = UUID()
    private var interfaceChanged = false
    private var inputRevision: UInt64 = 0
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
            commandRevision = UUID()
            stopScene()
            motionWatch = nil
            change = nil
            lastPreview = nil
            pointReference = nil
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
    package private(set) var current: SkydiveScreenContext?

    /// A control label is a short-lived observation. Changes to this list do
    /// not change the identity of a focused field or grant an actionable ID.
    struct Nearby {
        let context: UUID
        let controls: [String]
        let sampled: ContinuousClock.Instant
        var roles: [String]?
        var centers: [String?]?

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
        if visual {
            frames.onChange = { [weak self] frame in
                if let self, let frame, let watch = self.motionWatch, self.commandActive,
                    self.preparePreviews, self.focus?.secure == false, self.contextID == watch.context
                {
                    watch.offer(frame)
                }
                self?.sceneRevision &+= 1
                self?.prepareFrame()
            }
        }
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
                let input = self?.inputRevision
                if let activation = self?.activatedField, .now - activation.time >= .seconds(2) {
                    self?.activatedField = nil
                }
                if let edit = self?.edit, .now >= edit.expires { self?.edit = nil }
                let watch = self?.edit
                if self?.web.hasPeers == true {
                    self?.web.prepareIfNeeded(NSWorkspace.shared.frontmostApplication?.processIdentifier)
                }
                let info = await SkydiveFocusContext.read(
                    includeNearby: false, learning: self?.learningEnabled == true, watching: watch?.field,
                    checkWindow: self?.preparePreviews == true, observingWeb: self?.observingWeb == true)
                guard let self, !Task.isCancelled else { return }
                guard before == contextID, input == inputRevision else { continue }
                update(info)
                if let prepared, prepared.expires <= .now { self.prepared = nil }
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
        update(nil, invalidating: true)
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
            let sample = await SkydiveFocusContext.read(
                includeNearby: true, learning: self?.learningEnabled == true, watching: nil,
                checkWindow: self?.preparePreviews == true,
                observingWeb: self?.observingWeb == true)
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
            nearby = Nearby(
                context: contextID, controls: sample.controls, sampled: .now, roles: sample.controlRoles,
                centers: sample.controlCenters)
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
        pause?.cancel()
        pause = nil
        catalog?.cancel()
        catalog = nil
        nextCatalog = .now
        speechPreview = false
        monitor?.cancel()
        monitor = nil
        refresh = nil
        update(nil, invalidating: true)
        current = nil
        frames.onChange = nil
        frames.stop()
        activeUntil = .now
        visual = false
        preparePreviews = false
        shareNativeWindow = false
    }

    private func update(_ info: SkydiveFocusContext.Info?, invalidating: Bool = false) {
        let safe = info?.secure == false ? info : nil
        web.follow(safe?.webScope)
        let pid = safe?.anchor == nil ? nil : safe?.pid
        if world?.pid != pid {
            world?.stop()
            interfaceChanged = false
            world = pid.map { pid in
                SkydiveWorldState(pid: pid) { [weak self] in
                    guard let self, world?.pid == pid else { return }
                    sceneRevision &+= 1
                    guard !interfaceChanged else { return }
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
                    if focus.nativeWindowCandidate { pause?.cancel() }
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
        if let safe, focus?.sameFocus(as: safe) == true,
            focus?.webScope?.navigation == safe.webScope?.navigation,
            focus?.nativeWindowCandidate == safe.nativeWindowCandidate
        {
            focus = safe
            return
        }
        if invalidating || focus != nil || safe != nil { sceneRevision &+= 1 }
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

    /// A synchronous check against the observer's current nonsecure surface.
    /// The key sender independently checks the OS window at dispatch.
    func permitsKey(in window: SkydiveLiveFrames.Window, context: UUID) -> Bool {
        commandActive && contextID == context && current?.id == context && focus?.pid == window.pid
            && focus?.secure == false
    }

    func permitsClickedEditor(in window: SkydiveLiveFrames.Window, context: UUID) -> Bool {
        guard permitsKey(in: window, context: context), identity?.browser == false,
            let focus, focus.menuWindow != nil || focus.anchor != nil
        else { return false }
        let role = focus.focus?.split(separator: " ").first ?? "window"
        return role == "window" || role == "text_field" || role == "search_field"
    }

    func opaqueHost(in window: SkydiveLiveFrames.Window, context: UUID?) -> SkydiveFocusContext.MenuWindow? {
        guard let context, permitsClickedEditor(in: window, context: context),
            focus?.anchor == nil
        else { return nil }
        return focus?.menuWindow
    }

    /// Only a requested check of this turn's own insertion may inspect the value.
    /// No editable content enters the context, history or tool result.
    func matchesInsertion(_ text: String, at point: CGPoint, context id: UUID) async -> Bool {
        guard id == contextID, !text.isEmpty, !IsSecureEventInputEnabled(),
            let focus, !focus.secure, let anchor = focus.anchor
        else { return false }
        let check = Task.detached(priority: .userInitiated) {
            let reader = SkydiveFocusContext.Reader(app: focus, deadline: .now + .milliseconds(45))
            let field = anchor.field
            guard let role = reader.role(field), !role.secure, !role.hidden,
                role.kind == "text_field" || role.kind == "search_field",
                reader.frameBounds(field)?.contains(point) == true,
                !IsSecureEventInputEnabled(),
                let result = reader.attributes(field, [kAXFocusedAttribute, kAXValueAttribute]),
                result[0] as? Bool == true, let actual = result[1] as? String
            else { return false }
            return actual == text
        }
        return await check.value && !Task.isCancelled && contextID == id && self.focus?.anchor == anchor
            && !IsSecureEventInputEnabled()
    }

    func matches(_ id: UUID, editorAt point: CGPoint? = nil) async -> Bool {
        guard id == contextID, let focus, focus.anchor != nil,
            let latest = await SkydiveFocusContext.read(includeNearby: false, learning: learningEnabled),
            id == contextID, focus.sameFocus(as: latest)
        else { return false }
        guard let point else { return true }
        guard let field = latest.anchor?.field else { return false }
        let reader = SkydiveFocusContext.Reader(app: latest, deadline: .now + .milliseconds(30))
        return reader.frameBounds(field)?.contains(point) == true
    }

    /// Publish an intentional focus transition before the plan's new refs reach the helper.
    /// An activation or another sample racing this read always wins.
    func refreshPlanFocus(in window: SkydiveLiveFrames.Window) async -> Bool {
        let before = contextID
        guard monitor != nil,
            let info = await SkydiveFocusContext.read(
                includeNearby: false, learning: learningEnabled, watching: nil, checkWindow: preparePreviews,
                observingWeb: observingWeb),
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

    /// Local preparation never publishes pixels, assigns a pointer target or
    /// triggers a capture. Both the image and its visibility scope must match.
    struct PreparedFrame {
        enum Scope: Equatable {
            case document(SkydiveWorkspaceImage.Area)
            case native(SkydiveWindowOverlay)

            var masks: [CGRect] {
                switch self {
                case .document: []
                case .native(let layers): layers.masks ?? [layers.host.bounds]
                }
            }

            var window: SkydiveLiveFrames.Window {
                switch self {
                case .document(let area): area.window
                case .native(let layers): layers.host
                }
            }
        }

        let context: UUID
        let scope: Scope
        let capturedAt: ContinuousClock.Instant
        let imageID: ObjectIdentifier
        let expires: ContinuousClock.Instant
        let preview: SkydiveWorkspaceImage.Preview
        var compact: SkydiveWorkspaceImage.Preview?
        var baseline: SkydiveFrameChange?

        private func encoding(explicit: Bool) -> SkydiveWorkspaceImage.Preview? {
            let limit = explicit ? SkydiveRequest.maximumWorkspaceBytes : SkydiveRequest.screenshotChunkBytes
            guard let image = preview.png.count <= limit ? preview : compact, !image.png.isEmpty,
                image.png.count <= limit
            else {
                return nil
            }
            return image
        }

        // Each published preview gets an independent frame ID. Reusing the
        // encoding must never resurrect a retired pointer target.
        func publish(explicit: Bool) -> SkydiveWorkspaceImage.Preview? {
            guard let image = encoding(explicit: explicit) else { return nil }
            return .init(png: image.png, bounds: image.bounds, pixels: image.pixels, motionGrid: image.motionGrid)
        }

        /// A compact receipt can lose the detail needed to recognize a label.
        /// Keep the more detailed encoding only for this exact sample and
        /// scope. The comparison excludes masked pixels on both grids.
        func pointReference(
            for shared: SkydiveWorkspaceImage.Preview, frame: SkydiveLiveFrames.Frame, context: UUID, scope: Scope
        ) -> SkydiveWorkspaceImage.Preview {
            guard preview.bounds == shared.bounds,
                preview.pixels.count == 4, shared.pixels.count == 4, preview.pixels[2] > shared.pixels[2],
                matches(frame, context: context, scope: scope)
            else { return shared }
            return preview
        }

        /// A transient overlay may have disappeared by the time the stream settles.
        /// Compare with the original shared frame, including its exact visibility mask.
        func scenePNG(after reference: PublishedPreview, motionSince: String?) -> Data? {
            guard expires > .now, motionSince != reference.id, let then = reference.sample.capturedAt,
                capturedAt > then,
                reference.sample.context == context,
                let baseline, let image = encoding(explicit: false),
                reference.matches(scope: scope, bounds: image.bounds, measured: baseline),
                let difference = baseline.visibleDifference(
                    from: reference.sample.before, inside: image.bounds, masks: scope.masks),
                difference.bounds != nil, difference.percent >= 5
            else { return nil }
            return image.png
        }

        func matches(
            _ frame: SkydiveLiveFrames.Frame, context: UUID, scope: Scope,
            now: ContinuousClock.Instant = .now
        ) -> Bool {
            self.context == context && self.scope == scope && capturedAt == frame.capturedAt && now < expires
                && imageID == ObjectIdentifier(frame.image)
                && scope.window.pid == frame.pid && scope.window.id == frame.windowID
                && scope.window.bounds == frame.bounds
        }
    }

    private func clearPreparation() {
        change = nil
        published = nil
        lastPreview = nil
        preparation.reset()
        prepared = nil
    }

    /// Wake the existing coalesced reader. A pre-input scan must not replace
    /// post-input controls, even when focus stays in the same field.
    package func prepareFeedback() {
        guard monitor != nil, commandActive else { return }
        inputRevision &+= 1
        scanning?.cancel()
        scanning = nil
        interfaceChanged = true
        pause?.cancel()
    }

    /// The input dispatcher consumes point evidence before sending an event.
    /// A heartbeat after that event cannot make the previous image actionable.
    func invalidateSample(displaced: Bool = false) {
        // A refused click retires the published frame but keeps the newer
        // observation that stopped it. A real write invalidates both.
        let boundary = displaced ? published?.sample.capturedAt : nil
        published = nil
        if displaced { lastPreview = nil } else { change = nil }
        invalidatedAt = max(invalidatedAt, boundary ?? .now)
    }

    func endFeedback() {
        if !speechPreview && !commandActive { clearPreparation() }
    }

    private func prepareFrame() {
        guard monitor != nil, preparePreviews,
            commandActive || agentActive || (speechPreview && .now < activeUntil),
            let focus, !focus.secure,
            focus.anchor != nil
                || (shareNativeWindow && focus.menuWindow != nil && identity?.browser == false)
        else { return }
        guard preparation.ready else {
            preparation.whenReady { [weak self] in self?.prepareFrame() }
            return
        }
        guard AXIsProcessTrusted(), let frame = frames.latest(), frame.pid == focus.pid,
            frame.capturedAt > max(contextSince, invalidatedAt)
        else { return }
        let id = contextID
        preparation.submit(frame, context: id) { [weak self] in
            let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
            var scope: PreparedFrame.Scope?
            if let anchor = focus.anchor {
                scope = await SkydiveWorkspaceImage.area(in: window, anchor: anchor).map(PreparedFrame.Scope.document)
            } else if SkydiveLiveFrames.focusedWindowBounds(pid: frame.pid) != window.bounds {
                return
            }
            if scope == nil, focus.nativeWindowCandidate, self?.identity?.browser == false,
                self?.shareNativeWindow == true, let layers = SkydiveWindowOverlay.current(in: window),
                layers.masks != nil
            {
                scope = .native(layers)
            }
            guard let self, isLatest(frame, context: id) else { return }
            if let scope {
                async let baseline = InputBaseline.measure(frame)
                guard let image = await Self.encode(frame, scope: scope, explicit: true),
                    isLatest(frame, context: id)
                else { return }
                let compact =
                    image.png.count > SkydiveRequest.screenshotChunkBytes
                    ? await Self.encode(frame, scope: scope, explicit: false) : nil
                let measured = await baseline
                guard isLatest(frame, context: id) else { return }
                if case .native(let layers) = scope {
                    guard shareNativeWindow, SkydiveWindowOverlay.current(in: window) == layers else { return }
                }
                let prior = prepared
                prepared = PreparedFrame(
                    context: id, scope: scope, capturedAt: frame.capturedAt, imageID: ObjectIdentifier(frame.image),
                    expires: .now + .seconds(3), preview: image, compact: compact, baseline: measured)
                // Keep only the latest local change until the next receipt.
                if commandActive, let published, published.sample.context == id, let measured,
                    let previous = published.sample.capturedAt, previous < frame.capturedAt,
                    !published.matches(scope: scope, bounds: image.bounds, measured: measured)
                {
                    // A resize or a new document can leave keyboard focus unchanged.
                    // Retire the old viewport even when the new one doesn't overlap it.
                    change = .init(
                        bounds: published.bounds.integral, changedPercent: 100, capturedUptimeMS: frame.capturedUptimeMS
                    )
                    refresh?()
                } else if commandActive, let prior, prior.scope == scope, prior.context == id,
                    prior.expires > .now, let before = prior.baseline, let measured,
                    let difference = measured.visibleDifference(from: before, inside: image.bounds, masks: scope.masks),
                    let bounds = difference.bounds
                {
                    // A camera pan can change every tile. Compare the masked crop
                    // directly to the decision's published frame, never to just the
                    // preceding animation frame. No capture or PNG decode is needed.
                    var motionID: String?
                    if difference.percent >= 35, let reference = published, reference.sample.context == id,
                        scope.masks.isEmpty,
                        let previous = reference.sample.capturedAt, previous < frame.capturedAt,
                        let before = reference.motionGrid, let after = (compact ?? image).motionGrid
                    {
                        let command = commandRevision
                        let recent =
                            previous < prior.capturedAt && prior.capturedAt < frame.capturedAt
                            && frame.capturedAt - prior.capturedAt <= SkydiveFrameAlignment.Track.maxGap
                        let aligned = await before.supportsSteering(
                            via: recent ? (prior.compact ?? prior.preview).motionGrid : nil, to: after)
                        guard !Task.isCancelled, commandActive, commandRevision == command, preparePreviews,
                            contextID == id,
                            frame.capturedAt > max(contextSince, invalidatedAt)
                        else { return }
                        if aligned, published?.id == reference.id { motionID = reference.id }
                    }
                    if let event = SkydiveScreenContext.Change(
                        bounds: bounds, changedPercent: difference.percent, capturedUptimeMS: frame.capturedUptimeMS,
                        motionSinceFrameID: motionID)
                    {
                        change = event
                        refresh?()
                    }
                }
                // A transition can end with a quiet frame that emits no change.
                // Compare the final encoding with the shared view even then.
                scheduleScene()
            }
        }
    }

    private func isLatest(_ frame: SkydiveLiveFrames.Frame, context id: UUID) -> Bool {
        !Task.isCancelled && monitor != nil && preparePreviews && id == contextID && AXIsProcessTrusted()
            && frame.capturedAt > max(contextSince, invalidatedAt) && frames.latest()?.image === frame.image
    }

    private static func encode(
        _ frame: SkydiveLiveFrames.Frame, scope: PreparedFrame.Scope, explicit: Bool,
        previous: SkydiveWorkspaceImage.ReceiptSize? = nil
    ) async -> SkydiveWorkspaceImage.Preview? {
        switch scope {
        case .document(let area):
            return await SkydiveWorkspaceImage.encode(
                frame, bounds: area.bounds, explicit: explicit, previous: previous)
        case .native(let layers):
            guard let masks = layers.masks else { return nil }
            return await SkydiveWorkspaceImage.nativePreview(
                frame, window: layers.host, masks: masks, explicit: explicit, previous: previous)
        }
    }

    private func encodeRead(
        _ frame: SkydiveLiveFrames.Frame, scope: PreparedFrame.Scope, explicit: Bool
    ) async -> SkydiveWorkspaceImage.Preview? {
        if let prepared, frame.capturedAt > max(contextSince, invalidatedAt),
            prepared.matches(frame, context: contextID, scope: scope),
            let image = prepared.publish(explicit: explicit)
        {
            return image
        }
        let size = explicit ? nil : lastPreview?.receiptSize(context: contextID, scope: scope)
        return await Self.encode(frame, scope: scope, explicit: explicit, previous: size)
    }

    private func measure(_ frame: SkydiveLiveFrames.Frame) async -> SkydiveFrameChange? {
        if let prepared, prepared.matches(frame, context: contextID, scope: prepared.scope),
            let baseline = prepared.baseline
        {
            return baseline
        }
        return await InputBaseline.measure(frame)
    }

    /// Retain only hashes across a native input. An idle stream can provide a
    /// valid baseline, but its old pixels say nothing about a subsequent action.
    struct InputBaseline: Sendable {
        let context: UUID
        let before: SkydiveFrameChange
        let boundary: ContinuousClock.Instant
        var capturedAt: ContinuousClock.Instant?

        @concurrent static func measure(_ frame: SkydiveLiveFrames.Frame) async -> SkydiveFrameChange? {
            guard !Task.isCancelled else { return nil }
            let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
            return SkydiveFrameChange(window: window, region: frame.bounds, image: frame.image)
        }

        @concurrent func change(
            in frame: SkydiveLiveFrames.Frame, context: UUID, at point: CGPoint? = nil
        ) async -> String? {
            guard self.context == context, frame.capturedAt > boundary else { return nil }
            return await Self.measure(frame)?.difference(from: before, at: point)
        }

        func displaced(from published: Self, at point: CGPoint) -> Bool {
            guard context == published.context, let changes = before.nearbyChanges(from: published.before, at: point)
            else { return true }
            guard let capturedAt, let previous = published.capturedAt, capturedAt > previous else { return false }
            return changes >= 2 && !before.preservedTarget(from: published.before, at: point)
        }
    }

    /// Only this signature and the coarse comparison grid survive a write.
    /// Neither grants input authority.
    struct PublishedPreview {
        let id: String
        let sample: InputBaseline
        let scope: PreparedFrame.Scope
        let bounds: CGRect
        let pixels: [Int]
        var encodedBytes: Int?
        var motionGrid: SkydiveFrameAlignment.Grid?

        func matches(scope: PreparedFrame.Scope, bounds: CGRect, measured: SkydiveFrameChange) -> Bool {
            self.scope == scope && self.bounds == bounds && sample.before.sameGeometry(as: measured)
        }

        func receiptSize(context: UUID, scope: PreparedFrame.Scope) -> SkydiveWorkspaceImage.ReceiptSize? {
            guard sample.context == context, self.scope == scope, let encodedBytes, pixels.count == 4 else {
                return nil
            }
            // The size ladder includes both rulers in the encoded dimensions.
            return .init(edge: max(pixels[0] + pixels[2], pixels[1] + pixels[3]), bytes: encodedBytes)
        }

        func comparison(with previous: Self?) -> (id: String, difference: SkydiveFrameChange.VisibleDifference)? {
            guard let previous, id != previous.id, sample.context == previous.sample.context,
                let captured = sample.capturedAt, let earlier = previous.sample.capturedAt, captured >= earlier,
                scope == previous.scope, scope.window == sample.before.window,
                bounds == previous.bounds, pixels == previous.pixels,
                let difference = sample.before.visibleDifference(
                    from: previous.sample.before, inside: bounds, masks: scope.masks)
            else { return nil }
            return (previous.id, difference)
        }

        func motionDifference(from interim: Self, releasedAt: ContinuousClock.Instant)
            -> SkydiveFrameChange.VisibleDifference?
        {
            guard let during = interim.sample.capturedAt, during < releasedAt,
                let after = sample.capturedAt, after >= releasedAt,
                let comparison = comparison(with: interim)
            else { return nil }
            return comparison.difference
        }
    }

    /// Bind only the exact stream image used for the preview. A one-shot
    /// capture from another source must never inherit this image's signature.
    @discardableResult
    private func bind(
        _ preview: SkydiveWorkspaceImage.Preview, scope: PreparedFrame.Scope,
        to frame: SkydiveLiveFrames.Frame, measured: SkydiveFrameChange?,
        sampling: ((PublishedPreview) -> Void)? = nil
    ) -> (id: String, difference: SkydiveFrameChange.VisibleDifference)? {
        let signature = measured.map {
            let sample = InputBaseline(context: contextID, before: $0, boundary: .now, capturedAt: frame.capturedAt)
            return PublishedPreview(
                id: preview.id, sample: sample, scope: scope, bounds: preview.bounds, pixels: preview.pixels,
                encodedBytes: preview.png.count, motionGrid: preview.motionGrid)
        }
        // A prediction sample never authorizes input or replaces the baseline
        // used to measure the full effect of the hold.
        if let sampling {
            if let signature { sampling(signature) }
            return nil
        }
        let previous = lastPreview
        published = signature
        if signature != nil {
            pointReference =
                prepared?.pointReference(for: preview, frame: frame, context: contextID, scope: scope)
                ?? preview
        }
        lastPreview = published
        return published?.comparison(with: previous)
    }

    // At most one local comparison is in flight. There is no additional
    // capture, PNG encoding, IPC, or inference on the key release path.
    @MainActor final class MotionWatch {
        let context: UUID
        private let scope: PreparedFrame.Scope
        private let unchanged: (SkydiveLiveFrames.Frame, ContinuousClock.Instant) -> Bool
        private var queued: SkydiveLiveFrames.Frame?
        private var monitor = SkydiveFrameAlignment.Monitor()
        var track: SkydiveFrameAlignment.Track? {
            monitor.verifying || monitor.interrupted ? nil : monitor.track
        }
        private var candidate: SkydiveLiveFrames.Frame?
        private var processing = false
        private var sampled: ContinuousClock.Instant?

        init(
            context: UUID, scope: PreparedFrame.Scope, track: SkydiveFrameAlignment.Track? = nil,
            unchanged: @escaping (SkydiveLiveFrames.Frame, ContinuousClock.Instant) -> Bool
        ) {
            self.context = context
            self.scope = scope
            monitor.track = track
            self.unchanged = unchanged
        }

        func offer(_ frame: SkydiveLiveFrames.Frame) {
            guard !monitor.interrupted, frame.windowID == scope.window.id,
                frame.pid == scope.window.pid, frame.bounds == scope.window.bounds,
                sampled.map({ frame.capturedAt > $0 }) ?? true
            else { return }
            // A static surface may never emit another frame. Keep the newest
            // one while a comparison is running, even after a long idle period.
            if processing {
                if queued.map({ frame.capturedAt > $0.capturedAt }) ?? true { queued = frame }
                return
            }
            let document: CGRect?
            switch scope {
            case .document(let area): document = area.bounds
            case .native(let layers):
                guard layers.masks?.isEmpty == true, SkydiveWindowOverlay.current(in: scope.window) == layers
                else { return }
                document = nil
            }
            sampled = frame.capturedAt
            candidate = nil
            processing = true
            Task { [weak self, monitor] in
                let next = await monitor.reading(frame, document: document)
                guard let self else { return }
                self.monitor = next
                self.candidate = next.verifying ? frame : nil
                self.processing = false
                if let queued {
                    self.queued = nil
                    offer(queued)
                }
            }
        }

        var shouldRelease: Bool {
            if let candidate {
                return unchanged(candidate, candidate.capturedAt + .milliseconds(65))
            }
            return monitor.interrupted
        }
    }

    private weak var motionWatch: MotionWatch?

    func watchMotion(on context: UUID?, in window: SkydiveLiveFrames.Window) -> MotionWatch? {
        guard commandActive, preparePreviews, focus?.secure == false, context == contextID,
            let lastPreview, lastPreview.sample.context == contextID, lastPreview.scope.window == window,
            lastPreview.scope.masks.isEmpty
        else { return nil }
        let track = SkydiveFrameAlignment.Track(id: lastPreview.id, baseline: lastPreview.motionGrid)
        let watch = MotionWatch(context: contextID, scope: lastPreview.scope, track: track, unchanged: frames.unchanged)
        motionWatch = watch
        if let frame = frames.latest() { watch.offer(frame) }
        return watch
    }

    typealias MotionSample = (preview: SkydiveActionPreview, signature: PublishedPreview)

    func continuingMotionID(
        from interim: MotionSample, to release: SkydiveActionPreview, releasedAt: ContinuousClock.Instant,
        track: SkydiveFrameAlignment.Track?
    ) async -> String? {
        guard let published, published.id == release.frameID,
            let difference = published.motionDifference(from: interim.signature, releasedAt: releasedAt)
        else { return nil }
        if !difference.requiresAlignment { return interim.signature.id }
        // A pan changes most tile hashes. Compare the two already masked images
        // off the input path. Neither image survives this receipt.
        let revision = commandRevision
        let aligned: Bool
        if let track, let sample = interim.signature.sample.capturedAt,
            let next = published.motionGrid, let end = published.sample.capturedAt,
            await track.connects(from: interim.signature.id, sample: sample, to: next, at: end)
        {
            aligned = true
        } else if let before = interim.signature.motionGrid, let after = published.motionGrid {
            aligned = await before.continues(to: after)
        } else {
            aligned = await SkydiveFrameAlignment.supportsForecast(interim.preview, release)
        }
        guard aligned, revision == commandRevision, commandActive, preparePreviews, !Task.isCancelled,
            self.published?.id == release.frameID
        else { return nil }
        return interim.signature.id
    }

    func displaced(
        _ id: String, at point: CGPoint, destination: CGPoint?, hover: Bool, current: InputBaseline?, recheck: Bool
    ) async -> Bool {
        guard let published, published.id == id else { return false }
        // A quiet stream may have no new frame. It cannot veto a still-valid
        // one-shot capture or replace the independent geometry and AX checks.
        guard let current else { return false }
        let endpoints = [point, destination].compactMap { $0 }
        let changed = endpoints.filter { current.displaced(from: published.sample, at: $0) }
        guard !changed.isEmpty else { return false }
        let window = published.scope.window
        guard recheck, commandActive, preparePreviews, focus?.secure == false,
            let pointReference, let frame = frames.latest(), let sampled = current.capturedAt,
            sampled <= frame.capturedAt,
            window.pid == frame.pid, window.id == frame.windowID, window.bounds == frame.bounds,
            current.context == contextID, current.context == published.sample.context,
            current.before.sameGeometry(as: published.sample.before),
            valid(frame), window == current.before.window, endpoints.allSatisfy({ published.bounds.contains($0) }),
            let start = published.sample.capturedAt, start < frame.capturedAt
        else { return true }
        let revision = commandRevision
        let currentLayers: SkydiveWindowOverlay?
        let masks: [CGRect]
        switch published.scope {
        case .document:
            currentLayers = nil
            masks = []
        case .native(let original):
            guard let layers = SkydiveWindowOverlay.current(in: window),
                let visibleMasks = layers.comparisonMasks(with: original)
            else { return true }
            currentLayers = layers
            masks = visibleMasks
        }
        let matched = await Self.matchesLatest(
            frame,
            latest: {
                guard commandActive, revision == commandRevision, preparePreviews, focus?.secure == false,
                    self.published?.id == id, contextID == current.context, self.pointReference != nil
                else { return nil }
                if let currentLayers, SkydiveWindowOverlay.current(in: window) != currentLayers { return nil }
                return frames.latest()
            },
            compare: { sample in
                let image: CGImage
                switch published.scope {
                case .document(let area):
                    guard let (crop, visible) = SkydiveWorkspaceImage.documentCrop(sample, bounds: area.bounds),
                        visible == published.bounds
                    else { return false }
                    image = crop
                case .native: image = sample.image
                }
                // An unchanged endpoint is proven only on the measured frame.
                // Recheck both if the stream advances during comparison.
                let checks = sample.capturedAt == sampled ? changed : endpoints
                return await SkydiveFrameAlignment.stationaryTargets(
                    pointReference.png, pixels: pointReference.pixels, bounds: published.bounds, current: image,
                    points: checks, masks: masks, sharedPixels: published.pixels,
                    motionTarget: hover ? point : destination.flatMap { $0 == point ? nil : $0 })
            })
        return !matched
    }

    /// If the stream advances during comparison, check the exact original
    /// target again on the new pixels. Never move the point or reuse a failed
    /// comparison. Do not chase a changing stream for more than one tick.
    static func matchesLatest(
        _ initial: SkydiveLiveFrames.Frame, latest: () -> SkydiveLiveFrames.Frame?,
        compare: (SkydiveLiveFrames.Frame) async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + SkydiveLiveFrames.sampleInterval
        var sample = initial
        while !Task.isCancelled {
            guard await compare(sample), !Task.isCancelled, let next = latest(),
                next.pid == sample.pid, next.windowID == sample.windowID, next.bounds == sample.bounds,
                next.image.width == sample.image.width, next.image.height == sample.image.height
            else { return false }
            if next.capturedAt == sample.capturedAt { return next.image === sample.image }
            guard next.capturedAt > sample.capturedAt, .now < deadline else { return false }
            sample = next
        }
        return false
    }

    func inputBaseline(reusing current: InputBaseline? = nil) async -> InputBaseline? {
        let id = contextID
        guard visual, focus?.secure == false, let frame = frames.latest(), frame.pid == focus?.pid,
            focus?.anchor != nil
                || (shareNativeWindow && commandActive && focus?.menuWindow != nil && identity?.browser == false)
        else { return nil }
        let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
        if let sample = current ?? published?.sample, sample.context == id, sample.capturedAt == frame.capturedAt,
            sample.before.window == window
        {
            return InputBaseline(context: id, before: sample.before, boundary: .now, capturedAt: frame.capturedAt)
        }
        guard let before = await measure(frame), id == contextID, valid(frame) else { return nil }
        return InputBaseline(context: id, before: before, boundary: .now, capturedAt: frame.capturedAt)
    }

    func inputChange(since baseline: InputBaseline?, at point: CGPoint? = nil) async -> String? {
        guard let baseline, visual, baseline.context == contextID, let frame = frames.latest(),
            let change = await baseline.change(in: frame, context: contextID, at: point),
            baseline.context == contextID, valid(frame)
        else { return nil }
        return change
    }

    package struct PreviewOrigin: Sendable {
        let id: UUID
        let window: SkydiveLiveFrames.Window
        let area: SkydiveWorkspaceImage.Area?
        let title: String?
        let tool: String

        var feedback: SkydiveLiveFrames.Feedback { Self.feedback(for: tool) }

        static func feedback(for tool: String) -> SkydiveLiveFrames.Feedback {
            switch tool {
            case "desktop_mouse_click", "desktop_click", "desktop_double_click", "desktop_triple_click",
                "desktop_mouse_up", "desktop_drag":
                .click
            case "desktop_hover", "desktop_mouse_move": .hover
            default: .action
            }
        }
    }

    package func previewOrigin(for action: SkydiveAction) async -> PreviewOrigin? {
        let id = contextID
        guard monitor != nil, visual, action.target != "desktop_snapshot", action.supportsPreview,
            let focus, !focus.secure, let window = SkydiveLiveFrames.front(), window.pid == focus.pid
        else { return nil }
        guard let anchor = focus.anchor else {
            guard permitsNativePreview(window) else { return nil }
            return PreviewOrigin(
                id: id, window: window, area: nil, title: focus.title, tool: action.target)
        }
        // Reuse only a current document locator, never its pixels. A receipt
        // still revalidates the area and foreground after the input.
        if action.target == "desktop_batch", commandActive, preparePreviews, AXIsProcessTrusted(),
            !IsSecureEventInputEnabled(), let prepared, case .document(let area) = prepared.scope,
            area.window == window, let frame = frames.latest(), frame.capturedAt > max(invalidatedAt, contextSince),
            prepared.matches(frame, context: id, scope: prepared.scope)
        {
            return PreviewOrigin(id: id, window: window, area: area, title: focus.title, tool: action.target)
        }
        let area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor)
        guard id == contextID, window == SkydiveLiveFrames.front(), area != nil || permitsNativePreview(window)
        else { return nil }
        return PreviewOrigin(
            id: id, window: window, area: area, title: focus.title, tool: action.target)
    }

    /// An explicit read needs confirmation from the stream after the document
    /// was located. A quiet stream can confirm unchanged pixels with an idle
    /// heartbeat, but cannot carry them across a change of focus.
    func screenshot(in window: SkydiveLiveFrames.Window) async -> SkydiveWorkspaceImage.Preview? {
        let id = contextID
        guard monitor != nil, visual, preparePreviews, commandActive, !Task.isCancelled, let focus, !focus.secure,
            focus.pid == window.pid
        else { return nil }
        guard let anchor = focus.anchor else {
            return await explicitNativeRead(in: window, focus: focus, id: id)
        }
        let area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor)
        guard let area else {
            return await explicitNativeRead(in: window, focus: focus, id: id)
        }
        guard id == contextID, let read = await frames.read(in: window, since: max(invalidatedAt, contextSince)),
            id == contextID, read.frame.capturedAt > invalidatedAt
        else { return nil }
        let frame = read.frame
        await preparation.join(frame, context: id)
        guard id == contextID, frames.current(read)
        else { return nil }
        async let measurement = measure(frame)
        guard let image = await encodeRead(frame, scope: .document(area), explicit: true),
            await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == area,
            id == contextID, frames.current(read), frame.capturedAt > invalidatedAt
        else { return nil }
        let measured = await measurement
        guard id == contextID, frames.current(read), frame.capturedAt > invalidatedAt else { return nil }
        bind(image, scope: .document(area), to: frame, measured: measured)
        return image
    }

    func permitsNativePreview(_ window: SkydiveLiveFrames.Window, input: [String: Any] = [:]) -> Bool {
        shareNativeWindow && commandActive && focus?.pid == window.pid && focus?.nativeWindowCandidate == true
            && identity?.browser == false && !IsSecureEventInputEnabled()
            && SkydiveWindowOverlay.current(in: window)?.permits(input) == true
    }

    /// Diagnose only after both the live read and document lookup failed.
    /// A failed overlay lookup alone does not prove that something is covering the window.
    func previewMiss(in window: SkydiveLiveFrames.Window) -> SkydiveScreenshot.PreviewMiss {
        guard identity?.browser != true, let focus, focus.pid == window.pid, focus.nativeWindowCandidate
        else { return .noRegion }
        guard shareNativeWindow else { return .nativeOff }
        guard identity?.browser == false, commandActive, let layers = SkydiveWindowOverlay.current(in: window)
        else { return .notReady }
        return layers.masks == nil ? .covered : .notReady
    }

    private func sameNativeFocus(_ focus: SkydiveFocusContext.Info) async -> Bool {
        guard focus.nativeWindowCandidate, identity?.browser == false,
            let latest = await SkydiveFocusContext.read(
                includeNearby: false, learning: learningEnabled, watching: nil, checkWindow: true),
            latest.nativeWindowCandidate, focus.sameFocus(as: latest)
        else { return false }
        return true
    }

    func previewBounds(_ target: SkydiveFrameTarget) async -> CGRect? {
        if target.screen == target.window.bounds {
            return permitsNativePreview(target.window) ? target.window.bounds : nil
        }
        return await SkydiveWorkspaceImage.document(in: target.window)
    }

    /// Missing AX focus never grants image sharing. Only an explicitly enabled
    /// foreground window, rechecked on both sides of encoding, can supply pixels.
    private func explicitNativeRead(
        in window: SkydiveLiveFrames.Window, focus: SkydiveFocusContext.Info, id: UUID
    ) async -> SkydiveWorkspaceImage.Preview? {
        let boundary = max(contextSince, invalidatedAt)
        let command = commandRevision
        guard id == contextID, permitsNativePreview(window),
            let read = await frames.read(in: window, since: boundary),
            contextID == id, read.frame.capturedAt > max(boundary, invalidatedAt),
            await sameNativeFocus(focus), id == contextID, frames.current(read, nativePreview: true),
            let layers = SkydiveWindowOverlay.current(in: window), layers.masks != nil
        else { return nil }
        async let measurement = measure(read.frame)
        guard let preview = await encodeRead(read.frame, scope: .native(layers), explicit: true),
            await sameNativeFocus(focus)
        else { return nil }
        let measured = await measurement
        guard id == contextID, command == commandRevision, commandActive, shareNativeWindow,
            read.frame.capturedAt > invalidatedAt, frames.current(read, nativePreview: true),
            SkydiveWindowOverlay.current(in: window) == layers
        else { return nil }
        bind(preview, scope: .native(layers), to: read.frame, measured: measured)
        return preview
    }

    /// Keep one timer for a run of changed frames. Moving the deadline with
    /// each frame would starve a window that repaints faster than two ticks.
    @MainActor final class SceneObservation {
        typealias Time = ContinuousClock.Instant
        let after: String
        private let read: @MainActor (Time) async -> (UUID, Int, Data)?
        private var report: ((UUID, Int, Data) -> Void)?
        var pending: Bool { report != nil }
        private(set) var task: Task<Void, Never>?
        private(set) var deadline: Time?
        private var latest: Time?

        init(
            after: String, report: @escaping (UUID, Int, Data) -> Void,
            read: @escaping @MainActor (Time) async -> (UUID, Int, Data)?
        ) {
            self.after = after
            self.report = report
            self.read = read
        }

        func discard() {
            task?.cancel()
            task = nil
            deadline = nil
            latest = nil
        }

        func offer(_ time: Time) {
            guard pending, latest.map({ time > $0 }) ?? true else { return }
            latest = time
            guard task == nil else { return }
            let due = deadline ?? time + SkydiveLiveFrames.sampleInterval * 2
            deadline = due
            task = Task(priority: .utility) { [weak self] in
                do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
                guard let self, !Task.isCancelled else { return }
                while let selected = latest {
                    let sample = await read(selected)
                    guard !Task.isCancelled else { return }
                    // A newer candidate can arrive while AX verifies the crop.
                    // Only that candidate may now be checked and reported.
                    guard selected == latest else { continue }
                    task = nil
                    if let (context, captured, png) = sample, let report {
                        self.report = nil
                        report(context, captured, png)
                    }
                    return
                }
            }
        }
    }

    /// Arm only after the helper has received the original image. A one-shot
    /// update carries pixels, never a new frame ID or authority to move the pointer.
    package func observeScene(after id: String, report: @escaping (UUID, Int, Data) -> Void) {
        guard commandActive, preparePreviews, published?.id == id, lastPreview?.id == id, scene?.after != id
        else { return }
        scene = SceneObservation(after: id, report: report) { [weak self] time in
            await self?.sceneSample(after: id, at: time)
        }
        scheduleScene()
    }

    private func stopScene() {
        scene?.discard()
        scene = nil
    }

    private func scheduleScene() {
        guard let scene, scene.pending, let prepared, let published, published.id == scene.after
        else { return }
        guard prepared.scenePNG(after: published, motionSince: change?.motionSinceFrameID) != nil else {
            scene.discard()
            return
        }
        scene.offer(prepared.capturedAt)
    }

    private func sceneSample(after: String, at time: ContinuousClock.Instant) async -> (UUID, Int, Data)? {
        guard !Task.isCancelled, !IsSecureEventInputEnabled() else { return nil }
        // A quiet heartbeat settles a transition without emitting a new frame.
        if let frame = frames.latest(), frame.capturedAt == time, frame.transitioning {
            let settled = time + SkydiveLiveFrames.sampleInterval * 2
            do { try await Task.sleep(until: settled, clock: .continuous) } catch { return nil }
        }
        guard !Task.isCancelled, scene?.after == after, prepared?.capturedAt == time,
            let (sample, frame, _) = await authorizedPreview(origin: nil), !Task.isCancelled,
            let reference = published, reference.id == after, !IsSecureEventInputEnabled(),
            frame.capturedAt == time, !frame.transitioning, current?.id == sample.context,
            CGPreflightScreenCaptureAccess(), SkydiveLiveFrames.isFront(sample.scope.window),
            let png = sample.scenePNG(after: reference, motionSince: change?.motionSinceFrameID)
        else { return nil }
        return (sample.context, frame.capturedUptimeMS, png)
    }

    private func authorizedPreview(origin: PreviewOrigin?) async
        -> (PreparedFrame, SkydiveLiveFrames.Frame, SkydiveFrameChange)?
    {
        let command = commandRevision
        let id = contextID
        guard commandActive, preparePreviews, let focus, !focus.secure,
            let prepared, let frame = frames.latest(), frame.pid == focus.pid,
            prepared.matches(frame, context: id, scope: prepared.scope),
            SkydiveLiveFrames.Read.usable(frame, in: prepared.scope.window, since: max(invalidatedAt, contextSince)),
            AXIsProcessTrusted(), let measured = prepared.baseline
        else { return nil }
        let window = prepared.scope.window
        if let origin {
            guard origin.id == id, origin.title == focus.title, origin.window == window else { return nil }
            switch prepared.scope {
            case .document(let area): guard origin.area == area else { return nil }
            case .native: guard origin.area == nil else { return nil }
            }
        }
        switch prepared.scope {
        case .document(let area):
            guard let anchor = focus.anchor,
                await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == area
            else { return nil }
        case .native(let layers):
            guard shareNativeWindow, await sameNativeFocus(focus),
                layers.masks != nil, SkydiveWindowOverlay.current(in: window) == layers
            else { return nil }
        }
        guard commandActive, commandRevision == command, isLatest(frame, context: id),
            self.prepared?.preview.id == prepared.preview.id, prepared.expires > .now
        else { return nil }
        return (prepared, frame, measured)
    }

    /// A view replacement can arrive in the middle of a transition. Give
    /// the stream a chance to settle before selecting a frame. The caller
    /// must still authorize the current view after the wait.
    func settleTransition() async {
        guard preparePreviews, let frame = frames.latest(), frame.transitioning else { return }
        _ = await frames.feedback(after: frame.capturedAt, for: .click)
    }

    /// This path only publishes an existing local encoding. No capture,
    /// encoder or stream waiter can delay the caller on a cache miss.
    package func readyPreview(origin: PreviewOrigin? = nil) async -> SkydiveActionPreview? {
        guard let (prepared, frame, measured) = await authorizedPreview(origin: origin),
            let image = prepared.publish(explicit: false)
        else { return nil }
        return publish(image, scope: prepared.scope, frame: frame, measured: measured, returnedAt: nil, origin: nil)
    }

    /// After a refused click, fast-changing windows often have a newer
    /// stream frame than the prepared encoding. Return that frame directly
    /// without a second capture or waiting for another display update.
    func replacementPreview(origin: PreviewOrigin) async -> SkydiveActionPreview? {
        let revision = commandRevision
        guard commandActive, preparePreviews, contextID == origin.id, !Task.isCancelled else { return nil }
        if let ready = await readyPreview(origin: origin) { return ready }
        guard commandActive, revision == commandRevision, preparePreviews, contextID == origin.id,
            let preview = await workspacePreview(since: max(invalidatedAt, contextSince), origin: origin),
            revision == commandRevision, commandActive, preparePreviews, contextID == origin.id,
            preview.context == origin.id, preview.inputContext == nil, preview.window == origin.window.id,
            !Task.isCancelled
        else { return nil }
        return preview
    }

    /// Read only the running stream. A non-nil start and no receipt prevent
    /// both one-shot captures and waiting for an update.
    func motionSample(since pressedAt: ContinuousClock.Instant, origin: PreviewOrigin) async
        -> MotionSample?
    {
        let command = commandRevision
        var signature: PublishedPreview?
        guard commandActive, preparePreviews, origin.id == contextID,
            let preview = await workspacePreview(since: pressedAt, origin: origin, sampling: { signature = $0 }),
            let signature, preview.valid, preview.context == origin.id, preview.inputContext == nil,
            signature.scope.window == origin.window, await matches(origin.id),
            commandActive, commandRevision == command, preparePreviews, !Task.isCancelled,
            SkydiveLiveFrames.isFront(origin.window), CGPreflightScreenCaptureAccess()
        else { return nil }
        return (preview, signature)
    }

    /// Reuse only a complete frame that belongs to this focus. Idle heartbeats
    /// confirm stream health but never advance the timestamp of the image.
    func workspacePreview(
        since: ContinuousClock.Instant?, returnedAt: ContinuousClock.Instant? = nil,
        origin: PreviewOrigin? = nil, sampling: ((PublishedPreview) -> Void)? = nil,
        current: () -> Bool = { true }
    ) async -> SkydiveActionPreview? {
        guard monitor != nil, visual, !Task.isCancelled, current() else { return nil }
        let command = commandRevision
        let candidate: SkydiveLiveFrames.Frame?
        var refreshed: SkydiveLiveFrames.Read?
        var located: SkydiveWorkspaceImage.Area?
        let initialFocus = contextID
        if let returnedAt, let since, returnedAt >= since {
            // Locate the original document while the stream collects the next
            // frame. This work counts against the same observation budget.
            candidate = await frames.feedback(after: returnedAt, for: origin?.feedback ?? .action) { window in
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
            let latest = frames.latest()
            // A still window may have no stream update after a focus change.
            // Refresh an explicit observation only, never a receipt for a write.
            let boundary = max(invalidatedAt, contextSince)
            if since == nil, origin == nil, preparePreviews, commandActive,
                let focus, !focus.secure, let window = SkydiveLiveFrames.front(), window.pid == focus.pid,
                focus.anchor != nil || permitsNativePreview(window),
                latest.map({ !SkydiveLiveFrames.Read.usable($0, in: window, since: boundary) }) ?? true
            {
                refreshed = await frames.read(in: window, since: boundary)
                guard contextID == initialFocus, commandActive, preparePreviews,
                    let refreshed, refreshed.frame.capturedAt > invalidatedAt
                else { return nil }
                candidate = refreshed.frame
            } else {
                candidate = latest
            }
        }
        let id = contextID
        guard command == commandRevision, current(), let frame = candidate, let focus, !focus.secure,
            frame.pid == focus.pid, origin == nil || origin?.title == focus.title,
            frame.capturedAt > (origin == nil ? max(contextSince, since ?? contextSince) : since ?? contextSince)
        else { return nil }
        async let measurement = measure(frame)
        let preview: SkydiveWorkspaceImage.Preview
        let scope: PreparedFrame.Scope
        let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
        guard AXIsProcessTrusted(), window == SkydiveLiveFrames.front() else { return nil }
        if initialFocus != id { located = nil }
        if let anchor = focus.anchor, located == nil, origin == nil || origin?.area != nil {
            located = await SkydiveWorkspaceImage.area(in: window, anchor: anchor)
        }
        if let area = located, let anchor = focus.anchor {
            guard area.window == window, origin == nil || origin?.area == area else { return nil }
            if since == nil, origin == nil { await preparation.join(frame, context: id) }
            guard
                let document = await encodeRead(
                    frame, scope: .document(area), explicit: false),
                await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == area,
                !Task.isCancelled, window == SkydiveLiveFrames.front()
            else { return nil }
            preview = document
            scope = .document(area)
        } else {
            // A document receipt can never expand its original scope to a whole window.
            guard shareNativeWindow, commandActive, focus.nativeWindowCandidate, identity?.browser == false,
                (since == nil && origin == nil)
                    || (origin?.window == window && origin?.area == nil && origin?.id == id),
                frame.capturedAt > max(invalidatedAt, contextSince),
                let layers = SkydiveWindowOverlay.current(in: window), layers.masks != nil,
                let native = await encodeRead(
                    frame, scope: .native(layers), explicit: false),
                await sameNativeFocus(focus), shareNativeWindow, commandActive,
                SkydiveWindowOverlay.current(in: window) == layers
            else { return nil }
            preview = native
            scope = .native(layers)
        }
        let measured = await measurement
        guard command == commandRevision, current(), contextID == id, !Task.isCancelled, visual,
            refreshed.map({ frames.current($0, nativePreview: located == nil) && frame.capturedAt > invalidatedAt })
                ?? valid(frame)
        else { return nil }
        return publish(
            preview, scope: scope, frame: frame, measured: measured, returnedAt: returnedAt, origin: origin,
            sampling: sampling)
    }

    private func publish(
        _ preview: SkydiveWorkspaceImage.Preview, scope: PreparedFrame.Scope,
        frame: SkydiveLiveFrames.Frame, measured: SkydiveFrameChange?,
        returnedAt: ContinuousClock.Instant?, origin: PreviewOrigin?, sampling: ((PublishedPreview) -> Void)? = nil
    ) -> SkydiveActionPreview {
        let id = contextID
        let previous = bind(preview, scope: scope, to: frame, measured: measured, sampling: sampling)
        let inputContext = origin?.id == id ? nil : origin?.id
        let bounds = preview.bounds
        let transitioning = returnedAt != nil && origin?.feedback.waitsForChange == true && frame.transitioning
        var result = SkydiveActionPreview(
            png: preview.png, context: id, window: frame.windowID,
            bounds: [bounds.minX, bounds.minY, bounds.width, bounds.height], frameID: preview.id,
            pixelBounds: preview.pixels,
            captureOffsetMS: returnedAt.map { Int(floor((frame.capturedAt - $0) / .milliseconds(1))) },
            inputContext: inputContext,
            unchangedAfterReturn: returnedAt.flatMap { frames.unchanged(frame, after: $0) ? true : nil },
            stableSinceFrameID: !transitioning && inputContext == nil && previous?.difference.stable == true
                ? previous?.id : nil,
            changedSinceFrameID: inputContext == nil && previous?.difference.bounds != nil ? previous?.id : nil,
            capturedUptimeMS: frame.capturedUptimeMS)
        if transitioning { result.transitioning = true }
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
        let page = web.current
        let connected = web.connected(focus.pid)
        return SkydiveScreenContext(
            id: contextID, app: focus.app, bundle: focus.bundle,
            title: focus.title, focus: focus.focus,
            controls: sample?.controls ?? focus.controls, controlRoles: sample?.roles, controlCenters: sample?.centers,
            change: commandActive ? change : nil, appVersion: appVersion,
            isBrowser: connected ? true : identity?.browser,
            webControls: page.flatMap { $0.controls.isEmpty ? nil : $0.controls },
            webStatus: connected ? web.status : (identity?.browser == true ? "disconnected" : nil),
            knowledge: knowledge)
    }

    private func valid(_ frame: SkydiveLiveFrames.Frame) -> Bool {
        guard visual, frame.pid == focus?.pid, let fresh = frames.latest() else { return false }
        return fresh.pid == frame.pid && fresh.windowID == frame.windowID && fresh.bounds == frame.bounds
            && (fresh.capturedAt == frame.capturedAt || .now - frame.capturedAt < .milliseconds(750))
    }
}
