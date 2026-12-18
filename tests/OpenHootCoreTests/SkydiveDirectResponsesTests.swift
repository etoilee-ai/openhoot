import CoreGraphics
import Foundation
import ImageIO
import OpenHootConfiguration
import OpenHootContracts
import XCTest

@testable import OpenHootApplication
@testable import OpenHootExecution

@MainActor
final class SkydiveDirectResponsesTests: XCTestCase {
    private typealias Object = [String: Any]
    private let frames = [
        #"{"type":"response.created","response":{"id":"r"}}"#,
        #"{"type":"response.output_item.added","output_index":0,"item":{"type":"message","role":"assistant","id":"m"}}"#,
        #"{"type":"response.output_text.delta","item_id":"m","output_index":0,"content_index":0,"delta":"a"}"#,
        #"{"type":"response.output_text.delta","item_id":"m","output_index":0,"content_index":0,"delta":"b"}"#,
        """
        {"type":"response.completed","response":{"id":"r","status":"completed",
        "usage":{"input_tokens":70,"input_tokens_details":{"cached_tokens":20},"output_tokens":2},"output":[
        {"id":"m","type":"message","role":"assistant","content":[{"type":"output_text","text":"ab"}]}]}}
        """,
    ]

    func testWarmSocketStreamsIndependentDecisionsWithoutTools() async throws {
        let wire = FakeWire(frames)
        var opens = 0
        let client = SkydiveDirectResponses(apiKey: "test", model: "test-model") { request in
            opens += 1
            XCTAssertEqual(request.url?.absoluteString, "wss://api.openai.com/v1/responses")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
            return wire
        }
        client.prepare()
        XCTAssertEqual(opens, 1)
        XCTAssertTrue(wire.sent.isEmpty)
        var deltas = [String]()
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let answer = try await client.stream(instructions: "rules", prompt: "one", png: png) { text in
            deltas.append(text)
            XCTAssertEqual(wire.frames.count, 3 - deltas.count)
        }
        XCTAssertEqual(answer, "ab")
        XCTAssertEqual(client.usage, ["inputTokens": 70, "cachedInputTokens": 20, "outputTokens": 2])
        XCTAssertEqual(deltas, ["a", "b"])
        wire.frames = frames
        _ = try await client.stream(instructions: "rules", prompt: "two", png: nil) { _ in }
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(wire.sent.count, 2)
        for (index, text) in wire.sent.enumerated() {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object)
            XCTAssertEqual(json["type"] as? String, "response.create")
            XCTAssertEqual(json["model"] as? String, "test-model")
            XCTAssertEqual(json["store"] as? Bool, false)
            XCTAssertEqual(json["tool_choice"] as? String, "none")
            XCTAssertEqual((json["tools"] as? [Object])?.count, 0)
            XCTAssertNil(json["previous_response_id"])
            let input = try XCTUnwrap(json["input"] as? [Object])
            XCTAssertEqual(input.count, 1)
            let parts = try XCTUnwrap(input.first?["content"] as? [Object])
            XCTAssertEqual(parts.first?["text"] as? String, index == 0 ? "one" : "two")
            XCTAssertEqual(parts.count, index == 0 ? 2 : 1)
            if index == 0 {
                XCTAssertEqual(
                    parts.last?["image_url"] as? String, "data:image/png;base64," + png.base64EncodedString())
            }
        }
        client.close()
        client.prepare()
        XCTAssertTrue(wire.closed)
        XCTAssertEqual(opens, 1)
    }

    func testErrorOrUnexpectedItemNeverReplaysPartialDecision() async throws {
        for failure in [
            #"{"type":"error","error":{"message":"private data"}}"#,
            #"{"type":"response.output_item.added","item":{"type":"function_call"}}"#,
            #"{"type":"response.output_text.delta","item_id":"other","output_index":0,"content_index":0,"delta":"x"}"#,
            try XCTUnwrap(frames.last),
        ] {
            let wire = FakeWire(Array(frames.prefix(3)) + [failure])
            let client = SkydiveDirectResponses(apiKey: "test", model: "model") { _ in wire }
            var deltas = [String]()
            do {
                _ = try await client.stream(instructions: "", prompt: "one", png: nil) { deltas.append($0) }
                XCTFail("Accepted an invalid stream")
            } catch let issue as SkydiveCodexIssue {
                XCTAssertTrue(issue == .isolation || issue == .connection)
            }
            XCTAssertEqual(deltas, ["a"])
            XCTAssertTrue(wire.closed)
            XCTAssertEqual(wire.sent.count, 1)
        }
    }

    func testCancellationAndRevocationCloseBlockedRead() async throws {
        for revoke in [false, true] {
            let wire = FakeWire([])
            let client = SkydiveDirectResponses(apiKey: "test", model: "model") { _ in wire }
            let task = Task {
                try await client.stream(instructions: "", prompt: "one", png: nil) { _ in XCTFail() }
            }
            for await _ in wire.reading.stream {}
            if revoke { client.close() } else { task.cancel() }
            do {
                _ = try await task.value
                XCTFail("Returned an answer after cancellation")
            } catch is CancellationError {}
            XCTAssertTrue(wire.closed)
            XCTAssertEqual(wire.sent.count, 1)
        }
    }

    func testInvalidCredentialAndImageNeverOpenSocket() async throws {
        for key in ["", "invalid\nkey", "test"] {
            let client = SkydiveDirectResponses(apiKey: key, model: "model") { _ in
                XCTFail("Opened a connection")
                return FakeWire([])
            }
            do {
                _ = try await client.stream(instructions: "", prompt: "one", png: Data([1])) { _ in XCTFail() }
                XCTFail("Accepted invalid input")
            } catch let issue as SkydiveCodexIssue {
                XCTAssertEqual(issue, key == "test" ? .isolation : .signIn)
            }
        }
    }

    private final class FakeWire: SkydiveDirectResponses.Wire {
        var frames: [String]
        var sent = [String]()
        var closed = false
        let reading = AsyncStream.makeStream(of: Void.self)
        private var pending: CheckedContinuation<Data, Error>?

        init(_ frames: [String]) { self.frames = frames }

        func send(_ text: String) async throws { sent.append(text) }

        func receive() async throws -> Data {
            if !frames.isEmpty { return Data(frames.removeFirst().utf8) }
            return try await withCheckedThrowingContinuation {
                pending = $0
                reading.continuation.finish()
            }
        }

        func close() {
            closed = true
            pending?.resume(throwing: URLError(.cancelled))
            pending = nil
        }
    }
}

extension SkydiveDirectResponsesTests {
    /// Four independent synthetic images, one decision per provider and image.
    /// No desktop input, access to real windows, audio or persisted OpenHoot settings.
    func testLocalVisualDecisionComparison() async throws {
        func variable(_ name: String) -> String? { getenv(name).map { String(cString: $0) } }
        guard variable("CI") == nil, variable("OPENHOOT_SKYDIVE_COMPARE") == "1",
            let model = variable("OPENHOOT_SKYDIVE_COMPARE_MODEL"), !model.isEmpty,
            let key = variable("OPENHOOT_SKYDIVE_COMPARE_API_KEY"), !key.isEmpty,
            key.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw XCTSkip("Requires explicit local approval, a shared model and a separate API key.") }

        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let user = FileManager.default.homeDirectoryForCurrentUser
        let path = variable("PATH") ?? ExecutorLocator.systemPath
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "HOME": user.path, "PATH": path])
        let locator = ExecutorLocator(
            userHome: user, basePath: path, applicationDirectories: [URL(fileURLWithPath: "/Applications")],
            readLoginShell: { nil })
        let runner = AgentRunner(config: config, policy: try ProductPolicy.load().execution, locator: locator)
        var latest: AgentProcess?
        let models = AgentIntentModels(
            config: config, runner: runner,
            makeProcess: {
                let process = AgentProcess()
                latest = process
                return process
            })
        let direct = SkydiveDirectResponses(apiKey: key, model: model)
        defer { direct.close() }
        do {
            direct.prepare()
            try await models.beginSkydivePlanning(Data("[]".utf8), selection: .init(model: model, fast: false))
            let process = try XCTUnwrap(latest)
            let receive = process.onLine
            // Only count the current control turn. Leave the production stream handler intact.
            let meter = UsageMeter()
            process.onLine = { line in
                receive(line)
                meter.read(line)
            }
            try await compare(models, direct, meter)
        } catch {
            await models.shutdown()
            throw error
        }
        await models.shutdown()
    }

    private static let targets = ["up", "down", "left", "right"]

    private func controls() throws -> SkydiveControlSpace {
        let data = try JSONSerialization.data(
            withJSONObject: [
                "goal": "Move the blue circle one step toward the red square.", "mode": "keys", "keys": Self.targets,
            ] as Object)
        return try XCTUnwrap(SkydiveControlSpace(data: data))
    }

    private func compare(_ models: AgentIntentModels, _ direct: SkydiveDirectResponses, _ meter: UsageMeter)
        async throws
    {
        let menu = try controls()
        var correct = [String: Int]()
        for (index, target) in Self.targets.enumerated() {
            let image = try image(for: target)
            for useAPI in [!index.isMultiple(of: 2), index.isMultiple(of: 2)] {
                meter.reset()
                let source = useAPI ? "api" : "app-server"
                let start = ContinuousClock.now
                var first: Int?
                var partial = ""
                let delta: @MainActor (String) throws -> Void = {
                    partial += $0
                    if first == nil, let choice = try? menu.decode(partial), case .key = choice {
                        first = Self.elapsed(start)
                    }
                }
                let text: String
                if useAPI {
                    text = try await direct.stream(
                        instructions: menu.instructions, prompt: menu.goal, png: image, onDelta: delta)
                } else {
                    text = try await models.streamSkydiveControl(
                        instructions: menu.instructions, prompt: menu.goal, png: image, onDelta: delta)
                }
                let total = Self.elapsed(start)
                let command = try? menu.decode(text)
                if first == nil, partial.isEmpty, case .key = command { first = total }
                let valid = command == .key(target) && (partial.isEmpty || partial == text)
                if valid { correct[source, default: 0] += 1 }
                let usage = useAPI ? direct.usage : meter.counts
                func field(_ n: Int?) -> String { n.map(String.init) ?? "n/a" }
                print(
                    "Visual decision \(source) sample=\(index + 1) correct=\(valid) firstChoiceMs=\(field(first)) "
                        + "streamed=\(!partial.isEmpty) "
                        + "totalMs=\(total) input=\(field(usage["inputTokens"])) cached=\(field(usage["cachedInputTokens"])) "
                        + "output=\(field(usage["outputTokens"]))")
            }
        }
        for source in ["api", "app-server"] {
            print("Visual decision \(source) correct=\(correct[source, default: 0])/\(Self.targets.count)")
        }
    }

    private static func elapsed(_ start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now).components
        return Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
    }

    private final class UsageMeter {
        private var turn: String?
        private(set) var counts: [String: Int] = [:]

        func reset() {
            turn = nil
            counts = [:]
        }

        func read(_ line: String) {
            guard line.contains("turn/started") || line.contains("thread/tokenUsage/updated"),
                let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object,
                let params = event["params"] as? Object
            else { return }
            if event["method"] as? String == "turn/started" {
                turn = (params["turn"] as? Object)?["id"] as? String
            } else if event["method"] as? String == "thread/tokenUsage/updated", let turn,
                params["turnId"] as? String == turn,
                let usage = params["tokenUsage"] as? Object, let last = usage["last"] as? [String: Int]
            {
                counts = last
            }
        }
    }

    private func image(for target: String) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fillEllipse(in: CGRect(x: 104, y: 104, width: 48, height: 48))
        let centers = [
            "up": CGPoint(x: 128, y: 216), "down": CGPoint(x: 128, y: 40),
            "left": CGPoint(x: 40, y: 128), "right": CGPoint(x: 216, y: 128),
        ]
        let point = try XCTUnwrap(centers[target])
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48))
        let png = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        guard CGImageDestinationFinalize(destination) else { throw SkydiveCodexIssue.isolation }
        return png as Data
    }

    func testComparisonStimuliUseTheControlMenuAndSeparateTurnUsage() throws {
        let menu = try controls()
        var images = Set<Data>()
        for (letter, key) in zip("ABCD", Self.targets) {
            XCTAssertEqual(try menu.decode(String(letter)), .key(key))
            let png = try image(for: key)
            XCTAssertNoThrow(try SkydiveNativeTools.workspaceURL(png))
            XCTAssertTrue(images.insert(png).inserted)
        }
        let meter = UsageMeter()
        meter.read(#"{"method":"turn/started","params":{"turn":{"id":"now"}}}"#)
        let report =
            #"{"method":"thread/tokenUsage/updated","params":{"turnId":"now","tokenUsage":{"last":{"inputTokens":42}}}}"#
        meter.read(report.replacingOccurrences(of: "now", with: "old"))
        XCTAssertTrue(meter.counts.isEmpty)
        meter.read(report)
        XCTAssertEqual(meter.counts["inputTokens"], 42)
        meter.reset()
        meter.read(report)
        XCTAssertTrue(meter.counts.isEmpty)
    }
}
