import AppKit
import XCTest

/// The accessibility node with this identifier, searched depth-first from `node`.
@MainActor func accessibilityNode(_ id: String, in node: AnyObject) -> AnyObject? {
    if node.accessibilityIdentifier?() == id { return node }
    for child in node.accessibilityChildren?() ?? [] {
        if let match = accessibilityNode(id, in: child as AnyObject) { return match }
    }
    return nil
}

/// What VoiceOver calls the node. A menu carries its name as its title on macOS 27, in styled text,
/// and as its label before.
@MainActor func accessibilityName(_ node: AnyObject) -> String? {
    let label: String? = node.accessibilityLabel?()
    if let label { return label }
    let selector = #selector(NSAccessibilityProtocol.accessibilityTitle)
    guard let node = node as? NSObject, node.responds(to: selector) else { return nil }
    let title = node.perform(selector)?.takeUnretainedValue()
    return (title as? NSAttributedString)?.string ?? title as? String
}

/// Lays the host out until `ready` holds or the timeout passes; SwiftUI state can land a layout pass late.
@MainActor func waitForLayout(
    in host: NSView, timeout: Duration = .seconds(2), until ready: () -> Bool,
    file: StaticString = #filePath, line: UInt = #line
) async throws {
    let deadline = ContinuousClock.now + timeout
    host.layoutSubtreeIfNeeded()
    while !ready(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
        host.layoutSubtreeIfNeeded()
    }
    XCTAssertTrue(ready(), file: file, line: line)
}

/// Draws the host offscreen; with OPENHOOT_VIEW_PREVIEW_DIR set, also saves it as a PNG there.
@MainActor @discardableResult
func renderPreview(_ name: String, in host: NSView) throws -> NSBitmapImageRep {
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(png.count, 2_000)
    if let output = ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] {
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent(name + ".png"))
    }
    return bitmap
}
