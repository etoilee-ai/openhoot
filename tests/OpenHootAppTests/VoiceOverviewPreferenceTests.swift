import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import XCTest

@testable import OpenHootDesktop

@MainActor
final class VoiceOverviewPreferenceTests: XCTestCase {
    private func picture(
        width: Int = 896, height: Int = 640, gray: CGFloat = 1, app: String = "Canvas", window: UInt32? = 8,
        byteCount: Int? = nil
    ) throws -> LocalToolPicture {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 300, y: 200, width: 150, height: 130))
        var jpeg = try WindowPictures.encode(XCTUnwrap(context.makeImage()), motion: true).jpeg
        if let byteCount {
            // A valid JPEG comment controls the encoded length independently of pixels or encoder version.
            let size = byteCount - jpeg.count
            let length = try XCTUnwrap(UInt16(exactly: size - 2))
            guard length >= 2 else { throw VoiceServiceError.invalidCall }
            var comment = Data([0xFF, 0xFE, UInt8(length >> 8), UInt8(length & 0xFF)])
            comment.append(Data(repeating: 0x20, count: size - 4))
            jpeg.insert(contentsOf: comment, at: 2)
            XCTAssertEqual(jpeg.count, byteCount)
        }
        return LocalToolPicture(
            data: jpeg, mimeType: "image/jpeg",
            view: .init(id: UUID().uuidString, app: app, window: window, changed: true))
    }

    private func request(_ picture: LocalToolPicture) throws -> VoiceModelRequest {
        let area = try SteeringRegion("250,200,750,800")
        return VoiceModelRequest(
            input: [.result(call: "turn", text: "New view", pictures: [picture])], draft: nil, canNavigate: false,
            step: .init(last: "L", excluded: [], region: area))
    }

    func testMoreContextSelectsOnlyTheNewFullReceiptInTheSameWindow() async throws {
        var preference = VoiceOverviewPreference()
        let earlier = try picture()
        var turn = try request(earlier)
        try await turn.prepareFrame(overview: preference)
        let crop = try XCTUnwrap(turn.focus)
        XCTAssertEqual(crop.source.id, earlier.view?.id)
        preference.requested(turn)

        let current = try picture(gray: 0.6)
        XCTAssertNotEqual(current.view?.id, earlier.view?.id)
        XCTAssertNotEqual(current.data, earlier.data)
        turn.input.append(.result(call: "next", text: "Current view", pictures: [current]))
        try await turn.prepareFrame(overview: preference)
        XCTAssertTrue(turn.independentFrame)
        XCTAssertNil(turn.preparedFocus)
        XCTAssertNil(turn.focus)
        XCTAssertEqual(turn.surface, current)
        let payload = try XCTUnwrap(try turn.payload(from: 0, direct: true) as? [[String: Any]])
        XCTAssertEqual(payload.count, 1)
        let parts = try XCTUnwrap(payload.last?["content"] as? [[String: String]])
        XCTAssertEqual(
            parts.compactMap { $0["image_url"] }, ["data:image/jpeg;base64," + current.data.base64EncodedString()])
        try await turn.prepareFrame(overview: VoiceOverviewPreference())
        XCTAssertEqual(turn.focus?.source.id, current.view?.id)
    }

    func testPreferenceDoesNotCrossWindowOrApplicationBoundaries() async throws {
        var preference = VoiceOverviewPreference()
        var turn = try request(picture())
        try await turn.prepareFrame()
        XCTAssertNotNil(turn.focus)
        preference.requested(turn)
        for other in [try picture(window: 9), try picture(app: "Other")] {
            var next = try request(other)
            try await next.prepareFrame(overview: preference)
            XCTAssertEqual(next.focus?.source.id, other.view?.id)
        }
        XCTAssertFalse(preference.prefersWhole(try picture(window: nil)))
        XCTAssertTrue(preference.prefersWhole(try picture()))
    }

    func testPreferenceHonorsBothJPEGAndLongestSideLimits() async throws {
        var preference = VoiceOverviewPreference()
        var turn = try request(picture())
        try await turn.prepareFrame()
        XCTAssertNotNil(turn.focus)
        preference.requested(turn)
        let boundary = try picture(width: 960, byteCount: 48 * 1024)
        XCTAssertTrue(preference.prefersWhole(boundary))
        var small = try request(boundary)
        try await small.prepareFrame(overview: preference)
        XCTAssertNil(small.focus)
        for large in [try picture(width: 961), try picture(height: 961), try picture(byteCount: 48 * 1024 + 1)] {
            XCTAssertFalse(preference.prefersWhole(large))
            var next = try request(large)
            try await next.prepareFrame(overview: preference)
            XCTAssertEqual(next.focus?.source.id, large.view?.id)
        }
    }

    func testExistingFullImageDoesNotEnableThePreference() async throws {
        var preference = VoiceOverviewPreference()
        var turn = try request(picture())
        turn.step?.needsOverview = true
        try await turn.prepareFrame()
        XCTAssertNil(turn.focus)
        preference.requested(turn)
        turn.step?.needsOverview = false
        try await turn.prepareFrame(overview: preference)
        XCTAssertNotNil(turn.focus)
    }
}
