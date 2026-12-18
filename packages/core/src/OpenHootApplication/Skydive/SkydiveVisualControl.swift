import Foundation
import OpenHootContracts

/// A single foreground lease. The planner owns the goal. A tool-free inference
/// can only choose within its menu, never call an arbitrary desktop tool.
@MainActor
final class SkydiveVisualControl {
    typealias Frame = SkydiveActionPreview
    typealias Execute = @MainActor (_ tool: String, _ arguments: Data) async throws -> Receipt

    struct Receipt {
        let text: String
        let failed: Bool
        let frame: Frame?
    }

    private let surface: UUID
    private var lastChange: UUID?
    private var pending: Decision?
    private var stopped = false
    private var sent = 0
    private var reads = 0
    private var replacements = 0
    private var lastInput: String?

    init(surface: SkydiveScreenContext) {
        self.surface = surface.id
        lastChange = surface.change?.id
    }

    func stop() {
        stopped = true
        pending?.cancel()
    }

    func observe(_ context: SkydiveScreenContext?) {
        guard context?.id == surface else {
            stop()
            return
        }
        guard let change = context?.change, change.id != lastChange else { return }
        lastChange = change.id
        guard let pending, !pending.executing else { return }
        // Do not starve the decision stream on peripheral animations.
        if let percent = change.changedPercent, percent < 35 { return }
        let b = pending.frame.bounds
        let x = Double(change.x)
        let y = Double(change.y)
        let width = min(x + Double(change.width), b[0] + b[2]) - max(x, b[0])
        let height = min(y + Double(change.height), b[1] + b[3]) - max(y, b[1])
        guard width > 0, height > 0, width * height >= b[2] * b[3] / 6 else { return }
        pending.cancel()
    }

    func run(
        _ original: SkydiveControlSpace, initial: Frame? = nil, stream: @escaping SkydiveServices.ControlStream,
        route: (Frame) -> SkydiveServices.ControlStream? = { _ in nil },
        permitted: @MainActor () -> Bool, changed: (String) -> Void = { _ in }, execute: Execute
    ) async throws -> Receipt {
        var space = original
        var frame = initial
        var previous: Frame?
        var movements = [String]()
        var recentInputs: String {
            movements.isEmpty ? "" : "\nRecent inputs, oldest first: " + movements.joined(separator: ", ")
        }
        func finish(_ reason: String, failed: Bool = false) -> Receipt {
            let text =
                "Control returned. Inputs dispatched: \(sent), visual decisions: \(reads), superseded: \(replacements). "
                + "Dispatch does not establish success. " + reason + recentInputs
            return Receipt(text: text, failed: failed, frame: failed || stopped || !permitted() ? nil : frame)
        }
        while !stopped && permitted() {
            try Task.checkCancellation()
            if frame == nil {
                let result = try await execute("desktop_snapshot", Data("{}".utf8))
                guard !result.failed, let view = result.frame else {
                    return finish("No current shared view. " + String(result.text.prefix(512)), failed: true)
                }
                frame = view
            }
            guard let view = frame, view.context == surface, !stopped, permitted() else { break }
            guard view.valid else {
                return finish(
                    "Invalid workspace preview. Reassess from a fresh view without replaying inputs.", failed: true)
            }
            if let previous {
                guard view.sameSurface(as: previous, matchingPixels: space.isPaths) else {
                    return finish("The visible area changed.")
                }
                if let key = lastInput {
                    let different = view.png != previous.png
                    if space.isMotion && !different {
                        return finish("No visible change after timed input. Check focus and controls before resuming.")
                    }
                    space.record(key: key, changed: different)
                    if different { changed(key) }
                }
                if space.exhausted { return finish("No remaining key changed this view. Reassess the surface.") }
            }
            previous = view
            let decision = Decision(frame: view)
            pending = decision
            reads += 1
            defer {
                decision.cancel()
                pending = nil
            }
            let updates = decision.start(space: space, recentInputs: recentInputs, stream: route(view) ?? stream)
            do {
                for try await input in updates {
                    try Task.checkCancellation()
                    guard !decision.cancelled, !decision.failed, !stopped, permitted(), let current = frame else {
                        break
                    }
                    let tool: String
                    let arguments: [String: Any]
                    switch input {
                    case .stop:
                        return finish("The visual decision returned control. Inspect the result against the goal.")
                    case .key(let key):
                        tool = "desktop_press"
                        arguments = ["combo": key]
                        lastInput = key
                    case .hold(let hold):
                        tool = SkydiveKeyHold.name
                        arguments = ["keys": hold.keys, "duration_ms": hold.durationMS]
                        lastInput = hold.keys.joined(separator: "+")
                    case .path(let points):
                        guard let id = current.frameID, let pixels = current.pixelBounds else {
                            return finish("Missing coordinate binding. Reinspect before dragging.", failed: true)
                        }
                        tool = "desktop_drag"
                        func pixel(_ value: Int, _ axis: Int) -> Int {
                            pixels[axis] + (value * (pixels[axis + 2] - 1) + 500) / 1000
                        }
                        let path: [[Int]] = points.map { [pixel($0[0], 0), pixel($0[1], 1)] }
                        arguments = ["frame_id": id, "paths": [path]]
                    }
                    decision.executing = true
                    frame = nil
                    let receipt = try await execute(tool, JSONSerialization.data(withJSONObject: arguments))
                    decision.executing = false
                    guard !receipt.failed else { return finish(String(receipt.text.prefix(1500)), failed: true) }
                    sent += 1
                    if case .hold(let hold) = input, let lastInput {
                        movements.append("\(lastInput) \(hold.durationMS)ms")
                        if movements.count > 4 { movements.removeFirst() }
                    }
                    guard !stopped, permitted() else { break }
                    if let next = receipt.frame, next.valid,
                        next.sameSurface(as: current, matchingPixels: space.isPaths),
                        (next.captureOffsetMS ?? -1) >= 0 || next.unchangedAfterReturn == true
                    {
                        frame = next
                    }
                    if space.isPaths {
                        guard let next = frame, let id = current.frameID, next.stableSinceFrameID == id else {
                            return finish(
                                "Surface continuity not established. Discarded queued paths. Inspect before continuing."
                            )
                        }
                    }
                }
            } catch {
                try Task.checkCancellation()
                if !decision.cancelled {
                    return finish("No valid next decision. Reassess without replaying delivered input.", failed: true)
                }
            }
            if stopped || !permitted() { break }
            if decision.failed {
                return finish(
                    "Invalid decision stream. Discarded queued input. Reassess without replaying delivered input.",
                    failed: true)
            }
            if decision.cancelled {
                if space.isPaths && sent > 0 {
                    return finish(
                        "View changed between gestures. Dropped pending paths. Inspect before continuing.", failed: true
                    )
                }
                replacements += 1
                frame = nil
                lastInput = nil
                continue
            }
            if space.isPaths { return finish("Path stream ended. Compare the latest view with the goal.") }
        }
        return finish("Speech, focus or permission changed. Reassess before any further input.", failed: true)
    }

    /// Invalidating a generation wakes the consumer immediately, even if a
    /// transport ignores cancellation or still has buffered tokens in flight.
    @MainActor
    private final class Decision {
        let frame: Frame
        var executing = false
        private(set) var failed = false
        private(set) var cancelled = false
        private var producer: Task<Void, Never>?
        private let channel = AsyncThrowingStream<SkydiveControlSpace.Command, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(64))

        init(frame: Frame) { self.frame = frame }

        func cancel() {
            cancelled = true
            channel.continuation.finish()
            producer?.cancel()
            producer = nil
        }

        func start(space: SkydiveControlSpace, recentInputs: String, stream: @escaping SkydiveServices.ControlStream)
            -> AsyncThrowingStream<SkydiveControlSpace.Command, Error>
        {
            let output = channel.continuation
            let png = frame.png
            producer = Task { [weak self] in
                let parser = SkydiveControlDecoder(space: space) { command in
                    try Task.checkCancellation()
                    guard case .enqueued = output.yield(command) else { throw CancellationError() }
                }
                do {
                    let result = try await stream(space.instructions + recentInputs, space.goal, png, parser.append)
                    try Task.checkCancellation()
                    try parser.finish(result)
                    output.finish()
                } catch {
                    // finish(throwing:) alone would still drain queued gestures.
                    if self?.cancelled == false { self?.failed = true }
                    output.finish(throwing: error)
                }
            }
            return channel.stream
        }
    }
}

extension SkydiveActionPreview {
    /// Compression can change the raster size without moving the document.
    /// Only gestures reuse pixel coordinates across views.
    fileprivate func sameSurface(as other: Self, matchingPixels: Bool) -> Bool {
        context == other.context && window == other.window && bounds == other.bounds
            && (!matchingPixels || pixelBounds == other.pixelBounds)
    }
}

@MainActor
final class SkydiveControlDecoder {
    private let space: SkydiveControlSpace
    private let emit: (SkydiveControlSpace.Command) throws -> Void
    private var received = ""
    private var line = ""
    private var stopped = false
    private var started = false
    private struct Invalid: Error {}

    init(space: SkydiveControlSpace, emit: @escaping (SkydiveControlSpace.Command) throws -> Void) {
        self.space = space
        self.emit = emit
    }

    func append(_ delta: String) throws {
        received += delta
        guard space.isPaths else { return }
        for character in delta {
            if character == "\n" {
                try flush()
            } else {
                line.append(character)
                guard line.utf8.count <= 10241 else { throw Invalid() }
            }
        }
    }

    func finish(_ answer: String) throws {
        if received.isEmpty { try append(answer) }
        guard received == answer else { throw Invalid() }
        if !space.isPaths {
            try emit(space.decode(answer.trimmingCharacters(in: .newlines)))
            return
        }
        if !line.isEmpty { try flush() }
        guard started else { throw Invalid() }
    }

    private func flush() throws {
        guard !stopped else { throw Invalid() }
        let command = try space.decode(line)
        if command == .stop { stopped = true }
        try emit(command)
        started = true
        line = ""
    }
}
