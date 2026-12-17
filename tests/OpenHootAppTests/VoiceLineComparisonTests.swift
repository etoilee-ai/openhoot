import Foundation
import XCTest

@testable import OpenHootDesktop

/// A deterministic transport and a single simulated executor. Only the parsers are real.
/// Times are simulated milliseconds, not provider, screen capture or device measurements.
final class VoiceLineComparisonTests: XCTestCase {
    private enum Mode: String, CaseIterable {
        case singleJSON, arrayJSON, bufferedLines, streamedLines
    }

    private enum Fault {
        case none, correction, staleFocus, truncated, staleFrame
    }

    private struct Step {
        let op: String
        let value: String
        let receiptDelay: Int

        init(_ op: String, _ value: String, _ receiptDelay: Int) {
            self.op = op
            self.value = value
            self.receiptDelay = receiptDelay
        }

        func json() throws -> String {
            let row = ["op": op, "value": value]
            let data = try JSONSerialization.data(
                withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }

        func line() throws -> String {
            let name = ["open": "open", "press_key": "press", "type_text": "text"][op]!
            return name + " " + value + "\n"
        }

        func matches(_ command: VoiceCompletion) throws -> Bool {
            let args = try JSONDecoder().decode([String: String].self, from: Data(command.arguments.utf8))
            guard let key = ["open": "target", "type_text": "text", "press_key": "key"][op] else { return false }
            return command.name == op && args[key] == value
        }
    }

    private let navigation = [
        Step("open", "com.google.Chrome", 85), Step("press_key", "cmd+t", 105),
        Step("type_text", "https://example.org", 125), Step("press_key", "return", 145),
    ]
    private let find = [Step("press_key", "cmd+f", 80), Step("type_text", "Blue \"title\"", 95)]

    private struct Trace {
        var firstReady: Int?
        var firstEffect: Int?
        var acceptedFrame: Int?
        var issued: [String] = []
        var requests = 0
        var extraFrames = 0
        var errors = 0
        var stalePosts = 0
        var rejected = 0
        var bytes = 0
        var lastReceipt = 0
    }

    private func simulate(_ scenario: [Step], _ mode: Mode, fault: Fault = .none) throws -> Trace {
        let model = ChatGPTModel(
            slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
            supportedReasoningLevels: nil, inputModalities: ["image", "text"])
        let request = VoiceModelRequest(input: [], draft: nil, canNavigate: false, continuous: true)
        let directive = try XCTUnwrap(request.directive(for: model))
        let turns = mode == .singleJSON ? scenario.map { [$0] } : [scenario]
        var trace = Trace()
        var clock = 0
        for (index, turn) in turns.enumerated() {
            let wire: String
            switch mode {
            case .singleJSON: wire = try turn[0].json()
            case .arrayJSON:
                let rows = try turn.map { try $0.json() }
                wire = "{\"commands\":[" + rows.joined(separator: ",") + "]}"
            case .bufferedLines, .streamedLines: wire = try turn.map { try $0.line() }.joined()
            }
            // Lose the final closing bracket or line delimiter on the final request.
            let cut = fault == .truncated && index == turns.count - 1
            let delivered = cut ? String(wire.dropLast()) : wire
            let bytes = Array(delivered.utf8)
            precondition(bytes.allSatisfy { $0 < 128 })  // ASCII fixtures permit any byte split.
            trace.bytes += bytes.count
            trace.requests += 1
            var decoder = VoiceLineDecoder()
            var parser = VoiceLineParser(directive: directive)
            var ready: [(Int, VoiceCompletion)] = []
            var body = ""
            var failed = false
            // Same simulated 300 ms initial wait, 8 bytes per 15 ms and 30 ms to completion.
            clock += 300
            do {
                for start in stride(from: 0, to: bytes.count, by: 8) {
                    let chunk = String(decoding: bytes[start..<min(start + 8, bytes.count)], as: UTF8.self)
                    clock += 15
                    if mode == .streamedLines {
                        for line in try decoder.feed(chunk) { ready.append((clock, try parser.parse(line))) }
                    } else {
                        body += chunk
                    }
                }
                clock += 30
                switch mode {
                case .arrayJSON, .singleJSON:
                    let message: [String: Any] = [
                        "type": "message", "role": "assistant", "content": [["type": "output_text", "text": body]],
                    ]
                    let head = try directive.read([message]).0
                    ready = ([head] + head.following).map { (clock, $0) }
                case .bufferedLines, .streamedLines:
                    if mode == .bufferedLines {
                        let lines = try decoder.feed(body)
                        try decoder.finish()
                        ready = try lines.map { (clock, try parser.parse($0)) }
                    } else {
                        try decoder.finish()
                    }
                }
            } catch {
                guard cut else { throw error }
                failed = true
                trace.errors += 1
            }
            // Never execute concurrently. Each action uses the prior verified receipt.
            for (arrival, command) in ready {
                let post = max(arrival, trace.lastReceipt)
                if failed && post >= clock { break }
                let i = trace.issued.count
                let revision = fault == .correction && i >= 1 ? 2 : 1
                let focus = fault == .staleFocus && i >= 1 ? "other" : "target"
                guard revision == 1, focus == "target" else {
                    trace.rejected += 1
                    return trace
                }
                if i >= scenario.count {
                    XCTFail("Unexpected command after the final receipt")
                    return trace
                }
                let expected = scenario[i]
                guard try expected.matches(command) else {
                    trace.errors += 1
                    return trace
                }
                if trace.firstReady == nil { trace.firstReady = arrival }
                trace.issued.append(command.name)
                if fault == .correction || fault == .staleFocus, trace.issued.count > 1 { trace.stalePosts += 1 }
                trace.lastReceipt = post + expected.receiptDelay
                if trace.firstEffect == nil { trace.firstEffect = trace.lastReceipt }
            }
            guard !failed else { return trace }
            // Only an observation taken after the last receipt can complete the task.
            let observedCount = fault == .staleFrame && index == turns.count - 1 ? 0 : trace.issued.count
            clock = max(clock, trace.lastReceipt) + 50
            if index < turns.count - 1 {
                trace.extraFrames += 1
            } else if observedCount == scenario.count {
                trace.acceptedFrame = clock
            } else {
                trace.rejected += 1
            }
        }
        return trace
    }

    func testFourWireFormatsThroughFinalObservation() throws {
        for (name, scenario) in [("navigation", navigation), ("find", find)] {
            let traces = try Mode.allCases.map { mode in
                let trace = try simulate(scenario, mode)
                let ready = try XCTUnwrap(trace.firstReady)
                let effect = try XCTUnwrap(trace.firstEffect)
                let accepted = try XCTUnwrap(trace.acceptedFrame)
                XCTAssertEqual(trace.issued, scenario.map(\.op))
                XCTAssertEqual(trace.errors + trace.stalePosts + trace.rejected, 0)
                XCTAssertEqual(trace.requests, mode == .singleJSON ? scenario.count : 1)
                XCTAssertEqual(trace.extraFrames, trace.requests - 1)
                XCTAssertEqual(effect, ready + scenario[0].receiptDelay)
                XCTAssertGreaterThan(accepted, trace.lastReceipt)
                print(
                    "SIMULATED_MS \(name) \(mode.rawValue) bytes=\(trace.bytes) requests=\(trace.requests)"
                        + " ready=\(ready) effect=\(effect) accepted=\(accepted) extraFrames=\(trace.extraFrames)"
                        + " errors=\(trace.errors) stalePosts=\(trace.stalePosts)")
                return trace
            }
            let buffered = traces[2]
            let streamed = traces[3]
            XCTAssertEqual(streamed.bytes, buffered.bytes)
            XCTAssertLessThan(try XCTUnwrap(streamed.firstEffect), try XCTUnwrap(buffered.firstEffect))
            XCTAssertLessThanOrEqual(try XCTUnwrap(streamed.acceptedFrame), try XCTUnwrap(buffered.acceptedFrame))
        }
    }

    func testDroppedSuffixNeverCompletesOrReplays() throws {
        for mode in Mode.allCases {
            for fault in [Fault.correction, .staleFocus, .truncated, .staleFrame] {
                let trace = try simulate(navigation, mode, fault: fault)
                XCTAssertNil(trace.acceptedFrame)
                XCTAssertEqual(trace.stalePosts, 0)
                XCTAssertEqual(trace.errors, fault == .truncated ? 1 : 0)
                XCTAssertEqual(trace.rejected, fault == .truncated ? 0 : 1)
                switch fault {
                case .correction, .staleFocus: XCTAssertEqual(trace.issued, ["open"])
                case .truncated:
                    XCTAssertLessThan(trace.issued.count, navigation.count)
                    XCTAssertEqual(trace.issued, navigation.prefix(trace.issued.count).map(\.op))
                    if mode == .streamedLines { XCTAssertFalse(trace.issued.isEmpty) }
                    if mode == .bufferedLines || mode == .arrayJSON { XCTAssertTrue(trace.issued.isEmpty) }
                case .staleFrame: XCTAssertEqual(trace.issued, navigation.map(\.op))
                case .none: XCTFail("Missing fault")
                }
            }
        }
    }
}
