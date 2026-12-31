import AppKit
import SwiftUI
import Testing

@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// What History lists for a tab, an app and searched words, and the line of controls that sets them.
@MainActor
struct HistoryFilterTests {
    private let entries: [OpenHootHistory.Entry] = [
        .init(id: "task", kind: .task, said: "Plan the café visit", at: 5, taskIDs: ["task"]),
        entry("mail", "Send the Report", app: "com.example.mail"),
        entry("notes", "report the café bill", app: "com.example.notes"),
        entry("mail2", "Hello", app: "com.example.mail"),
        entry("old", "No app was kept", app: nil),
    ]

    private static func entry(_ id: String, _ text: String, app: String?) -> OpenHootHistory.Entry {
        .init(id: id, kind: .input, said: text, at: 1, taskIDs: [], input: .init(id: id, text: text, at: 1, app: app))
    }

    private func ids(_ filter: HistoryFilter) -> [String] { filter.entries(in: entries).map(\.id) }

    @Test func kindAppAndWordsNarrowTogether() {
        #expect(ids(.init()) == ["task", "mail", "notes", "mail2", "old"])
        #expect(ids(.init(kind: .input)) == ["mail", "notes", "mail2", "old"])
        #expect(ids(.init(app: "com.example.mail")) == ["mail", "mail2"])
        #expect(ids(.init(query: "  REPORT ")) == ["mail", "notes"])
        #expect(ids(.init(app: "com.example.mail", query: "report")) == ["mail"])
        #expect(ids(.init(query: "cafe")) == ["task", "notes"])
        #expect(ids(.init(query: "invoice")).isEmpty)
    }

    @Test func anAppRestsWhereItCannotApply() {
        #expect(ids(.init(kind: .task, app: "com.example.mail")) == ["task"])
        #expect(ids(.init(app: "com.example.gone")).count == entries.count)
    }

    @Test func appsAreListedByUse() {
        let apps = HistoryFilter.apps(in: entries)
        #expect(apps.map(\.app) == ["com.example.mail", "com.example.notes"])
        #expect(apps.map(\.count) == [2, 1])
    }

    @Test func everyMatchIsMarked() {
        let text = highlighted(AttributedString("你好，Ｎote and note"), "note", size: 14)
        let marked = text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        #expect(marked == ["Ｎote", "note"])
        let plain = AttributedString("Nothing here")
        #expect(highlighted(plain, "", size: 14) == plain)
    }

    @Test func theControlsNeverMeetTheField() {
        for (width, narrow) in [(CGFloat(736), true), (815, true), (864, false), (984, false), (1180, false)] {
            let layout = HistoryControlsLayout(narrow: narrow)
            let menu: CGFloat = narrow ? 86 : 100
            let gap: CGFloat = narrow ? 16 : 24
            let start = layout.start(tabs: 250, in: width)
            #expect(start + 250 + gap + menu + gap <= width - layout.field)
        }
        // With room, the tabs start where the open record does.
        #expect(HistoryControlsLayout(narrow: false).start(tabs: 250, in: 984) == 379)
    }
}
