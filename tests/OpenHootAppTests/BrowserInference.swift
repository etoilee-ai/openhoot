import Foundation
import OpenHootConnectorContracts
import XCTest

@testable import OpenHootDesktop

/// One signed-in, isolated browser run. Count actual response.create messages
/// (including repairs) before writing to the socket. No HTTP or other clients.
@MainActor
final class BrowserInference: VoiceModel {
    private let plan: ChatGPTPlan
    private let primary: Meter
    private let secondary: Meter
    private let first: VoiceSocket
    private let sockets: VoiceSockets

    private var session: ChatGPTPlan.Session

    init(plan: ChatGPTPlan, app: HeadlessChrome, session: ChatGPTPlan.Session) throws {
        self.session = session
        let env = ProcessInfo.processInfo.environment
        guard let max = Int(env["OPENHOOT_GAME_LIMIT"] ?? "800"), (1...1000).contains(max) else {
            throw VoiceServiceError.limit
        }
        self.plan = plan
        let run = Run(app: app, limit: max, named: env["OPENHOOT_GAME_NAMED_STREAM"] == "1")
        let primary = Meter(run: run, lane: 1)
        let secondary = Meter(run: run, lane: 2)
        self.primary = primary
        self.secondary = secondary
        first = VoiceSocket { MeteredWire($0, meter: primary) }
        let second = VoiceSocket { MeteredWire($0, meter: secondary) }
        sockets = VoiceSockets(primary: first, secondary: second)
        app.trace("budget", ["limit": max])
    }

    func prepareConnection() { sockets.prepare(session) }

    func closeVoice() {
        primary.withdrawCurrent()
        secondary.withdrawCurrent()
        sockets.close()
    }

    func respond(
        _ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> VoiceCompletion {
        let session = try await plan.session(forVoice: true)
        guard session.model.isTerra, request.judge == nil, request.draft == nil else {
            throw VoiceServiceError.unsupported
        }
        try Task.checkCancellation()
        guard request.flight?.retired != true else { throw CancellationError() }
        self.session = session
        let socket = sockets.select(for: request, session: session)
        let meter = socket === first ? primary : secondary
        let index = try meter.expect(request)
        do {
            while true {
                do {
                    let result = try await MeteredWire.$index.withValue(index) {
                        try await socket.respond(request, session: session, progress: progress)
                    }
                    try meter.validate(index)
                    guard let response = result else { throw VoiceServiceError.network }
                    var record: [String: Any] = ["index": index, "tool": response.name]
                    if response.name == "steer" {
                        guard request.surface != nil,
                            let args = try JSONSerialization.jsonObject(with: Data(response.arguments.utf8))
                                as? [String: Any],
                            let key = args["direction"] as? String, VoiceSteering.Step.directions.contains(key)
                        else { throw VoiceServiceError.invalidCall }
                        record["direction"] = key
                    }
                    if response.name == "voice_reply", request.focus != nil {
                        record["overview"] = true
                    }
                    meter.answered(record, index: index)
                    return response
                } catch {
                    try meter.validate(index)
                    // Only the first synthetic game instruction can negotiate
                    // a named stream. No generated response can be replayed.
                    guard meter.run.named, meter.refusedName, index == 1 else { throw error }
                    meter.run.named = false
                    meter.run.app.trace("unnamed_retry")
                }
            }
        } catch {
            if Task.isCancelled || request.flight?.retired == true { meter.withdraw(index) }
            throw error
        }
    }

    /// Both sockets debit this one counter before any send, including repairs and retries.
    @MainActor
    private final class Run {
        let app: HeadlessChrome
        let limit: Int
        var named: Bool
        var index = 0
        var count = 0

        init(app: HeadlessChrome, limit: Int, named: Bool) {
            self.app = app
            self.limit = limit
            self.named = named
        }
    }

    @MainActor
    private final class Meter {
        let run: Run
        let lane: Int
        private var flight: VoiceFlight?
        private var active: Int?
        private var image: Data?
        private var sawResponse = false
        private var sawText = false
        private var independent = false
        private(set) var refusedName = false

        init(run: Run, lane: Int) {
            self.run = run
            self.lane = lane
        }

        func expect(_ request: VoiceModelRequest) throws -> Int {
            guard active == nil else { throw VoiceServiceError.unavailable }
            let shot = request.surface
            if request.step != nil, shot == nil { throw DesktopView.stale }
            let index = run.index + 1
            independent = request.independentFrame
            image = request.focus?.jpeg ?? shot?.data
            var metrics: [String: Any] = [
                "index": index, "imageBytes": shot?.data.count ?? 0, "directional": request.step != nil,
                "focused": request.focus != nil, "sentImageBytes": image?.count ?? 0,
                "reviewingWindow": request.reviewingWindow, "lane": lane,
            ]
            if let shot {
                metrics["sourceFrame"] = try run.app.sourceFrame(for: shot)
                if let focus = request.focus {
                    guard let area = request.step?.region, let derived = VoiceFrame.focus(shot, region: area),
                        focus.source == shot.view, derived.jpeg == focus.jpeg
                    else { throw DesktopView.stale }
                }
            }
            run.index = index
            active = index
            flight = request.flight
            flight?.onRetire = { [weak self] in self?.withdraw(index) }
            run.app.trace("request", metrics)
            return index
        }

        func validate(_ index: Int) throws {
            guard active == index, !Task.isCancelled, flight?.retired != true else { throw CancellationError() }
        }

        func withdrawCurrent() {
            if let active { withdraw(active) }
        }

        func withdraw(_ index: Int) {
            finish("withdrawn", index: index, record: ["index": index])
        }

        // A response observed on the wire can still lose the race with a changed scene.
        // Log it only after the harness accepts it. A withdrawal is recorded synchronously.
        func answered(_ record: [String: Any], index: Int) {
            image = nil
            if let flight {
                flight.onAccept = { [weak self] in self?.finish("response", index: index, record: record) }
            } else {
                finish("response", index: index, record: record)
            }
        }

        private func finish(_ event: String, index: Int, record: [String: Any]) {
            guard active == index else { return }
            active = nil
            image = nil
            flight = nil
            run.app.trace(event, record)
        }

        func check(_ text: String) throws -> String {
            guard let index = MeteredWire.index else { throw VoiceServiceError.format }
            try validate(index)
            guard run.count < run.limit else { throw VoiceServiceError.limit }
            guard var object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                object["type"] as? String == "response.create", object["store"] as? Bool == false,
                object["model"] as? String == ChatGPTModel.terra, (object["tools"] as? [Any])?.isEmpty == true,
                (object["reasoning"] as? [String: String])?["effort"] == "none",
                !independent || object["previous_response_id"] == nil,
                let input = object["input"] as? [[String: Any]]
            else { throw VoiceServiceError.format }
            let urls = input.compactMap { $0["content"] as? [[String: Any]] }.flatMap { $0 }
                .compactMap { $0["image_url"] as? String }
            if let image {
                guard urls.count == 1, urls[0] == "data:image/jpeg;base64," + image.base64EncodedString()
                else { throw DesktopView.stale }
            }
            let named = run.named
            if named { object["stream_id"] = "voice" }
            let payload =
                named ? String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) : text
            run.count += 1
            refusedName = false
            sawResponse = false
            sawText = false
            run.app.trace(
                "wire",
                [
                    "index": index, "number": run.count, "lane": lane, "bytes": payload.utf8.count,
                    "parent": object["previous_response_id"] != nil, "named": named,
                    "matched": image != nil, "images": urls.count, "inputItems": input.count,
                ])
            return payload
        }

        func observe(_ text: String) {
            // The transport may drain a withdrawn reply to keep its socket warm.
            // Its events cannot update a later measurement or negotiate a retry.
            guard let index = MeteredWire.index, active == index, !Task.isCancelled, flight?.retired != true,
                let event = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                let type = event["type"] as? String
            else { return }
            if type == "error" || type == "response.failed" {
                let error = VoiceTestAccount.diagnose(event)
                refusedName = type == "error" && run.named && !sawResponse && error.refusesStream
                run.app.trace("service_error", ["category": error.code, "refusedName": refusedName])
            }
            if type == "response.output_text.delta", !sawText {
                sawText = true
                run.app.trace("first_text", ["index": index])
            }
            if !sawResponse, type.hasPrefix("response.") {
                sawResponse = true
                run.app.trace("first_event", ["index": index, "echo": event["stream_id"] as? String == "voice"])
            }
        }
    }

    private final class MeteredWire: VoiceWire {
        // Carries the sending task's own request identity through every async receive.
        @TaskLocal static var index: Int?
        let base: VoiceWebSocket
        let meter: Meter
        init(_ request: URLRequest, meter: Meter) {
            self.meter = meter
            base = VoiceWebSocket(request)
        }
        func ping(_ completion: @escaping @Sendable (Error?) -> Void) { base.ping(completion) }
        func close() { base.close() }
        func send(_ payload: String) async throws {
            let checked = try await meter.check(payload)
            try Task.checkCancellation()
            try await base.send(checked)
        }
        func receive() async throws -> String {
            let line = try await base.receive()
            await meter.observe(line)
            return line
        }
    }
}
