import AppKit
import SwiftUI
import Testing

@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct SkydiveChatHistoryViewTests {
    @Test func browsingAutomaticallyShowsFailedStepsWithoutRunningOrModifyingThem() async throws {
        let live = SkydiveLiveChat()
        live.startArchive()
        live.recognized("Inspect the window")
        let step = live.begin("desktop_snapshot")
        live.end(step, status: "Observed", milliseconds: 12)
        live.end(live.begin("desktop_find"), status: "Failed", failed: true, milliseconds: 8)
        live.reply("Window visible")
        let saved = SkydiveChatRecord(
            id: UUID(), startedAt: .now, endedAt: .now, provider: .openRouter, model: "sample-model", effort: "medium",
            fast: false,
            entries: live.finishArchive())
        live.clear()

        let history = SkydiveChatHistory()
        history.connect(
            save: { _ in Issue.record("Browsing must not save another chat") },
            load: { ([saved], 0) },
            delete: { _ in Issue.record("No deletion was requested") })
        let view = SkydiveChatHistoryView(history: history).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 510), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        history.refresh()
        // macOS exposes selectable text inside a scroll area even when the
        // offscreen window has no interactive accessibility buttons in that area.
        func shows(_ text: String, in node: AnyObject) -> Bool {
            let value: Any? = node.accessibilityValue?()
            if value as? String == text || node.accessibilityLabel?() == text { return true }
            return (node.accessibilityChildren?() ?? []).contains { shows(text, in: $0 as AnyObject) }
        }
        try await waitForLayout(in: host) { !history.loading && shows("Observed", in: host) }
        for text in [
            "OpenRouter · sample-model · " + L10n.text("中", "Medium"), "Inspect the window", "desktop_snapshot",
            "Observed", "desktop_find", "8 ms",
            "Window visible",
        ] {
            #expect(shows(text, in: host))
        }
        #expect(accessibilityNode("skydive.history.delete", in: host) != nil)
        #expect(accessibilityNode("skydive.history.filter", in: host) != nil)
        #expect(accessibilityNode("skydive.chat.latest", in: host) == nil)
        let toggle = try #require(accessibilityNode("skydive.history.save", in: host))
        try #require(toggle.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { !history.savingEnabled }
        #expect(history.records == [saved] && live.entries.isEmpty)
        #expect(!window.isVisible)
    }
}
