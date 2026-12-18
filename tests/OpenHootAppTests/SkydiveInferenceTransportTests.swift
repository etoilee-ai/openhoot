import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveInferenceTransportTests {
    private typealias Object = [String: Any]
    private typealias Command = SkydiveWireCommand
    private typealias Reply = SkydiveWireReply
    private typealias Lane = SkydiveResponseLane

    #if DEBUG
        @Test func routerFlattensDesktopFunctionsWithoutLosingClientLookupOrChangingEffort() throws {
            let raw: Object = [
                "tools": [
                    namespace("desktop_snapshot"), ["type": "tool_search", "execution": "client"],
                    ["type": "web_search"],
                ],
                "previous_response_id": "local-only", "reasoning": ["effort": "none"], "service_tier": "priority",
            ]
            let bytes = try SkydiveRouterLane.payload(raw, input: [])
            let request = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
            let tools = try #require(request["tools"] as? [Object])
            #expect(tools.compactMap { $0["type"] as? String } == ["function", "tool_search"])
            #expect((request["reasoning"] as? Object)?["effort"] as? String == "none")
            #expect(request["previous_response_id"] == nil)
            #expect(request["store"] as? Bool == false)
            #expect((request["provider"] as? Object)?["allow_fallbacks"] as? Bool == false)
        }

        @Test func routerDropsBothKindsOfOldImagesAndPreservesCallPairing() throws {
            let parts = [["type": "input_text", "text": "evidence"], ["type": "input_image", "image_url": "private"]]
            let input: [Object] = [
                ["role": "user", "content": parts],
                ["type": "function_call_output", "call_id": "one", "output": parts],
            ]
            let saved = SkydiveRouterLane.remember(input, [["type": "reasoning"], ["type": "tool_search_call"]])
            #expect(saved.count == 3)
            #expect(saved[0]["content"] as? String == "evidence")
            #expect(saved[1]["output"] as? String == "evidence")
            #expect(saved[1]["call_id"] as? String == "one")
            #expect(saved[2]["type"] as? String == "tool_search_call")
        }
    #endif

    @MainActor private final class Wire: Lane.Wire {
        var usable = true
        var status: Int?
        var sent = [String]()
        var events = [Data]()
        var pending: Lane.Reply<Data>?
        let waiting = AsyncStream<Void>.makeStream()

        func ping(_ reply: @escaping Lane.Reply<Void>) { reply(.success(())) }
        func close() {
            usable = false
            waiting.continuation.finish()
        }

        func send(_ text: String, reply: @escaping Lane.Reply<Void>) {
            sent.append(text)
            reply(.success(()))
        }

        func receive(_ reply: @escaping Lane.Reply<Data>) {
            if events.isEmpty {
                pending = reply
                waiting.continuation.yield()
            } else {
                reply(.success(events.removeFirst()))
            }
        }
    }

    @MainActor private final class Fixture {
        var wires = [SkydiveLane: Wire]()
        var commands = [String]()
        lazy var transport = SkydiveInferenceTransport(
            selection: .init(model: "sample", effort: .high),
            makeLane: { key in
                Lane(
                    readTimeout: .seconds(3),
                    authenticate: { model in
                        .init(
                            client: "local", token: "sample",
                            model: .init(
                                slug: model, displayName: model, visibility: "list", supportedReasoningLevels: nil,
                                inputModalities: ["image"]))
                    }, current: { _ in true },
                    open: { [weak self] _ in
                        let wire = Wire()
                        self?.wires[key] = wire
                        return wire
                    })
            },
            run: { [weak self] command in
                self?.commands.append(command)
                return "sample result"
            }, availableEfforts: { [.high, .low] })

        func request(
            _ lane: SkydiveLane, _ command: Command, images: Bool = false, actions: Bool = false
        ) async throws -> Reply {
            let (events, signal) = AsyncStream<Reply>.makeStream()
            let deadline = Task {
                try await Task.sleep(for: .seconds(5))
                signal.finish()
            }
            defer { deadline.cancel() }
            transport.handle(ticket: UUID(), lane: lane, command: command, allowImages: images, allowActions: actions) {
                signal.yield($0)
            }
            var data = Data()
            for await event in events {
                switch event {
                case .failed(let issue): throw issue
                case .chunk(let bytes, let last):
                    #expect(bytes.count <= SkydiveRequest.screenshotChunkBytes)
                    data.append(bytes)
                    if last { return .chunk(data, last: true) }
                default: return event
                }
            }
            throw VoiceServiceError.timeout
        }

        func open(_ lane: SkydiveLane) async throws -> UUID {
            guard case .opened(let id) = try await request(lane, .open) else { throw VoiceServiceError.format }
            return id
        }
    }

    private func create(_ id: UUID, _ extras: Object = [:]) throws -> Command {
        let base: Object = [
            "type": "response.create", "model": "sample", "store": false,
            "input": [], "tools": [], "reasoning": ["effort": "none"],
        ]
        return .send(id, try JSONSerialization.data(withJSONObject: base.merging(extras) { _, new in new }))
    }

    private func namespace(_ name: String) -> Object {
        ["type": "namespace", "name": "desktop", "tools": [["type": "function", "name": name]]]
    }

    @Test func warmupAllowsDefinitionsButGenerationAndShellRequireActiveMainScope() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let tools = [namespace("shell"), ["type": "web_search"]]
        _ = try await f.request(.main, create(id, ["tools": tools, "generate": false]))
        for extra: Object in [[:], ["generate": 0], ["generate": false, "input": "some text"]] {
            let packet = try create(id, extra)
            await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.main, packet) }
        }
        for extra: Object in [
            ["model": "other"], ["store": true], ["store": 0], ["type": "other"],
            ["tools": [["type": "function", "name": "shell"]]],
        ] {
            let packet = try create(id, extra)
            await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.main, packet, actions: true) }
        }
        await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.main, .shell("test")) }
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await f.request(.review, .shell("test"), actions: true)
        }
        #expect(f.commands.isEmpty && f.wires[.main]?.sent.count == 1)
        _ = try await f.request(.main, create(id, ["tools": tools]), actions: true)
        let result = try await f.request(.main, .shell("test"), actions: true)
        guard case .chunk(let bytes, true) = result else { throw VoiceServiceError.format }
        #expect(f.commands == ["test"] && String(decoding: bytes, as: UTF8.self) == "sample result")
    }

    @Test func proposalsStayIsolatedAndUseAnAvailableAuxiliaryEffort() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.prediction)
        let call = try create(id, ["tools": [namespace("desktop_click")]])
        _ = try await f.request(.prediction, call)
        let sent = try #require(f.wires[.prediction]?.sent.first)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? Object)
        #expect((body["reasoning"] as? Object)?["effort"] as? String == "low")
        for tool in [namespace("shell"), namespace("desktop_press"), ["type": "web_search"]] {
            let request = try create(id, ["tools": [tool]])
            await #expect(throws: SkydiveCodexIssue.isolation) {
                try await f.request(.prediction, request, actions: true)
            }
        }
        let surface = try await f.open(.surface)
        let packet = try create(surface, ["tools": [namespace("desktop_click")]])
        await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.surface, packet, actions: true) }
        #expect(f.wires[.surface]?.sent.isEmpty == true && f.wires[.prediction]?.sent.count == 1)
    }

    @Test func screenshotsRequirePermissionEvenInsideToolOutputsAndSteering() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let image = ["type": "input_image", "image_url": "data:image/png;base64,iVBORw0KGgo="]
        let input: [Object] = [["type": "function_call_output", "output": [image]]]
        let steer: Object = ["type": "response.steer", "previous_response_id": "r", "input": input]
        for packet in try [create(id, ["input": input]), .send(id, JSONSerialization.data(withJSONObject: steer))] {
            await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.main, packet, actions: true) }
            _ = try await f.request(.main, packet, images: true, actions: true)
        }
        #expect(f.wires[.main]?.sent.count == 2)
    }

    @Test func lookupOnlyReturnsDesktopFunctionsOnAnActiveMainLane() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let deferred: Object = ["type": "function", "name": "desktop_hover", "defer_loading": true]
        func output(_ tool: Object) -> Object {
            [
                "type": "tool_search_output", "execution": "client", "status": "completed",
                "call_id": "one", "tools": [tool],
            ]
        }
        let command = try create(id, ["input": [output(deferred)]])
        _ = try await f.request(.main, command, actions: true)
        let review = try create(try await f.open(.review), ["input": [output(deferred)]])
        await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.review, review, actions: true) }
        for tool in [["type": "function", "name": "shell"], ["type": "computer_use_preview"]] {
            let injected = try create(id, ["input": [output(tool)]])
            await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.main, injected, actions: true) }
        }
    }

    @Test func onlyLeadingObservationItemsAreForwardedBeforeTheTerminalEvent() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        func item(_ name: String, _ index: Int) throws -> Data {
            let event: Object = [
                "type": "response.output_item.done", "output_index": index,
                "item": ["type": "function_call", "name": name, "status": "completed"],
            ]
            return try JSONSerialization.data(withJSONObject: event)
        }
        let read = try item("desktop_snapshot", 0)
        f.wires[.main]?.events = try [item("desktop_press", 0), item("desktop_snapshot", 1), read]
        guard case .chunk(let event, true) = try await f.request(.main, .read(id)) else {
            throw VoiceServiceError.format
        }
        #expect(event == read)
    }

    @Test func readDropsNoiseAndReassemblesLargeMessagesButStreamsControlText() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let delta = Data(#"{"type":"response.output_text.delta","delta":"x"}"#.utf8)
        let completed = try JSONSerialization.data(withJSONObject: [
            "type": "response.completed", "value": String(repeating: "x", count: 750_000),
        ])
        f.wires[.main]?.events = [Data(#"{"type":"response.in_progress"}"#.utf8), delta, completed]
        guard case .chunk(let bytes, true) = try await f.request(.main, .read(id)) else {
            throw VoiceServiceError.format
        }
        #expect(bytes == completed)
        let control = try await f.open(.control)
        let message = Data(
            #"{"type":"response.output_item.added","output_index":0,"item":{"id":"m","type":"message","role":"assistant"}}"#
                .utf8)
        let text = Data(
            #"{"type":"response.output_text.delta","response_id":"r","item_id":"m","output_index":0,"content_index":0,"delta":"x"}"#
                .utf8)
        f.wires[.control]?.events = [
            Data(#"{"type":"response.created","response":{"id":"r"}}"#.utf8), message, text, delta,
        ]
        _ = try await f.request(.control, .read(control))
        guard case .chunk(let part, true) = try await f.request(.control, .read(control)) else {
            throw VoiceServiceError.format
        }
        #expect(part == text)
        await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.control, .read(control)) }
    }

    @Test func cancellationAndCloseOnlyAffectTheirOwnLaneAndConnection() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let old = try #require(f.wires[.main])
        let ticket = UUID()
        f.transport.handle(ticket: ticket, lane: .main, command: .read(id), allowImages: false, allowActions: false) {
            _ in Issue.record("Cancelled operation delivered a stale event")
        }
        var started = old.waiting.stream.makeAsyncIterator()
        let reading = await started.next() != nil
        try #require(reading)
        _ = try await f.request(.surface, .cancel(ticket))
        #expect(old.usable)
        _ = try await f.request(.main, .cancel(ticket))
        let ended = await started.next() == nil
        try #require(ended && !old.usable)
        let current = try await f.open(.main)
        _ = try await f.request(.main, .close(id))
        old.pending?(.failure(URLError(.networkConnectionLost)))
        _ = try await f.request(.main, create(current), actions: true)
        #expect(id != current && !old.usable && f.wires[.main]?.sent.count == 1)
    }
}
