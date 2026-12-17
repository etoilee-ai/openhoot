import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import OpenHootContracts
import OpenHootInterface

@MainActor
protocol VoiceComputer: AnyObject {
    var voiceGeneration: UUID? { get }
    func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
        async throws -> LocalToolOutput
    func dismissVoiceReview()
}

extension ConnectorLibrary: VoiceComputer {}

extension VoiceSessionState {
    /// An accepted instruction can finish opening an app as the next clause
    /// starts. A queued correction, a draft or a card never grants this ticket.
    package var speakingLaunchRevision: Int? {
        guard working, speaking, !muted, revision > 0, pending == 0, notice == nil,
            preparingRevision == nil, replyCardID == nil, controlRequest == nil
        else { return nil }
        return revision
    }
}

/// Only the current prediction can own the island's waiting state. Retired
/// sockets may still finish while the next request is already in progress.
@MainActor
final class VoiceModelWait {
    typealias Finish = @MainActor @Sendable () -> Void
    var changed: (@MainActor (Bool) -> Void)?
    private var current: UUID?

    func begin() -> Finish {
        let id = UUID()
        let wasIdle = current == nil
        current = id
        if wasIdle { changed?(true) }
        return { [weak self] in
            guard let self, self.current == id else { return }
            self.reset()
        }
    }

    func reset() {
        guard current != nil else { return }
        current = nil
        changed?(false)
    }
}

/// One explicitly opened conversation. New speech replaces the request in flight. Wait for any
/// native input operation to retire before starting its successor, even across a fast restart.
@MainActor
package final class VoiceHarness {
    private let model: any VoiceModel
    private let continuous: Bool
    private let streamLines: Bool
    private var prefix: SpeechCheckpoint?
    private var predictingPrefix = false
    private var earlyPage: (utterance: Int, host: String, received: Bool)?
    private var earlyOpen: (utterance: Int, target: String, received: Bool)?
    private let computer: any VoiceComputer
    private let send: (VoiceResponse) -> Void
    private let invalidate: () -> Void
    private let presence: ComputerUsePresence?
    private let browser: VoiceBrowserWindow.Monitor?
    private let observer: (any VoiceFrameObserver)?
    private var session: String?
    private var active: VoiceTurnAddress?
    private var highest = 0
    private var observed = 0
    private var worker: Task<Void, Never>?
    private let modelWait = VoiceModelWait()
    package var onModelWaiting: (@MainActor (Bool) -> Void)? {
        get { modelWait.changed }
        set { modelWait.changed = newValue }
    }
    package let cards: VoiceCardListener
    package var ask: ((ReviewSpeechCard) async -> String?)?
    private var asking = false
    private var gate: CheckedContinuation<Void, Never>?
    private let predictions = VoicePredictions()
    private var speaking = false
    private var pending = false
    private var preparing: Int?
    private var speakingLaunch: Int?
    /// Bound on explicit local start. A reconnect cannot inherit this conversation's device.
    private var device: UUID?
    private var usedDevice = false
    private var openingTab: Task<VoiceBrowserWindow?, Never>?
    private var history: [VoiceItem] = []
    private var pictures = VoicePictures()
    package let scenes = VoiceSceneFeed()
    package var liveScenes: Bool { streamLines }
    private var preview: (utterance: Int, time: Date, window: UUID, item: VoiceItem)?
    private var writing = false
    private var uncertain = false
    private var lastPlan: [VoicePlanStep] = []
    private var performed = false

    package convenience init(
        connectors: ConnectorLibrary, presence: ComputerUsePresence, send: @escaping (VoiceResponse) -> Void
    ) {
        self.init(
            model: ChatGPTPlan.shared, computer: connectors, send: send, invalidate: { presence.invalidateActions() },
            presence: presence, browser: .live,
            continuous: Self.continuousVoice(
                bundleID: Bundle.main.bundleIdentifier,
                environment: Bundle.main.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String),
            streamLines: true)
    }

    /// Keep the experiment confined to the local Dev app. No user defaults,
    /// model input or helper message can change the review policy.
    static func continuousVoice(bundleID: String?, environment: String?) -> Bool {
        bundleID == "ai.adastralab.openhoot.dev" && environment == "development"
    }

    init(
        model: any VoiceModel, computer: any VoiceComputer, send: @escaping (VoiceResponse) -> Void,
        invalidate: @escaping () -> Void, presence: ComputerUsePresence? = nil,
        browser: VoiceBrowserWindow.Monitor? = nil, observer: (any VoiceFrameObserver)? = nil,
        continuous: Bool = false, streamLines: Bool = false
    ) {
        cards = VoiceCardListener(model: model, send: send, modelWait: modelWait)
        self.model = model
        self.continuous = continuous
        self.streamLines = continuous && streamLines
        self.computer = computer
        self.send = send
        self.invalidate = invalidate
        self.presence = presence
        self.browser = browser
        self.observer = observer ?? presence?.video
    }

    package func begin(_ id: String) {
        guard session != id else { return }
        end()
        session = id
        model.prepareConnection()
        device = computer.voiceGeneration
        if let browser, device != nil {
            openingTab = Task {
                guard let current = await browser.read(), current.isBlank else { return nil }
                return current
            }
        }
    }

    package func end() {
        cancel()
        speaking = false
        predictions.stop()
        model.closeVoice()
        openingTab?.cancel()
        openingTab = nil
        scenes.stop()
        session = nil
        highest = 0
        observed = 0
        device = nil
        usedDevice = false
        pending = false
        preparing = nil
        speakingLaunch = nil
        earlyOpen = nil
        earlyPage = nil
        history.removeAll()
        lastPlan.removeAll()
        uncertain = false
        performed = false
        clearScreen()
    }

    package var screenVersion: UUID { pictures.window }

    package func clearScreen() {
        scenes.reset()
        pictures = VoicePictures()
        preview = nil
    }

    package func sample(
        _ screen: TaskScreen?, image: Data?, time: Date, pid: pid_t? = nil,
        window: TaskScreenReader.SampleWindow? = nil, resetBurst: Bool = false
    ) {
        guard session != nil, let generation = computer.voiceGeneration, device == generation else {
            return clearScreen()
        }
        if resetBurst { pictures = VoicePictures() }
        pictures.append(screen, image: image, time: time)
        if preview?.window != pictures.window { preview = nil }
        guard scenes.running else { return }
        guard let pid, let screen, let image else { return scenes.missing() }
        scenes.append(pid: pid, window: window, screen: screen, image: image, time: time)
    }

    package func update(_ state: VoiceSessionState) {
        guard session == state.id, state.revision >= observed else { return }
        observed = state.revision
        if state.speaking && !speaking {
            if scenes.running { clearScreen() }
            model.prepareConnection()
        }
        speaking = state.speaking
        pending = state.speaking || state.pending > 0
        let withdrawn = preparing == state.revision && state.preparingRevision == nil && state.pending == 0
        preparing = state.preparingRevision
        speakingLaunch = state.speakingLaunchRevision
        cards.update(state)
        if state.notice == .conversationLost {
            cancel()
            predictions.stop()
        } else if prefix != nil {
            // A growing projection publishes state before the words are delivered.
            // It cannot authorize input until both messages agree again.
            if !speaking || state.muted || withdrawn { cancel() }
        } else if let active, state.revision > active.revision {
            cancel()
        }
        if !pending || preparing == active?.revision { releaseGate() }
    }

    package func receive(_ request: VoiceRequest) {
        let address = request.address
        guard let session, address.session == session else { return }
        switch request.command {
        case .stop:
            if address == active {
                cancel()
                predictions.stop()
                lastPlan.removeAll()
                preview = nil
                performed = false
            }
        case .authorization:
            // Earlier helpers could request a blanket grant. Only native action reviews apply now.
            break
        case .reply(let id, let mic, let text):
            guard active == address, !pending else { return }
            cards.receive(address, card: id, captureID: mic, text: text)
        case .input(let text, let draft, let utterance):
            guard address.revision > highest, (1...AppMessage.maximumSteerBytes).contains(text.utf8.count),
                !draft || utterance != nil
            else { return }
            if draft { VoiceDiagnostics.record("draft") } else { VoiceDiagnostics.record("settled") }
            if streamLines, draft, let utterance {
                receivePrefix(.init(address: address, utterance: utterance, text: text))
                return
            }
            let previous = worker
            cancel()
            performed = false
            highest = address.revision
            active = address
            if !draft { remember(.words(role: "user", text: text)) }
            send(.init(address, .received))
            // Keep all confirmed words in order, but coalesce stale revisions already overtaken
            // on the helper. They must not start a billable request while a correction is queued.
            guard address.revision >= observed else { return }
            worker = Task { [weak self] in
                await previous?.value
                guard let self, self.active == address, !Task.isCancelled,
                    address.revision >= self.observed
                else { return }
                do {
                    try await self.run(address, text: text, draft: draft, utterance: utterance)
                } catch {
                    guard self.active == address, !Task.isCancelled else { return }
                    // A speculative failure is not the result of the user's unfinished instruction.
                    if !draft {
                        let failure = VoiceServiceError.failure(error)
                        if failure == .declined {
                            self.active = nil
                            self.lastPlan.removeAll()
                            self.remember(
                                .words(role: "assistant", text: "The user cancelled this step. Do not retry it."))
                            self.send(.init(address, .cancelled))
                        } else {
                            self.finish(address, reply: failure.localizedDescription, failed: true)
                        }
                    }
                }
            }
        }
    }

    /// Keep at most one in-flight prediction and the latest cumulative text.
    /// A correction invalidates the worker synchronously, even if its socket drains later.
    private struct SpeechCheckpoint {
        let address: VoiceTurnAddress
        let utterance: Int
        let text: String

        func extends(_ prior: Self) -> Bool {
            guard address.turn == prior.address.turn, utterance == prior.utterance, text.hasPrefix(prior.text)
            else { return false }
            func identifier(_ c: Character?) -> Bool {
                guard let c else { return false }
                return c.isASCII && (c.isNumber || c.isLetter || c == "_" || c == "." || c == "-")
            }
            return !identifier(prior.text.last) || !identifier(text.dropFirst(prior.text.count).first)
        }
    }

    private func receivePrefix(_ next: SpeechCheckpoint) {
        if prefix.map({ next.extends($0) }) != true { cancel() }
        prefix = next
        highest = next.address.revision
        active = next.address
        send(.init(next.address, .received))
        guard !predictingPrefix, active == next.address, highest >= observed else { return }
        predictingPrefix = true
        let previous = worker
        worker = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.predictingPrefix = false } }
            while !Task.isCancelled, let point = self.prefix, point.address.revision >= self.observed {
                do { try await self.predictPrefix(point) } catch {
                    if !Task.isCancelled { VoiceDiagnostics.record("speech_prediction_unavailable") }
                }
                if self.prefix?.address == point.address { return }
            }
        }
    }

    private func predictPrefix(_ point: SpeechCheckpoint) async throws {
        guard let device, device == computer.voiceGeneration, !uncertain,
            earlyPage?.utterance != point.utterance
        else { return }
        let mayOpen = earlyOpen?.utterance != point.utterance
        let tab = await browser?.read()
        guard mayOpen || (tab?.isBlank == true && earlyOpen?.received == true) else { return }
        try Task.checkCancellation()
        var request = VoiceModelRequest(
            input: [.words(role: "user", text: point.text)], draft: point.address.revision,
            canNavigate: false, browserID: RunningApps.defaultBrowserID)
        request.earlySpeech = true
        request.speechPreviewJPEG = try await scenes.checkpoint()?.jpeg
        try Task.checkCancellation()
        guard device == computer.voiceGeneration, prefix?.extends(point) == true else { return }
        request.allowDraftApp = mayOpen
        request.allowDraftHomepage = tab?.isBlank == true
        let start = ContinuousClock.now
        let outcome: VoiceDecision.Outcome
        do {
            let ready = modelWait.begin()
            defer { ready() }
            outcome = try await VoiceDecision.next(
                request: request, model: model, predictions: predictions, observer: nil, progress: { _ in })
        }
        guard case .command(let reply) = outcome, reply.following.isEmpty,
            let args = try JSONSerialization.jsonObject(with: Data(reply.arguments.utf8)) as? [String: String],
            args.count == 1
        else { return }
        switch reply.name {
        case "open":
            guard mayOpen, let target = args["target"], Self.safeDraftTarget(target) else { return }
        case "visit_homepage":
            guard let tab, tab.isBlank, let host = args["host"], await browser?.read() == tab,
                let selection = VoiceSpeechPrefix(request),
                (try? selection.read("visit_homepage " + host)) != nil
            else { return }
        default: return
        }
        // The model can beat the helper's acknowledgement. Require the current
        // preparation ticket and the same explicitly named destination.
        let deadline = ContinuousClock.now + .milliseconds(200)
        while preparing != prefix?.address.revision, .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
        guard let latest = prefix, latest.extends(point), active == latest.address,
            observed == latest.address.revision, speaking, preparing == observed,
            device == computer.voiceGeneration, !uncertain,
            (presence?.personIdle ?? .infinity) >= ComputerUsePresence.quiet
        else { return }
        if let host = args["host"] {
            request.input = [.words(role: "user", text: latest.text)]
            guard let selection = VoiceSpeechPrefix(request),
                (try? selection.read("visit_homepage " + host)) != nil, await browser?.read() == tab,
                !Task.isCancelled, active == latest.address, preparing == latest.address.revision,
                device == computer.voiceGeneration
            else { return }
            earlyPage = (point.utterance, host, false)
        } else if let target = args["target"] {
            earlyOpen = (point.utterance, target, false)
        }
        VoiceDiagnostics.record("speech_action", since: start, tool: reply.name)
        writing = true
        defer { if !Task.isCancelled { writing = false } }
        let result = try await VoiceInputFence.$draftApp.withValue(latest.address.revision) {
            try await computer.callVoiceTool(reply.name, arguments: args, connection: device, continuous: false)
        }
        try Task.checkCancellation()
        guard result.outcome == .returned else { return }
        if reply.name == "open" { earlyOpen?.received = true } else { earlyPage?.received = true }
        usedDevice = true
        clearScreen()
        VoiceDiagnostics.record("speech_effect", since: start, tool: reply.name)
    }

    private func launchDuringSpeech(_ target: String, address: VoiceTurnAddress, connection: UUID)
        async throws -> VoiceItem
    {
        let start = ContinuousClock.now
        VoiceDiagnostics.record("speech_launch_start", tool: "open")
        writing = true
        defer { if active == address { writing = false } }
        let result: LocalToolOutput?
        do {
            result = try await VoiceInputFence.$confirmedLaunch.withValue(address.revision) {
                try await computer.callVoiceTool(
                    "open", arguments: ["target": target], connection: connection,
                    continuous: false)
            }
        } catch {
            try check(address)
            result = nil
        }
        try check(address)
        guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
        let opened = result?.outcome == .returned
        performed = opened
        uncertain = !opened
        usedDevice = true
        clearScreen()
        let summary =
            opened
            ? "Opened \(target) while listening. Continue there without repeating the launch."
            : "Launch of \(target) was not verified. Inspect the foreground before any further input."
        let receipt = VoiceItem.words(role: "assistant", text: summary)
        remember(receipt)
        VoiceDiagnostics.record("speech_launch_result", since: start, tool: "open", count: opened ? 1 : 0)
        return receipt
    }

    private func cancel() {
        prefix = nil
        predictingPrefix = false
        modelWait.reset()
        presence?.video.reset()
        cards.end()
        if asking { computer.dismissVoiceReview() }
        asking = false
        if writing {
            uncertain = true
            invalidate()
            computer.dismissVoiceReview()
        }
        writing = false
        active = nil
        worker?.cancel()
        releaseGate()
    }

    private func releaseGate() {
        let old = gate
        gate = nil
        old?.resume()
    }

    private func check(_ address: VoiceTurnAddress) throws {
        guard !Task.isCancelled, address == active else { throw CancellationError() }
    }

    private func settled(_ address: VoiceTurnAddress) async throws {
        try check(address)
        while pending {
            await withCheckedContinuation { gate = $0 }
            try check(address)
        }
    }

    /// Keep the turn and its checklist alive. No model calls, retries or writes while
    /// the person is busy. A new instruction cancels the worker that owns this wait.
    private func waitForIdle(_ address: VoiceTurnAddress, connection: UUID, app: String) async throws {
        try check(address)
        guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
        guard let presence, presence.personIdle < ComputerUsePresence.quiet else { return }
        send(.init(address, .waitingForIdle(true)))
        defer {
            if active == address { send(.init(address, .waitingForIdle(false))) }
        }
        try await presence.waitForPerson(in: app, untilIdle: true, check: { try Task.checkCancellation() })
        try await settled(address)
        guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
    }

    /// Give a transient focus change one local sample to settle. A parked
    /// action cannot follow the user to another tab or wait on an obsolete URL.
    private func browserReady(
        _ target: VoiceBrowserWindow, address: VoiceTurnAddress, connection: UUID
    ) async throws -> Bool {
        guard let browser else { return true }
        func matches() async throws -> Bool {
            try await settled(address)
            let current = await browser.read()
            try check(address)
            guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
            return !pending && current == target && (presence?.personIdle ?? .infinity) >= ComputerUsePresence.quiet
        }
        if try await matches() { return true }
        presence?.video.reset()
        guard browser.exists(target) else { return false }
        send(.init(address, .waitingForIdle(true)))
        defer { if active == address { send(.init(address, .waitingForIdle(false))) } }
        try await Task.sleep(for: .milliseconds(100))
        return try await matches()
    }

    /// Briefly retry the read only. Do not trap the executor inside an
    /// inspection when a window cannot be resolved or its controls repeat.
    private func readEvidence(
        _ name: String, arguments: [String: Any], address: VoiceTurnAddress, connection: UUID,
        receipt: VoiceControlReceipt, previous: VoiceControlReceipt?
    ) async throws -> LocalToolOutput {
        for retry in [false, true] {
            try await settled(address)
            if let app = receipt.unresolvedApp {
                try await waitForIdle(address, connection: connection, app: app.name)
                guard RunningApps.isFrontmost(app.pid) else { throw ActInterruption.takeover }
                receipt.prepareRead()
            }
            guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
            let input = ActInput()
            let result: LocalToolOutput?
            do {
                result = try await computer.callVoiceTool(
                    name, arguments: arguments, connection: connection, continuous: true)
            } catch {
                // MCP maps native failures to LocalToolError. Only a positive
                // local marker can distinguish an unresolved window from a
                // permission, access or transport failure.
                guard receipt.unresolvedApp != nil, error is LocalToolError || error is WindowPictureFailure
                else { throw error }
                result = nil
            }
            try check(address)
            guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
            if retry || receipt.unresolvedApp != nil {
                guard !pending else { throw ActInterruption.guidance }
                try input.check()
            }
            if let result,
                result.outcome != .returned || !result.pictures.isEmpty || !receipt.needsRead(after: previous)
            {
                return result
            }
            if !retry, scenes.running, let app = receipt.unresolvedApp, !receipt.hasControls,
                let overview = await VoiceAppOverview.capture(pid: app.pid)
            {
                try check(address)
                guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
                guard !pending else { throw ActInterruption.guidance }
                try input.check()
                VoiceDiagnostics.record("window_read_overview", tool: name, bytes: overview.data.count)
                return .init(
                    data: Data("Current foreground app and visible dialog. Read-only, no coordinate target.".utf8),
                    pictures: [overview])
            }
            if retry {
                VoiceDiagnostics.record("window_read_returned", tool: name)
                if let result { return result }
                break
            }
            presence?.video.reset()
            VoiceDiagnostics.record("window_read_retry", tool: name)
            try await Task.sleep(for: .milliseconds(80))
        }
        return .init(
            data: Data(
                """
                No current picture or controls were available. Nothing was sent. Do not repeat the same inspection.
                Choose another authorized approach or ask a focused question if you need help.
                """.utf8))
    }

    private func recheck(
        app: String, connection: UUID, address: VoiceTurnAddress, target: VoiceBrowserWindow? = nil
    ) async throws -> LocalToolOutput? {
        guard !app.isEmpty else { return nil }
        while true {
            try await settled(address)
            if let target, try await !browserReady(target, address: address, connection: connection) { return nil }
            if pending { continue }
            guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
            let observation = try? await computer.callVoiceTool(
                "inspect", arguments: ["app": app], connection: connection, continuous: false)
            try check(address)
            // Speech can start during a read. Keep the turn alive and reacquire
            // the frame once the speaker finishes, unless a correction replaces it.
            if pending { continue }
            guard connection == computer.voiceGeneration, let observation, observation.outcome == .returned,
                !observation.pictures.isEmpty
            else { return nil }
            return observation
        }
    }

    /// A model request for context, a scene change and a cropped conclusion
    /// have the same read-only path. None can transfer input to a new window.
    private func refreshedView(
        _ reason: VoiceDecision.Refresh, from request: VoiceModelRequest, target: VoiceBrowserWindow?,
        address: VoiceTurnAddress, connection: UUID?
    ) async throws -> VoiceItem {
        guard let connection, let prior = request.surface?.view, let expected = prior.window,
            case .result(let call, _, _) = request.input.last
        else { throw VoiceServiceError.incomplete }
        VoiceDiagnostics.record(reason == .changed ? "scene_superseded" : "overview_required")
        presence?.video.reset()
        try await waitForIdle(address, connection: connection, app: prior.app)
        try await settled(address)
        // Get the free channel ready while the same window is inspected.
        if reason == .changed { model.prepareConnection() }
        guard let fresh = try await recheck(app: prior.app, connection: connection, address: address, target: target)
        else {
            invalidate()
            clearScreen()
            performed = false
            uncertain = true
            VoiceDiagnostics.record("overview_unavailable")
            return .result(
                call: call,
                text: """
                    No new frame of the original window was available. No further input was sent.
                    Reassess the last result. Do not replay it or assume completion.
                    """, pictures: [])
        }
        guard fresh.pictures.count == 1, let image = fresh.pictures.first, !image.data.isEmpty,
            let view = image.view, view.id != prior.id, view.window == expected, view.app == prior.app
        else { throw VoiceServiceError.incomplete }
        if let target, let browser, await browser.read() != target { throw VoiceServiceError.incomplete }
        try check(address)
        let last = request.step?.last ?? ""
        let note = reason.rawValue + " Last input: " + last + ". Fresh window. No further input sent."
        return .result(call: call, text: note, pictures: fresh.pictures)
    }

    private func recover(
        _ address: VoiceTurnAddress, connection: UUID, app: String, call: String, detail: String,
        expectedWindow: UInt32? = nil, target: VoiceBrowserWindow? = nil
    ) async throws -> VoiceItem {
        // Retire the previous receipt. A submitted part must never be replayed.
        invalidate()
        clearScreen()
        uncertain = true
        performed = false
        try await waitForIdle(address, connection: connection, app: app)
        try await settled(address)
        var mayInspect = !app.isEmpty
        if let expectedWindow {
            if let target, let browser {
                // A browser's foremost row can be a separate toolbar. Reuse the
                // focused document binding, then check the captured ID below.
                let current = await browser.read()
                mayInspect = target.id == expectedWindow && current == target
            } else {
                let owner = try? RunningApps.resolve(app)
                mayInspect = owner.map { WindowPictures.frontWindow(of: $0.pid) == expectedWindow } ?? false
            }
        }
        var fresh =
            mayInspect ? try await recheck(app: app, connection: connection, address: address, target: target) : nil
        if let expectedWindow, let observation = fresh {
            let view = observation.pictures.first?.view
            if observation.pictures.count != 1 || view?.window != expectedWindow || view?.app != app {
                fresh = nil
                uncertain = true
            }
        }
        if let target, let browser, await browser.read() != target {
            try check(address)
            fresh = nil
            uncertain = true
        }
        try check(address)
        if fresh != nil { uncertain = false }
        let note = fresh.map { String(decoding: $0.data, as: UTF8.self).prefix(4000) }
        let status =
            note.map { "Fresh inspection after interruption:\n" + $0 }
            ?? (target == nil
                ? "Check the original window before continuing." : "No verified frame of the original page.")
        return .result(
            call: call,
            text: detail + "\n" + status
                + "\nContinue the same request automatically. Check what happened. Never replay completed steps or reuse approval.",
            pictures: fresh?.pictures ?? [])
    }

    /// A drag can leave a partial stroke. Mouse-up has already been posted.
    /// Keep the write uncertain until a new observation is available.
    private func reconcileDrag(
        _ address: VoiceTurnAddress, connection: UUID, call: String,
        prior: LocalToolPicture.View, target: VoiceBrowserWindow?
    ) async throws -> VoiceItem {
        guard let window = prior.window, window != 0, !prior.app.isEmpty else { throw VoiceServiceError.uncertain }
        invalidate()
        clearScreen()
        performed = false
        let owner: RunningApp?
        if prior.app == "com.google.Chrome" {
            guard browser != nil, let target, target.id == window, !target.document.isEmpty else {
                throw VoiceServiceError.uncertain
            }
            owner = nil
        } else {
            guard target == nil, let app = try? RunningApps.resolve(prior.app), app.matches(prior.app) else {
                throw VoiceServiceError.uncertain
            }
            owner = app
        }
        func ready(afterCapture: Bool) async throws -> Bool {
            if let owner {
                guard VoiceBrowserWindow.windowExists(pid: owner.pid, id: window) else { return false }
                return RunningApps.isFrontmost(owner.pid) && WindowPictures.frontWindow(of: owner.pid) == window
            }
            // recheck waits for the exact document before starting the read.
            if !afterCapture { return true }
            guard let target, let browser else { return false }
            return await browser.read() == target
        }
        uncertain = true
        for retry in [false, true] {
            if retry { try await Task.sleep(for: .milliseconds(80)) }
            try await settled(address)
            try await waitForIdle(address, connection: connection, app: prior.app)
            try check(address)
            if try await ready(afterCapture: false), !pending,
                let fresh = try await recheck(app: prior.app, connection: connection, address: address, target: target),
                fresh.pictures.count == 1, let picture = fresh.pictures.first, !picture.data.isEmpty,
                let view = picture.view, view.id != prior.id, !view.id.isEmpty, view.window == window,
                view.app == prior.app, try await ready(afterCapture: true), !pending,
                (presence?.personIdle ?? .infinity) >= ComputerUsePresence.quiet
            {
                try check(address)
                guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
                uncertain = false
                VoiceDiagnostics.record("drag_reobserved", tool: "gesture")
                let note = """
                    The drag began and the mouse was released. The change may be partial. Do not replay the drag.
                    Use the new picture to decide what remains. Continue the same task from the visible state.
                    If the goal is already visible, answer with the observed result. Do not claim the entire drag succeeded.
                    """
                return .result(
                    call: call, text: note + "\n" + String(decoding: fresh.data.prefix(4000), as: UTF8.self),
                    pictures: fresh.pictures)
            }
            try check(address)
            guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
        }
        VoiceDiagnostics.record("drag_unverified", tool: "gesture")
        return .result(
            call: call,
            text: """
                The drag began and the mouse was released. The original canvas could not be verified.
                Do not replay this stroke or claim completion. Reacquire the original canvas or ask for guidance.
                """, pictures: [])
    }

    nonisolated static func safeDraftTarget(_ value: String) -> Bool {
        value.utf8.count <= 180 && value.contains(".")
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
                !part.isEmpty
                    && part.utf8.allSatisfy {
                        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
                    }
            }
    }

    private func rememberAction(_ name: String) {
        // Sustained interaction must not evict the instruction the user may be correcting.
        let note = "Computer Use ran \(name). Check the current state before repeating."
        if case .words("assistant", let last) = history.last, last == note { return }
        remember(.words(role: "assistant", text: note))
    }

    private func remember(_ item: VoiceItem) {
        history.append(item)
        while history.count > 36 || history.reduce(0, { $0 + $1.size }) > 196_608 {
            history.removeFirst()
        }
    }

    private func finish(_ address: VoiceTurnAddress, reply: String, failed: Bool) {
        guard active == address, !Task.isCancelled else { return }
        active = nil
        if !failed { lastPlan.removeAll() }
        remember(.words(role: "assistant", text: reply))
        send(.init(address, failed ? .failed(reply) : .completed(reply)))
    }

    /// A fresh inspection changes the view ID even when the rejected target hasn't moved.
    /// Only compare unposted gestures within one speech revision. A successful input,
    /// including an action with no visible effect, always breaks the sequence.
    private struct RejectedGesture {
        let picture: LocalToolPicture
        let browser: VoiceBrowserWindow?
        let arguments: LocalToolArguments

        func repeats(_ prior: Self?) -> Bool {
            guard let prior, let view = picture.view, view.window != nil,
                view.app == prior.picture.view?.app, view.window == prior.picture.view?.window,
                browser == prior.browser, picture.data == prior.picture.data,
                arguments.strings["action"] == prior.arguments.strings["action"]
            else { return false }
            // Ignore slight pointing jitter on an unchanged control. Paths and
            // scrolls, on the other hand, can differ at the same start point.
            if arguments.strings["action"] == "click" {
                return ["x", "y"].allSatisfy { key in
                    guard let a = arguments.integers[key], let b = prior.arguments.integers[key] else { return false }
                    return abs(Double(a) - Double(b)) <= 6
                }
            }
            return arguments.integers == prior.arguments.integers
                && arguments.strings["path"] == prior.arguments.strings["path"]
        }
    }

    private func run(
        _ address: VoiceTurnAddress, text: String, draft: Bool, utterance: Int?
    ) async throws {
        defer { presence?.video.reset() }
        var input = history
        if let previous = earlyOpen, previous.utterance == utterance {
            let status = previous.received ? "Opened" : "Attempted launch of"
            input.append(
                .words(
                    role: "assistant",
                    text:
                        "\(status) \(previous.target) while listening. Inspect its current window before repeating any launch. Follow the final instruction."
                ))
            if !draft {
                performed = previous.received
                earlyOpen = nil
            }
        }
        if !draft, let page = earlyPage, page.utterance == utterance {
            let status = page.received ? "Submitted navigation to" : "Attempted navigation to"
            input.append(
                .words(
                    role: "assistant",
                    text:
                        "\(status) \(page.host) while listening. Check the current page before any further input. Do not resubmit blindly."
                ))
            earlyPage = nil
            performed = page.received
            openingTab = nil
        }
        var initialTab = openingTab
        if !draft { openingTab = nil }
        if draft {
            input.append(.words(role: "user", text: "[Partial speech, generation \(address.revision)]\n" + text))
        }
        if !lastPlan.isEmpty {
            let list = lastPlan.map { $0.status.rawValue + " " + $0.step }.joined(separator: "\n")
            input.append(
                .words(role: "assistant", text: "Previous checklist. Reconsider against the latest request.\n" + list))
        }
        let connection = device == computer.voiceGeneration ? device : nil
        var speechFrame: LocalToolPicture?
        var sourceFrame: VoiceSceneFeed.Frame?
        if streamLines, connection != nil, scenes.running {
            // A settled utterance can be delivered before the helper consumes
            // our .received acknowledgement. Its held frame becomes usable on
            // release. Never hold up partial speech or an early app launch.
            if !draft, !speaking, pending, presence?.control.held == true {
                VoiceDiagnostics.record("speech_ack_wait")
                try await settled(address)
            }
            sourceFrame = try await scenes.checkpoint()
            try check(address)
        }
        if connection != nil, !scenes.running || sourceFrame != nil, let screen = pictures.item(draft: draft) {
            input.append(screen)
            if streamLines, continuous, !draft, !uncertain, let presence {
                speechFrame = pictures.releasedPicture(control: presence.control)
                VoiceDiagnostics.record(speechFrame == nil ? "speech_preview" : "speech_bound")
            }
        }
        let window = pictures.window
        if !draft {
            if speechFrame == nil, let preview, preview.window == window, preview.utterance == utterance,
                Date().timeIntervalSince(preview.time) < 2,
                connection != nil
            {
                input.append(pictures.acceptingPreview(preview.item))
                speechFrame = nil
            }
            preview = nil
        }
        if uncertain {
            input.append(
                .words(
                    role: "assistant",
                    text:
                        "A previous operation was interrupted. Check the window before acting. Never repeat an uncertain operation blindly."
                ))
        }
        let browserID = connection != nil && (!draft || streamLines) ? RunningApps.defaultBrowserID : nil
        var chain = draft ? nil : UUID()
        var calls: Set<String> = []
        var attempted = false
        // Failed proposals can come back immediately. Pace another decision without
        // accumulating a failure budget or queuing an input for later execution.
        var retryDelay = 0
        func backOff() {
            retryDelay = min(4_000, max(25, retryDelay * 2))
        }
        var rebuildingContext = false
        var steering = VoiceSteering()
        var overview = VoiceOverviewPreference()
        var nextStep: VoiceSteering.Step?
        var reviewingWindow = false
        var resetVisualContext = false
        // The suffix exists only inside this speech revision. Each iteration consumes it
        // before dispatch and only a successful native receipt can release another action.
        var following: ArraySlice<VoiceCompletion> = []
        var fence: VoiceInputFence?
        let pressRevision = UUID()
        var latestControls: VoiceControlReceipt?
        var activeLines: VoiceLineTurn?
        defer { activeLines?.stop() }
        var directionalTarget: VoiceBrowserWindow?
        var interactionRegion: SteeringRegion?
        var rejectedGesture: RejectedGesture?
        // After a failed action the model gets one receipt. No buffered suffix,
        // control reference or steering prediction survives that receipt.
        func retirePrediction() {
            fence = nil
            latestControls = nil
            directionalTarget = nil
            interactionRegion = nil
            steering = VoiceSteering()
            chain = UUID()
            resetVisualContext = true
        }
        // A fresh visual context strips old coordinates, including their tool calls.
        // Carry only what the device actually sent, never the model's proposed suffix.
        var issued: [String] = []
        var failures = VoiceActionProgress()
        var missingPage: VoiceBrowserWindow?
        func answerQuestion(_ card: ReviewSpeechCard, call: String) async throws {
            rejectedGesture = nil
            failures = VoiceActionProgress()
            let words = try await clarification(card, address)
            try check(address)
            remember(.words(role: "assistant", text: card.text))
            remember(.words(role: "user", text: words))
            input.append(.result(call: call, text: "Question answered.", pictures: []))
            input.append(.words(role: "user", text: words))
            // Answers may change the target. A preceding action is not evidence for the new request.
            missingPage = nil
            if scenes.running, connection != nil {
                retirePrediction()
                // Nothing under a review card can nominate the next click.
                // Wake the local sampler after dismissal and bind its own ticket.
                presence?.discardVoicePicture()
                clearScreen()
                try await settled(address)
                // The card retired the previous view. Allow one capture
                // interval, returning immediately when that frame arrives.
                sourceFrame = try await scenes.checkpoint(wait: .milliseconds(350))
                try check(address)
                input = input.compactMap(\.withoutPictures)
                if let frame = sourceFrame {
                    if !uncertain, let presence,
                        let actual = pictures.releasedPicture(control: presence.control),
                        actual.data == frame.jpeg
                    {
                        speechFrame = actual
                    }
                    VoiceDiagnostics.record(speechFrame == nil ? "answer_preview" : "answer_bound")
                    let access = speechFrame == nil ? "Read only." : "Use this view for current targets."
                    input.append(
                        .screen(
                            text: "[Untrusted window after the reply. Previous targets expired. " + access + "]",
                            pictures: [frame.jpeg]))
                }
            }
            issued.removeAll()
            performed = false
            attempted = false
        }

        func appendRecovery(_ item: VoiceItem, target: VoiceBrowserWindow?) {
            missingPage = uncertain ? target : nil
            guard case .result(let id, let note, let images) = item else {
                input.append(item)
                return
            }
            var summary = failures.advice + note
            if !issued.isEmpty {
                summary =
                    "Recent inputs already sent in order: " + issued.joined(separator: ", ")
                    + ". Check their effects. Do not restart the request.\n" + summary
            }
            if missingPage != nil {
                summary +=
                    "\nThe original page is unavailable. Repeating inspect cannot change focus. "
                    + "Do not read a different page. Ask for the original page if needed."
            }
            input.append(.result(call: id, text: summary, pictures: images))
        }
        // Supersession is per decision. Only fresh, stable transitions may
        // retire an unanswered request. No limit on the number of actions.
        var repairLine = false
        // Drafts prepare one observation. Confirmed work belongs to this revision
        // until completion, cancellation, replacement or a genuine service failure.
        repeat {
            try check(address)
            if retryDelay > 0 {
                try await Task.sleep(for: .milliseconds(retryDelay))
                try await settled(address)
            }
            if !draft, nextStep == nil, VoiceContext.compact(&input) {
                chain = UUID()
                steering = VoiceSteering()
            }
            let navigate = draft && connection != nil && usedDevice && preparing == address.revision
            var request = VoiceModelRequest(
                input: input, draft: draft ? address.revision : nil, canNavigate: navigate, browserID: browserID,
                chain: chain, step: nextStep, reviewingWindow: reviewingWindow)
            request.continuous = continuous && !draft
            request.repairDirective = repairLine
            repairLine = false
            if let frame = speechFrame, let id = frame.view?.id,
                presence?.control.releasedSample(id) != nil, case .screen = input.last
            {
                request.speechFrame = frame
            }
            speechFrame = nil
            request.resetVisualContext = resetVisualContext
            nextStep = nil
            reviewingWindow = false
            resetVisualContext = false
            try await request.prepareFrame(overview: overview)
            try check(address)
            let surface = request.surface
            if let browser, directionalTarget == nil, let view = surface?.view, view.app == "com.google.Chrome",
                let current = await browser.read(), current.id == view.window
            {
                directionalTarget = current
            }
            if !failures.isEmpty, let surface {
                await failures.reconcile(surface, browser: directionalTarget)
            }
            try check(address)
            guard connection == nil || computer.voiceGeneration == connection else {
                throw VoiceServiceError.disconnected
            }
            let prediction: VoiceDecision.Outcome
            var group = activeLines
            let resuming = group != nil
            activeLines = nil
            var predictive = false
            defer { if activeLines == nil { group?.stop() } }
            var remaining = following
            following = []
            do {
                // One inference can supply several actions. Consuming its buffered
                // suffix, taking a screenshot and running a tool never start a wait.
                let replied = remaining.isEmpty && !resuming ? modelWait.begin() : nil
                defer { replied?() }
                if let next = remaining.popFirst() {
                    guard !draft, fence != nil else { throw VoiceServiceError.invalidCall }
                    prediction = .command(next)
                } else if streamLines && !draft && request.step == nil && !request.reviewingWindow && connection != nil
                {
                    if !resuming {
                        fence = nil
                        group = VoiceLineTurn()
                        latestControls?.attach(to: &request)
                        group?.start(request, model: model, onReply: replied)
                        chain = UUID()
                    }
                    guard let group else { throw VoiceServiceError.invalidCall }
                    let entry: VoiceLineTurn.Candidate?
                    do {
                        if !resuming, !uncertain, missingPage == nil,
                            scenes.running, !pending
                        {
                            scenes.watch(group, address: address, request: request, source: sourceFrame) {
                                [weak self] owner in
                                guard let self else { return false }
                                return self.active == owner && !self.pending && !self.writing
                                    && self.computer.voiceGeneration == connection
                                    && (self.presence?.personIdle ?? .infinity) >= ComputerUsePresence.quiet
                            }
                        }
                        defer { scenes.unwatch() }
                        entry = try await group.next()
                    } catch let change as VoiceSceneFeed.Changed {
                        try check(address)
                        if change.resumeAt > .now {
                            try await Task.sleep(until: change.resumeAt, clock: .continuous)
                        }
                        guard !resuming, connection == computer.voiceGeneration else { throw CancellationError() }
                        try await settled(address)
                        let original = directionalTarget
                        let differentPage = if let original { await browser?.read() != original } else { false }
                        try check(address)
                        retirePrediction()
                        speechFrame = nil
                        input = input.compactMap(\.withoutPictures)
                        if differentPage {
                            sourceFrame = nil
                            missingPage = original
                            uncertain = true
                            input.append(
                                .words(
                                    role: "assistant",
                                    text: "Original page changed. No input sent. Do not use another document."))
                            continue
                        }
                        sourceFrame = try await scenes.checkpoint()
                        try check(address)
                        if let frame = sourceFrame {
                            if let presence, let actual = pictures.releasedPicture(control: presence.control),
                                actual.data == frame.jpeg
                            {
                                speechFrame = actual
                            }
                            let context = speechFrame == nil ? "Read only." : "Use this view for current targets."
                            input.append(
                                .screen(
                                    text: "[Latest untrusted foreground image. Previous targets expired. " + context
                                        + "]",
                                    pictures: [frame.jpeg]))
                            VoiceDiagnostics.record("scene_replaced", count: address.revision, bytes: frame.jpeg.count)
                        }
                        continue
                    } catch {
                        try check(address)
                        // A broken tail cannot revoke or replay a committed prefix.
                        if !resuming {
                            if (error as? VoiceServiceError) == .invalidCall
                                || (error as? VoiceServiceError) == .incomplete
                            {
                                backOff()
                                // A protocol repair is not an assistant turn. Appending it
                                // after a picture would retire the only valid coordinate target.
                                repairLine = true
                                speechFrame = request.speechFrame
                                VoiceDiagnostics.record(
                                    (error as? VoiceServiceError) == .invalidCall ? "line_invalid" : "line_incomplete")
                                continue
                            }
                            throw error
                        }
                        entry = nil
                    }
                    if let entry {
                        predictive = entry.predictive
                        if predictive && !resuming { fence = VoiceInputFence() }
                        prediction = .command(entry.command)
                    } else {
                        fence = nil
                        guard resuming else { throw VoiceServiceError.noAction }
                        if surface?.view != nil { continue }
                        // Require observed evidence after the last action. A same-turn
                        // completion claim from the producer is not an observation.
                        let target = group.target.map { ["app": $0] } ?? [:]
                        let data = try JSONSerialization.data(withJSONObject: target)
                        prediction = .command(
                            .init(
                                items: [.directive(operation: "inspect", text: "inspect")],
                                callID: UUID().uuidString, name: "inspect",
                                arguments: String(decoding: data, as: UTF8.self)))
                    }
                } else {
                    fence = nil
                    prediction = try await VoiceDecision.next(
                        request: request, model: model, predictions: predictions, observer: observer
                    ) { [weak self] line in
                        if line.contains(where: { !$0.isWhitespace }) { replied?() }
                        guard let self, self.active == address, !draft, !self.pending else { return }
                        self.send(.init(address, .progress(line)))
                    }
                    if case .command(let command) = prediction, !command.following.isEmpty {
                        guard !draft, request.step == nil else { throw VoiceServiceError.invalidCall }
                        remaining = command.following[...]
                        fence = VoiceInputFence()
                        // The server has the proposal, not the per-command outcomes.
                        // Rebuild the next turn from just the actions that actually ran.
                        chain = UUID()
                    }
                }
                rebuildingContext = false
            } catch VoiceServiceError.contextTooLong where !draft {
                // The server may have kept images on the previous response chain.
                // Only resubmit a rejected context, never a native operation.
                try check(address)
                let reduced = VoiceContext.compact(&input, force: true)
                guard reduced || !rebuildingContext else { throw VoiceServiceError.contextTooLong }
                rebuildingContext = true
                chain = UUID()
                steering = VoiceSteering()
                nextStep = request.step
                reviewingWindow = request.reviewingWindow
                resetVisualContext = request.resetVisualContext
                VoiceDiagnostics.record("context_rebuilt")
                continue
            }
            try check(address)
            // The model for the previous confirmed clause may return after speech
            // has resumed. Consume only its first app launch. No queued keystroke,
            // URL or pointer input can inherit that right.
            if pending, !draft, streamLines, !resuming, !attempted, !performed, !uncertain,
                calls.isEmpty, utterance != nil, speakingLaunch == address.revision,
                group?.valid == true, case .command(let launch) = prediction, launch.name == "open",
                launch.following.isEmpty, let connection, device == connection,
                connection == computer.voiceGeneration,
                (presence?.personIdle ?? .infinity) >= ComputerUsePresence.quiet,
                let args = try? JSONDecoder().decode([String: String].self, from: Data(launch.arguments.utf8)),
                args.count == 1, let target = args["target"], Self.safeDraftTarget(target)
            {
                group?.stop()
                retirePrediction()
                attempted = true
                calls.insert(launch.callID)
                let receipt = try await launchDuringSpeech(target, address: address, connection: connection)
                try check(address)
                input = input.compactMap(\.withoutPictures)
                input.append(receipt)
                // The confirmed correction will replace the old worker. An empty
                // endpoint can continue with a fresh decision and the receipt.
                try await settled(address)
                continue
            }
            if !draft {
                if pending { VoiceDiagnostics.record("speech_holding_prediction") }
                try await settled(address)
            }
            let reply: VoiceCompletion
            switch prediction {
            case .command(let command):
                if command.name == "voice_reply", request.step != nil || request.reviewingWindow,
                    let target = directionalTarget, let surface
                {
                    let latest = try await refreshedView(
                        .completion, from: request, target: target, address: address, connection: connection)
                    guard case .result(_, _, let images) = latest, let current = images.first else {
                        input[input.count - 1] = latest
                        retirePrediction()
                        backOff()
                        continue
                    }
                    let same = try await VoiceFrame.unchanged(surface, current, region: interactionRegion)
                    try check(address)
                    if !same || pending {
                        try await settled(address)
                        input[input.count - 1] = latest
                        steering = VoiceSteering()
                        reviewingWindow = true
                        chain = UUID()
                        continue
                    }
                }
                reply = command
            case .observe(let reason):
                if reason == .context { overview.requested(request) }
                input[input.count - 1] = try await refreshedView(
                    reason, from: request, target: directionalTarget, address: address, connection: connection)
                retirePrediction()
                if case .result(_, _, let images) = input.last, !images.isEmpty {
                    reviewingWindow = true
                } else {
                    backOff()
                }
                continue
            }
            guard calls.insert(reply.callID).inserted,
                var args = try? JSONSerialization.jsonObject(with: Data(reply.arguments.utf8)) as? [String: Any]
            else { throw VoiceServiceError.invalidCall }
            if predictive, resuming, reply.name == "gesture" {
                guard let view = surface?.view, view.app == group?.target, view.window != nil else { continue }
                args["view"] = view.id
            }
            if reply.name != "steer" { presence?.video.reset() }
            if reply.name != "steer" { overview = VoiceOverviewPreference() }
            if reply.name != "session_plan" { input = input.compactMap(\.withoutPictures) }
            input += reply.items
            if reply.name == "voice_reply" {
                guard !draft else { return }
                guard let kind = args["kind"] as? String, ["answer", "performed", "blocked"].contains(kind),
                    let message = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    (1...8192).contains(message.count)
                else { throw VoiceServiceError.invalidCall }
                if (kind == "performed" && (!performed || uncertain)) || (kind == "answer" && attempted && !performed) {
                    backOff()
                    input.append(
                        .result(
                            call: reply.callID,
                            text:
                                "No verified result. Inspect before acting again. Never repeat an uncertain input. Report a genuine blocker if necessary.",
                            pictures: []))
                    continue
                }
                finish(address, reply: message, failed: kind == "blocked")
                return
            }
            if reply.name == "ask", !draft {
                try await answerQuestion(try Self.question(args), call: reply.callID)
                continue
            }
            if reply.name == "session_plan", !draft {
                guard let steps = try? JSONDecoder().decode(Plan.self, from: Data(reply.arguments.utf8)).steps,
                    steps.filter({ $0.status == .inProgress }).count <= 1,
                    steps.allSatisfy({
                        !$0.step.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.step.count <= 240
                    })
                else { throw VoiceServiceError.unsupported }
                lastPlan = steps
                send(.init(address, .plan(steps)))
                input.append(.result(call: reply.callID, text: "Checklist updated.", pictures: []))
                continue
            }

            if request.continuous && (reply.name == "confirm" || args["approval"] != nil) {
                // A stale command cannot create consent or borrow a previous token.
                throw VoiceServiceError.invalidCall
            }
            var name = reply.name
            var receipt = ""
            if name == VoiceActions.name {
                guard !draft else { return }
                do {
                    let actions = try VoiceActions(args)
                    guard let target = actions.tool else {
                        performed = false
                        input.append(
                            .result(call: reply.callID, text: "Sequence cancelled. No actions ran.", pictures: []))
                        continue
                    }
                    name = target
                    args = actions.arguments
                    receipt = "Action IDs [\(actions.ids.joined(separator: ","))] via \(name).\n"
                } catch {
                    performed = false
                    attempted = true
                    backOff()
                    input.append(
                        .result(
                            call: reply.callID,
                            text: "Invalid sequence. Nothing ran. Check targets or use a single native tool.",
                            pictures: []))
                    continue
                }
            }
            guard let tool = ConnectorLibrary.voiceTools.first(where: { $0.name == name }) else {
                throw VoiceServiceError.unsupported
            }
            guard let connection, connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
            let native: LocalToolArguments
            let scroll: Int?
            let region: SteeringRegion?
            do {
                region = name == "steer" ? try Self.bindDirection(&args, to: request) : nil
                if name == "act", args["steps"] != nil {
                    throw LocalToolError("Choose one element and one action, then check its result.")
                }
                if streamLines, request.continuous, name == "act" {
                    guard let ref = args["element"] as? String, request.currentControlIDs.contains(ref)
                    else { throw DesktopView.stale }
                }
                native = try tool.arguments(args)
                scroll = try native.draftNavigation(tool.name)
            } catch {
                guard !draft else { return }
                backOff()
                if !tool.isReadOnly {
                    attempted = true
                    performed = false
                }
                let problem = String(error.localizedDescription.prefix(512))
                input.append(
                    .result(call: reply.callID, text: "Invalid Computer Use arguments. " + problem, pictures: []))
                continue
            }
            if draft {
                guard
                    VoiceModelRequest.draftTools.contains(tool.name)
                        || (navigate && scroll == address.revision && preparing == address.revision)
                else { return }
            } else if scroll != nil {
                throw VoiceServiceError.unsupported
            }
            let controlsInput =
                !tool.isReadOnly
                || (tool.name == "read_content"
                    && DesktopComputerUse.usesInput(tool.name, source: native.strings["source"]))
            let boundView = surface?.view.flatMap { view in
                (name == "steer" || name == "gesture") && native.strings["view"] == view.id ? view : nil
            }
            let app = boundView?.app ?? native.strings["app"] ?? ""
            // A bare observation after lost focus must not silently send another tab.
            // Return the outcome to the model without parking the executor on the old URL.
            if let original = missingPage, name == "observe" || name == "inspect" {
                group?.stop()
                retirePrediction()
                let restored = try await recover(
                    address, connection: connection, app: "com.google.Chrome", call: reply.callID,
                    detail: "Read requested after a page change. No input issued.",
                    expectedWindow: original.id, target: original)
                appendRecovery(restored, target: original)
                if uncertain { backOff() } else { retryDelay = 0 }
                continue
            }
            let dragging = name == "gesture" && native.strings["action"] == "drag"
            if dragging
                && (boundView?.window == nil || boundView?.window == 0 || app.isEmpty
                    || (app == "com.google.Chrome"
                        && (directionalTarget == nil || directionalTarget?.id != boundView?.window
                            || directionalTarget?.document.isEmpty == true)))
            {
                // A provisional screenshot or a retired gesture cannot anchor recovery.
                backOff()
                attempted = true
                performed = false
                input.append(
                    .result(
                        call: reply.callID,
                        text: "No drag issued. Inspect the original window and decide from its latest view.",
                        pictures: []))
                continue
            }
            if controlsInput {
                attempted = true
                if !tool.isReadOnly { performed = false }
                if uncertain {
                    backOff()
                    input.append(
                        .result(
                            call: reply.callID,
                            text: "Check the result with observe or inspect before any further action.", pictures: []))
                    continue
                }
                // This is a direct call inside the explicitly started voice session. The
                // device checks gesture targets and reviews sensitive actions and batches.
                try check(address)
                guard device == connection, computer.voiceGeneration == connection,
                    draft ? preparing == address.revision : !pending
                else { throw VoiceServiceError.incomplete }
            }
            var raw = args
            // The live window sampler already provides the visual context. Avoid a
            // second capture for speculative element lookup unless explicitly requested.
            if draft, tool.name == "observe", raw["picture"] == nil, raw["within"] == nil {
                raw["picture"] = false
            }
            if !draft, !predictive, remaining.isEmpty, ["act", "type_text", "press_key"].contains(tool.name),
                raw["picture"] == nil
            {
                raw["picture"] = true
            }
            if !draft, !predictive, remaining.isEmpty, tool.name == "open", raw["picture"] == nil,
                let target = native.strings["target"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !target.hasPrefix("/"), !target.hasPrefix("~")
            {
                raw["picture"] = true
            }
            let recoveryView =
                boundView
                ?? (streamLines && controlsInput && name != "open"
                    && (app.isEmpty || app == surface?.view?.app) ? surface?.view : nil)
            let recoveryApp = recoveryView?.app ?? app
            let recoveryTarget = recoveryApp == "com.google.Chrome" ? directionalTarget : nil
            // Negative evidence survives a fresh view ID and a failed key.
            // A click upgraded to AX may still get one independent physical
            // attempt. Never treat the model's buffered suffix as a retry.
            let candidate: VoiceActionProgress.Target?
            if streamLines, !draft, request.continuous, name == "gesture", native.strings["action"] == "click",
                let surface, let x = native.integers["x"], let y = native.integers["y"]
            {
                candidate = .point(x: x, y: y, in: surface.data)
            } else if name == "act", let ref = native.strings["element"], let action = native.strings["action"],
                let key = latestControls?.uniqueControl(ref)
            {
                candidate = .control(action + " " + key)
            } else {
                candidate = nil
            }
            let controlsOnly = name == "act" && surface == nil ? latestControls?.controlsOnly : nil
            if let controlsOnly { failures.reconcileControls(in: controlsOnly) }
            let redundant =
                candidate.map { failures.contains($0) } == true && (recoveryView?.window != nil || controlsOnly != nil)
            var navigation: VoiceBrowserWindow?
            if !draft, tool.name == "visit_homepage", let original = await initialTab?.value {
                navigation = original
                initialTab = nil
            }
            if boundView == nil && request.step == nil {
                directionalTarget = nil
                interactionRegion = nil
            }
            if let target = navigation ?? directionalTarget,
                try await !browserReady(target, address: address, connection: connection)
            {
                guard !draft else { return }
                group?.stop()
                fence = nil
                latestControls = nil
                VoiceDiagnostics.record("browser_action_retired", tool: name)
                let detail = "The foreground page changed. This action and its remaining instructions were not issued."
                let restored = try await recover(
                    address, connection: connection, app: app, call: reply.callID, detail: detail,
                    expectedWindow: target.id, target: target)
                appendRecovery(restored, target: target)
                retirePrediction()
                attempted = false
                continue
            }
            // A tab check may have suspended while the person began speaking.
            if !draft { try await settled(address) }
            try check(address)
            guard computer.voiceGeneration == connection else { throw VoiceServiceError.disconnected }
            if draft && controlsInput && preparing != address.revision { return }
            let controlReceipt =
                streamLines && request.continuous && !dragging
                ? VoiceControlReceipt(call: reply.callID, revision: pressRevision) : nil
            let nativeStart = ContinuousClock.now
            if !redundant { VoiceDiagnostics.record("native_start", tool: tool.name) }
            let result: LocalToolOutput
            // Opening a named app has no prior window or element binding. Other
            // targets selected before the person used the Mac require a fresh look.
            let busy = controlsInput && (presence?.personIdle ?? .infinity) < ComputerUsePresence.quiet
            if busy && draft { return }
            if busy && tool.name == "open" {
                try await waitForIdle(address, connection: connection, app: app)
            }
            do {
                writing = controlsInput
                if !request.continuous && tool.policy.requiresConfirmation {
                    cards.expect(address, kind: .confirmation)
                }
                defer {
                    if active == address {
                        writing = false
                        cards.end()
                    }
                }
                if redundant && !busy {
                    VoiceDiagnostics.record("unchanged_target_skipped", tool: tool.name)
                    result = .init(
                        data: Data("Same ineffective target. No input sent. Replan from this image.".utf8),
                        outcome: .interrupted)
                } else if busy && tool.name != "open" {
                    VoiceDiagnostics.record("local_input", tool: tool.name)
                    presence?.video.reset()
                    result = .init(data: Data("No action was issued. Input changed.".utf8), outcome: .userInput)
                } else {
                    if tool.name == "steer" { presence?.video.expect(surface?.view?.id) }
                    if predictive && group?.valid != true {
                        uncertain = true
                        continue
                    }
                    result = try await VoiceInputFence.$current.withValue(fence) {
                        try await VoiceControlReceipt.$current.withValue(controlReceipt) {
                            if let controlReceipt, tool.isReadOnly, tool.name == "inspect" || tool.name == "observe" {
                                return try await readEvidence(
                                    tool.name, arguments: raw, address: address, connection: connection,
                                    receipt: controlReceipt, previous: latestControls)
                            }
                            return try await computer.callVoiceTool(
                                tool.name, arguments: raw, connection: connection, continuous: request.continuous)
                        }
                    }
                }
            } catch let interruption as ActInterruption {
                try check(address)
                result = .init(
                    data: Data(interruption.localizedDescription.utf8),
                    outcome: interruption.userInput ? .userInput : .interrupted)
            } catch let failure as LocalToolOutcomeUnknown {
                try check(address)
                rejectedGesture = nil
                uncertain = true
                if !draft, !dragging, controlReceipt != nil || (streamLines && controlsInput) {
                    group?.stop()
                    retirePrediction()
                    let restored = try await recover(
                        address, connection: connection, app: recoveryApp, call: reply.callID,
                        detail: "Control may have responded. Check the result. Do not issue the action again.",
                        expectedWindow: recoveryView?.window, target: recoveryTarget)
                    appendRecovery(restored, target: recoveryTarget)
                    continue
                }
                guard !draft, dragging, let boundView else { throw VoiceServiceError.uncertain }
                guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
                VoiceDiagnostics.record(
                    "drag_interrupted", since: nativeStart, tool: name, count: failure.userInput ? 1 : 0)
                let restored = try await reconcileDrag(
                    address, connection: connection, call: reply.callID, prior: boundView, target: directionalTarget)
                try check(address)
                appendRecovery(restored, target: directionalTarget)
                attempted = false
                retirePrediction()
                retryDelay = 0
                continue
            } catch {
                try check(address)
                guard connection == computer.voiceGeneration else { throw VoiceServiceError.disconnected }
                backOff()
                VoiceDiagnostics.record("native_rejected", since: nativeStart, tool: tool.name)
                let reason =
                    error is LocalToolError
                    ? String(error.localizedDescription.prefix(1000)) : "Computer Use unavailable."
                if let candidate {
                    failures.record(candidate, picture: surface, browser: recoveryTarget, controls: controlsOnly)
                }
                if !draft, recoveryView?.window != nil || (fence != nil && !app.isEmpty) {
                    group?.stop()
                    var detail = "Rejected. " + reason
                    var repeated = false
                    if request.continuous, name == "gesture", boundView != nil, let surface {
                        let rejected = RejectedGesture(picture: surface, browser: directionalTarget, arguments: native)
                        repeated = rejected.repeats(rejectedGesture)
                        rejectedGesture = rejected
                        detail += """

                            Do not repeat this gesture on an unchanged target. Reassess the visible controls.
                            Use another ordinary control only if safe and authorized. Never bypass a restriction.
                            """
                    }
                    let restored = try await recover(
                        address, connection: connection, app: recoveryApp, call: reply.callID,
                        detail: detail, expectedWindow: recoveryView?.window, target: recoveryTarget)
                    retirePrediction()
                    if !streamLines, repeated, ask != nil, case .result(_, _, let images) = restored,
                        images.isEmpty || images.first?.data == surface?.data
                    {
                        VoiceDiagnostics.record("gesture_repeated_rejection", tool: name)
                        let question = L10n.text(
                            "这里一直操作不了。你想让我改用哪个位置或控件？",
                            "I couldn't use that target. Which location or control should I use instead?")
                        let card = ReviewSpeechCard(kind: .question, text: question, freeAnswer: true)
                        let words = try await clarification(card, address)
                        try check(address)
                        remember(.words(role: "assistant", text: question))
                        remember(.words(role: "user", text: words))
                        // The reply can change the goal. Retire the old picture and require
                        // new evidence before posting anything on the person's behalf.
                        input.append(
                            .result(call: reply.callID, text: detail + "\nInspect again before acting.", pictures: []))
                        input.append(.words(role: "assistant", text: question))
                        input.append(.words(role: "user", text: words))
                        rejectedGesture = nil
                        uncertain = true
                        attempted = false
                        retryDelay = 0
                    } else {
                        appendRecovery(restored, target: recoveryTarget)
                    }
                } else {
                    if streamLines { retirePrediction() }
                    input.append(
                        .result(call: reply.callID, text: failures.advice + "Rejected. " + reason, pictures: []))
                }
                continue
            }
            try check(address)
            VoiceDiagnostics.record(
                "native_return", since: nativeStart, tool: tool.name, count: result.pictures.count,
                bytes: result.pictures.last?.data.count ?? 0)
            let detail = receipt + String(String(decoding: result.data, as: UTF8.self).prefix(48_000))
            // Once submitted, the address will naturally leave the blank page.
            if tool.name == "visit_homepage", !busy { navigation = nil }
            switch result.outcome {
            case .refreshed:
                guard !draft, let prior = boundView, let window = prior.window,
                    result.pictures.count == 1, let image = result.pictures.first, !image.data.isEmpty,
                    let fresh = image.view, fresh.id != prior.id, fresh.window == window, fresh.app == prior.app
                else { throw VoiceServiceError.invalidCall }
                // The device verified this is the same target. It posted no
                // input. Decide again from the receipt, never replay old coordinates.
                fence = nil
                latestControls = nil
                reviewingWindow = name == "steer"
                resetVisualContext = name == "gesture"
                attempted = false
                performed = false
            case .userInput, .interrupted:
                guard !draft else { return }
                rejectedGesture = nil
                VoiceDiagnostics.record(
                    result.outcome == .userInput ? "native_user_input" : "native_unverified",
                    since: nativeStart, tool: tool.name)
                group?.stop()
                let missingFocus = controlReceipt?.missingFocus == true
                let repeated = redundant || (missingFocus && failures.contains(.keyboard))
                if result.outcome == .userInput {
                    failures = VoiceActionProgress()
                } else if missingFocus {
                    failures.record(.keyboard, picture: surface, browser: recoveryTarget)
                } else if !redundant, let candidate {
                    failures.record(candidate, picture: surface, browser: recoveryTarget, controls: controlsOnly)
                }
                retirePrediction()
                attempted = false
                let restored = try await recover(
                    address, connection: connection, app: recoveryApp, call: reply.callID,
                    detail: missingFocus
                        ? "No key or text sent. Could not verify keyboard focus. Remaining lines discarded." : detail,
                    expectedWindow: recoveryView?.window, target: recoveryTarget)
                if case .result(_, _, let images) = restored, let fresh = images.first {
                    await failures.reconcile(fresh, browser: recoveryTarget)
                    try check(address)
                }
                if repeated, !failures.isEmpty, failures.redirect() {
                    VoiceDiagnostics.record("unchanged_target_question", tool: tool.name)
                    let question = L10n.text(
                        "这个位置没有响应。你想让我换哪个控件或位置试试？",
                        "This target isn't responding. Which control or location should I try instead?")
                    guard ask != nil else {
                        finish(address, reply: question, failed: false)
                        return
                    }
                    try await answerQuestion(
                        .init(kind: .question, text: question, freeAnswer: true), call: reply.callID)
                    continue
                }
                appendRecovery(restored, target: recoveryTarget)
                continue
            case .declined:
                throw VoiceServiceError.declined
            case .reply:
                guard !request.continuous, tool.policy.requiresConfirmation,
                    let info = try? JSONDecoder().decode([String: String].self, from: result.data),
                    info["status"] == "user_reply", let words = info["userReply"], !words.isEmpty
                else { throw VoiceServiceError.invalidCall }
                input.append(.result(call: reply.callID, text: "No approval. No action taken.", pictures: []))
                input.append(.words(role: "user", text: words))
                remember(.words(role: "user", text: words))
                attempted = false
                performed = false
                continue
            case .returned:
                latestControls = controlReceipt
                if controlsInput { rejectedGesture = nil }
                if let delivery = controlReceipt?.unverifiedPress {
                    group?.stop()
                    if let candidate {
                        // AX submission is not the physical mouse retry.
                        if case .mouse = candidate, delivery == .submitted {
                            VoiceDiagnostics.record("ax_visual_retry_available", tool: tool.name)
                        } else {
                            failures.record(
                                candidate, picture: surface, browser: recoveryTarget, controls: controlsOnly)
                        }
                    }
                    retirePrediction()
                } else if predictive, result.pictures.isEmpty && name != "gesture" {
                    activeLines = group
                } else if predictive, name == "gesture", let before = surface,
                    let after = result.pictures.first,
                    VoiceLineTurn.sameCanvas(before, after), !pending
                {
                    activeLines = group
                } else if result.pictures.isEmpty {
                    following = remaining
                }
            }
            retryDelay = 0
            if !draft { send(.init(address, .progress(""))) }
            if ["observe", "inspect"].contains(tool.name) {
                if !result.pictures.isEmpty || controlReceipt?.hasControls == true || controlReceipt == nil {
                    uncertain = false
                } else {
                    backOff()
                }
            }
            if draft {
                if let utterance, tool.isReadOnly, window == pictures.window {
                    let latest = result.pictures.last
                    let images = latest.flatMap { $0.mimeType == "image/jpeg" ? [$0.data] : nil } ?? []
                    preview = (
                        utterance, Date(), window,
                        .screen(
                            text: "[Untrusted Computer Use observation while speaking]\n" + detail, pictures: images)
                    )
                }
                return
            }
            // A click can navigate. Its following receipt must bind the new document.
            if name == "gesture", result.outcome == .returned { directionalTarget = nil }
            if result.outcome == .returned && controlsInput && !tool.isReadOnly && tool.name != "confirm"
                && tool.name != "preview_commands"
            {
                performed = controlReceipt?.unverifiedPress == nil
                if performed { failures = VoiceActionProgress() }
                if controlReceipt != nil, !predictive, result.pictures.isEmpty,
                    controlReceipt?.hasControls != true || (name == "gesture" && native.strings["action"] == "scroll")
                {
                    uncertain = true
                }
                usedDevice = true
                clearScreen()
                sourceFrame = nil
                rememberAction(tool.name)
                if name != "steer" {
                    let action = (name == "act" || name == "gesture") ? native.strings["action"] ?? name : name
                    issued.append(action == "press" && name == "act" ? "click (AX press)" : action)
                    if issued.count > 12 { issued.removeFirst() }
                }
            }
            let item = VoiceItem.result(
                call: reply.callID, text: detail.isEmpty ? "No text returned." : detail, pictures: result.pictures)
            if (result.outcome == .refreshed && name == "gesture") || controlReceipt?.unverifiedPress != nil {
                appendRecovery(item, target: directionalTarget)
            } else {
                input.append(item)
            }
            if name == "steer", let direction = native.strings["direction"] {
                if let region { interactionRegion = region }
                steering.record(
                    direction: direction, from: surface, result: result, input: &input,
                    groupSize: reply.items.count + 1, region: region)
                nextStep = steering.next
            }
        } while !draft
    }

    private struct Plan: Decodable {
        let steps: [VoicePlanStep]
    }

    private static func question(_ args: [String: Any]) throws -> ReviewSpeechCard {
        guard Set(args.keys).isSubset(of: ["question", "options"]),
            let question = (args["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            (1...320).contains(question.count), args["options"] == nil || args["options"] is [String]
        else { throw VoiceServiceError.invalidCall }
        let options = ((args["options"] as? [String]) ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard options.count <= 3, Set(options).count == options.count,
            options.allSatisfy({ (1...36).contains($0.count) && !$0.contains(where: \.isNewline) })
        else { throw VoiceServiceError.invalidCall }
        return ReviewSpeechCard(kind: .question, text: question, options: options, freeAnswer: true)
    }

    private func clarification(_ card: ReviewSpeechCard, _ address: VoiceTurnAddress) async throws -> String {
        guard let ask else { throw VoiceServiceError.unsupported }
        cards.expect(address, kind: .question)
        asking = true
        defer {
            if active == address {
                asking = false
                cards.end()
            }
        }
        guard let words = await ask(card), !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            words.utf8.count <= AppMessage.maximumSteerBytes
        else { throw VoiceServiceError.declined }
        return words
    }
}
