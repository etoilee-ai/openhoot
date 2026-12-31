import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// What History shows of a dictation: its changes, its words as spoken and the line below them.
@MainActor
struct HistoryDetailTests {
    private func entry(_ text: String, spoken: String? = nil, recorded: Bool? = nil) -> OpenHootHistory.Entry {
        OpenHootHistory.entries(
            [], inputs: [.init(id: "a", text: text, at: 1_000_000, spoken: spoken, recorded: recorded)])[0]
    }

    @Test func changesReadAsPhrasesInBothLanguages() {
        let english = TextChanges(
            transcript: "um let us move the review to Monday", text: "let us move the review to Tuesday.")
        #expect(english.segments.map(\.kind) == [.removed, .same, .removed, .inserted])
        #expect(english.changes == 2)
        let chinese = TextChanges(transcript: "嗯我们周一开会吧", text: "我们周一开会。")
        #expect(chinese.segments.map(\.text) == ["嗯", "我们周一开会", "吧", "。"])
        #expect(chinese.changes == 2)
    }

    @Test func spacingAndMarkWidthAreNoChange() {
        #expect(!TextChanges(transcript: "用Swift写，好", text: "用 Swift 写, 好").differs)
        let marks = TextChanges(transcript: "Yes please", text: "Yes, please.")
        #expect(marks.differs)
        #expect(marks.changes == 0)
    }

    @Test func aRewriteShowsBothTextsInsteadOfACount() {
        let changes = TextChanges(transcript: "one two three four five", text: "Something else entirely")
        #expect(changes.blocks)
        let meta = OpenHootHistoryDetail.meta(
            entry("Something else entirely"), changes: changes, retention: .week, locale: Locale(identifier: "en"))
        #expect(meta == L10n.text("3 字", "3 words"))
    }

    @Test func theLineBelowNamesOnlyWhatWasKept() {
        let old = entry("Two words")
        #expect(OpenHootHistoryDetail.changes(old) == nil)
        let locale = Locale(identifier: "en")
        #expect(
            OpenHootHistoryDetail.meta(
                old, changes: nil, retention: .week, locale: locale) == L10n.text("2 字", "2 words"))
        let kept = entry("Two words", spoken: "um Two words", recorded: true)
        let changes = OpenHootHistoryDetail.changes(kept)
        let meta = OpenHootHistoryDetail.meta(kept, changes: changes, retention: .week, locale: locale)
        #expect(meta?.contains(L10n.text("1 处改动", "1 change")) == true)
        #expect(meta?.contains("Jan 8") == true)
        let forever = OpenHootHistoryDetail.meta(kept, changes: changes, retention: .forever, locale: locale)
        #expect(forever?.hasSuffix(L10n.text("录音一直保留", "Recording kept until you delete it")) == true)
    }

    @Test func aMarkFollowsItsWordWithoutASpace() {
        let changes = TextChanges(transcript: "in the, uh, bottom right corner", text: "in the bottom right corner")
        #expect(String(OpenHootHistoryDetail.marked(changes).characters) == "in the, uh, bottom right corner")
    }

    @Test func longerTextReadsSmaller() {
        #expect(OpenHootHistoryDetail.size("Short", narrow: false) == 28)
        #expect(OpenHootHistoryDetail.size(String(repeating: "字", count: 100), narrow: false) == 20)
        #expect(OpenHootHistoryDetail.size(String(repeating: "字", count: 300), narrow: false) == 16)
    }
}
