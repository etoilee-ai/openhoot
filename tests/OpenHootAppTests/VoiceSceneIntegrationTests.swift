import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceSceneIntegrationTests: XCTestCase {
    @MainActor private final class Device: VoiceModel, VoiceComputer {
        let voiceGeneration: UUID? = UUID()
        let jpeg: Data
        let commitFirst: Bool
        var baseImage: Data?
        var previews: [[Data]] = []
        var writes: [String] = []
        var inspections = 0
        var completions: [VoiceResponse.Event] = []
        var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
        var returned: [Int] = []

        init(jpeg: Data, commitFirst: Bool) {
            self.jpeg = jpeg
            self.commitFirst = commitFirst
        }

        func dismissVoiceReview() {}

        func callVoiceTool(_ name: String, arguments: [String: Any], connection: UUID, continuous: Bool)
            async throws -> LocalToolOutput
        {
            XCTAssertEqual(connection, voiceGeneration)
            XCTAssertTrue(continuous)
            if name == "open" {
                writes.append(try XCTUnwrap(arguments["target"] as? String))
                return .init(data: Data("Submitted".utf8))
            }
            XCTAssertEqual(name, "inspect")
            inspections += 1
            let view = LocalToolPicture(
                data: jpeg, mimeType: "image/jpeg",
                view: .init(id: UUID().uuidString, app: try XCTUnwrap(writes.last), window: 42))
            return .init(data: Data("Verified".utf8), pictures: [view])
        }

        func respond(_ request: VoiceModelRequest, progress: @escaping @MainActor @Sendable (String) -> Void)
            async throws -> VoiceCompletion
        {
            let model = ChatGPTModel(
                slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list",
                supportedReasoningLevels: nil, inputModalities: ["image", "text"])
            let stream = try XCTUnwrap(request.lineTurn)
            var parser = VoiceLineParser(directive: try XCTUnwrap(request.directive(for: model)))
            if inspections > 0 {
                XCTAssertEqual(request.surface?.view?.app, writes.last)
                return try parser.parse("finish Verified")
            }
            let images = request.input.flatMap { item -> [Data] in
                if case .screen(_, let pictures) = item { return pictures }
                return []
            }
            previews.append(images)
            let index = previews.count
            guard index <= (commitFirst ? 1 : 2) else { throw VoiceServiceError.unavailable }
            let target = images.isEmpty || images.last == baseImage ? "org.example.Initial" : "org.example.Updated"
            let command = try parser.parse("open " + target)
            // Simulate a wire whose obsolete receive finishes even after cancellation.
            defer { returned.append(index) }
            if !commitFirst { await withCheckedContinuation { waiting[index] = $0 } }
            try stream.offer(command, app: target)
            if commitFirst { await withCheckedContinuation { waiting[index] = $0 } }
            return command
        }

        func release(_ index: Int) {
            waiting.removeValue(forKey: index)?.resume()
        }
    }

    private func preview(blank: Bool = false) throws -> Data {
        let drawing = try XCTUnwrap(
            CGContext(
                data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 1280,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        drawing.setFillColor(gray: 1, alpha: 1)
        drawing.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        drawing.setFillColor(gray: 0, alpha: 1)
        if !blank { drawing.fill(CGRect(x: 60, y: 40, width: 130, height: 80)) }
        let jpeg = try WindowPictures.encode(XCTUnwrap(drawing.makeImage())).jpeg
        XCTAssertTrue(AppMessage.validSteerImage(jpeg))
        return jpeg
    }

    private func run(order: [Int], commitFirst: Bool = false, transition: Bool = false, switchApp: Bool = false)
        async throws
    {
        let jpeg = try preview()
        let device = Device(jpeg: jpeg, commitFirst: commitFirst)
        let harness = VoiceHarness(
            model: device, computer: device,
            send: { response in
                switch response.event {
                case .completed, .failed, .cancelled: device.completions.append(response.event)
                default: break
                }
            }, invalidate: {}, continuous: true, streamLines: true)
        harness.begin("live")
        harness.scenes.start()
        harness.scenes.focus(1234)
        defer {
            harness.scenes.stop()
            harness.end()
            for index in Array(device.waiting.keys) { device.release(index) }
        }
        let deadline = ContinuousClock.now + .milliseconds(800)
        func wait(_ condition: () -> Bool) async throws {
            while !condition() && .now < deadline { await Task.yield() }
            guard condition() else { throw VoiceServiceError.timeout }
        }
        let screen = TaskScreen(
            app: "Viewer", bundleID: "org.example.Viewer", window: "Canvas", focused: nil, selection: nil)
        if transition {
            device.baseImage = try preview(blank: true)
            harness.sample(screen, image: device.baseImage, time: Date(), pid: 1234)
        }
        let first = device.baseImage.map { [$0] } ?? []
        harness.receive(
            .init(
                .init(session: "live", turn: UUID(), revision: 1),
                .input(text: "Open the matching app", draft: false, utterance: 1)))
        try await wait { device.waiting[1] != nil && (!commitFirst || !device.writes.isEmpty) }
        XCTAssertEqual(device.previews, [first])
        if switchApp {
            XCTAssertTrue(harness.scenes.focus(4321))
            harness.clearScreen()
            let next = TaskScreen(
                app: "Editor", bundleID: "org.example.Editor", window: "Popup", focused: nil, selection: nil)
            harness.sample(next, image: jpeg, time: Date(), pid: 4321)
        } else {
            harness.sample(screen, image: jpeg, time: Date(), pid: 1234)
        }
        if transition && !switchApp {
            // The first distinct image alone may still be part of an animation.
            while device.waiting[2] == nil && .now < deadline {
                try await Task.sleep(for: .milliseconds(15))
                harness.sample(screen, image: jpeg, time: Date(), pid: 1234)
            }
        }
        if !commitFirst {
            // Neither response is released until the new frame is already in flight.
            try await wait { device.waiting[2] != nil }
            XCTAssertEqual(device.previews, [first, [jpeg]])
        }
        for index in order {
            device.release(index)
            try await wait { device.returned.contains(index) }
            if index == 2 { try await wait { !device.completions.isEmpty } }
        }
        try await wait { !device.completions.isEmpty }
        XCTAssertEqual(device.returned, order)
        XCTAssertEqual(device.writes, [commitFirst ? "org.example.Initial" : "org.example.Updated"])
        XCTAssertEqual(device.inspections, 1)
        XCTAssertEqual(device.completions, [.completed("Verified")])
    }

    func testNewForegroundAppRetiresUnansweredRequestBeforeFirstAction() async throws {
        try await run(order: [1, 2], transition: true, switchApp: true)
    }

    func testStablePopupReplacesTheBlankWindowWithoutResendingIt() async throws {
        try await run(order: [2, 1], transition: true)
    }

    func testLateFirstImageSupersedesAnOlderReplyThatFinishesFirst() async throws {
        try await run(order: [1, 2])
    }

    func testUpdatedReplyCanFinishBeforeObsoleteWireReturns() async throws {
        try await run(order: [2, 1])
    }

    func testLateFirstImageDoesNotReplayAnAlreadyIssuedPrefix() async throws {
        try await run(order: [1], commitFirst: true)
    }
}
