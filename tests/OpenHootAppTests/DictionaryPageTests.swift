import AppKit
import SwiftUI
import XCTest

@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// The dictionary's page over invented words.
@MainActor
final class DictionaryPageTests: XCTestCase {
    /// The day of the pictures. Words are added now, so tests that add one start from today; the
    /// words that are there came a minute earlier.
    private let day = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 14, hour: 16))!

    private func editor(on now: Date = Date()) -> DictionaryEditor {
        let words: [(String, [String], Int, Int)] = [
            ("OpenHoot", ["open hood", "open hut"], 41, 10), ("林悦", ["林月", "林越"], 26, 9),
            ("Sophie Durand", ["Sophie Duran"], 17, 8), ("release candidate", [], 12, 6),
            ("canary release", ["canary at least"], 9, 5), ("SwiftUI", ["swift you eye"], 8, 3),
            ("OKR", ["oh k r"], 6, 2),
            ("Tom Zhao", ["Tom Jow"], 3, 1), ("Harbor Lab", ["harbour lap"], 0, 0),
        ]
        let editor = DictionaryEditor(
            DictationDictionary(
                words: words.map { word, heardAs, _, days in
                    .init(
                        id: word, word: word, heardAs: heardAs,
                        added: now.addingTimeInterval(-86_400 * Double(days) - 60).timeIntervalSince1970 * 1_000)
                }))
        editor.uses = Dictionary(uniqueKeysWithValues: words.map { ($0.0, $0.2) })
        return editor
    }

    private func page(_ editor: DictionaryEditor, width: CGFloat = 1_040, height: CGFloat = 720) -> PagePreview {
        PagePreview(DictionaryContent(editor: editor, now: day), width: width, height: height)
    }

    private func render(_ name: String, _ editor: DictionaryEditor, width: CGFloat = 1_040, height: CGFloat = 720)
        async throws
    {
        let page = page(editor, width: width, height: height)
        defer { page.close() }
        // The focus asked for on arrival lands a layout pass later.
        try await Task.sleep(for: .milliseconds(60))
        page.host.layoutSubtreeIfNeeded()
        try renderPreview(name, in: page.host)
    }

    // MARK: Pictures

    func testTheListInEnglish() async throws {
        try await withInterface(in: .english) {
            try await render("dictionary", editor(on: day))
            let form = editor(on: day)
            form.openAdding()
            form.type("Ada Lin")
            form.heardDraft = "Ada Linn"
            form.selection = "OKR"
            try await render("dictionary-form", form)
            form.type("okr")
            form.heardDraft = ""
            form.add()
            try await render("dictionary-duplicate", form)
            let rename = editor(on: day)
            rename.sort(by: .heard)
            rename.rename("林悦")
            try await render("dictionary-rename", rename)
        }
    }

    func testSearchAndTheFirstWord() async throws {
        try await withInterface(in: .english) {
            let search = editor(on: day)
            search.query = "re"
            try await render("dictionary-search", search)
            search.query = "open hoodzz"
            try await render("dictionary-missing", search)
            let first = DictionaryEditor(DictationDictionary())
            first.type("林悦")
            try await render("dictionary-first", first)
        }
    }

    func testChineseAndTheSmallestWindow() async throws {
        try await withInterface(in: .chinese) {
            let form = editor(on: day)
            form.openAdding()
            form.type("okr")
            form.add()
            try await render("dictionary-zh", form)
            try await render("dictionary-zh-880", form, width: 880, height: 600)
            form.query = "没有的词"
            try await render("dictionary-missing-zh", form)
            try await render("dictionary-first-zh", DictionaryEditor(DictationDictionary()))
        }
        try await withInterface(in: .english) {
            let form = editor(on: day)
            form.openAdding()
            form.type("okr")
            form.add()
            try await render("dictionary-880", form, width: 880, height: 600)
        }
    }

    // MARK: Order and search

    func testColumnsSortBothWays() {
        let editor = editor()
        XCTAssertEqual(editor.rows.first?.id, "Harbor Lab", "The newest come first")
        editor.sort(by: .added)
        XCTAssertEqual(editor.rows.first?.id, "OpenHoot")
        editor.sort(by: .heard)
        XCTAssertEqual(editor.rows.prefix(2).map(\.id), ["OpenHoot", "林悦"])
        editor.sort(by: .heard)
        XCTAssertEqual(editor.rows.prefix(2).map(\.id), ["Harbor Lab", "Tom Zhao"])
        editor.sort(by: .word)
        XCTAssertTrue(editor.ascending)
        XCTAssertEqual(
            editor.rows.map(\.id),
            [
                "canary release", "Harbor Lab", "林悦", "OKR", "OpenHoot", "release candidate", "Sophie Durand",
                "SwiftUI", "Tom Zhao",
            ], "Chinese is ordered by pinyin and case does not matter")
    }

    func testNumbersInWordsAreOrderedByValue() {
        let editor = DictionaryEditor(DictationDictionary())
        editor.type("Team 10\nteam 2\nTeam 1\n张三\n李四")
        editor.sort(by: .word)
        XCTAssertEqual(editor.rows.map(\.word.word), ["李四", "Team 1", "team 2", "Team 10", "张三"])
    }

    func testBarsCompareWithTheMostUsedWordAlsoWhileSearching() {
        let editor = editor()
        editor.query = "OKR"
        XCTAssertEqual(editor.rows.map(\.id), ["OKR"])
        XCTAssertEqual(editor.rows[0].share, 6.0 / 41, accuracy: 0.001)
        editor.query = "open hood"
        XCTAssertEqual(editor.rows.map(\.id), ["OpenHoot"], "What is heard instead is searched too")
        editor.uses = nil
        XCTAssertNil(editor.rows[0].uses)
    }

    // MARK: Changing words

    func testANewWordIsChosenOnTopOfTheNewestFirst() {
        let editor = editor()
        editor.sort(by: .word)
        editor.openAdding()
        editor.type("Ada Lin")
        editor.heardDraft = "Ada Linn"
        editor.add()
        XCTAssertEqual(editor.rows.first?.word.word, "Ada Lin")
        XCTAssertEqual(editor.rows.first?.word.heardAs, ["Ada Linn"])
        XCTAssertEqual(editor.selection, editor.rows.first?.id)
        XCTAssertTrue(editor.draft.isEmpty && editor.heardDraft.isEmpty && editor.addsWords)
        XCTAssertNil(editor.message)
        editor.type("  ada lin")
        editor.add()
        XCTAssertEqual(editor.message, .existing)
        XCTAssertEqual(editor.draft, "  ada lin", "The text stays to be changed")
        editor.type("x")
        XCTAssertNil(editor.message)
    }

    func testAPastedListIsAddedAtOnceInItsOrder() {
        let editor = editor()
        editor.openAdding()
        editor.type("Ada Lin\n\nOKR\r\n Mei Chen \nPort 8080")
        XCTAssertEqual(editor.message, .added(3))
        XCTAssertEqual(editor.rows.prefix(3).map(\.word.word), ["Ada Lin", "Mei Chen", "Port 8080"])
        XCTAssertTrue(editor.draft.isEmpty)
        editor.type("\n")
        XCTAssertTrue(editor.draft.isEmpty)
    }

    func testSearchingClosesTheNewLineAndCanAddWhatIsMissing() {
        let editor = editor()
        editor.openAdding()
        editor.query = "Mei"
        XCTAssertFalse(editor.addsWords)
        editor.addSearched()
        XCTAssertEqual(editor.query, "")
        XCTAssertEqual(editor.rows.first?.word.word, "Mei")
        XCTAssertFalse(editor.addsWords)
    }

    func testOnlyWordsThatNeedAHeardFormAskForOne() {
        let editor = DictionaryEditor(DictationDictionary())
        for (word, needs) in [("", false), ("林悦", true), ("OKR", true), ("canary", true), ("OpenHoot", false)] {
            editor.type(word)
            XCTAssertEqual(editor.needsHeardAs, needs, word)
        }
    }

    func testRenaming() {
        let editor = editor()
        editor.rename("OKR")
        XCTAssertEqual([editor.name, editor.heardName], ["OKR", "oh k r"])
        editor.name = "OKRs"
        editor.heardName = "oh k r, okay ours"
        editor.choose("OpenHoot")
        XCTAssertNil(editor.renaming, "Choosing another row saves")
        let word = editor.dictionary.words.first { $0.id == "OKR" }
        XCTAssertEqual(word?.word, "OKRs")
        XCTAssertEqual(word?.heardAs, ["oh k r", "okay ours"])
        editor.rename("OKR")
        editor.name = "openhoot"
        editor.saveName()
        XCTAssertEqual(editor.dictionary.words.first { $0.id == "OKR" }?.word, "OKRs")
        XCTAssertEqual(editor.selection, "OpenHoot", "A name that is taken shows the word that has it")
        editor.rename("OKR")
        editor.name = "x"
        editor.cancelName()
        XCTAssertEqual(editor.dictionary.words.first { $0.id == "OKR" }?.word, "OKRs")
    }

    func testDeletingAndTakingItBack() {
        let editor = editor()
        editor.selection = "林悦"
        editor.remove("林悦")
        XCTAssertNil(editor.selection)
        XCTAssertEqual(editor.rows.count, 8)
        editor.query = "OKR"
        editor.undoRemove()
        XCTAssertEqual(editor.selection, "林悦")
        XCTAssertEqual(editor.query, "", "The restored word is in sight")
        XCTAssertEqual(editor.rows[7].id, "林悦", "It keeps its date")
    }

    func testArrowsMoveTheChoice() {
        let editor = editor()
        editor.move(1)
        XCTAssertEqual(editor.selection, "Harbor Lab")
        editor.move(1)
        XCTAssertEqual(editor.selection, "Tom Zhao")
        editor.move(-1)
        editor.move(-1)
        XCTAssertEqual(editor.selection, "Harbor Lab")
    }

    // MARK: The page itself

    private func press(
        _ character: Int, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in page: PagePreview
    ) throws {
        let text = String(UnicodeScalar(character)!)
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: page.window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        if modifiers.contains(.command) {
            XCTAssertTrue(page.window.performKeyEquivalent(with: event))
        } else {
            page.window.sendEvent(event)
        }
    }

    private func undo(in page: PagePreview) throws { try press(122, 6, .command, in: page) }

    private func waitForList(in page: PagePreview) async throws {
        try await waitForLayout(in: page.host) {
            page.window.firstResponder !== page.window && !(page.window.firstResponder is NSTextView)
        }
    }

    private func waitForField(in page: PagePreview) async throws -> NSTextView {
        try await waitForLayout(in: page.host) { page.window.firstResponder is NSTextView }
        return try XCTUnwrap(page.window.firstResponder as? NSTextView)
    }

    func testTheKeyboardShortcutTakesADeletionBack() async throws {
        let editor = editor()
        editor.remove("OKR")
        let page = page(editor)
        defer { page.close() }
        try undo(in: page)
        XCTAssertEqual(editor.selection, "OKR")
    }

    /// ↓ chooses, Return renames, Esc leaves the word alone and ⌫ deletes.
    func testTheListIsWorkedWithTheKeyboard() async throws {
        let editor = editor()
        let page = page(editor)
        defer { page.close() }
        try await waitForList(in: page)
        try press(NSDownArrowFunctionKey, 125, in: page)
        try press(NSDownArrowFunctionKey, 125, in: page)
        XCTAssertEqual(editor.selection, "Tom Zhao")
        try press(NSCarriageReturnCharacter, 36, in: page)
        XCTAssertEqual(editor.renaming, "Tom Zhao")
        let text = try await waitForField(in: page)
        text.insertText("Thomas", replacementRange: text.selectedRange())
        XCTAssertEqual(editor.name, "Thomas")
        try press(NSDeleteCharacter, 51, in: page)
        XCTAssertEqual(editor.name, "Thoma", "In the field ⌫ deletes a letter")
        text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(editor.renaming)
        try await waitForList(in: page)
        try press(NSDeleteCharacter, 51, in: page)
        XCTAssertEqual(editor.dictionary.words.count, 8)
        XCTAssertEqual(editor.dictionary.deleted.map(\.word), ["Tom Zhao"])
    }

    /// Without a word left the line for a new one is ready, and ⌘Z gives the list the keyboard again.
    func testTheLastWordCanBeDeletedAndTakenBack() async throws {
        let editor = DictionaryEditor(DictationDictionary(words: [.init(id: "OKR", word: "OKR", added: 0)]))
        let page = page(editor)
        defer { page.close() }
        try await waitForList(in: page)
        try press(NSDownArrowFunctionKey, 125, in: page)
        try press(NSDeleteCharacter, 51, in: page)
        XCTAssertTrue(editor.dictionary.words.isEmpty)
        _ = try await waitForField(in: page)
        try undo(in: page)
        XCTAssertEqual(editor.dictionary.words.map(\.id), ["OKR"])
        try await waitForList(in: page)
        try press(NSCarriageReturnCharacter, 36, in: page)
        XCTAssertEqual(editor.renaming, "OKR")
    }

    /// Only the field that is edited keeps ⌘Z for its text.
    func testAWaitingDraftDoesNotBlockUndo() async throws {
        let editor = editor()
        editor.openAdding()
        editor.type("Ada")
        editor.remove("OKR")
        let page = page(editor)
        defer { page.close() }
        try await waitForList(in: page)
        try undo(in: page)
        XCTAssertEqual(editor.selection, "OKR")
        XCTAssertEqual(editor.draft, "Ada")
    }

    /// The page as the window shows it, with its own counts.
    func testThePageInTheSmallestWindow() async throws {
        let now = Date().timeIntervalSince1970 * 1_000
        let history = OpenHootInputHistory(items: [
            .init(id: "1", text: "Ask 林悦 about OpenHoot", at: now), .init(id: "2", text: "openhoot", at: now),
        ])
        let records = DictationStores(history: history, dictionary: .init())
        _ = records.dictionary.add("OpenHoot\n林悦\nOKR")
        for (language, name) in [(AppLanguage.english, "dictionary-page"), (.chinese, "dictionary-page-zh")] {
            try await withInterface(in: language) {
                let page = PagePreview(
                    DictionaryPage(records: records, state: MainWindowState()), width: 880, height: 600)
                defer { page.close() }
                try await Task.sleep(for: .milliseconds(120))
                page.host.layoutSubtreeIfNeeded()
                try renderPreview(name, in: page.host)
            }
        }
    }

    /// Leaving both fields of a row saves it; going from one to the other does not.
    func testLeavingARenamedRowSaves() async throws {
        let editor = editor()
        let page = page(editor)
        defer { page.close() }
        editor.rename("OKR")
        try await waitForLayout(in: page.host) { page.window.firstResponder is NSTextView }
        editor.name = "OKRs"
        try await waitForLayout(in: page.host) { self.textFields(in: page.host).contains { $0.stringValue == "OKRs" } }
        let heard = try XCTUnwrap(textFields(in: page.host).first { $0.stringValue == "oh k r" })
        page.window.makeFirstResponder(heard)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(editor.renaming, "OKR")
        page.window.makeFirstResponder(nil)
        try await waitForLayout(in: page.host) { editor.renaming == nil }
        XCTAssertEqual(editor.dictionary.words.first { $0.id == "OKR" }?.word, "OKRs")
    }

    /// Another page can be opened without the field losing the keyboard first.
    func testLeavingThePageSavesARenamedRow() async throws {
        let editor = editor()
        let page = page(editor)
        defer { page.close() }
        editor.rename("OKR")
        try await waitForLayout(in: page.host) { page.window.firstResponder is NSTextView }
        editor.name = "OKRs"
        page.window.contentView = NSView()
        page.close()
        let saved = { editor.dictionary.words.first { $0.id == "OKR" }?.word }
        for _ in 0..<50 where saved() != "OKRs" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(saved(), "OKRs")
        XCTAssertNil(editor.renaming)
    }

    func testOnlyAWordInSightCanBeDeletedOrRenamed() {
        let editor = editor()
        editor.query = "OKR"
        editor.move(1)
        XCTAssertEqual(editor.chosen, "OKR")
        editor.rename("OKR")
        editor.name = "Goals"
        editor.heardName = ""
        editor.saveName()
        XCTAssertTrue(editor.rows.isEmpty)
        XCTAssertNil(editor.chosen, "The search no longer shows it")
        editor.query = ""
        XCTAssertEqual(editor.chosen, "OKR")
    }

    /// A single-line field keeps the line breaks of pasted text, and is empty once they became words.
    func testPastingAListIntoTheField() async throws {
        let editor = DictionaryEditor(DictationDictionary())
        let page = page(editor)
        defer { page.close() }
        let field = try XCTUnwrap(textFields(in: page.host).first)
        XCTAssertTrue(page.window.makeFirstResponder(field))
        let text = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let board = NSPasteboard(name: .init("openhoot.dictionary.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Ada Lin\nMei Chen\n", forType: .string)
        XCTAssertTrue(text.readSelection(from: board))
        try await waitForLayout(in: page.host) { editor.dictionary.words.count == 2 }
        XCTAssertEqual(editor.rows.map(\.word.word), ["Ada Lin", "Mei Chen"])
        try await waitForLayout(in: page.host) { (self.textFields(in: page.host).last?.stringValue ?? "") == "" }
        XCTAssertTrue(editor.addsWords, "The line stays for the next word")
        XCTAssertTrue(textFields(in: page.host).allSatisfy(\.stringValue.isEmpty))
    }

    /// The whole page counts by itself, away from the main thread.
    func testWordsAreCountedInHistoryOnArrival() async throws {
        let history = OpenHootInputHistory(items: [
            .init(id: "1", text: "Ask 林悦 about OpenHoot", at: Date().timeIntervalSince1970 * 1_000),
            .init(id: "2", text: "openhoot and OpenHoot", at: Date().timeIntervalSince1970 * 1_000),
            // Voice Assistant wrote this one.
            .init(id: "3", text: "OpenHoot", at: Date().timeIntervalSince1970 * 1_000, assistant: true),
        ])
        let records = DictationStores(history: history, dictionary: .init())
        _ = records.dictionary.add("OpenHoot\n林悦\nOKR")
        var counted: [[String: Int]] = []
        let page = PagePreview(
            Color.clear.modifier(DictionaryUses(records: records) { counted.append($0) }))
        defer { page.close() }
        let ids = records.dictionary.words.map(\.id)
        try await waitForLayout(in: page.host) { ids.map { counted.last?[$0] } == [2, 1, 0] }
        history.remove(id: "2")
        try await waitForLayout(in: page.host) { ids.map { counted.last?[$0] } == [1, 1, 0] }
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(textFields)
    }
}
