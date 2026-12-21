import AppKit
import Carbon.HIToolbox
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

@MainActor
final class SkydiveRuntime {
    var preparation: UUID?
    var session: UUID?
    var epoch: UInt64 = 0
    var audio: CaptureAudioSession?
    var command: UUID?
    var prefetch: UUID?
    var pendingInterruption: SkydivePresentation.Interruption?
    var live: SkydiveLiveTurn?
    var screenshotRequested = false
    var seen: Set<UUID> = []
    var action: Task<Void, Never>?
    var startup: Task<Void, Never>?
    var audioMonitor = SkydiveAudioMonitor()
    var audioWatch: Task<Void, Never>?
    var escape: Any?
    var localEscape: Any?
    let server = SkydiveDesktopServer()
    let pointer = SkydivePointerOverlay()
    var discovery: Task<Void, Never>?
    var inference: SkydiveInferenceTransport?
    var responses: SkydiveResponsesSocket?
    var sharedFrame: SkydiveActionPreview?
    var visualJob: (id: UUID, task: Task<Void, Never>)?

    func cancelVisual() {
        visualJob?.task.cancel()
        visualJob = nil
    }

    func disconnect() {
        inference?.close()
        inference = nil
        responses?.close()
        responses = nil
        sharedFrame = nil
    }

    func revoke(adopting command: UUID? = nil, pausing: UUID? = nil, continuing: UUID? = nil) {
        cancelVisual()
        sharedFrame = nil
        screenshotRequested = false
        self.command = nil
        server.live.agentActive = false
        server.live.commandActive = false
        prefetch = nil
        action?.cancel()
        pointer.endCommand()
        action = nil
        seen.removeAll()
        live = nil
        server.client.willCall = nil
        server.client.onPointer = nil
        server.resetTurn(adopting: command, pausing: pausing, continuing: continuing)
    }
}

extension AppController {
    private func observeSkydive(_ session: UUID, epoch: UInt64) {
        let state = model.skydive
        skydiveRuntime.server.live.start(
            session: session, epoch: epoch, visual: state.usesLiveWindow, preparePreviews: state.usesCodexVision,
            shareNativeWindow: state.sharesNativeWindow
        ) { [weak self] request in
            guard let self, skydiveRuntime.session == session, skydiveRuntime.epoch == epoch else { return }
            client.send(.skydive(request))
            if skydiveRuntime.command != nil, case .context(_, _, let surface) = request {
                skydiveRuntime.live?.updateBrowser(surface)
            }
            if state.sharesWindowLabels, skydiveRuntime.command == nil, case .context(_, _, let surface?) = request {
                skydiveRuntime.server.primeAccessibility(for: surface)
            }
        }
    }

    func updateSkydiveVision() {
        let runtime = skydiveRuntime
        guard let session = runtime.session else { return }
        // Invalidate any pending image transfer before notifying the helper.
        if runtime.screenshotRequested {
            runtime.pointer.hide()
            model.skydive.interrupt(.vision)
            runtime.revoke()
            model.skydive.resetStatus()
            model.skydive.phase = .listening
            model.skydive.showResult(SkydivePresentation.Interruption.vision.message)
        }
        client.send(.skydive(.vision(session, screenshots: model.skydive.screenshotsEnabled)))
        runtime.server.live.stop()
        client.send(.skydive(.context(session, epoch: runtime.epoch, value: nil)))
        if model.skydive.phase != .preparing { observeSkydive(session, epoch: runtime.epoch) }
    }

    func prepareSkydive() {
        let settings = model.skydive
        guard settings.enabled, coreConnected, coreProcess != nil, !settings.active else { return }
        let router = model.skydive.usesOpenRouter
        if !router { ChatGPTPlan.shared.loadIfNeeded() }
        let id = UUID()
        skydiveRuntime.preparation = id
        settings.codexReady = nil
        settings.codexIssue = nil
        let runtime = skydiveRuntime
        runtime.discovery?.cancel()
        runtime.discovery = Task { [weak self] in
            guard let self else { return }
            do {
                let catalog = try await runtime.server.discover()
                guard runtime.preparation == id, runtime.session == nil, !Task.isCancelled else { return }
                if !router { await ChatGPTPlan.shared.restored() }
                guard runtime.preparation == id, runtime.session == nil, !Task.isCancelled else { return }
                guard router || (ChatGPTPlan.shared.isConnected && ChatGPTPlan.shared.supports(settings.codexSelection))
                else {
                    settings.codexIssue = ChatGPTPlan.shared.isConnected ? .model : .signIn
                    settings.codexReady = false
                    return
                }
                client.send(.skydive(settings.prepareRequest(id, catalog: catalog)))
            } catch {
                if runtime.preparation == id, !Task.isCancelled {
                    model.inform(AppText("无法连接 agent-desktop MCP", "Cannot connect to agent-desktop MCP."))
                }
            }
        }
    }

    func toggleSkydive() {
        let state = model.skydive
        let runtime = skydiveRuntime
        if state.active { return stopSkydive() }
        guard state.enabled, !mainWindow.showsOnboarding else { return }
        guard coreConnected, coreProcess != nil, model.core.supportsSkydive == true else {
            model.inform(AppText("本机核心尚未就绪", "The local helper isn’t ready."))
            return
        }
        guard !capturing, captureAudio == nil, practiceAudio == nil, !model.core.isCapturing else {
            model.inform(AppText("请先结束当前语音输入", "Finish the current recording first."))
            return
        }
        guard speechModels.skydiveSpeechAvailable else {
            menuSkydiveSettings()
            model.inform(AppText("请先准备 Qwen3-ASR 1.7B 语音模型", "Set up Qwen3-ASR 1.7B to start listening."))
            return
        }
        let plan = ChatGPTPlan.shared
        let router = model.skydive.usesOpenRouter
        if !router { plan.loadIfNeeded() }
        shortcutGesture.cancelPending()
        let session = UUID()
        runtime.session = session
        runtime.epoch = 0
        state.beginSession(session)
        updateSpokenReplyConnection()
        let audio = microphone.capture(frameDuration: .skydive)
        runtime.audio = audio
        runtime.startup = Task { [weak self] in
            guard let self else { return }
            if router {
                do { try await SkydiveInferenceTransport.prepareOpenRouter() } catch {
                    guard runtime.session == session, !Task.isCancelled else { return }
                    stopSkydive()
                    state.codexIssue = error as? SkydiveCodexIssue ?? .connection
                    model.inform(state.codexProblem)
                    return
                }
            } else {
                await plan.restored()
            }
            guard runtime.session == session, !Task.isCancelled else { return }
            guard router || (plan.isConnected && plan.supports(state.codexSelection)) else {
                stopSkydive()
                state.codexIssue = plan.isConnected ? .model : .signIn
                menuSkydiveSettings()
                model.inform(
                    plan.isConnected
                        ? AppText("请检查模型和推理设置", "Check the model and reasoning settings.")
                        : AppText("请先连接 ChatGPT", "Connect ChatGPT to start listening."))
                return
            }
            let allowed = await audio.authorize()
            guard runtime.session == session, !Task.isCancelled else { return }
            guard allowed, audio.isCurrent else {
                stopSkydive()
                model.inform(AppText("麦克风不可用，请检查权限", "Check microphone access."))
                return
            }
            let catalog: Data
            do {
                catalog = try await runtime.server.discover()
                guard runtime.session == session, !Task.isCancelled else { return }
            } catch {
                guard runtime.session == session else { return }
                stopSkydive()
                model.inform(AppText("无法连接 agent-desktop MCP", "Cannot connect to agent-desktop MCP."))
                return
            }
            guard router || (plan.isConnected && plan.supports(state.codexSelection)) else { return stopSkydive() }
            runtime.server.live.learningEnabled = true
            runtime.inference = SkydiveInferenceTransport(selection: state.codexSelection, useOpenRouter: router)
            plan.onDisconnect = { [weak self] in
                guard !router, let self, skydiveRuntime.session == session else { return }
                stopSkydive()
                model.inform(AppText("ChatGPT 连接已断开", "ChatGPT disconnected."))
            }
            if !router, state.usesLiveWindow, state.usesCodexVision {
                runtime.responses = SkydiveResponsesSocket()
                runtime.responses?.prepare(model: state.codexSelection.model)
            }
            client.send(
                .skydive(
                    state.startRequest(
                        session, catalog: catalog, directVisionEnabled: runtime.responses != nil)))
            do {
                try listenSkydive(audio, session: session)
                try await Task.sleep(for: .seconds(30))
                if runtime.session == session, state.phase == .preparing {
                    stopSkydive()
                    model.inform(AppText("Skydive 准备超时", "Skydive startup timed out."))
                }
            } catch is CancellationError {
            } catch {
                stopSkydive()
                model.inform(AppText("麦克风启动失败", "Couldn’t start the microphone."))
            }
        }
        let escape: @MainActor (NSEvent) -> Bool = { [weak self] event in
            guard let self, skydiveRuntime.session == session,
                model.skydive.canCancel || model.skydive.speaking != nil
            else { return false }
            if let raw = event.cgEvent, let pid = Int32(exactly: raw.getIntegerValueField(.eventSourceUnixProcessID)),
                skydiveRuntime.server.client.generatedEscape(
                    sourcePID: pid, tag: raw.getIntegerValueField(.eventSourceUserData))
            {
                return false
            }
            cancelSkydiveCommand(.escape)
            return true
        }
        runtime.escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape), !event.isARepeat { _ = MainActor.assumeIsolated { escape(event) } }
        }
        runtime.localEscape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == UInt16(kVK_Escape), !event.isARepeat else { return event }
            return MainActor.assumeIsolated { escape(event) } ? nil : event
        }
    }

    private func listenSkydive(_ audio: CaptureAudioSession, session: UUID) throws(AudioSourceError) {
        let epoch = skydiveRuntime.epoch
        try audio.listen(
            meter: meter,
            onFrame: { [weak self] frame in
                guard let self, skydiveRuntime.session == session, skydiveRuntime.epoch == epoch else { return }
                skydiveRuntime.audioMonitor.captured(level: frame.level)
                if frame.level > 0.24 { skydiveRuntime.server.live.heard() }
                client.send(.skydive(.audio(session, epoch: epoch, pcm: frame.bytes)))
            },
            onFailure: { [weak self] problem in
                guard let self, skydiveRuntime.session == session, skydiveRuntime.epoch == epoch else { return }
                stopSkydive()
                model.inform(problem.message)
            })
        if skydiveRuntime.session == session { model.skydive.microphoneActive = audio.running }
    }

    private func watchSkydiveAudio(_ id: UUID) {
        let runtime = skydiveRuntime
        guard runtime.audioWatch == nil else { return }
        runtime.audioMonitor = SkydiveAudioMonitor()
        runtime.audioWatch = Task { [weak self, weak runtime] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let runtime, runtime.session == id, !Task.isCancelled else { return }
                let action = runtime.audioMonitor.check()
                guard action != .none else { continue }
                guard action != .stop, runtime.audio?.isCurrent == true else {
                    stopSkydive()
                    model.inform(AppText("语音输入已中断，监听已停止", "Audio stalled. Listening stopped."))
                    return
                }
                model.skydive.restoringSpeech = true
                if action == .noTranscript { model.skydive.missingTranscript() }
                // Cancel is idempotent for the same epoch. Never advance it on a missing acknowledgement.
                if runtime.pendingInterruption != nil {
                    client.send(.skydive(.cancel(id, epoch: runtime.epoch)))
                }
                client.send(.skydive(.restartSpeech(id, epoch: runtime.epoch)))
                if action == .restartInput {
                    let audio = microphone.capture(frameDuration: .skydive)
                    runtime.audio = audio
                    do { try listenSkydive(audio, session: id) } catch {
                        stopSkydive()
                        model.inform(AppText("麦克风恢复失败", "Couldn’t restart the microphone."))
                        return
                    }
                }
            }
        }
    }

    func stopSkydive() {
        let runtime = skydiveRuntime
        let session = runtime.session
        runtime.session = nil
        ChatGPTPlan.shared.onDisconnect = nil
        runtime.disconnect()
        runtime.server.live.learningEnabled = false
        runtime.pendingInterruption = nil
        runtime.pointer.hide()
        runtime.discovery?.cancel()
        runtime.discovery = nil
        runtime.server.close()
        runtime.preparation = nil
        runtime.audio?.stop()
        runtime.audio = nil
        runtime.startup?.cancel()
        runtime.startup = nil
        runtime.audioWatch?.cancel()
        runtime.audioWatch = nil
        runtime.revoke()
        if let escape = runtime.escape { NSEvent.removeMonitor(escape) }
        if let escape = runtime.localEscape { NSEvent.removeMonitor(escape) }
        runtime.escape = nil
        runtime.localEscape = nil
        model.skydive.phase = .off
        model.skydive.codexReady = nil
        if let session { client.send(.skydive(.stop(session))) }
        if coreConnected { client.send(.skydive(.release)) }
        updateSpokenReplyConnection()
    }

    func cancelSkydiveCommand(_ reason: SkydivePresentation.Interruption = .control) {
        let runtime = skydiveRuntime
        guard let id = runtime.session, let audio = runtime.audio, audio.running else { return }
        model.skydive.interrupt(reason)
        runtime.pendingInterruption = reason
        runtime.pointer.hide()
        runtime.server.cancelInteraction()
        runtime.revoke()
        model.skydive.resetStatus()
        // Keep Live Chat visible. Report recovery until the helper actually
        // consumes the new microphone stream, not merely when the model loads.
        model.skydive.restoringSpeech = true
        model.skydive.phase = .listening
        runtime.audioMonitor = SkydiveAudioMonitor(afterInterruption: true)
        runtime.inference?.close()
        runtime.inference = SkydiveInferenceTransport(
            selection: model.skydive.codexSelection, useOpenRouter: model.skydive.usesOpenRouter)
        runtime.epoch &+= 1
        client.send(.skydive(.cancel(id, epoch: runtime.epoch)))
        do { try listenSkydive(audio, session: id) } catch {
            stopSkydive()
            model.inform(AppText("麦克风恢复失败", "Couldn’t restart the microphone."))
        }
    }

    private func performSkydive(_ action: SkydiveAction, session id: UUID, turn: UUID, call: UUID) {
        let state = model.skydive
        let runtime = skydiveRuntime
        guard let live = runtime.live, runtime.action == nil, runtime.seen.insert(call).inserted else { return }
        runtime.sharedFrame = nil
        let operation = action.target
        runtime.server.live.agentActive = true
        live.begin(action)
        state.showAction(action, call: call)
        var observedControl: SkydiveAffordance?
        runtime.server.client.onPointer = { [weak runtime] event in
            guard let runtime, runtime.session == id, runtime.command == turn,
                state.activeCall == call
            else { return }
            if event.endsHold {
                runtime.pointer.show(event)
                return
            }
            guard !Task.isCancelled else { return }
            if operation == "desktop_mouse_click", event.kind == .click, event.clickCount == 1,
                let point = event.point, observedControl == nil
            {
                observedControl = runtime.server.live.observedClick(at: point)
            }
            state.showPointerAction(event.kind)
            // Secure AX fields clear the live context. Mask explicit key taps there, too.
            if event.kind == .key, !event.held, runtime.server.live.current == nil || IsSecureEventInputEnabled() {
                runtime.pointer.show(.init(.key))
            } else {
                runtime.pointer.show(event)
            }
        }
        var actionPreview: SkydiveActionPreview?
        var observerRead = false
        let finish: @MainActor (SkydiveOutcome) -> Void = { [weak self, weak runtime] outcome in
            guard let self, let runtime, runtime.session == id, runtime.command == turn, !Task.isCancelled else {
                return
            }
            runtime.action = nil
            runtime.server.live.agentActive = false
            runtime.server.client.onPointer = nil
            runtime.server.client.willCall = nil
            // A screenshot's final chunk may already have started the next model step.
            guard state.activeCall == call else { return }
            if runtime.responses != nil { runtime.sharedFrame = actionPreview }
            let receipt = live.completeAction(outcome, observerRead: observerRead)
            state.endCall(call, nativeTool: live.activeNativeTool, receipt: receipt)
            if !runtime.server.client.nativePointerVisible {
                switch outcome {
                case .blocked, .uncertain: runtime.pointer.show(.init(.failure))
                case .delivered, .focusOnly, .partialInput, .retryableObservation: runtime.pointer.show(.init(.working))
                default: runtime.pointer.show(.init(.success))
                }
            }
            if case .screenshot = outcome { return }
            client.send(
                .skydive(
                    .reply(
                        id, command: turn, call: call, result: outcome, preview: actionPreview,
                        control: observedControl, recovery: runtime.server.targetRecovery
                    )))
        }
        if action.target == "desktop_screenshot" {
            guard state.screenshotsEnabled else {
                finish(.blocked(L10n.text("截图已关闭", "Screenshots are off.")))
                return
            }
            runtime.screenshotRequested = true
        }
        runtime.server.client.willCall = { [weak runtime, chat = state.chat] name, arguments in
            guard runtime?.session == id, runtime?.command == turn,
                state.activeCall == call, !Task.isCancelled
            else { return nil }
            // MCP receives screen points after the desktop has converted any preview coordinates.
            if operation == name, let arguments {
                live.requestedClicks(name, arguments: arguments)
                if name == "desktop_mouse_click" {
                    observedControl = runtime?.server.live.observedClick(arguments: arguments)
                }
            }
            state.showTool(name, call: call)
            guard name != operation else { return nil }
            let nested = chat.begin(name, arguments: arguments.flatMap(SkydiveToolArguments.preview))
            return { [weak runtime] returned, elapsed, summary in
                guard runtime?.command == turn, state.activeCall == call else { return }
                let status = returned ? L10n.text("已返回", "Returned") : L10n.text("失败", "Failed")
                chat.end(nested, status: status, failed: !returned, milliseconds: elapsed, outputSummary: summary)
            }
        }
        let permit = runtime.server.input
        runtime.action = Task { [weak self] in
            guard let self, runtime.session == id, runtime.command == turn, !Task.isCancelled else { return }
            let source = runtime.server.live.current?.id
            let sharePreview = action.prefersWorkspace == true && state.usesCodexVision
            if sharePreview, state.usesLiveWindow, action.previewOnly == true,
                let preview = await runtime.server.controlPreview(for: action),
                runtime.session == id, runtime.command == turn, state.activeCall == call,
                state.usesCodexVision, state.usesLiveWindow, !Task.isCancelled
            {
                actionPreview = preview
                observerRead = true
                finish(.verified("Current workspace preview only. No control references."))
                return
            }
            let origin =
                sharePreview && state.usesLiveWindow
                ? await runtime.server.live.previewOrigin(for: action) : nil
            guard runtime.session == id, runtime.command == turn, !Task.isCancelled else { return }
            let began = ContinuousClock.now
            var liveEvidence: String?
            var workspace: SkydiveDesktop.Workspace?
            if action.target == "desktop_screenshot", !action.savesScreenshot {
                guard sharePreview else {
                    finish(
                        .retryableObservation(
                            "Workspace image sharing is off. Accessibility controls remain available."))
                    return
                }
                workspace = { liveEvidence = $0 }
            }
            var motion: SkydiveDesktop.Motion?
            if action.anticipateMotion == true, let origin {
                motion = .init(origin: origin) { [weak self, epoch = runtime.epoch] preview, remaining in
                    guard let self, !Task.isCancelled, runtime.session == id, runtime.epoch == epoch,
                        runtime.command == turn, state.activeCall == call, runtime.server.input === permit,
                        state.usesLiveWindow, state.usesCodexVision,
                        source == preview.context, runtime.server.live.current?.id == preview.context,
                        !IsSecureEventInputEnabled()
                    else { return false }
                    self.client.send(
                        .skydive(.motionSample(id, command: turn, call: call, remainingMS: remaining, preview: preview))
                    )
                    return true
                }
            }
            let result = await SkydiveDesktop.perform(
                action, server: runtime.server, workspace: workspace, permit: permit, motion: motion
            ) {
                runtime.session == id && runtime.command == turn && !Task.isCancelled
            }
            guard runtime.session == id, runtime.command == turn, !Task.isCancelled else { return }
            if case .screenshot(let png) = result {
                guard let liveEvidence, sharePreview, state.screenshotsEnabled, state.usesCodexVision,
                    state.activeCall == call, source == runtime.server.live.current?.id, !IsSecureEventInputEnabled()
                else {
                    finish(.retryableObservation("Window or capture permissions changed. No image shared."))
                    return
                }
                do {
                    try await client.sendScreenshot(
                        png, session: id, command: turn, call: call, evidence: liveEvidence, workspace: true)
                } catch {
                    finish(.blocked(L10n.text("截图传输失败", "Screenshot transfer failed.")))
                    return
                }
            }
            // Only a fully dispatched native batch is independent. Batches
            // with reads, conditions or partial delivery retain their receipt.
            let observedBatch =
                action.target == "desktop_batch" && runtime.server.nativeBatchDispatched
            if !observedBatch, sharePreview, state.usesLiveWindow, action.acceptsPreview(result),
                (action.target != "desktop_press" && action.target != SkydiveKeyHold.name) || origin != nil,
                let source,
                let preview = await runtime.server.actionPreview(
                    since: action.target == "desktop_snapshot" ? nil : began, origin: origin,
                    replacingDisplaced: result == .displacedPointer),
                source == (preview.inputContext ?? preview.context),
                action.acceptsPreview(result, focusChanged: preview.inputContext != nil),
                runtime.session == id, runtime.command == turn,
                state.activeCall == call,
                state.usesCodexVision, state.usesLiveWindow, !Task.isCancelled
            {
                actionPreview = preview
            }
            if actionPreview == nil, !action.isObservation, action.planID == nil, action.continuousID == nil,
                runtime.session == id, runtime.command == turn, state.activeCall == call, !Task.isCancelled
            {
                switch result {
                case .verified, .delivered:
                    runtime.server.live.prepareFeedback()
                default:
                    if sharePreview, action.acceptsPreview(result) { runtime.server.live.prepareFeedback() }
                }
            }
            finish(result)
        }
    }

    private func decideSkydiveVisual(
        session id: UUID, epoch: UInt64, command: UUID, ticket: UUID, frameID: String, instructions: String,
        goal: String
    ) {
        let runtime = skydiveRuntime
        let state = model.skydive
        runtime.cancelVisual()
        let job = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, runtime.visualJob?.id == ticket else { return }
            @MainActor func reply(_ part: SkydiveVisualPart) {
                guard !Task.isCancelled, runtime.visualJob?.id == ticket,
                    runtime.session == id, runtime.epoch == epoch, runtime.command == command
                else { return }
                client.send(.skydive(.visualReply(id, epoch: epoch, command: command, ticket: ticket, part: part)))
            }
            var final = SkydiveVisualPart.interrupted
            defer {
                reply(final)
                if runtime.visualJob?.id == ticket { runtime.visualJob = nil }
            }
            guard let socket = runtime.responses else {
                final = .unavailable
                return
            }
            // Resolve the reference locally. The helper cannot supply an arbitrary image.
            guard let frame = runtime.sharedFrame, frame.frameID == frameID, frame.valid else { return }
            let selection = state.codexSelection
            var emitted = false
            let authorized: @MainActor @Sendable () -> Bool = {
                guard runtime.session == id, runtime.epoch == epoch, runtime.command == command,
                    runtime.visualJob?.id == ticket, socket === runtime.responses,
                    state.usesLiveWindow, state.usesCodexVision, !IsSecureEventInputEnabled(),
                    runtime.server.live.current?.id == frame.context
                else { return false }
                // A streamed gesture can advance the frame. Subsequent gestures
                // are bound to fresh geometry by the visual controller.
                return emitted
                    || (runtime.sharedFrame?.frameID == frameID && runtime.server.permitsVisualDecision(frame))
            }
            guard authorized() else { return }
            let row = state.chat.begin("Responses · \(selection.title)")
            var status = L10n.text("已中断", "Interrupted")
            defer { state.chat.end(row, status: status, failed: final != .completed) }
            do {
                _ = try await socket.decide(
                    model: selection.model, effort: selection.effort.rawValue, fast: selection.fast,
                    instructions: instructions, goal: goal, png: frame.png, isAuthorized: authorized
                ) { text in
                    emitted = true
                    reply(.delta(text))
                }
                final = .completed
                switch socket.lastServiceTier {
                case "priority", "fast": status = "Fast"
                case "default", "standard": status = L10n.text("标准", "Standard")
                default: status = L10n.text("已返回", "Returned")
                }
            } catch SkydiveCodexIssue.usageLimit {
                final = .usageLimit
                status = SkydiveNotice.display(SkydiveNotice.usageLimit.rawValue)
            } catch {
                guard !Task.isCancelled, authorized() else { return }
                if !emitted {
                    final = .unavailable
                    status = L10n.text("切换至主会话", "Returning to the main session")
                }
            }
        }
        runtime.visualJob = (ticket, job)
    }

    private func skydiveAudioResumed(_ id: UUID, epoch: UInt64) {
        let runtime = skydiveRuntime
        model.skydive.restoringSpeech = false
        if let reason = runtime.pendingInterruption {
            runtime.pendingInterruption = nil
            observeSkydive(id, epoch: epoch)
            model.skydive.showResult(reason.message)
        }
    }

    func receivedSkydive(_ event: SkydiveEvent) {
        let state = model.skydive
        let runtime = skydiveRuntime
        switch event {
        case .inferenceIO(let id, let epoch, let ticket, let lane, let operation)
        where runtime.session == id && runtime.epoch == epoch:
            guard let transport = runtime.inference else { return }
            let secure = IsSecureEventInputEnabled()
            transport.handle(
                ticket: ticket, lane: lane, command: operation, allowImages: state.usesCodexVision && !secure,
                allowActions: runtime.command != nil && !secure,
                allowMotion: { [weak runtime, command = runtime.command] in
                    guard let runtime, let command, runtime.session == id, runtime.epoch == epoch,
                        runtime.command == command, state.usesLiveWindow, state.usesCodexVision
                    else { return false }
                    return SkydiveInferenceTransport.motionAccess()
                },
                reply: { [weak self, weak transport] part in
                    guard let self, let transport, runtime.session == id, runtime.epoch == epoch,
                        transport === runtime.inference
                    else { return }
                    client.send(.skydive(.inferenceReply(id, epoch: epoch, ticket: ticket, part: part)))
                })
        case .visualDecision(let id, let epoch, let command, let ticket, let frameID, let instructions, let goal)
        where id == runtime.session && epoch == runtime.epoch && command == runtime.command:
            decideSkydiveVisual(
                session: id, epoch: epoch, command: command, ticket: ticket, frameID: frameID,
                instructions: instructions, goal: goal)
        case .cancelVisualDecision(let id, let epoch, let ticket)
        where id == runtime.session && epoch == runtime.epoch && ticket == runtime.visualJob?.id:
            runtime.cancelVisual()
        case .loadGuides(let id, let epoch, let ticket, let scope)
        where runtime.session == id && runtime.epoch == epoch:
            let records = state.learning.guides(for: scope)
            client.send(.skydive(.guides(id, epoch: epoch, ticket: ticket, records: records)))
        case .saveGuides(let id, let epoch, let records)
        where runtime.session == id && runtime.epoch == epoch:
            for text in state.learning.receive(records) { state.chat.archiveLearning(text) }
        case .parallel(let id, let epoch, let activity) where id == runtime.session && epoch == runtime.epoch:
            state.chat.parallel(activity)
        case .planProgress(let id, let command, let plan, let update)
        where id == runtime.session && command == runtime.command:
            runtime.live?.updatePlan(plan, update)
            state.showPlanProgress(update)
        case .memory(let id, let data) where id == runtime.session:
            for text in SkydiveSessionLearning.timings(data) { state.chat.archiveLearning(text) }
        case .codexIssue(let id, let issue)
        where id == runtime.session || (runtime.session == nil && id == runtime.preparation):
            state.codexIssue = issue
        case .prepared(let id, let ready) where id == runtime.preparation && runtime.session == nil:
            state.codexReady = ready
        case .listening(let id, let epoch)
        where id == runtime.session && epoch == runtime.epoch && state.sharesWindowLabels && runtime.command == nil:
            runtime.startup?.cancel()
            watchSkydiveAudio(id)
            runtime.preparation = nil
            state.codexReady = true
            if runtime.pendingInterruption == nil { observeSkydive(id, epoch: epoch) }
            state.phase = .listening
        case .audioProgress(let id, let epoch) where id == runtime.session && epoch == runtime.epoch:
            runtime.audioMonitor.processed()
            if state.restoringSpeech { skydiveAudioResumed(id, epoch: epoch) }
        case .speechBegan(let id, let epoch) where id == runtime.session && epoch == runtime.epoch:
            runtime.audioMonitor.receivedSpeechEvent()
            if runtime.command == nil { runtime.responses?.prepare(model: state.codexSelection.model) }
            if runtime.command != nil { runtime.server.speechBegan() }
            state.speechBegan()
        case .inputSettled(let id, let command, let changed)
        where id == runtime.session && command == runtime.command:
            runtime.server.inputSettled(changed: changed)
        case .transcribing(let id, let epoch, let text) where id == runtime.session && epoch == runtime.epoch:
            if !text.isEmpty { runtime.audioMonitor.receivedSpeechEvent() }
            runtime.server.live.preview(text)
            state.transcribing(text)
        case .prepareControls(let id, let epoch, let command, let focus)
        where id == runtime.session && epoch == runtime.epoch && state.sharesWindowLabels && runtime.command == nil:
            // Keep speculative reads out of the active tool slot. A new turn retires
            // the result without cancelling the shared MCP transport.
            if let previous = runtime.prefetch {
                state.chat.parallel(.init(id: previous, kind: .prefetch, state: .discarded))
            }
            runtime.prefetch = command
            state.chat.parallel(.init(id: command, kind: .prefetch, state: .started, detail: "desktop_snapshot"))
            Task { [weak self] in
                guard let self, runtime.session == id, runtime.epoch == epoch, runtime.prefetch == command
                else { return }
                let result = await runtime.server.prepareControls(command: command, focus: focus)
                guard runtime.session == id, runtime.epoch == epoch, runtime.prefetch == command
                else { return }
                guard let text = result else {
                    state.chat.parallel(.init(id: command, kind: .prefetch, state: .discarded))
                    runtime.prefetch = nil
                    return
                }
                state.chat.parallel(.init(id: command, kind: .prefetch, state: .ready))
                client.send(.skydive(.preparedControls(id, epoch: epoch, command: command, text: text)))
            }
        case .transcribed(let id, let epoch, let text) where id == runtime.session && epoch == runtime.epoch:
            runtime.audioMonitor.receivedSpeechEvent()
            state.transcribed(text)
        case .speechMissed(let id, let epoch) where id == runtime.session && epoch == runtime.epoch:
            runtime.audioMonitor.receivedSpeechEvent()
            state.speechMissed()
        case .began(let id, let epoch, let command, let continuing)
        where id == runtime.session && epoch == runtime.epoch:
            if runtime.command != nil { state.interrupt(.superseded) }
            if state.restoringSpeech { skydiveAudioResumed(id, epoch: epoch) }
            let prefetch = runtime.prefetch
            runtime.revoke(adopting: command, continuing: continuing)
            state.resetStatus()
            runtime.command = command
            runtime.server.live.commandActive = true
            runtime.server.observeCommand()
            state.chat.commandID = command
            if let prefetch {
                let used = prefetch == command && runtime.server.adoptedPreparedControls
                state.chat.parallel(.init(id: prefetch, kind: .prefetch, state: used ? .used : .discarded))
            }
            runtime.live = SkydiveLiveTurn(chat: state.chat)
            state.phase = .understanding
        case .recognized(let id, let command, let text) where id == runtime.session && command == runtime.command:
            state.associateSpeech(text)
            if let context = runtime.server.live.current {
                runtime.live?.observedApp(context.app, webStatus: context.webStatus)
            }
        case .inference(let id, let command, let model) where id == runtime.session && command == runtime.command:
            state.showInference(model)
            runtime.live?.begin(model)
        case .codexActivity(let id, let command, let activity)
        where id == runtime.session && command == runtime.command:
            let receipt = runtime.live?.update(activity)
            state.showNativeTool(runtime.live?.activeNativeTool, receipt: receipt)
        case .frame(let id, let command, let number, let frameID, let stamp, let source)
        where id == runtime.session && command == runtime.command:
            state.chat.archiveFrame(number: number, frameID: frameID, stamp: stamp, source: source)
            if let frameID, state.usesLiveWindow, state.usesCodexVision {
                runtime.server.live.observeScene(after: frameID) {
                    [weak self, weak runtime, epoch = runtime.epoch]
                    context, captured, png in
                    guard let self, let runtime, runtime.session == id, runtime.epoch == epoch,
                        runtime.command == command, runtime.server.live.current?.id == context,
                        state.usesLiveWindow, state.usesCodexVision, !IsSecureEventInputEnabled(), !Task.isCancelled
                    else { return }
                    client.send(
                        .skydive(
                            .scene(
                                id, epoch: epoch, command: command, after: frameID, capturedUptimeMS: captured,
                                context: context, png: png)))
                }
            }
        case .visualAnswer(let id, let command, let number, let question, let answer, let ms, let failed, let delivery)
        where id == runtime.session && command == runtime.command:
            state.chat.visualAnswer(
                number: number, question: question, answer: answer, milliseconds: ms, failed: failed, delivery: delivery
            )
        case .reflection(let id, let command, let question, let answer, let evidence, let ms, let frame)
        where id == runtime.session && command == runtime.command:
            state.chat.reflection(
                question: question, answer: answer, evidence: evidence, milliseconds: ms, frame: frame)
        case .learning(let id, let command, let text) where id == runtime.session && command == runtime.command:
            state.chat.archiveLearning(text, fromModel: true)
        case .decision(let id, let command, let ms, let images, let calls, let failed)
        where id == runtime.session && command == runtime.command:
            state.chat.archiveDecision(milliseconds: ms, images: images, calls: calls, failed: failed)
        case .progress(let id, let command, let text) where id == runtime.session && command == runtime.command:
            state.showProgress(text)
        case .thinking(let id, let command, let text) where id == runtime.session && command == runtime.command:
            state.thinking(SkydiveNotice.display(text))
        case .response(let id, let command, let text) where id == runtime.session && command == runtime.command:
            state.responding(text)
        case .waitingForSpeech(let id, let command, let message)
        where id == runtime.session && command == runtime.command:
            let notice = L10n.text("等你继续说…", "Listening for more…")
            state.chat.waitingForSpeech(notice)
            runtime.live?.finish("")
            runtime.revoke(pausing: message == true ? command : nil)
            state.phase = .listening
            let seconds = message == true ? SkydiveEvent.questionSeconds : SkydiveEvent.continuationSeconds
            state.showQuestion(notice, seconds: seconds)
        case .busy(let id, let epoch) where id == runtime.session && epoch == runtime.epoch:
            let text = L10n.text("请稍后重复下一条指令", "Please repeat the next command later.")
            let notice = state.chat.begin(L10n.text("正在处理上一条指令", "Still working"))
            state.chat.end(notice, status: text, failed: true)
            if runtime.command == nil { state.showResult(text, failed: true) }
        case .result(let id, let command, let message) where id == runtime.session && command == runtime.command:
            guard let live = runtime.live else { return }
            let text = SkydiveNotice.display(message)
            live.finish(text)
            runtime.revoke()
            state.phase = .listening
            if !text.isEmpty, text != "—" { state.showResult(text) }
        case .failed(let id, let command, let message) where id == runtime.session && command == runtime.command:
            guard let live = runtime.live else { return }
            let text = state.failureText(message).text
            live.finish(text, failed: true)
            runtime.revoke()
            state.phase = .listening
            state.showResult(text, failed: true)
        case .perform(let id, let turn, let call, let action)
        where id == runtime.session && turn == runtime.command:
            performSkydive(action, session: id, turn: turn, call: call)
        case .stopped(let id, let reason) where id == runtime.session:
            stopSkydive()
            switch reason {
            case .codex:
                state.codexReady = false
                let label =
                    state.usesOpenRouter
                    ? AppText("检查 OpenRouter", "Check OpenRouter") : AppText("检查 Codex", "Check Codex")
                let action = ActivityOverlayModel.IslandAction(label: label) {
                    [weak self] in self?.menuSkydiveSettings()
                }
                model.inform(state.codexProblem, action: action)
            case .speech:
                speechModels.prepareSkydiveSpeech(installing: false)
                let action = ActivityOverlayModel.IslandAction(label: AppText("检查模型", "Check model")) {
                    [weak self] in self?.menuSkydiveSettings()
                }
                model.inform(AppText("Qwen3-ASR 1.7B 语音识别不可用", "Qwen3-ASR 1.7B is unavailable."), action: action)
            case .busy: model.inform(AppText("请先结束当前录音", "Finish the current recording first."))
            case .unavailable:
                model.inform(AppText("等待超时，操作可能已经生效", "Timed out. Check whether the action took effect."))
            case nil: break
            }
        default: break
        }
    }
}
