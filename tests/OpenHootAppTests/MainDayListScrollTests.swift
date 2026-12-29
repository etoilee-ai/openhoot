import AppKit
import SwiftUI
import Testing

@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct MainDayListScrollTests {
    @Test func removingTheSelectedRowRevealsItsReplacement() async throws {
        _ = NSApplication.shared
        let rows = (0..<50).map { index in
            OpenHootInputHistory.Item(id: "row-\(index)", text: "Record \(index)", at: 1_790_000_000_000)
        }
        let removed = try #require(rows.last).id
        let replacement = try #require(rows.first).id
        var visibleSelection: String?
        let bounds = CGRect(x: 0, y: 0, width: 348, height: 320)
        func unexpectedOpen(_ id: String) { Issue.record("Scrolling must not activate row \(id)") }

        func list(_ items: [OpenHootInputHistory.Item], selected: String) -> some View {
            MainDayList(
                items: items, selection: selected, at: \.at, title: \.text,
                accessibility: "History", open: unexpectedOpen
            ) { item in
                Text(item.id)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: { frame in
                        if item.id == selected && bounds.contains(frame) { visibleSelection = item.id }
                    }
            }
        }

        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: list(rows, selected: removed))
        host.sizingOptions = []
        window.contentView = host

        func waitForSelection(_ id: String) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(2)
            repeat {
                host.layoutSubtreeIfNeeded()
                window.display()
                if visibleSelection == id { return true }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            return false
        }

        try #require(await waitForSelection(removed))
        host.rootView = list(Array(rows.dropLast()), selected: replacement)
        #expect(try await waitForSelection(replacement))
    }
}
