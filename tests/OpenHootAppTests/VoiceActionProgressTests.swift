import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceActionProgressTests: XCTestCase {
    private static let tab = VoiceBrowserWindow(pid: 87, id: 12, document: "https://example.org/canvas")

    private static func picture(width: Int, box: CGRect? = nil) throws -> WindowPicture {
        let height = width / 2
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let box {
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(box)
        }
        var result = try WindowPictures.encode(XCTUnwrap(context.makeImage()))
        result.windowID = tab.id
        result.frame = CGRect(x: -500, y: 0, width: 512, height: 256)
        return result
    }

    private static func image(_ width: Int, box: CGRect? = nil) throws -> LocalToolPicture {
        .init(
            data: try picture(width: width, box: box).jpeg, mimeType: "image/jpeg",
            view: .init(id: UUID().uuidString, app: "com.google.Chrome", window: tab.id))
    }

    func testDirectClickRequiresTargetOrPanelEvidenceFromTheMatchingReceipt() throws {
        func view(_ box: CGRect? = nil) throws -> DesktopView {
            DesktopView(
                picture: try Self.picture(width: 512, box: box),
                app: RunningApp(pid: 87, name: "Chrome", bundleID: "com.google.Chrome"), title: nil, ticket: 1)
        }
        let before = try view()
        let target = CGRect(x: -460, y: 40, width: 48, height: 48)
        let unrelated = try view(CGRect(x: 350, y: 32, width: 18, height: 18))
        let local = try view(CGRect(x: 50, y: 180, width: 22, height: 22))
        let panel = try view(CGRect(x: 250, y: 32, width: 172, height: 100))
        XCTAssertFalse(before.pressChanged(at: target, after: unrelated, imageID: unrelated.id))
        XCTAssertFalse(before.pressChanged(at: target, after: local, imageID: before.id))
        XCTAssertTrue(before.pressChanged(at: target, after: local, imageID: local.id))
        XCTAssertTrue(before.pressChanged(at: target, after: panel, imageID: panel.id))
    }

    func testFailureExpiresWithLocalChangeOrNewDocumentNotImageScaleOrControlNumber() async throws {
        let small = try Self.image(512)
        let large = try Self.image(1024)
        let point = try XCTUnwrap(VoiceActionProgress.Target.point(x: 64, y: 64, in: small.data))
        var history = VoiceActionProgress()
        history.record(point, picture: small, browser: Self.tab)
        await history.reconcile(large, browser: Self.tab)
        XCTAssertTrue(history.contains(try XCTUnwrap(.point(x: 130, y: 128, in: large.data))))
        XCTAssertFalse(history.contains(try XCTUnwrap(.point(x: 179, y: 128, in: large.data))))
        let changed = try Self.image(512, box: CGRect(x: 50, y: 180, width: 22, height: 22))
        await history.reconcile(changed, browser: Self.tab)
        XCTAssertTrue(history.isEmpty)
        let receipt = VoiceControlReceipt(call: "one")
        receipt.publish([AppElement(ref: "e1", kind: "button", label: "Start")])
        let control = try XCTUnwrap(receipt.uniqueControl("e1"))
        history.record(.control(control), picture: small, browser: Self.tab)
        receipt.publish([AppElement(ref: "e2", kind: "button", label: "Start")])
        XCTAssertTrue(history.contains(.control(try XCTUnwrap(receipt.uniqueControl("e2")))))
        receipt.publish([
            AppElement(ref: "e2", kind: "button", label: "Start"),
            AppElement(ref: "e3", kind: "button", label: "Start"),
        ])
        XCTAssertNil(receipt.uniqueControl("e2"))
        await history.reconcile(small, browser: .init(pid: 87, id: 12, document: "https://example.org/new"))
        XCTAssertTrue(history.isEmpty)
    }

    @MainActor private final class Probe: VoiceComputer, VoiceModel {
        let voiceGeneration: UUID? = UUID()
        var instructions: [String] = []
        var forwarded: [Int] = []
        var receipts: [String] = []
        var finished = false
        var questions = 0
        var onlyControls = false
        var inspections = 0
        var presses: [String] = []
        var axFirst = false
        func dismissVoiceReview() {}

        func respond(_ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void)
            async throws -> VoiceCompletion
        {
            if case .result(_, let note, _) = request.input.last { receipts.append(note) }
            guard !instructions.isEmpty else { throw VoiceServiceError.invalidCall }
            let model = ChatGPTModel(
                slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
                supportedReasoningLevels: nil, inputModalities: ["image", "text"])
            var parser = VoiceLineParser(directive: try XCTUnwrap(request.directive(for: model)))
            let line = instructions.removeFirst()
            let command = try parser.parse(line)
            if line.hasPrefix("press") {
                let stream = try XCTUnwrap(request.lineTurn)
                try stream.offer(command, app: "com.google.Chrome")
                try stream.offer(try parser.parse("text stale"), app: "com.google.Chrome")
            }
            return command
        }

        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
            async throws -> LocalToolOutput
        {
            switch name {
            case "act":
                let id = try XCTUnwrap(arguments["element"] as? String)
                presses.append(id)
                if id != "e99" { VoiceControlReceipt.current?.markUnverifiedPress(.submitted) }
                return .init(
                    data: Data("Submitted".utf8), pictures: id == "e99" ? [try VoiceActionProgressTests.image(512)] : []
                )
            case "inspect":
                if onlyControls {
                    inspections += 1
                    let source = VoiceControlReceipt.Window(
                        pid: 87, frame: CGRect(x: 0, y: 0, width: 512, height: 256), document: "canvas", title: "Title")
                    VoiceControlReceipt.current?.publish(
                        [
                            .init(ref: "e\(inspections)", kind: "button", label: "Start"),
                            .init(ref: "e99", kind: "button", label: "Alternate"),
                        ], withoutPictureIn: source)
                    return .init(data: Data("Controls".utf8))
                }
                return .init(
                    data: Data("Inspected".utf8),
                    pictures: [try VoiceActionProgressTests.image(forwarded.isEmpty ? 512 : 1024)])
            case "press_key":
                VoiceControlReceipt.current?.markMissingFocus()
                return .init(data: Data(), outcome: .interrupted)
            case "gesture":
                let x = try XCTUnwrap(arguments["x"] as? Int)
                forwarded.append(x)
                if forwarded.count == 1 {
                    VoiceControlReceipt.current?.markUnverifiedPress(axFirst ? .submitted : .mouse)
                }
                let box = forwarded.count > 1 ? CGRect(x: 36, y: 32, width: 150, height: 140) : nil
                return .init(
                    data: Data("Click sent".utf8), pictures: [try VoiceActionProgressTests.image(512, box: box)])
            default:
                XCTFail("The interrupted suffix must never execute")
                throw VoiceServiceError.invalidCall
            }
        }
    }

    private func run(_ instructions: [String], axFirst: Bool = false, onlyControls: Bool = false) async throws -> Probe
    {
        let probe = Probe()
        probe.instructions = instructions
        probe.axFirst = axFirst
        probe.onlyControls = onlyControls
        let harness = VoiceHarness(
            model: probe, computer: probe,
            send: {
                if case .completed = $0.event { probe.finished = true }
            }, invalidate: {}, browser: .init(read: { Self.tab }, exists: { _ in true }), continuous: true,
            streamLines: true)
        harness.ask = { _ in
            probe.questions += 1
            return "Use the other tool"
        }
        defer { harness.end() }
        harness.begin("abc")
        harness.receive(
            .init(
                .init(session: "abc", turn: UUID(), revision: 1),
                .input(text: "Choose the tool", draft: false, utterance: 1)))
        let deadline = ContinuousClock.now + .milliseconds(800)
        while !probe.finished && .now < deadline { try await Task.sleep(for: .milliseconds(4)) }
        XCTAssertTrue(probe.finished)
        XCTAssertTrue(probe.instructions.isEmpty)
        return probe
    }

    func testRenumberedButtonCannotLoopEvenWithoutAScreenshot() async throws {
        let probe = try await run(
            [
                "inspect", "click #1", "inspect", "click #2", "inspect", "click #99", "finish Verified",
            ], onlyControls: true)
        XCTAssertEqual(probe.presses, ["e1", "e99"])
        XCTAssertEqual(probe.questions, 0)
    }

    func testAlternatingMouseAndFocusFailureCannotReplayOldTargetOrSuffix() async throws {
        let probe = try await run([
            "inspect", "click 64,64", "press p", "click 129,128", "click 256,128", "finish Verified",
        ])
        XCTAssertEqual(probe.forwarded, [64, 256])
        XCTAssertTrue(probe.receipts.contains { $0.contains("Keyboard focus") && $0.contains("mouse target") })
        XCTAssertTrue(probe.receipts.contains { $0.contains("No input sent") })
        XCTAssertEqual(probe.questions, 0)
    }

    func testAnAXSubmissionStillAllowsAnIndependentPhysicalAttempt() async throws {
        let probe = try await run(["inspect", "click 64,64", "click 64,64", "finish Verified"], axFirst: true)
        XCTAssertEqual(probe.forwarded, [64, 64])
        XCTAssertEqual(probe.questions, 0)
    }

    func testRepeatedUnchangedTargetRequestsClarificationOnceInsteadOfSpinning() async throws {
        let probe = try await run([
            "inspect", "click 64,64", "click 64,64", "click 128,128", "inspect", "click 256,128", "finish Verified",
        ])
        XCTAssertEqual(probe.forwarded, [64, 256])
        XCTAssertEqual(probe.questions, 1)
    }
}
