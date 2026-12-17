import CoreGraphics
import Foundation
import XCTest

@testable import OpenHootDesktop

final class ScrollFeedbackTests: XCTestCase {
    private let center = CGPoint(x: 0.5, y: 0.5)

    /// Draw horizontal details in top-left coordinates. A positive shift moves the ink down.
    private func picture(
        width: Int = 320, shift: Int = 0, pane: CGRect? = nil, backgroundShift: Int = 0,
        blank: Bool = false, repeating: Bool = false
    ) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: 256, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.translateBy(x: 0, y: 256)
        context.scaleBy(x: 1, y: -1)
        func draw(_ offset: Int) {
            for row in 0..<128 {
                let shade = repeating ? (row % 4) * 80 : (row * row * 47 + row * 13) % 251
                context.setFillColor(gray: blank ? 1 : CGFloat(shade) / 255, alpha: 1)
                context.fill(CGRect(x: 0, y: row * 3 - 64 + offset, width: width, height: 3))
            }
        }
        if let pane {
            draw(backgroundShift)
            context.clip(to: pane)
        }
        draw(shift)
        return try WindowPictures.encode(XCTUnwrap(context.makeImage()), motion: true).jpeg
    }

    func testWheelSignAndContentMotion() throws {
        let original = try picture()
        let up = try picture(shift: -23)
        XCTAssertEqual(ScrollFeedback.compare(before: original, after: up, at: center, lines: -3), .moved)
        XCTAssertEqual(ScrollFeedback.compare(before: original, after: up, at: center, lines: 3), .opposite)
        XCTAssertEqual(ScrollFeedback.compare(before: up, after: original, at: center, lines: 3), .moved)
        XCTAssertEqual(ScrollFeedback.compare(before: up, after: original, at: center, lines: -3), .opposite)
    }

    func testTopLeftPaneOnly() throws {
        let original = try picture()
        let next = try picture(shift: -24, pane: CGRect(x: 0, y: 0, width: 160, height: 152))
        XCTAssertEqual(ScrollFeedback.compare(before: original, after: next, at: .zero, lines: -3), .moved)
        for point in [CGPoint(x: 0.2, y: 0.9), CGPoint(x: 0.8, y: 0.2)] {
            XCTAssertEqual(ScrollFeedback.compare(before: original, after: next, at: point, lines: -3), .unconfirmed)
        }
    }

    func testNarrowScrollPaneUsesCloserPatchesWithoutAttributingNeighborMotion() throws {
        let before = try picture()
        let after = try picture(shift: -24, pane: CGRect(x: 132, y: 0, width: 56, height: 256))
        XCTAssertEqual(ScrollFeedback.compare(before: before, after: after, at: center, lines: -3), .moved)
        XCTAssertEqual(ScrollFeedback.compare(before: before, after: after, at: center, lines: 3), .opposite)
        XCTAssertEqual(
            ScrollFeedback.compare(before: before, after: after, at: CGPoint(x: 0.7, y: 0.5), lines: -3), .unconfirmed)
    }

    func testLargeScrollClippedByFixedHeader() throws {
        let original = try picture()
        let next = try picture(shift: -50, pane: CGRect(x: 0, y: 104, width: 320, height: 152))
        XCTAssertEqual(ScrollFeedback.compare(before: original, after: next, at: center, lines: -5), .moved)
    }

    func testScrollNearHeaderCanUseNewlyVisiblePatches() throws {
        let original = try picture()
        let next = try picture(shift: -57, pane: CGRect(x: 0, y: 129, width: 320, height: 127))
        let point = CGPoint(x: 0.5, y: 0.56)
        XCTAssertEqual(ScrollFeedback.compare(before: original, after: next, at: point, lines: -4), .moved)
        XCTAssertEqual(ScrollFeedback.compare(before: original, after: next, at: point, lines: 4), .opposite)
    }

    func testConflictingMotionAndAmbiguousPatterns() throws {
        let original = try picture()
        let split = try picture(shift: -24, pane: CGRect(x: 0, y: 0, width: 160, height: 256), backgroundShift: 24)
        let stripes = try picture(repeating: true)
        let shifted = try picture(shift: 6, repeating: true)
        let flat = try picture(blank: true)
        for (before, after) in [(original, split), (stripes, shifted), (flat, original), (original, original)] {
            XCTAssertEqual(ScrollFeedback.compare(before: before, after: after, at: center, lines: -3), .unconfirmed)
        }
    }

    func testInvalidFramesOrInput() throws {
        let original = try picture()
        let next = try picture(shift: -24)
        for invalid in [Data([0, 1]), try picture(width: 321, shift: -24)] {
            XCTAssertEqual(
                ScrollFeedback.compare(before: original, after: invalid, at: center, lines: -3), .unconfirmed)
        }
        XCTAssertEqual(ScrollFeedback.compare(before: original, after: next, at: center, lines: 0), .unconfirmed)
        XCTAssertEqual(
            ScrollFeedback.compare(before: original, after: next, at: CGPoint(x: 1.1, y: 0.5), lines: -1), .unconfirmed)
    }
}
