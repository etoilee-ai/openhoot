import Foundation
import ImageIO
import OpenHootConnectorContracts

/// The receiver can work ahead of one serial executor. No commands survive
/// a cancelled revision, a changed target or failure of the preceding action.
@MainActor
final class VoiceLineTurn {
    struct Candidate {
        let command: VoiceCompletion
        let predictive: Bool
    }

    private var waiting: CheckedContinuation<Void, Never>?
    private var producer: Task<Void, Never>?
    private let flight = VoiceFlight()
    private var drain: Task<Void, Never>?
    private var queue: [Candidate] = []
    private var ended = false
    private var error: Error?
    private var onReply: VoiceModelWait.Finish?
    private(set) var target: String?
    private(set) var started = false
    var valid: Bool { error == nil }

    static func sameCanvas(_ before: LocalToolPicture, _ after: LocalToolPicture) -> Bool {
        guard let previous = before.view, let current = after.view,
            previous.app == current.app, previous.window != nil, previous.window == current.window,
            previous.id != current.id, before.data != after.data
        else { return false }
        func decode(_ picture: LocalToolPicture) -> CGImage? {
            guard let source = CGImageSourceCreateWithData(picture.data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let a = decode(before), let b = decode(after), a.width == b.width, a.height == b.height,
            let left = WindowSignal(a), let right = WindowSignal(b)
        else { return false }
        return right.stableCanvas(comparedTo: left)
    }

    private func wake() {
        let old = waiting
        waiting = nil
        old?.resume()
    }

    fileprivate func receivedReply() {
        onReply?()
        onReply = nil
    }

    func start(_ original: VoiceModelRequest, model: any VoiceModel, onReply: VoiceModelWait.Finish? = nil) {
        self.onReply = onReply
        var request = original
        request.lineTurn = self
        request.flight = flight
        request.structuredDirective = false
        request.chain = nil
        target = original.surface?.view?.app
        producer = Task { [weak self, request] in
            defer {
                self?.drain?.cancel()
                self?.drain = nil
                self?.producer = nil
            }
            do {
                let result = try await model.respond(request) { [weak self] text in
                    if text.contains(where: { !$0.isWhitespace }) { self?.receivedReply() }
                }
                try Task.checkCancellation()
                guard let self, !self.ended else { return }
                if !self.started {
                    self.queue.append(.init(command: result, predictive: false))
                }
                self.ended = true
                self.wake()
            } catch {
                self?.stop(error)
            }
        }
    }

    func offer(_ command: VoiceCompletion, app: String?) throws {
        try Task.checkCancellation()
        guard !ended else { throw CancellationError() }
        if let app { target = app }
        receivedReply()
        started = true
        queue.append(.init(command: command, predictive: true))
        wake()
    }

    /// A newer frame supersedes this turn before the executor claims a line.
    /// Wake the consumer now. A submitted response may finish on its own wire.
    func retire(_ reason: Error) {
        guard error == nil else { return }
        flight.resolve(accepted: false)
        onReply = nil
        queue.removeAll()
        error = reason
        ended = true
        wake()
        guard let producer else { return }
        guard flight.submitted else {
            producer.cancel()
            return
        }
        drain = Task {
            do { try await Task.sleep(for: VoiceConcurrency.drainTime) } catch { return }
            producer.cancel()
        }
    }

    func stop(_ reason: Error = CancellationError()) {
        guard error == nil else { return }
        producer?.cancel()
        producer = nil
        onReply = nil
        queue.removeAll()
        error = reason
        ended = true
        wake()
    }

    func next() async throws -> Candidate? {
        while !ended && queue.isEmpty {
            try Task.checkCancellation()
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiting = $0 }
            } onCancel: {
                Task { @MainActor in self.stop() }
            }
        }
        try Task.checkCancellation()
        if let error { throw error }
        return queue.isEmpty ? nil : queue.removeFirst()
    }
}

/// Only one final assistant message on this socket may release complete lines.
/// Explicit commentary is never executable.
/// Never replay deltas from the completed message.
@MainActor
struct VoiceLineEvents {
    let turn: VoiceLineTurn
    private var parser: VoiceLineParser
    private var decoder = VoiceLineDecoder()
    private var message: String?
    private var commentary = Set<String>()
    private var index: Int?
    private var incremental = false
    private var body = ""
    private var bytes = 0
    private var complete: VoiceCompletion?
    private var ended = false

    init(_ turn: VoiceLineTurn, directive: VoiceDirective) {
        self.turn = turn
        parser = VoiceLineParser(directive: directive)
    }

    private mutating func deliver(_ chunk: String) throws {
        for line in try decoder.feed(chunk) {
            let command = try parser.parse(line)
            if parser.pendingPointer { continue }
            complete = command
            if parser.terminal {
                turn.receivedReply()
            } else {
                try turn.offer(command, app: parser.destination)
            }
        }
    }

    mutating func read(_ frame: String) throws -> VoiceCompletion? {
        bytes += frame.utf8.count
        guard !ended, bytes < 12 * 1024 * 1024,
            let event = try JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any],
            let kind = event["type"] as? String
        else { throw VoiceServiceError.stream }
        if event["error"] != nil || ["error", "response.failed", "response.incomplete"].contains(kind) {
            throw VoiceServiceError.response(event, fallback: .incomplete)
        }
        switch kind {
        case "response.output_item.added":
            guard let item = event["item"] as? [String: Any] else { throw VoiceServiceError.stream }
            if item["type"] as? String == "reasoning" { return nil }
            if item["type"] as? String == "message", item["role"] as? String == "assistant",
                item["phase"] as? String == "commentary", let id = item["id"] as? String, message == nil
            {
                commentary.insert(id)
                return nil
            }
            guard message == nil, item["type"] as? String == "message", item["role"] as? String == "assistant",
                let id = item["id"] as? String, !id.isEmpty, let position = event["output_index"] as? Int,
                item["phase"] == nil || item["phase"] is NSNull || item["phase"] as? String == "final_answer"
            else { throw VoiceServiceError.invalidCall }
            message = id
            index = position
            incremental = item["phase"] as? String == "final_answer" || item["phase"] == nil || item["phase"] is NSNull
        case "response.output_text.delta":
            if let id = event["item_id"] as? String, commentary.contains(id) { return nil }
            guard let message, event["item_id"] as? String == message, event["output_index"] as? Int == index,
                event["content_index"] as? Int == 0, let delta = event["delta"] as? String,
                body.utf8.count + delta.utf8.count <= 65_536
            else { throw VoiceServiceError.invalidCall }
            body += delta
            // A spoken answer can span many deltas. Only signal first content.
            // The parser still requires a complete line before releasing any input.
            if complete == nil, let space = body.prefix(8).firstIndex(of: " "),
                ["answer", "finish", "blocked", "ask"].contains(String(body[..<space])),
                body[space...].contains(where: { !$0.isWhitespace })
            {
                turn.receivedReply()
            }
            if incremental { try deliver(delta) }
        case "response.completed":
            ended = true
            guard let response = event["response"] as? [String: Any], response["status"] as? String == "completed",
                let output = response["output"] as? [[String: Any]], let index, output.indices.contains(index),
                output.filter({ $0["type"] as? String != "reasoning" && $0["phase"] as? String != "commentary" }).count
                    == 1,
                let message, output[index]["id"] as? String == message,
                output[index]["role"] as? String == "assistant", output[index]["type"] as? String == "message",
                output[index]["status"] as? String == "completed",
                output[index]["phase"] == nil || output[index]["phase"] is NSNull
                    || output[index]["phase"] as? String == "final_answer",
                let parts = output[index]["content"] as? [[String: Any]], parts.count == 1,
                parts[0]["type"] as? String == "output_text", let text = parts[0]["text"] as? String,
                text.utf8.elementsEqual(body.utf8)
            else { throw VoiceServiceError.invalidCall }
            if !incremental { try deliver(body) }
            // Only an intact final envelope can terminate a last line without LF.
            if !body.hasSuffix("\n") { try deliver("\n") }
            try decoder.finish()
            guard !parser.pendingPointer else { throw VoiceServiceError.incomplete }
            guard let complete else { throw VoiceServiceError.invalidCall }
            // A model may have put all actions in commentary, then concluded it had
            // no device. Recover the missing final-channel instruction without executing commentary.
            if !commentary.isEmpty && !turn.started && complete.name == "voice_reply",
                body.hasPrefix("blocked ")
            {
                throw VoiceServiceError.invalidCall
            }
            return complete
        default: break
        }
        return nil
    }
}
