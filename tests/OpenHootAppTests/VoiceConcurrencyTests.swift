import Foundation
import XCTest

@testable import OpenHootDesktop

/// Live checks use a fresh OAuth grant scoped to the test process. Never inspect the installed app's account.
@MainActor
enum VoiceTestAccount {
    /// Never print server messages, account details or response IDs. Emit
    /// only a classified code and whether the refusal identifies stream_id.
    static func diagnose(_ event: [String: Any]) -> (code: String, refusesStream: Bool) {
        let response = event["response"] as? [String: Any]
        let info = (event["error"] ?? response?["error"]) as? [String: Any] ?? event
        let code = info["code"] as? String ?? info["type"] as? String ?? ""
        let safe = [
            "invalid_request_error", "unknown_parameter", "unsupported_parameter",
            "rate_limit_exceeded", "invalid_value", "unsupported_value", "invalid_parameter",
            "subscription_sharing_unsupported_capability", "subscription_sharing_route_not_supported",
            "subscription_sharing_usage_limit_exceeded", "invalid_request", "websocket_connection_limit_reached",
            "unsupported_feature", "server_error", "model_not_found", "invalid_model",
        ]
        let note = (info["message"] as? String ?? "").lowercased()
        let field = (info["param"] as? String ?? "").lowercased()
        let identifies = field == "stream_id" || note.contains("stream_id") || note.contains("multiplex")
        let refusal = ["unsupported", "not supported", "not allowed", "unknown", "unrecognized", "invalid"]
            .contains { note.contains($0) }
        let rejectedField = [
            "invalid_request_error", "unknown_parameter", "unsupported_parameter", "invalid_value",
            "unsupported_value", "invalid_parameter", "invalid_request", "unsupported_feature",
            "subscription_sharing_unsupported_capability",
        ].contains(code)
        return (safe.contains(code) ? code : "other", identifies && (rejectedField || code.isEmpty && refusal))
    }

    private struct SocketSample: Sendable {
        let id: String
        let sent: Int
        let created: Int
        let first: Int?
        let last: Int?
        let complete: Int
    }

    private static func ready(_ wire: any VoiceWire) async throws -> Int {
        let start = ContinuousClock.now
        let (pongs, signal) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            signal.finish()
        }
        defer {
            deadline.cancel()
            signal.finish()
        }
        wire.ping { error in signal.yield(error == nil) }
        var next = pongs.makeAsyncIterator()
        guard let received = await next.next() else { throw VoiceServiceError.timeout }
        guard received else { throw VoiceServiceError.network }
        return elapsed(since: start)
    }

    private static func elapsed(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    /// Each wire has one reader and sends exactly one unnamed request. Keep response IDs in memory.
    private static func sample(
        _ wire: any VoiceWire, tag: String, start: ContinuousClock.Instant
    ) async throws -> SocketSample {
        let expected = ([tag] + (1...64).map { String($0) }).joined(separator: " ")
        let payload: [String: Any] = [
            "type": "response.create", "model": ChatGPTModel.terra,
            "store": false, "tools": [], "reasoning": ["effort": "none"],
            "instructions": "Copy the following text exactly, with no additional text or formatting.",
            "input": [["role": "user", "content": expected]],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        try Task.checkCancellation()
        print("dual \(tag) attempt_ms=\(elapsed(since: start))")
        try await wire.send(String(decoding: data, as: UTF8.self))
        let sent = elapsed(since: start)
        var id: String?
        var created: Int?
        var first: Int?
        var last: Int?
        var text = ""
        while true {
            try Task.checkCancellation()
            let line = try await wire.receive()
            let time = elapsed(since: start)
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let kind = event["type"] as? String
            else { throw VoiceServiceError.format }
            if ["error", "response.failed", "response.incomplete", "response.cancelled"].contains(kind) {
                print("dual \(tag) rejected code=\(diagnose(event).code)")
                throw VoiceServiceError.rejected
            }
            let response = event["response"] as? [String: Any]
            if let current = response?["id"] as? String ?? event["response_id"] as? String {
                guard !current.isEmpty, id == nil || id == current else { throw VoiceServiceError.stream }
                id = current
            }
            switch kind {
            case "response.created":
                guard created == nil else { throw VoiceServiceError.stream }
                created = time
            case "response.in_progress":
                print("dual \(tag) in_progress_ms=\(time)")
            case "response.output_text.delta":
                guard let delta = event["delta"] as? String, !delta.isEmpty else { continue }
                if first == nil { first = time }
                last = time
                text += delta
                guard text.utf8.count <= 1024 else { throw VoiceServiceError.format }
            case "response.output_text.done":
                guard let final = event["text"] as? String, text.isEmpty || text == final else {
                    throw VoiceServiceError.stream
                }
                text = final
            case "response.completed":
                guard let id, let created, response?["id"] as? String == id,
                    text.trimmingCharacters(in: .whitespacesAndNewlines) == expected
                else { throw VoiceServiceError.stream }
                print(
                    "dual \(tag) sent_ms=\(sent) created_ms=\(created) first_delta_ms=\(first ?? -1) "
                        + "last_delta_ms=\(last ?? -1) completed_ms=\(time) text_valid=true")
                return SocketSample(id: id, sent: sent, created: created, first: first, last: last, complete: time)
            default: break
            }
        }
    }

    /// Acknowledgements can overlap even if generation is serialized. A positive result requires
    /// overlapping delivery of text deltas. Neither timing measures server-side accelerator use.
    @discardableResult
    static func probeSockets(_ session: ChatGPTPlan.Session) async throws -> Bool {
        guard session.model.isTerra else { throw VoiceServiceError.terraUnavailable }
        let url = try XCTUnwrap(URL(string: "wss://api.openai.com/v1/responses"))
        let request = VoiceHTTP.request(url, token: session.token)
        let a = VoiceWebSocket(request)
        let b = VoiceWebSocket(request)
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            a.close()
            b.close()
        }
        defer {
            deadline.cancel()
            a.close()
            b.close()
        }
        do {
            async let pingA = ready(a)
            async let pingB = ready(b)
            let times = try await (pingA, pingB)
            print("dual ready alpha_ms=\(times.0) bravo_ms=\(times.1)")
            let start = ContinuousClock.now
            async let alpha = sample(a, tag: "ALPHA", start: start)
            async let bravo = sample(b, tag: "BRAVO", start: start)
            let (x, y) = try await (alpha, bravo)
            guard x.id != y.id else { throw VoiceServiceError.stream }
            let end = min(x.complete, y.complete)
            let pending = max(0, end - max(x.sent, y.sent))
            let accepted = max(0, end - max(x.created, y.created))
            var output = 0
            if let firstA = x.first, let firstB = y.first, let lastA = x.last, let lastB = y.last {
                output = max(0, min(lastA, lastB) - max(firstA, firstB))
            }
            let evidence = output > 0 ? "overlapping_text" : "inconclusive"
            print(
                "dual distinct_responses=true client_overlap_ms=\(pending) created_overlap_ms=\(accepted) "
                    + "delta_overlap_ms=\(output) evidence=\(evidence)")
            return output > 0
        } catch {
            throw VoiceServiceError.failure(error)
        }
    }

    static func signIn(onCallback: @escaping @MainActor () -> Void = {}) async throws -> ChatGPTPlan {
        let plan = ChatGPTPlan(
            load: { VoiceProfiles() }, save: { _ in },
            browser: { login in
                let grant = try await ChatGPTBrowser(login: login).signIn(timeout: .seconds(900))
                onCallback()
                return grant
            })
        plan.signIn()
        defer { plan.cancelSignIn() }
        while plan.busy { try await Task.sleep(for: .milliseconds(80)) }
        guard plan.connected, plan.ready else { throw VoiceServiceError.signIn }
        return plan
    }
}

@MainActor
final class VoiceConcurrencyTests: XCTestCase {
    func testTerraSockets() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["OPENHOOT_BROWSER_CHECK"] == "dual", env["CI"] == nil else {
            throw XCTSkip("Run the two-connection check explicitly.")
        }
        let plan = try await VoiceTestAccount.signIn()
        defer { plan.closeVoice() }
        let session = try await plan.session(forVoice: true)
        let overlap = try await VoiceTestAccount.probeSockets(session)
        XCTAssertTrue(overlap, "Both requests completed, but concurrent text delivery was inconclusive.")
    }

    /// Opt in separately from the browser run. Two synthetic text requests, no capture or action tools.
    func testTerraLanes() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["OPENHOOT_BROWSER_CHECK"] == "probe", env["CI"] == nil else {
            throw XCTSkip("Run the signed-in transport check explicitly.")
        }
        let plan = try await VoiceTestAccount.signIn()
        defer { plan.closeVoice() }
        let session = try await plan.session(forVoice: true)
        guard session.model.isTerra else { throw VoiceServiceError.terraUnavailable }
        let url = try XCTUnwrap(URL(string: "wss://api.openai.com/v1/responses"))
        let wire = VoiceWebSocket(VoiceHTTP.request(url, token: session.token))
        let limit = Task {
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            wire.close()
        }
        defer {
            limit.cancel()
            wire.close()
        }
        let start = ContinuousClock.now
        func ms() -> Int {
            let elapsed = start.duration(to: .now).components
            return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
        }
        let inputs = [
            ("alpha", "Write ALPHA then every integer from 1 through 72, separated by spaces. No other text."),
            ("bravo", "Reply with only BRAVO."),
        ]
        for (lane, text) in inputs {
            let payload: [String: Any] = [
                "type": "response.create", "model": session.model.slug, "stream_id": lane,
                "store": false, "tools": [], "reasoning": ["effort": "none"],
                "instructions": "Respond literally to the request.",
                "input": [["role": "user", "content": text]],
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            try await wire.send(String(decoding: data, as: UTF8.self))
            print("probe \(lane) sent \(ms()) ms")
        }

        var started = [String: Int]()
        var first = [String: Int]()
        var done = [String: Int]()
        var replies = [String: String]()
        var responseIDs = [String: String]()
        while done.count < 2 {
            let data = try await wire.receive()
            let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any])
            let kind = try XCTUnwrap(event["type"] as? String)
            let response = event["response"] as? [String: Any]
            if ["error", "response.failed", "response.incomplete", "response.cancelled"].contains(kind) {
                let detail = VoiceTestAccount.diagnose(event)
                print("probe failed \(kind) \(detail.code) stream_id=\(detail.refusesStream)")
                throw VoiceServiceError.rejected
            }
            guard kind.hasPrefix("response.") else { continue }
            guard let lane = event["stream_id"] as? String, inputs.contains(where: { $0.0 == lane }),
                done[lane] == nil
            else { return XCTFail("Missing, unknown or retired stream identifier") }
            if let id = response?["id"] as? String {
                if let prior = responseIDs[lane] { XCTAssertEqual(prior == id, true) }
                responseIDs[lane] = id
            }
            switch kind {
            case "response.created", "response.in_progress":
                let time = ms()
                if kind == "response.in_progress" { started[lane] = time }
                print("probe \(lane) \(kind) \(time) ms")
            case "response.output_text.delta":
                if first[lane] == nil {
                    first[lane] = ms()
                    print("probe \(lane) first_delta \(ms()) ms")
                }
                replies[lane, default: ""] += event["delta"] as? String ?? ""
            case "response.output_text.done":
                if let value = event["text"] as? String { replies[lane] = value }
            case "response.completed":
                done[lane] = ms()
                print("probe \(lane) complete \(ms()) ms")
            default: break
            }
        }
        XCTAssertEqual(Set(responseIDs.values).count, 2)
        XCTAssertTrue(replies["alpha"]?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("ALPHA") == true)
        XCTAssertTrue(replies["bravo"]?.trimmingCharacters(in: .whitespacesAndNewlines) == "BRAVO")
        let finish = try XCTUnwrap(done.values.min())
        let overlap = started.count == 2 ? finish - (started.values.max() ?? finish) : 0
        let interleaved = first.count == 2 && first.values.allSatisfy { $0 < finish }
        print("probe overlap_ms=\(overlap) both_started_output=\(interleaved)")
        XCTAssertTrue(overlap > 0 || interleaved, "Could not verify two active responses on the same socket")
    }
}
