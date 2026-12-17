import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

final class VoicePicturesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)
    private let screen = TaskScreen(app: "Viewer", bundleID: "viewer", window: "One", focused: nil, selection: nil)

    private func jpeg(_ byte: UInt8) -> Data { Data([255, 216, 255, byte, 255, 217]) }

    private func content(_ item: VoiceItem?) -> (text: String, images: [Data]) {
        guard case .screen(let text, let pictures) = item else {
            XCTFail("Expected a screen observation")
            return ("", [])
        }
        return (text, pictures)
    }

    func testReleasedSpeechFrameCanGroundTheFirstGestureWithoutInspectOrDuplicateUpload() throws {
        let control = ComputerUseControl()
        control.hold(true)
        let image = jpeg(1)
        let capture = WindowPicture(
            jpeg: image, width: 300, height: 200, windowID: 17, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let sample = DesktopView(
            picture: capture, app: RunningApp(pid: 42, name: "Viewer", bundleID: "viewer"), title: "One",
            ticket: try XCTUnwrap(control.sampleTicket), liveSample: true)
        XCTAssertTrue(control.offer(sample))
        var pictures = VoicePictures()
        var observation = screen
        observation.liveView = .init(id: sample.id, width: 300, height: 200)
        pictures.append(observation, image: image, time: now, now: now)
        XCTAssertNil(pictures.releasedPicture(control: control, now: now))
        control.hold(false)
        let item = try XCTUnwrap(pictures.item(draft: false, now: now))
        var request = VoiceModelRequest(input: [item], draft: nil, canNavigate: false)
        XCTAssertFalse(VoiceHints.lines(for: request).contains("click X,Y"))
        request.speechFrame = try XCTUnwrap(pictures.releasedPicture(control: control, now: now))
        XCTAssertEqual(request.clickSurface?.view?.id, sample.id)
        XCTAssertTrue(VoiceHints.lines(for: request).contains("click X,Y"))
        var parser = VoiceLineParser(
            directive: .init(step: nil, names: ["gesture"], clickSurface: request.clickSurface, allowsMultiple: true))
        let click = try parser.parse("click 10,15")
        XCTAssertEqual(click.name, "gesture")
        XCTAssertTrue(click.arguments.contains(sample.id))
        let body = try JSONSerialization.data(withJSONObject: request.payload(from: 0, direct: true))
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "input_image").count, 2)
        request.input.append(.words(role: "user", text: "Change it"))
        XCTAssertNil(request.clickSurface)
        XCTAssertNil(pictures.releasedPicture(control: control, now: now.addingTimeInterval(1.3)))
        pictures.append(observation, image: jpeg(2), time: now, now: now)
        XCTAssertNil(pictures.releasedPicture(control: control, now: now))
        XCTAssertNotNil(control.takeSample(sample.id))
        XCTAssertNil(control.releasedSample(sample.id))
    }

    func testOnlyAChromeCaptureWithVerifiedDocumentCanSupplyCoordinates() throws {
        let control = ComputerUseControl()
        control.hold(true)
        let image = jpeg(2)
        let capture = WindowPicture(
            jpeg: image, width: 300, height: 200, windowID: 17, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let app = RunningApp(pid: 42, name: "Chrome", bundleID: "com.google.Chrome")
        var sample = DesktopView(
            picture: capture, app: app, title: "One", ticket: try XCTUnwrap(control.sampleTicket), liveSample: true)
        var pictures = VoicePictures()
        var observation = TaskScreen(app: app.name, bundleID: app.bundleID, window: "One", focused: nil, selection: nil)
        observation.liveView = .init(id: sample.id, width: 300, height: 200)
        pictures.append(observation, image: image, time: now, now: now)
        XCTAssertTrue(control.offer(sample))
        control.hold(false)
        XCTAssertNil(pictures.releasedPicture(control: control, now: now))
        control.hold(true)
        sample = DesktopView(
            picture: capture, app: app, title: "One", ticket: try XCTUnwrap(control.sampleTicket), liveSample: true)
        sample.browser = .init(app: app, id: 17, title: "One", frame: capture.frame, document: "https://example.org")
        observation.liveView = .init(id: sample.id, width: 300, height: 200)
        pictures.append(observation, image: image, time: now, now: now)
        XCTAssertTrue(control.offer(sample))
        control.hold(false)
        XCTAssertEqual(pictures.releasedPicture(control: control, now: now)?.view?.window, 17)
        control.invalidate()
        XCTAssertNil(pictures.releasedPicture(control: control, now: now))
    }

    func testNewerLocalScenesCannotStealAnInFlightViewOrCrossSpeech() throws {
        let control = ComputerUseControl()
        let app = RunningApp(pid: 23, name: "Viewer", bundleID: "org.example.viewer")
        func sample(_ value: UInt8) throws -> DesktopView {
            let picture = WindowPicture(
                jpeg: jpeg(value), width: 300, height: 200, windowID: 2,
                frame: CGRect(x: 0, y: 0, width: 300, height: 200))
            return DesktopView(picture: picture, app: app, title: nil, ticket: try control.ticket(), liveSample: true)
        }
        let old = try sample(1)
        XCTAssertTrue(control.stage(old))
        XCTAssertNil(control.takeSample(old.id))
        XCTAssertNotNil(control.promote(old.id, image: jpeg(1)))
        let next = try sample(2)
        XCTAssertTrue(control.stage(next))
        XCTAssertNil(control.promote(next.id, image: jpeg(1)))
        XCTAssertNotNil(control.releasedSample(old.id))
        XCTAssertNotNil(control.promote(next.id, image: jpeg(2)))
        XCTAssertNil(control.takeSample(old.id))
        XCTAssertNotNil(control.takeSample(next.id))
        XCTAssertNil(control.promote(next.id, image: jpeg(2)))
        let late = try sample(3)
        XCTAssertTrue(control.stage(late))
        control.hold(true)
        control.hold(false)
        XCTAssertNil(control.promote(late.id, image: jpeg(3)))
        XCTAssertFalse(control.stage(late))
    }

    func testAdaptiveCadenceSpeedsUpAgainAfterAChange() {
        var cadence = VoiceFrameCadence()
        let revision = UUID()
        XCTAssertEqual(cadence.interval(after: revision), .milliseconds(200))
        XCTAssertEqual(cadence.interval(after: revision), .milliseconds(400))
        XCTAssertEqual(cadence.interval(after: revision), .milliseconds(600))
        XCTAssertEqual(cadence.interval(after: revision), .milliseconds(600))
        XCTAssertEqual(cadence.interval(after: UUID()), .milliseconds(200))
        XCTAssertEqual(cadence.interval(after: nil), .milliseconds(600))
        XCTAssertEqual(cadence.interval(after: revision), .milliseconds(200))
    }

    func testOnlyDistinctFramesAndTheLatestTicketReachTheModel() {
        var pictures = VoicePictures()
        var observation = screen
        let first = UUID().uuidString
        observation.liveView = .init(id: first, width: 300, height: 200)
        for byte: UInt8 in [1, 2, 1] { pictures.append(observation, image: jpeg(byte), time: now, now: now) }
        let version = pictures.window
        let last = UUID().uuidString
        observation.liveView = .init(id: last, width: 300, height: 200)
        pictures.append(observation, image: jpeg(1), time: now, now: now)
        XCTAssertEqual(pictures.window, version)
        let draft = content(pictures.item(draft: true, now: now))
        XCTAssertEqual(draft.images, [jpeg(1)])
        XCTAssertFalse(draft.text.contains(last))
        let settled = content(pictures.item(draft: false, now: now))
        XCTAssertEqual(settled.images, [jpeg(2), jpeg(1)])
        XCTAssertTrue(settled.text.contains(last))
        XCTAssertFalse(settled.text.contains(first))
        let preview = VoiceItem.screen(text: "Verified controls", pictures: [jpeg(1), jpeg(3)])
        let extra = content(pictures.acceptingPreview(preview))
        XCTAssertEqual(extra.text, "Verified controls")
        XCTAssertEqual(extra.images, [jpeg(3)])
    }

    func testChangedFocusSelectionAndPixelsRetireSpeculativeTargets() {
        var pictures = VoicePictures()
        var observation = screen
        pictures.append(observation, image: jpeg(1), time: now, now: now)
        let original = pictures.window
        pictures.append(observation, image: jpeg(2), time: now, now: now)
        XCTAssertNotEqual(pictures.window, original)
        let beforeFocus = pictures.window
        observation.focused = "text_field"
        pictures.append(observation, image: jpeg(2), time: now, now: now)
        XCTAssertNotEqual(pictures.window, beforeFocus)
        XCTAssertEqual(content(pictures.item(draft: false, now: now)).images, [jpeg(2)])
        let beforeSelection = pictures.window
        observation.selection = "New selection"
        pictures.append(observation, image: jpeg(2), time: now, now: now)
        XCTAssertNotEqual(pictures.window, beforeSelection)
        let beforeLoss = pictures.window
        pictures.append(observation, image: nil, time: now, now: now)
        XCTAssertNotEqual(pictures.window, beforeLoss)
        XCTAssertTrue(content(pictures.item(draft: false, now: now)).images.isEmpty)
    }

    func testAStillFrameCanDescribeAPauseWithoutOfferingOldCoordinates() {
        var pictures = VoicePictures()
        var observation = screen
        let id = UUID().uuidString
        observation.liveView = .init(id: id, width: 300, height: 200)
        pictures.append(observation, image: jpeg(1), time: now.addingTimeInterval(-1), now: now)
        pictures.append(observation, image: jpeg(2), time: now, now: now)
        let recent = content(pictures.item(draft: false, now: now.addingTimeInterval(0.5)))
        XCTAssertEqual(recent.images, [jpeg(2)])
        XCTAssertTrue(recent.text.contains(id))
        let paused = content(pictures.item(draft: false, now: now.addingTimeInterval(2)))
        XCTAssertEqual(paused.images, [jpeg(2)])
        XCTAssertFalse(paused.text.contains(id))
        XCTAssertNil(pictures.item(draft: false, now: now.addingTimeInterval(4.1)))
    }
}
