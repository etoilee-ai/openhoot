import AppKit
import OpenHootContracts
import SwiftUI
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Words beside the caret need a caret that can be trusted, room for them, and a way out.
@Suite(.serialized) @MainActor
struct DictationCaretTests {
    private let screen = CGRect(x: 0, y: 70, width: 1_440, height: 800)

    // MARK: Reading

    @Test func anEmptyRangeGivesTheCaretAndTheLetterBeforeItStandsIn() {
        #expect(DictationCaret.frame(at: NSNotFound) { _ in .zero } == nil)
        #expect(DictationCaret.frame(at: -1) { _ in .zero } == nil)
        let caret = CGRect(x: 100, y: 200, width: 0, height: 18)
        #expect(DictationCaret.frame(at: 4) { $0.length == 0 ? caret : nil } == caret)
        let letter = CGRect(x: 90, y: 200, width: 9, height: 18)
        let standIn = CGRect(x: 99, y: 200, width: 1, height: 18)
        // What fields really answer for an empty range: nothing, a corner of the screen, a whole row.
        for answer in [nil, CGRect(x: 0, y: 900, width: 0, height: 0), CGRect(x: 40, y: 200, width: 600, height: 18)] {
            #expect(DictationCaret.frame(at: 4) { $0.length == 0 ? answer : letter } == standIn)
        }
        var asked: [NSRange] = []
        let first = DictationCaret.frame(at: 0) { range in
            asked.append(range)
            return nil
        }
        #expect(first == nil)
        #expect(asked == [NSRange(location: 0, length: 0)], "Nothing is before the first letter")
        for letter in [
            CGRect(x: 90, y: 200, width: 0, height: 18), CGRect(x: 90, y: 200, width: 600, height: 18),
            CGRect(x: 90, y: 200, width: 9, height: 300), CGRect(x: 90, y: CGFloat.nan, width: 9, height: 18),
        ] {
            #expect(DictationCaret.frame(at: 4) { $0.length == 0 ? nil : letter } == nil)
        }
    }

    @Test func aCaretScrolledOutOfItsFieldIsNoCaret() {
        let field = CGRect(x: 80, y: 100, width: 400, height: 200)
        let frame = CGRect(x: 100, y: 250, width: 1, height: 18)
        #expect(DictationCaret.caret(frame, in: field, atEnd: true)?.atEnd == true)
        #expect(DictationCaret.caret(frame.offsetBy(dx: 0, dy: 90), in: field, atEnd: true) == nil)
        #expect(DictationCaret.caret(frame, in: nil, atEnd: false)?.field == nil)
    }

    @Test func openHootsOwnFieldsTellTooButNeverAPasswordOrASelection() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 400, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        view.string = "Hi team, "
        window.contentView = view
        defer { window.contentView = nil }
        view.setSelectedRange(NSRange(location: 9, length: 0))
        let caret = try #require(DictationCaret.read(view))
        #expect(caret.atEnd && caret.field?.contains(caret.frame.origin) == true)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let earlier = try #require(DictationCaret.read(view))
        #expect(!earlier.atEnd && earlier.frame.minX < caret.frame.minX)
        view.setSelectedRange(NSRange(location: 2, length: 3))
        #expect(DictationCaret.read(view) == nil)
        view.setSelectedRange(NSRange(location: 9, length: 0))
        view.isEditable = false
        #expect(DictationCaret.read(view) == nil && DictationCaret.read(nil) == nil)
        view.isEditable = true
        let password = PasswordField(frame: .zero)
        view.delegate = password
        #expect(DictationCaret.read(view) == nil)
        view.delegate = nil
    }

    /// A password field edits in a text view that it is the delegate of.
    private final class PasswordField: NSSecureTextField, NSTextViewDelegate {}

    // MARK: Placing

    private func caret(
        x: CGFloat = 200, y: CGFloat = 500, height: CGFloat = 20, field: CGRect? = nil, atEnd: Bool = true
    ) -> DictationCaret {
        DictationCaret(frame: CGRect(x: x, y: y, width: 1, height: height), field: field, atEnd: atEnd)
    }

    @Test func wordsGoOnInTheLineWhenNothingFollowsTheCaret() throws {
        let place = try #require(DictationCursorPlace(caret: caret(), screen: screen))
        #expect(place.style == .line && place.textSize == 14 && place.lineHeight == 20)
        #expect(place.window.minX == 197 && place.window.maxY == 523 && place.window.height == 26)
        #expect(place.window.width == 560)
        let field = CGRect(x: 100, y: 300, width: 300, height: 300)
        let narrow = try #require(DictationCursorPlace(caret: caret(field: field), screen: screen))
        #expect(narrow.style == .line && narrow.window.maxX <= field.maxX)
        #expect(try #require(DictationCursorPlace(caret: caret(height: 60), screen: screen)).textSize == 21)
        #expect(try #require(DictationCursorPlace(caret: caret(height: 8), screen: screen)).textSize == 13)
    }

    @Test func otherwiseTheyFloatUnderOrOverIt() throws {
        let margin = DictationCursorPlace.margin
        let below = try #require(DictationCursorPlace(caret: caret(atEnd: false), screen: screen))
        #expect(below.style == .below && below.window.maxY - margin == 493 && below.window.minX + margin == 192)
        #expect(below.window.width - margin * 2 == 420)
        let above = try #require(DictationCursorPlace(caret: caret(y: 90, atEnd: false), screen: screen))
        #expect(above.style == .above && above.window.minY + margin == 117)
        let tight = CGRect(x: 100, y: 300, width: 180, height: 300)
        #expect(DictationCursorPlace(caret: caret(field: tight), screen: screen)?.style == .below)
        let right = try #require(DictationCursorPlace(caret: caret(x: 1_400), screen: screen))
        #expect(right.style == .below && right.window.maxX - margin <= screen.maxX - 8)
        #expect(DictationCursorPlace(caret: caret(x: 1_600), screen: screen) == nil, "Another screen")
        let low = CGRect(x: 0, y: 70, width: 1_440, height: 60)
        #expect(DictationCursorPlace(caret: caret(y: 100, atEnd: false), screen: low) == nil, "No room")
    }

    /// Whether the caret is still followed after each look.
    private func followed(_ looks: [DictationCaret?]) -> [Bool] {
        var trail = DictationCaretTrail()
        return looks.map { trail.look($0) }
    }

    @Test func threeMissingOrMovedLooksGiveUp() {
        #expect(followed([nil, nil, nil]) == [true, true, false])
        #expect(followed([nil, nil, caret(), nil, nil, caret()]).allSatisfy { $0 })
        #expect(followed([caret(), nil, caret(y: 480), caret(y: 480)]).allSatisfy { $0 }, "It moved once and stayed")
        #expect(followed([caret(), caret(y: 480), caret(y: 460), caret(y: 440)]) == [true, true, true, false])
    }

    @Test func aDisplayLeftOfTheMainOneUsesItsOwnEdges() throws {
        let second = screen.offsetBy(dx: -screen.width, dy: 600)
        let place = try #require(DictationCursorPlace(caret: caret(x: -12, y: 700), screen: second))
        #expect(place.style == .above)
        #expect(second.contains(place.window.insetBy(dx: DictationCursorPlace.margin, dy: DictationCursorPlace.margin)))
    }

    @Test func theWaveformDoesNotCoverTheFirstWordsInAChatComposer() {
        let bar = CGRect(x: 674, y: 88, width: 92, height: 36)
        let composer = caret(x: 665, y: 130, atEnd: false)
        #expect(DictationCursorPlace(caret: composer, screen: screen, avoiding: bar)?.style == .above)
        let shortScreen = CGRect(x: 0, y: 70, width: 1_440, height: 100)
        #expect(DictationCursorPlace(caret: composer, screen: shortScreen, avoiding: bar) == nil)
    }

    @Test func practiceAndAssistantNeverLookForACaret() async {
        let model = DictationModel()
        var reads = 0
        let window = DictationCursorWindow(model: model) {
            reads += 1
            return nil
        }
        defer { window.stop() }
        model.begin(practice: true)
        window.follow(model.id)
        await Task.yield()
        model.begin(.task)
        window.follow(model.id)
        await Task.yield()
        #expect(reads == 0)
    }

    @Test func aLateLookupCannotShowWordsFromTheNextDictation() async throws {
        let model = DictationModel()
        var resume: CheckedContinuation<DictationCaret?, Never>?
        let window = DictationCursorWindow(model: model) {
            await withCheckedContinuation { resume = $0 }
        }
        model.begin()
        window.follow(model.id)
        defer { window.stop() }
        await Task.yield()
        #expect(resume == nil)
        model.heard(DictationTranscript(text: "A draft", id: model.id))
        let deadline = ContinuousClock.now + .milliseconds(300)
        while resume == nil, ContinuousClock.now < deadline { await Task.yield() }
        let lookup = try #require(resume)
        model.begin()
        lookup.resume(returning: caret())
        await Task.yield()
        #expect(window.showing == nil)
    }

    @Test func choicesOverrideThePreviousAllFieldsSwitch() {
        typealias Display = AppPreferences.SpeakingDisplay
        #expect(Display(choice: nil, liveText: false) == .voice)
        #expect(Display(choice: nil, liveText: true) == .bottom)
        #expect(Display(choice: "unknown", liveText: false) == .voice)
        for choice in Display.allCases {
            for previous in [true, false] {
                #expect(Display(choice: choice.rawValue, liveText: previous) == choice)
            }
        }
    }

    @Test func theExampleFinishesWithTheSameSentence() {
        #expect(SpeakingExample.first.next == .more)
        #expect(SpeakingExample.more.next == .heard)
        #expect(SpeakingExample.heard.next == .written)
        let draft = SpeakingExample.heard.words
        #expect(draft.firm + draft.loose == SpeakingExample.written.words.firm)
        #expect(SpeakingExample.written.next == nil)
        #expect(SpeakingExample.written.lasts == nil)
    }
}
