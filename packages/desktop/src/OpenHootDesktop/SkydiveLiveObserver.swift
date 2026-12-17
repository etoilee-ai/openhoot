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
    package var agentActive = false
    private var clicks: Any?
    private var identityTask: Task<Void, Never>?
    private var identity: SkydiveSurfaceIdentity?
    private var windowScope = UUID()
    private var inventory: SkydiveSurfaceInventory?
    private var inventoryTask: Task<Void, Never>?
    private var menu: [SkydiveAffordance]?
    private var nextMenuScan = ContinuousClock.Instant.now
    private var demonstration: SkydiveAffordance?
    private var activeUntil = ContinuousClock.Instant.now
    private var speechPreview = false
    private var contextID = UUID()
    private var contextSince = ContinuousClock.Instant.now
    private var refresh: (() -> Void)?
    private var visual = false
    private var preparePreviews = false
    private var preparation: Task<Void, Never>?
    private var prepared: PreparedFrame?
    private var nextPreparation = ContinuousClock.Instant.now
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
        session: UUID, epoch: UInt64, visual: Bool, preparePreviews: Bool = false,
        send: @escaping (SkydiveRequest) -> Void
    ) {
        speechPreview = false
        guard monitor == nil else { return }
        self.visual = visual
        self.preparePreviews = visual && preparePreviews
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
                let info = await SkydiveFocusContext.read(includeNearby: false, learning: self?.learningEnabled == true)
                guard let self, !Task.isCancelled else { return }
                guard before == contextID else { continue }
                update(info)
                if let prepared, prepared.expires <= .now { self.prepared = nil }
                publish()
                let speaking = .now < activeUntil
                scanNearby(speaking: speaking || changed)
                if let focus, focus.menuWindow != nil { discover(focus) }
                if visual, let info = focus, info.anchor != nil, !info.secure {
                    frames.start(pid: info.pid)
                    if speechPreview { prepareFrame() }
                } else {
                    frames.stop()
                }
                if interfaceChanged { continue }
                let timer = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(speaking ? 160 : 360)) }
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

    private func scanNearby(speaking: Bool) {
        let id = contextID
        guard scanning == nil, focus?.anchor != nil,
            nearby?.due(for: id, speaking: speaking) != false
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

    private func observeClick(at point: CGPoint) {
        guard learningEnabled, !agentActive, monitor != nil,
            let pid = focus?.pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            let command = inventory?.demonstration(at: point)
        else { return }
        demonstration = command
        refresh?()
        demonstration = nil
        pause?.cancel()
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
        inventoryTask = Task(priority: .utility) { [weak self, menu] in
            let result = await SkydiveSurfaceInventory.capture(info, browser: identity.browser, menu: menu)
            guard let self, !Task.isCancelled, contextID == id else { return }
            inventoryTask = nil
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == info.pid,
                AXIsProcessTrusted(), !IsSecureEventInputEnabled()
            else { return }
            inventory = result
            if self.menu == nil, let items = result?.commands.filter({ $0.region == "menu" }), !items.isEmpty {
                self.menu = items
            }
            refresh?()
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
        frames.stop()
        activeUntil = .now
        visual = false
        preparePreviews = false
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
            if learningEnabled, let safe, let bundle = safe.bundle {
                let pid = safe.pid
                identityTask = Task(priority: .utility) { [weak self] in
                    let inspected = await SkydiveSurfaceIdentity.inspect(pid: pid, bundle: bundle)
                    guard let self, !Task.isCancelled, let focus, focus.pid == pid, let inspected else { return }
                    identity = inspected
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
        if let old = focus?.anchor, let new = safe?.anchor {
            if !CFEqual(old.window, new.window) { windowScope = UUID() }
        } else {
            windowScope = UUID()
        }
        inventoryTask?.cancel()
        inventoryTask = nil
        inventory = nil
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
            let info = await SkydiveFocusContext.read(includeNearby: false, learning: learningEnabled),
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
        preparation?.cancel()
        preparation = nil
        prepared = nil
        nextPreparation = .now
    }

    private func prepareFrame() {
        guard preparePreviews, .now >= nextPreparation, let focus, !focus.secure, let anchor = focus.anchor else {
            return
        }
        nextPreparation = .now + .milliseconds(400)
        guard let frame = frames.latest(), frame.pid == focus.pid, frame.capturedAt > contextSince,
            prepared?.capturedAt != frame.capturedAt
        else { return }
        preparation?.cancel()
        prepared = nil
        let id = contextID
        preparation = Task(priority: .utility) { [weak self] in
            let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
            guard let area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor),
                let image = await SkydiveWorkspaceImage.encode(frame, bounds: area.bounds, explicit: true),
                !Task.isCancelled, self?.contextID == id, self?.frames.latest()?.image === frame.image
            else { return }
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
            clearPreparation()
            return prepared.preview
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
        let area: SkydiveWorkspaceImage.Area
        let title: String?
    }

    package func previewOrigin(for action: SkydiveAction) async -> PreviewOrigin? {
        let id = contextID
        guard monitor != nil, visual, action.target != "desktop_snapshot", action.supportsPreview,
            let focus, !focus.secure, let anchor = focus.anchor,
            let window = SkydiveLiveFrames.front(), window.pid == focus.pid,
            let area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor),
            id == contextID, window == SkydiveLiveFrames.front()
        else { return nil }
        return PreviewOrigin(id: id, area: area, title: focus.title)
    }

    /// An explicit read needs confirmation from the stream after the document
    /// was located. A quiet stream can confirm unchanged pixels with an idle
    /// heartbeat, but cannot carry them across a change of focus.
    func screenshot(in window: SkydiveLiveFrames.Window) async -> SkydiveWorkspaceImage.Preview? {
        let id = contextID
        guard monitor != nil, visual, !Task.isCancelled, let focus, !focus.secure, focus.pid == window.pid,
            let anchor = focus.anchor, let area = await SkydiveWorkspaceImage.area(in: window, anchor: anchor),
            id == contextID, let frame = await frames.feedback(after: .now, for: .screenshot),
            id == contextID, frame.pid == window.pid, frame.windowID == window.id, frame.bounds == window.bounds,
            frame.capturedAt > contextSince,
            let image = await encodeRead(frame, area: area),
            await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == area,
            id == contextID, !Task.isCancelled, frames.latest()?.image === frame.image
        else { return nil }
        return image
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
                guard window == origin.area.window, let focus, !focus.secure, let anchor = focus.anchor,
                    window.pid == focus.pid, AXIsProcessTrusted(), window == SkydiveLiveFrames.front()
                else { return false }
                located = await SkydiveWorkspaceImage.area(in: window, anchor: anchor)
                return located == nil || located == origin.area
            }
            // A click can move focus within a document. Only a new focus
            // warrants locating the area again with the new AX anchor.
            if origin != nil, initialFocus == contextID, located == nil { return nil }
        } else {
            candidate = frames.latest()
        }
        let id = contextID
        guard let frame = candidate, let focus, !focus.secure, let anchor = focus.anchor,
            frame.pid == focus.pid, origin == nil || origin?.title == focus.title,
            frame.capturedAt > (origin == nil ? max(contextSince, since ?? contextSince) : since ?? contextSince),
            let preview = await receiptPreview(
                frame, anchor: anchor, since: since, origin: origin, located: initialFocus == id ? located : nil),
            contextID == id, !Task.isCancelled, valid(frame)
        else { return nil }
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
        // Never use a speculative frame to verify a write. A plain snapshot
        // may consume it only after a fresh AX and live-frame identity check.
        if since == nil, origin == nil, let prepared,
            prepared.preview.png.count <= SkydiveRequest.screenshotChunkBytes,
            prepared.capturedAt == frame.capturedAt,
            let area = await SkydiveWorkspaceImage.area(in: prepared.area.window, anchor: anchor),
            prepared.matches(frame, context: contextID, area: area), frames.latest()?.image === frame.image
        {
            clearPreparation()
            return prepared.preview
        }
        let window = SkydiveLiveFrames.Window(pid: frame.pid, id: frame.windowID, bounds: frame.bounds)
        guard !Task.isCancelled, AXIsProcessTrusted(), window == SkydiveLiveFrames.front() else { return nil }
        let document = if let located { located } else { await SkydiveWorkspaceImage.area(in: window, anchor: anchor) }
        guard let document, document.window == window, origin == nil || origin?.area == document,
            let result = await SkydiveWorkspaceImage.encode(frame, bounds: document.bounds),
            await SkydiveWorkspaceImage.area(in: window, anchor: anchor) == document,
            !Task.isCancelled, window == SkydiveLiveFrames.front()
        else { return nil }
        return result
    }

    private func snapshot() -> SkydiveScreenContext? {
        guard let focus else { return nil }
        let sample = nearby.flatMap { $0.fresh(for: contextID) ? $0 : nil }
        let knowledge = identity.flatMap { app -> SkydiveSurfaceInfo? in
            if focus.menuWindow != nil, !app.browser, let inventory, !inventory.commands.isEmpty {
                return SkydiveSurfaceInfo(
                    scope: app.app, name: String(focus.app.prefix(72)), page: SkydiveSurfaceInfo.menuPage,
                    revision: String((appVersion ?? "").prefix(96)), kind: .desktop, controls: inventory.commands)
            }
            return focus.location?.info(
                app: app, name: focus.app, version: appVersion ?? "", window: windowScope,
                controls: inventory?.commands ?? [], demonstration: demonstration)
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
