import AppKit
import SwiftUI
import Testing

@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct SkydiveChatHistoryViewTests {
    // macOS exposes selectable text inside a scroll area even when the
    // offscreen window has no interactive accessibility buttons in that area.
    private func shows(_ text: String, in node: AnyObject) -> Bool {
        let value: Any? = node.accessibilityValue?()
        if value as? String == text || node.accessibilityLabel?() == text { return true }
        return (node.accessibilityChildren?() ?? []).contains { shows(text, in: $0 as AnyObject) }
    }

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

extension SkydiveChatHistoryViewTests {
    @Test func analysisDisplaysAnOverlappingSessionAtTwoWidthsWithoutStartingWork() async throws {
        let id = UUID()
        func row(
            _ kind: String, _ title: String, _ start: Int, _ end: Int, _ status: String? = nil,
            state: String = "observed", activity: String? = nil, answer: String? = nil, evidence: String? = nil
        ) -> SkydiveChatRecord.Row {
            .init(
                id: UUID(), kind: kind, text: title, detail: answer, state: state, activity: activity,
                status: status, diagnostic: nil, taskFailed: false, milliseconds: nil, startOffsetMS: start,
                endOffsetMS: end, associatedOffsetMS: kind == "user" ? end : nil, commandID: id, outputSummary: evidence
            )
        }
        let goal = row("strategy", "Check the toolbar for export options", 870, 870)
        let saved = SkydiveChatRecord(
            id: UUID(), startedAt: .now, endedAt: .now, provider: .codex, model: "sample-model", effort: "medium",
            fast: true,
            entries: [
                row("user", "Export the document", 0, 560),
                row("parallel", "Interpret window", 200, 1140, "Used by main task"),
                row("step", "desktop_snapshot", 520, 855, "Observed", activity: "observation"),
                row("step", "Frame #1", 856, 856, "desktop_snapshot", activity: "frame"),
                row("step", "desktop_vision", 860, 1150, "Frame #1", activity: "observation"),
                row("step", "Decision model", 565, 1300, "Returned", state: "completed"),
                goal,
                row(
                    "reflection", "Is export available here?", 1150, 1225, "Frame #1",
                    answer: "The toolbar has no export button.", evidence: "Only edit controls are visible."),
                row("learning", "Export is available from the File menu", 1060, 1060, "Model finding"),
                row("step", "desktop_find", 1305, 1460, "No usable result", state: "noResult", activity: "observation"),
                row("strategy", "Use the File menu instead", 1520, 1520),
                row("step", "desktop_click", 1540, 2150, "Executed", state: "completed", activity: "action"),
                row("assistant", "Exported the document.", 2230, 2650),
            ])
        let history = SkydiveChatHistory()
        history.connect(
            save: { _ in Issue.record("Unexpected write") }, load: { ([saved], 0) },
            delete: { _ in Issue.record("Unexpected deletion") })
        let host = NSHostingView(
            rootView: SkydiveChatHistoryView(history: history).environment(\.accessibilityEnabled, true).environment(
                \.forceReduceMotion, true))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 820),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func find(_ title: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityLabel?() == title { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let button = find(title, in: child as AnyObject) { return button }
            }
            return nil
        }
        history.refresh()
        let analysis = L10n.text("执行分析", "Analysis")
        try await waitForLayout(in: host) { !history.loading && find(analysis, in: host) != nil }
        try #require(find(analysis, in: host)?.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) {
            find(L10n.text("执行时间线", "Timeline"), in: host) != nil
        }
        try renderPreview("skydive-analysis", in: host)
        window.setContentSize(NSSize(width: 740, height: 675))
        host.layoutSubtreeIfNeeded()
        for label in [
            L10n.text("语音", "Speech"), L10n.text("感知", "Perception"),
            L10n.text("决策", "Decisions"), L10n.text("执行", "Actions"),
        ] {
            #expect(shows(label, in: host))
        }
        try renderPreview("skydive-analysis-narrow", in: host)
        let learned = L10n.text("本次学习", "Learned")
        try #require(find(learned, in: host)?.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host) { find("Export is available from the File menu", in: host) != nil }
        try renderPreview("skydive-learned", in: host)
        #expect(history.records == [saved] && !window.isVisible)
    }
}
