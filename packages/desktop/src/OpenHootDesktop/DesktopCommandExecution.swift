import AppKit
import Carbon.HIToolbox
import OpenHootConnectorContracts
import OpenHootInterface

extension DesktopCommands.Command {
    var element: String? {
        switch action {
        case .element(let step): step.element
        case .type(let ref, _), .key(let ref, _): ref
        default: nil
        }
    }

    /// Derive every step from the parsed command, never from a free-form model summary.
    func describe(target: ElementTarget?) -> String {
        let ref = target?.element.line ?? ""
        switch action {
        case .element(let step):
            return "\(step.action) \(ref)" + (step.value.map { "\n" + AppElement.quote($0, limit: $0.count) } ?? "")
        case .type(_, let text): return "Type into \(ref)\n" + AppElement.quote(text, limit: text.count)
        case .key(_, let chord): return "Press \(chord.name) on \(ref)"
        case .move: return "Point on the overlay"
        case .ink(let path): return "Draw a temporary overlay with \(path.count) points"
        case .wait(let ms): return "Wait \(ms) ms"
        }
    }

    var isWrite: Bool {
        switch action {
        case .type, .element, .key: true
        case .move, .ink, .wait: false
        }
    }
}

extension DesktopComputerUse {
    private struct ReviewedCommands: Sendable {
        let view: DesktopView
        let batch: Int
        let steps: [DesktopCommands.Command]
        let targets: [String: ElementTarget]
        let review: InputReview
    }

    func clearCommandStream() {
        commandStream = nil
        commandExpiry?.cancel()
        commandExpiry = nil
    }

    private func stream(_ args: LocalToolArguments, preview: Bool = false) throws -> (DesktopView, DesktopCommands, Int)
    {
        guard let batch = args.integers["batch"] else { throw DesktopView.stale }
        let view = try currentView(args.text("view"))
        try view.validate(id: args.text("view"), ticket: control.ticket(preview: preview))
        try view.input.check()
        let stream = commandStream ?? DesktopCommands(viewID: view.id)
        guard stream.viewID == view.id else { throw DesktopView.stale }
        return (view, stream, batch)
    }

    func previewCommands(_ args: LocalToolArguments, check: LocalAccessCheck) async throws -> LocalToolOutput {
        let (view, previous, batch) = try stream(args, preview: true)
        var stream = previous
        let paths = try stream.preview(batch: batch, updates: args.text("updates"), for: view)
        let current = try await currentPicture(
            view.app, title: view.title, frame: view.frame, liveSample: view.liveSample, check: check)
        guard latestView?.id == view.id, view.matches(current) else { throw DesktopView.stale }
        try check()
        commandStream = stream
        commandExpiry?.cancel()
        commandExpiry = Task { [weak self] in
            try? await Task.sleep(until: view.captured + .seconds(30), clock: .continuous)
            if !Task.isCancelled { await self?.clearCommandStream() }
        }
        if paths.isEmpty { await presence?.mark([]) }
        for path in paths {
            try check()
            guard let last = path.last else { continue }
            await presence?.approach(CGRect(origin: last, size: CGSize(width: 1, height: 1)))
            try check()
            guard latestView?.id == view.id else { throw DesktopView.stale }
            await presence?.mark(path)
        }
        return .init(data: Data("Preview only. No app input. Next batch \(stream.nextBatch).".utf8))
    }

    /// Use the same preflight for reviewed batches and continuous voice.
    /// Preflight is read-only, including for an inline batch with no earlier preview.
    func prepareCommands(_ args: LocalToolArguments) async throws -> LocalToolMutation {
        let (view, previous, batch) = try stream(args)
        var stream = previous
        let steps = try stream.accept(batch: batch, updates: args.text("updates"), for: view)
        guard !steps.isEmpty else {
            throw LocalToolError("Use preview_commands to stage or cancel. Review requires a complete sequence.")
        }
        guard await RunningApps.isFrontmost(view.app.pid), !IsSecureEventInputEnabled() else {
            throw DesktopView.stale
        }
        var targets: [String: ElementTarget] = [:]
        var sections: [ConnectorReviewSection] = [.init(.title, view.app.label + "\n" + (view.title ?? ""))]
        for (index, command) in steps.enumerated() {
            if let ref = command.element {
                let target = try await elements.run { try $0.target(ref) }
                guard target.pid == view.app.pid, !target.secure else { throw DesktopView.stale }
                targets[command.id] = target
            }
            sections.append(.init(.detail, "\(index + 1). " + command.describe(target: targets[command.id])))
        }
        try view.input.check()
        try control.check(view.ticket)
        guard latestView?.id == view.id, (commandStream?.nextBatch ?? 1) == batch else { throw DesktopView.stale }
        let prepared = ReviewedCommands(
            view: view, batch: batch, steps: steps, targets: targets, review: InputReview(args))
        let review = LocalActionReview(
            title: L10n.text("确认窗口操作", "Review window actions"), sections: sections,
            confirmTitle: L10n.text("执行以上步骤", "Run these steps"))
        return LocalToolMutation(reviewWithPictures: review) { check in
            try await self.commit(prepared, check: check)
        }
    }

    private func commit(_ batch: ReviewedCommands, check: LocalAccessCheck) async throws -> LocalToolOutput {
        let view = batch.view
        // The review itself may have required a click. From acceptance, any new hardware input
        // interrupts this sequence. Re-read the pixels and every target after the review.
        let input = ActInput()
        let control = self.control
        @Sendable func authorized() throws {
            try Task.checkCancellation()
            try check()
            try input.check()
            try view.validate(id: view.id, ticket: control.ticket())
            guard AXIsProcessTrusted(), WindowPictures.allowed, !IsSecureEventInputEnabled() else {
                throw DesktopView.stale
            }
        }
        await beginWrite()
        defer { endWrite() }
        try authorized()
        try await checkAccess()
        guard latestView?.id == view.id, (commandStream?.nextBatch ?? 1) == batch.batch else { throw DesktopView.stale }
        clearCommandStream()
        latestView = nil
        viewRequested = nil
        synchronizeApprovals(view.ticket)
        await presence?.act(in: view.app.name)
        do {
            let current = try await currentPicture(
                view.app, title: view.title, frame: view.frame, liveSample: view.liveSample, check: authorized)
            guard view.matches(current) else { throw DesktopView.stale }
            let result = try await perform(batch, check: authorized)
            await presence?.settled()
            return result
        } catch {
            await presence?.settled()
            throw error
        }
    }

    private func perform(_ batch: ReviewedCommands, check: LocalAccessCheck) async throws -> LocalToolOutput {
        let view = batch.view
        var outcomes: [String] = []
        var review = batch.review
        var writeAttempted = false
        for (index, command) in batch.steps.enumerated() {
            do {
                try check()
                let window = try await elements.run { try $0.visualWindow(pid: view.app.pid, appName: view.app.name) }
                guard window.title == view.title, window.frame == view.frame,
                    await RunningApps.isFrontmost(view.app.pid),
                    viewRequested == nil
                else { throw DesktopView.stale }
                let target = batch.targets[command.id]
                if let target {
                    let current = try await elements.run { try $0.target(target.element.ref) }
                    try target.validate(current)
                }
                try check()
                let detail: String
                // A throw from a Mac API does not prove that an already submitted input had no effect.
                if command.isWrite { writeAttempted = true }
                switch command.action {
                case .element(let step):
                    let result = try await act(step, in: view.app, first: target, review: &review, check: check)
                    detail = result.message
                case .key(let ref, let chord):
                    detail = try await press(chord, app: view.app, requiring: ref, review: review, check: check)
                case .type(let ref, let text):
                    detail = try await type(text, app: view.app, requiring: ref, check: check)
                case .move(let point):
                    await presence?.approach(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
                    detail = "Pointed on overlay"
                case .ink(let path):
                    if let last = path.last {
                        await presence?.approach(CGRect(origin: last, size: CGSize(width: 1, height: 1)))
                    }
                    try check()
                    await presence?.mark(path)
                    detail = "Drew on overlay"
                case .wait(let ms):
                    try await Task.sleep(for: .milliseconds(ms))
                    detail = "Waited"
                }
                outcomes.append("\(command.id) completed · \(detail.prefix(500))")
                if case .element(let step) = command.action, let delay = ActionPacing.after(step.action) {
                    try await Task.sleep(for: delay)
                }
                try check()
            } catch {
                let cause: String
                switch error as? ActInterruption {
                case .guidance: cause = "new_input"
                case .takeover, .valueSubmitted: cause = "user_input"
                default: cause = "stale_or_refused"
                }
                if outcomes.count == index { outcomes.append("\(command.id) interrupted · \(cause)") }
                outcomes += batch.steps.dropFirst(index + 1).map { "\($0.id) skipped" }
                let explanation = outcomes.joined(separator: "\n") + "\n" + error.localizedDescription
                let input = (error as? any LocalInputInterruption)?.userInput == true
                if writeAttempted || error is LocalToolOutcomeUnknown || (error as? ActInterruption) == .valueSubmitted
                {
                    throw LocalToolOutcomeUnknown(explanation, userInput: input)
                }
                if input { throw error }
                throw LocalToolError(explanation)
            }
        }
        let report = outcomes.joined(separator: "\n")
        do {
            try check()
            return try await inspect(view.app, result: report + "\n", check: check)
        } catch {
            // A lost follow-up observation does not authorize a second execution.
            return .init(data: Data((report + "\nNo new view. Check the result before acting again.").utf8))
        }
    }
}
