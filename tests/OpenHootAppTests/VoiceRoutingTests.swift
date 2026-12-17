import Foundation
import XCTest

@testable import OpenHootDesktop

/// Opt-in comparison of public Responses WebSocket features. Every message and
/// instruction is synthetic. Do not log account data, response IDs or server text.
@MainActor
final class VoiceRoutingTests: XCTestCase {
    private struct Outcome {
        var responseID: String?
        var streamEcho = false
        var correct = false
        var rejectedField = false
    }

    private func input(_ text: String) -> [[String: Any]] {
        [["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]]
    }

    private func check(
        _ session: ChatGPTPlan.Session, model: String, named: Bool, warm: Bool = false,
        instructions: Bool = true
    ) async throws -> Outcome {
        let url = try XCTUnwrap(URL(string: "wss://api.openai.com/v1/responses"))
        let wire = VoiceWebSocket(VoiceHTTP.request(url, token: session.token))
        let timer = Task {
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            wire.close()
        }
        defer {
            timer.cancel()
            wire.close()
        }
        let label = "\(model) named=\(named) instructions=\(instructions)"
        var body: [String: Any] = [
            "type": "response.create", "store": false, "model": model, "input": input("Reply only with OK."),
        ]
        if instructions { body["instructions"] = "Follow the input exactly." }
        if named { body["stream_id"] = "planner" }
        guard warm else {
            return try await exchange(wire, body: body, label: label, expected: "OK")
        }

        // Only the ungenerated request contains the random word. A plausible
        // answer to the follow-up alone cannot verify inherited context.
        let word = "WARM-\(UUID().uuidString.prefix(8))"
        body["generate"] = false
        body["input"] = input("Remember this synthetic word for my next message: \(word)")
        let warmup = try await exchange(wire, body: body, label: label + " prewarm", expected: nil)
        guard warmup.correct, let parent = warmup.responseID else { throw VoiceServiceError.incomplete }
        body.removeValue(forKey: "generate")
        body["previous_response_id"] = parent
        body["input"] = input("Return only the synthetic word from my preceding message. No additional text.")
        let child = try await exchange(wire, body: body, label: label + " continuation", expected: word)
        guard child.correct, let next = child.responseID, next != parent else { throw VoiceServiceError.incomplete }
        print("routing same_socket=true prewarm_silent=true inherited_context=true")
        return child
    }

    /// Measure each send independently. The very first send includes socket setup.
    private func exchange(
        _ wire: any VoiceWire, body: [String: Any], label: String, expected: String?
    ) async throws -> Outcome {
        let payload = try JSONSerialization.data(withJSONObject: body)
        let start = ContinuousClock.now
        func ms() -> Int {
            let elapsed = start.duration(to: .now).components
            return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
        }
        try Task.checkCancellation()
        print("routing \(label) attempt")
        try await wire.send(String(decoding: payload, as: UTF8.self))
        let sent = ms()
        var first: Int?
        var text = ""
        var textDone = false
        var allEcho = true
        var identity: String?
        while true {
            try Task.checkCancellation()
            let line = try await wire.receive()
            let time = ms()
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let kind = event["type"] as? String
            else { throw VoiceServiceError.format }
            let response = event["response"] as? [String: Any]
            if ["error", "response.failed", "response.incomplete", "response.cancelled"].contains(kind) {
                let detail = VoiceTestAccount.diagnose(event)
                let error = (event["error"] ?? response?["error"]) as? [String: Any] ?? event
                let msg = (error["message"] as? String ?? "").lowercased()
                let param = (error["param"] as? String ?? "").lowercased()
                let allowed = [
                    "stream_id", "generate", "instructions", "model", "input", "store", "previous_response_id",
                ]
                let clues =
                    (allowed + [
                        "unsupported parameter", "not supported", "not allowed", "unknown parameter",
                        "unrecognized", "invalid", "unsupported", "required", "unexpected", "not permitted",
                        "chatgpt", "subscription", "multiplex", "not available", "extra inputs", "unknown field",
                    ]).filter { msg.contains($0) }
                let field = allowed.contains(param) ? param : "-"
                let status = event["status"] as? Int ?? 0
                print(
                    "routing \(label) status=\(status) category=\(detail.code) param=\(field) "
                        + "clues=\(clues) elapsed_ms=\(time)")
                return Outcome(rejectedField: detail.refusesStream)
            }
            guard kind.hasPrefix("response.") else { continue }
            allEcho = allEcho && event["stream_id"] as? String == "planner"
            if let current = response?["id"] as? String ?? event["response_id"] as? String {
                guard (1...256).contains(current.utf8.count), identity == nil || identity == current else {
                    throw VoiceServiceError.stream
                }
                identity = current
            }
            switch kind {
            case "response.output_text.delta":
                guard let chunk = event["delta"] as? String, !textDone else { throw VoiceServiceError.stream }
                if first == nil, !chunk.isEmpty { first = time }
                text += chunk
                guard text.utf8.count <= 1024 else { throw VoiceServiceError.format }
            case "response.output_text.done":
                guard let final = event["text"] as? String, !textDone, text.isEmpty || text == final else {
                    throw VoiceServiceError.stream
                }
                textDone = true
                text = final
            case "response.completed":
                guard let response, response["status"] as? String == "completed",
                    let id = response["id"] as? String, id == identity,
                    let output = response["output"] as? [[String: Any]]
                else { throw VoiceServiceError.stream }
                let correct: Bool
                if let expected {
                    let visible = output.filter { $0["type"] as? String != "reasoning" }
                    guard visible.count == 1, let message = visible.first,
                        message["type"] as? String == "message", message["role"] as? String == "assistant",
                        let parts = message["content"] as? [[String: Any]], parts.count == 1,
                        parts[0]["type"] as? String == "output_text", let final = parts[0]["text"] as? String,
                        text.isEmpty || text == final
                    else { throw VoiceServiceError.stream }
                    correct = final.trimmingCharacters(in: .whitespacesAndNewlines) == expected
                } else {
                    correct = text.isEmpty && output.isEmpty
                }
                print(
                    "routing \(label) completed echo=\(allEcho) correct=\(correct) sent_ms=\(sent) "
                        + "first_delta_ms=\(first ?? -1) completed_ms=\(time)")
                return Outcome(responseID: id, streamEcho: allEcho, correct: correct)
            default: break
            }
        }
    }

    func testSignedRouting() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["OPENHOOT_BROWSER_CHECK"] == "routing", env["CI"] == nil else {
            throw XCTSkip("Explicit subscription check only.")
        }
        do {
            let plan = try await VoiceTestAccount.signIn()
            defer { plan.closeVoice() }
            let session = try await plan.session(forVoice: true)
            let model = session.model.slug
            guard model == ChatGPTModel.terra else { throw VoiceServiceError.terraUnavailable }
            let named = try await check(session, model: model, named: true)
            let control = try await check(session, model: model, named: false)
            guard control.correct else { throw VoiceServiceError.incomplete }
            if !named.streamEcho {
                _ = try await check(session, model: model, named: true, instructions: false)
                let listURL = try XCTUnwrap(URL(string: ChatGPTLogin.resource + "/models"))
                let data = try await VoiceHTTP.fetch(VoiceHTTP.request(listURL, token: session.token))
                let models = try ChatGPTPlan.catalog(data)
                if models.contains(where: { $0.slug == "gpt-6.3-astra" }) {
                    _ = try await check(session, model: "gpt-6.3-astra", named: true, instructions: false)
                    _ = try await check(session, model: "gpt-6.3-astra", named: true)
                }
            }
            _ = try await check(session, model: model, named: false, warm: true)
            XCTAssertTrue(named.rejectedField || named.correct)
        } catch {
            throw VoiceServiceError.failure(error)
        }
    }
}
