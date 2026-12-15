import AppKit
import SpriteKit
import WebKit
import XCTest

@testable import OpenHootViews

@MainActor
final class GenieTransitionRecoveryTests: XCTestCase {
    private func surface() -> (NSWindow, DeferredSnapshotWebView) {
        _ = NSApplication.shared
        let frame = NSRect(x: 100, y: 100, width: 160, height: 90)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let webView = DeferredSnapshotWebView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = webView
        return (window, webView)
    }

    func testSleepingDisplayCompletesWithoutTakingASnapshot() {
        let (window, webView) = surface()
        defer { window.close() }
        let transition = GenieTransition(
            displayAsleep: { _ in true },
            attachOverlay: { _, _ in
                XCTFail("A sleeping display should never receive an overlay")
            })
        defer { transition.cancel() }
        for opening in [true, false] {
            var completions = 0
            transition.animate(window: window, webView: webView, opening: opening) { completions += 1 }
            XCTAssertEqual(completions, 1)
            XCTAssertFalse(webView.hasPendingSnapshot)
            XCTAssertFalse(transition.isRunning)
            XCTAssertFalse(window.ignoresMouseEvents)
            XCTAssertEqual(window.alphaValue, 1)
            XCTAssertFalse(window.isVisible)
        }
    }

    func testCancelledTransitionIgnoresALateSnapshot() {
        let (window, webView) = surface()
        defer { window.close() }
        let transition = GenieTransition(
            displayAsleep: { _ in false },
            attachOverlay: { _, _ in
                XCTFail("A cancelled snapshot should never attach an overlay")
            })
        transition.animate(window: window, webView: webView, opening: true) {
            XCTFail("A cancelled transition should never complete")
        }
        XCTAssertTrue(webView.hasPendingSnapshot)
        transition.cancel()
        webView.deliverSnapshot()
        XCTAssertFalse(transition.isRunning)
        XCTAssertFalse(window.isVisible)
    }
}

@MainActor
private final class DeferredSnapshotWebView: WKWebView {
    private var pending: (@MainActor (NSImage?, Error?) -> Void)?
    var hasPendingSnapshot: Bool { pending != nil }

    override func takeSnapshot(
        with configuration: WKSnapshotConfiguration?,
        completionHandler: @escaping @MainActor (NSImage?, Error?) -> Void
    ) {
        pending = completionHandler
    }

    func deliverSnapshot() {
        let completion = pending
        pending = nil
        let image = NSImage(size: bounds.size, flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            return true
        }
        completion?(image, nil)
    }
}
