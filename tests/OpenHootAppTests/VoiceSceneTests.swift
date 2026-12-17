import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceSceneTests: XCTestCase {
    private let screen = TaskScreen(
        app: "Canvas", bundleID: "org.example.Canvas", window: nil, focused: nil, selection: nil)
    private let address = VoiceTurnAddress(session: "task", turn: UUID(), revision: 7)

    private func image(_ square: Int) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 512, height: 288, bitsPerComponent: 8, bytesPerRow: 2048,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 288))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 80, y: 80, width: square, height: square))
        return try WindowPictures.encode(XCTUnwrap(context.makeImage())).jpeg
    }

    func testOnlySustainedSceneChangesTriggerAReplacement() throws {
        let plain = try image(0)
        let caret = try image(6)
        let dialog = try image(50)
        XCTAssertTrue(VoiceSceneFeed.transition(from: plain, to: dialog, previous: dialog).stable)
        let popup = try image(175)
        let moving = try image(110)
        XCTAssertFalse(VoiceSceneFeed.transition(from: plain, to: plain, previous: plain).major)
        XCTAssertFalse(VoiceSceneFeed.transition(from: plain, to: caret, previous: caret).major)
        XCTAssertFalse(VoiceSceneFeed.transition(from: plain, to: popup, previous: nil).stable)
        XCTAssertFalse(VoiceSceneFeed.transition(from: plain, to: popup, previous: moving).stable)
        XCTAssertTrue(VoiceSceneFeed.transition(from: plain, to: popup, previous: popup).stable)
    }

    func testFrameOrderFocusAndRetirement() async throws {
        let feed = VoiceSceneFeed()
        feed.start()
        feed.focus(12)
        let old = Date().addingTimeInterval(-0.5)
        let data = try image(85)
        let waiting = VoiceLineTurn()
        feed.watch(waiting, address: address, baseline: nil) { _ in true }
        feed.append(pid: 12, window: nil, screen: screen, image: data, time: old)
        XCTAssertTrue(waiting.valid)
        feed.append(pid: 13, window: nil, screen: screen, image: data, time: Date())
        XCTAssertTrue(waiting.valid)
        feed.append(pid: 12, window: nil, screen: screen, image: data, time: Date())
        XCTAssertFalse(waiting.valid)
        waiting.stop()
        do {
            _ = try await waiting.next()
            XCTFail("A superseded turn cannot supply a command.")
        } catch is VoiceSceneFeed.Changed {}
        feed.append(pid: 12, window: nil, screen: screen, image: try image(12), time: old)
        let frame = try await feed.checkpoint()
        XCTAssertEqual(frame?.jpeg, data)
        let epoch = feed.epoch
        feed.focus(13)
        XCTAssertNotEqual(feed.epoch, epoch)
        XCTAssertNil(feed.latest)
        feed.stop()
        feed.append(pid: 13, window: nil, screen: screen, image: data, time: Date())
        XCTAssertNil(feed.latest)
    }

    func testBoundToolWindowCanRefreshButCropsDoNotBecomeWindowObservations() throws {
        let feed = VoiceSceneFeed()
        feed.start()
        feed.focus(12)
        let data = try image(100)
        for bound in [false, true] {
            let picture = LocalToolPicture(
                data: data, mimeType: "image/jpeg",
                view: bound ? .init(id: UUID().uuidString, app: "org.example.Canvas", window: 25) : nil)
            let request = VoiceModelRequest(
                input: [.result(call: "read", text: "Window", pictures: [picture])],
                draft: nil, canNavigate: false)
            let group = VoiceLineTurn()
            feed.watch(group, address: address, request: request, source: nil) { _ in true }
            feed.append(
                pid: 12, window: .init(pid: 12, id: 26, frame: .zero), screen: screen, image: data, time: Date())
            XCTAssertEqual(group.valid, !bound)
        }
    }

    func testSamePixelsDifferentWindowAndNewSpeech() throws {
        let feed = VoiceSceneFeed()
        feed.start()
        feed.focus(12)
        let data = try image(100)
        func publish(_ id: CGWindowID) {
            feed.append(
                pid: 12, window: .init(pid: 12, id: id, frame: .zero), screen: screen, image: data, time: Date())
        }
        publish(1)
        let group = VoiceLineTurn()
        feed.watch(group, address: address, baseline: feed.latest) { _ in true }
        publish(1)
        XCTAssertTrue(group.valid)
        publish(2)
        XCTAssertFalse(group.valid)
        let old = VoiceLineTurn()
        feed.watch(old, address: address, baseline: feed.latest) { _ in false }
        publish(3)
        XCTAssertTrue(old.valid)
        feed.reset()
        publish(4)
        XCTAssertTrue(old.valid)
    }
}
