import Foundation
import ImageIO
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
        @Test func routerForwardsDesktopAndHostedSearchAndPreservesEffort() throws {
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
            #expect(tools.compactMap { $0["type"] as? String } == ["function", "openrouter:web_search"])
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
            let saved = SkydiveRouterLane.remember(input, [["type": "reasoning"], ["type": "message"]])
            #expect(saved.count == 3)
            #expect(saved[0]["content"] as? String == "evidence")
            #expect(saved[1]["output"] as? String == "evidence")
            #expect(saved[1]["call_id"] as? String == "one")
            #expect(saved[2]["type"] as? String == "message")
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
        var created = [SkydiveLane]()
        var wires = [SkydiveLane: Wire]()
        var commands = [String]()
        var allowMotion: @MainActor () -> Bool = { true }
        lazy var transport = SkydiveInferenceTransport(
            selection: .init(model: "sample", effort: .high),
            makeLane: { [weak self] key in
                self?.created.append(key)
                return Lane(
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
            transport.handle(
                ticket: UUID(), lane: lane, command: command, allowImages: images,
                allowActions: actions, allowMotion: allowMotion
            ) { signal.yield($0) }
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

        func open(_ lane: SkydiveLane, actions: Bool = false) async throws -> UUID {
            guard case .opened(let id) = try await request(lane, .open, actions: actions) else {
                throw VoiceServiceError.format
            }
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

    private func motionPNG(width: Int = 512, height: Int = 256, binary: Bool = false) throws -> String {
        // Deterministic texture, drawn in memory without reading the desktop.
        let bitmap = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(bitmap.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        var seed: UInt64 = 11
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            for channel in 0..<3 {
                pixels[offset + channel] = binary ? UInt8(seed >> 63) * 255 : UInt8(seed >> 59)
            }
        }
        return try encodedPNG(bitmap)
    }

    private func encodedPNG(_ bitmap: CGContext) throws -> String {
        let bytes = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(bitmap.makeImage()), nil)
        try #require(CGImageDestinationFinalize(writer))
        return "data:image/png;base64," + (bytes as Data).base64EncodedString()
    }

    private func frame(_ label: String, _ image: String) -> Object {
        [
            "role": "user",
            "content": [["type": "input_text", "text": label], ["type": "input_image", "image_url": image]],
        ]
    }

    // A textured plane and an independently movable patch, in top-left screen coordinates.
    private func scene(
        dx: Int = 0, dy: Int = 0, relativeX: Int = 0, relativeY: Int = 0,
        seed: Int = 0, flat: Bool = false, scale: Int = 1, fixedBorder: Bool = false
    ) throws -> String {
        let width = 144 * scale
        let height = 96 * scale
        let bitmap = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let pixels = try #require(bitmap.data).bindMemory(to: UInt8.self, capacity: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let fixed = fixedBorder && (min(x, width - x) < width / 8 || min(y, height - y) < height / 8)
                let u = x / scale - (fixed ? 0 : dx)
                let v = y / scale - (fixed ? 0 : dy)
                let patch = (60..<106).contains(u - relativeX) && (25..<64).contains(v - relativeY)
                let index = patch ? (v - relativeY + 256) * 512 + u - relativeX : (v + 64) * 512 + u
                var hash = UInt32(index + seed) &* 0x9e37_79b1
                hash ^= hash >> 16
                hash &*= 0x85eb_ca6b
                pixels[y * width + x] = flat ? UInt8(seed) : UInt8(hash >> 24)
            }
        }
        return try encodedPNG(bitmap)
    }

    private func motionText(_ previous: String, _ current: String) async throws -> String {
        let input = [previous, current].map { image -> Object in
            [
                "role": "user",
                "content": [["type": "input_text", "text": "Original"], ["type": "input_image", "image_url": image]],
            ]
        }
        let pair = try #require(SkydiveMotionImages(input))
        let messages = try await pair.messages()
        let content = try #require(messages.last?["content"] as? [[String: String]])
        return try #require(content.first?["text"])
    }

    @Test func motionSeparatesViewportShiftAndRelativeMovement() async throws {
        let before = try scene(scale: 4)
        let shifted = try scene(dx: 10, dy: -10, scale: 4)
        let text = try await motionText(before, shifted)
        #expect(text.contains("Dominant (7,-10)."))
        #expect(!text.contains("Local"))
        #expect(text.hasSuffix("\nOriginal"))
        let moved = try scene(dx: 5, dy: -4, relativeX: -12, relativeY: 6, scale: 4)
        let both = try await motionText(before, moved)
        #expect(both.contains("Dominant (3,-4)."))
        #expect(both.contains("moved (-8,6) relative to dominant."))
        let local = try await motionText(before, scene(relativeX: -6, relativeY: 6, scale: 4))
        #expect(local.contains("Dominant (0,0)."))
        #expect(local.contains("moved (-4,6) relative to dominant."))
    }

    @Test func motionOmitsStaticUnrelatedAndIncomparableViews() async throws {
        let before = try scene()
        for other in [before, try scene(seed: 500_000), try scene(dx: 10, scale: 2)] {
            #expect(try await motionText(before, other) == "Original")
        }
        #expect(try await motionText(scene(flat: true), scene(seed: 125, flat: true)) == "Original")
    }

    @Test func stationaryBorderDoesNotTurnViewportMotionIntoLocalMotion() async throws {
        let text = try await motionText(scene(fixedBorder: true), scene(dx: 5, dy: 5, fixedBorder: true))
        #expect(text.contains("Dominant (3,5)."))
        #expect(!text.contains("Local"))
    }

    @Test func largeSingleViewKeepsFullResolutionAndNeverExpandsPairAuthority() async throws {
        let fixture = Fixture()
        defer { fixture.transport.close() }
        let id = try await fixture.open(.control)
        let wire = try #require(fixture.wires[.control])
        let png = try motionPNG(width: 1024, height: 384)
        let source = try #require(Data(base64Encoded: String(png.dropFirst("data:image/png;base64,".count))))
        try #require(source.count > SkydiveRequest.screenshotChunkBytes)
        let question = frame("Read the label at the given coordinates.", png)
        let request = try create(id, ["input": [question]])
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, request, actions: true)
        }
        var checks = 0
        fixture.allowMotion = {
            checks += 1
            return checks == 1
        }
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, request, images: true, actions: true)
        }
        #expect(checks == 2 && wire.sent.isEmpty)
        fixture.allowMotion = { true }
        let pair = try create(id, ["input": [question, question]])
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, pair, images: true, actions: true)
        }
        _ = try await fixture.request(.control, request, images: true, actions: true)
        let sent = try #require(wire.sent.last)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? Object)
        let input = try #require(body["input"] as? [Object])
        let content = try #require(input.first?["content"] as? [[String: String]])
        #expect(input.count == 1 && content.first?["text"] == "Read the label at the given coordinates.")
        let url = try #require(content.last?["image_url"])
        let prefix = "data:image/jpeg;base64,"
        try #require(url.hasPrefix(prefix))
        let bytes = try #require(Data(base64Encoded: String(url.dropFirst(prefix.count))))
        let encoded = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
        #expect(bytes.count * 5 <= source.count * 4 && image.width == 1024 && image.height == 384)
        // JPEG is an internal transport choice, never a new helper input format.
        let replay = try create(id, ["input": input])
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, replay, images: true, actions: true)
        }
    }

    @Test func singleViewPreservesSmallOrMoreCompactOriginals() async throws {
        let tiny = try scene(flat: true)
        #expect(SkydiveMotionImages([frame("Small", tiny)]) == nil)
        let png = try motionPNG(width: 768, height: 320, binary: true)
        let view = try #require(SkydiveMotionImages([frame("Fine detail", png)]))
        let messages = try await view.messages()
        let content = try #require(messages.first?["content"] as? [[String: String]])
        #expect(content.last?["image_url"] == png)
    }

    @Test func onlyAuthorizedControlPairsShrinkHistoryAndKeepCurrentResolution() async throws {
        let fixture = Fixture()
        defer { fixture.transport.close() }
        let png = try motionPNG()
        let input = [frame("Before", png), frame("Current", png)]
        let control = try await fixture.open(.control)
        let request = try create(control, ["input": input])
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, request, actions: true)
        }
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, request, images: true)
        }
        let wire = try #require(fixture.wires[.control])
        var checks = 0
        fixture.allowMotion = {
            checks += 1
            return checks == 1
        }
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, request, images: true, actions: true)
        }
        #expect(checks == 2 && wire.sent.isEmpty)
        fixture.allowMotion = { true }
        _ = try await fixture.request(.control, request, images: true, actions: true)
        let sent = try #require(wire.sent.last)
        #expect(sent.utf8.count < 2 * png.utf8.count)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? Object)
        #expect((body["reasoning"] as? Object)?["effort"] as? String == "low")
        let users = try #require(body["input"] as? [Object])
        try #require(users.count == 2)
        for (index, user) in users.enumerated() {
            let content = try #require(user["content"] as? [[String: String]])
            #expect(content.first?["text"] == (index == 0 ? "Before" : "Current"))
            let url = try #require(content.last?["image_url"])
            let prefix = "data:image/jpeg;base64,"
            try #require(url.hasPrefix(prefix))
            let bytes = try #require(Data(base64Encoded: String(url.dropFirst(prefix.count))))
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == (index == 0 ? 384 : 512))
            #expect(image.height == (index == 0 ? 192 : 256))
        }
        let bad = frame("Before", "data:image/png;base64,iVBORw0KGgo=")
        _ = try await fixture.request(
            .control, create(control, ["input": [bad, input[1]]]), images: true, actions: true)
        let fallback = try #require(wire.sent.last)
        let requestBody = try #require(try JSONSerialization.jsonObject(with: Data(fallback.utf8)) as? Object)
        let remaining = try #require(requestBody["input"] as? [Object])
        try #require(remaining.count == 1)
        let content = try #require(remaining[0]["content"] as? [[String: String]])
        #expect(content.first?["text"]?.contains("previous frame is unavailable") == true)
        #expect(content.last?["image_url"] == png)
        let invalidCurrent = try create(control, ["input": [input[0], bad]])
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, invalidCurrent, images: true, actions: true)
        }
        let injected = frame("Before", "data:image/jpeg;base64,/9j/")
        let untrusted = try create(control, ["input": [injected, input[1]]])
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.control, untrusted, images: true, actions: true)
        }
        let main = try await fixture.open(.main)
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await fixture.request(.main, create(main, ["input": input]), images: true, actions: true)
        }
        #expect(fixture.wires[.main]?.sent.isEmpty == true)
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
            try await f.request(.control, .shell("test"), actions: true)
        }
        #expect(f.commands.isEmpty && f.wires[.main]?.sent.count == 1)
        _ = try await f.request(.main, create(id, ["tools": tools]), actions: true)
        let result = try await f.request(.main, .shell("test"), actions: true)
        guard case .chunk(let bytes, true) = result else { throw VoiceServiceError.format }
        #expect(f.commands == ["test"] && String(decoding: bytes, as: UTF8.self) == "sample result")
    }

    @Test func delegatedControlCannotClaimMainToolsEvenDuringAnActiveTurn() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.control)
        for tool in [
            namespace("desktop_click"), namespace("shell"), namespace("desktop_press"), ["type": "web_search"],
        ] {
            let request = try create(id, ["tools": [tool]])
            await #expect(throws: SkydiveCodexIssue.isolation) {
                try await f.request(.control, request, actions: true)
            }
        }
        #expect(f.wires[.control]?.sent.isEmpty == true)
    }

    @Test func reflectionOpensOnDemandForOneTextQuestionWithoutToolsOrHistory() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let main = try await f.open(.main)
        let control = try await f.open(.control)
        _ = try await f.request(.reflection, .close(nil))
        await #expect(throws: SkydiveCodexIssue.isolation) { try await f.open(.reflection) }
        #expect(f.created == [.main, .control])
        let id = try await f.open(.reflection, actions: true)
        let wire = try #require(f.wires[.reflection])
        #expect(id != main && id != control && f.created == [.main, .control, .reflection])
        let image = ["type": "input_image", "image_url": "data:image/png;base64,iVBORw0KGgo="]
        let user = ["role": "user", "content": "A badge appeared"]
        let fields: Object = [
            "instructions": "Describe the change.", "input": [user],
            "text": ["format": SkydiveResponsesAPI.reflectionFormat], "service_tier": "priority",
            "reasoning": ["effort": "high"],
        ]
        let good = try create(id, fields)
        await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.reflection, good) }
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await f.request(.reflection, .shell("test"), actions: true)
        }
        var schema = SkydiveResponsesAPI.reflectionFormat
        schema["strict"] = false
        for extra: Object in [
            ["tools": [namespace("desktop_click")]], ["tools": [namespace("shell")]],
            ["tools": [["type": "web_search"]]], ["input": [["role": "user", "content": [image]] as Object]],
            ["input": [["type": "function_call_output", "output": "details"]]],
            ["input": [user, user]], ["input": []], ["previous_response_id": "other"],
            ["type": "response.steer"], ["generate": false], ["text": ["format": schema]],
            ["instructions": [image]], ["tool_choice": "auto"],
        ] {
            let bad = try create(id, fields.merging(extra) { _, new in new })
            await #expect(throws: SkydiveCodexIssue.isolation) {
                try await f.request(.reflection, bad, images: true, actions: true)
            }
        }
        #expect(wire.sent.isEmpty && f.commands.isEmpty)
        _ = try await f.request(.reflection, good, actions: true)
        let bytes = Data(try #require(wire.sent.first).utf8)
        let body = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
        #expect(body["model"] as? String == "sample")
        #expect((body["reasoning"] as? [String: String])?["effort"] == "low")
        #expect(body["input"] as? [[String: String]] == [user])
        #expect((body["tools"] as? [Object])?.isEmpty == true)
        #expect(f.wires[.main]?.sent.isEmpty == true && f.wires[.control]?.sent.isEmpty == true)
        _ = try await f.request(.reflection, .close(id))
        #expect(!wire.usable && f.wires[.main]?.usable == true && f.wires[.control]?.usable == true)
    }

    @Test func reflectionFiltersIntermediateEventsAndRejectsCallsInTheFinalAnswer() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.reflection, actions: true)
        let wire = try #require(f.wires[.reflection])
        let message: Object = [
            "type": "message", "role": "assistant",
            "content": [["type": "output_text", "text": "public"]],
        ]
        func completed(_ items: [Object]) throws -> Data {
            let response: Object = ["id": "r", "status": "completed", "output": items]
            return try JSONSerialization.data(
                withJSONObject: ["type": "response.completed", "response": response] as Object)
        }
        wire.events = try [
            Data(#"{"type":"response.output_text.delta","delta":"draft"}"#.utf8),
            Data(#"{"type":"response.steer.accepted"}"#.utf8),
            Data(#"{"type":"response.web_search_call.in_progress"}"#.utf8),
            Data(#"{"type":"response.reasoning_summary_text.delta","delta":"note"}"#.utf8),
            completed([["type": "reasoning"], message]),
            completed([["type": "function_call", "name": "shell"], message]),
        ]
        guard case .chunk(let bytes, true) = try await f.request(.reflection, .read(id), actions: true) else {
            throw VoiceServiceError.format
        }
        let response = try #require((try JSONSerialization.jsonObject(with: bytes) as? Object)?["response"] as? Object)
        let output = try #require(response["output"] as? [Object])
        #expect(output.count == 1 && output.first?["role"] as? String == "assistant")
        await #expect(throws: SkydiveCodexIssue.isolation) {
            try await f.request(.reflection, .read(id), actions: true)
        }
    }

    @Test func plannerRejectsImagesEvenWithPermissionInsideToolOutputsAndSteering() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let image = ["type": "input_image", "image_url": "data:image/png;base64,iVBORw0KGgo="]
        let input: [Object] = [["type": "function_call_output", "output": [image]]]
        let steer: Object = ["type": "response.steer", "previous_response_id": "r", "input": input]
        for packet in try [create(id, ["input": input]), .send(id, JSONSerialization.data(withJSONObject: steer))] {
            await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.main, packet, actions: true) }
            await #expect(throws: SkydiveCodexIssue.isolation) {
                try await f.request(.main, packet, images: true, actions: true)
            }
        }
        #expect(f.wires[.main]?.sent.isEmpty == true)
    }

    @Test func mainLaneCannotPublishToolsInTheMiddleOfATurn() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let output: Object = [
            "type": "tool_search_output", "execution": "client", "status": "completed",
            "call_id": "one", "tools": [["type": "function", "name": "desktop_hover"]],
        ]
        let command = try create(id, ["input": [output]])
        await #expect(throws: SkydiveCodexIssue.isolation) { try await f.request(.main, command, actions: true) }
    }

    @Test func subscriptionCollectsCompletedItemsOnceInOutputOrderAndPreservesUsage() async throws {
        let f = Fixture()
        defer { f.transport.close() }
        let id = try await f.open(.main)
        let wire = try #require(f.wires[.main])
        let first: Object = [
            "type": "function_call", "name": "desktop_launch", "namespace": "desktop",
            "status": "completed", "call_id": "c1", "arguments": #"{"app":"Sample"}"#,
        ]
        let second: Object = [
            "type": "function_call", "name": "desktop_press", "namespace": "desktop",
            "status": "completed", "call_id": "c2", "arguments": #"{"combo":"Tab"}"#,
        ]
        for repeated in [false, true] {
            let response: Object = [
                "id": "r", "status": "completed", "output": repeated ? [first, second] : [],
                "usage": ["total_tokens": 47],
            ]
            let events: [Object] = [
                ["type": "response.created", "response": ["id": "r"]],
                ["type": "response.output_item.done", "response_id": "r", "output_index": 1, "item": second],
                ["type": "response.output_item.done", "response_id": "r", "output_index": 0, "item": first],
                ["type": "response.completed", "response": response],
            ]
            wire.events = try events.map { try JSONSerialization.data(withJSONObject: $0) }
            guard case .chunk = try await f.request(.main, .read(id)),
                case .chunk(let bytes, true) = try await f.request(.main, .read(id))
            else { throw VoiceServiceError.format }
            let event = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
            #expect(event["type"] as? String == "response.completed")
            let answer = try #require(event["response"] as? Object)
            let output = try #require(answer["output"] as? [Object])
            #expect(output.compactMap { $0["call_id"] as? String } == ["c1", "c2"])
            #expect(output.first?["arguments"] as? String == first["arguments"] as? String)
            #expect((answer["usage"] as? [String: Int])?["total_tokens"] == 47)
            #expect(wire.events.isEmpty)
        }
    }

    @Test func unfinishedOrMismatchedOutputsCannotSupplyAnAction() throws {
        let start = Data(#"{"type":"response.created","response":{"id":"r"}}"#.utf8)
        let done = Data(#"{"type":"response.completed","response":{"id":"r","status":"completed","output":[]}}"#.utf8)
        let item = Data(
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","status":"completed"}}"#
                .utf8)
        for rejected in [
            [item, item],
            [
                item,
                Data(#"{"type":"response.completed","response":{"id":"other","status":"completed","output":[]}}"#.utf8),
            ],
            [Data(#"{"type":"response.output_item.done","response_id":"other","output_index":0,"item":{}}"#.utf8)],
            [Data(#"{"type":"response.output_item.done","output_index":1,"item":{"type":"message"}}"#.utf8), done],
            [
                Data(
                    #"{"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","status":"incomplete"}}"#
                        .utf8), done,
            ],
        ] {
            var stream = SkydiveResponseOutput()
            _ = try stream.receive(start)
            #expect(throws: VoiceServiceError.format) {
                for packet in rejected { _ = try stream.receive(packet) }
            }
        }
        for terminal in ["response.failed", "response.cancelled", "response.incomplete", "error"] {
            var stream = SkydiveResponseOutput()
            for packet in [start, item, Data(#"{"type":"\#(terminal)"}"#.utf8), start, done] {
                #expect(try stream.receive(packet) == packet)
            }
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
        _ = try await f.request(.control, .cancel(ticket))
        _ = try await f.request(.reflection, .cancel(ticket))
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
