import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootPresentation

/// The dictionary corrects dictated text before it is typed, on this Mac.
@MainActor
@Suite
struct DictationDictionaryTests {
    private let day = Date(timeIntervalSince1970: 1_000)

    private func dictionary(_ words: [(String, String)]) -> DictationDictionary {
        let dictionary = DictationDictionary()
        for (word, heard) in words { _ = dictionary.add(word, heardAs: heard, at: day) }
        return dictionary
    }

    @Test func heardFormsBecomeTheWord() {
        let dictionary = dictionary([
            ("OpenHoot", "open hood, open hut"), ("林悦", "林月、林越"), ("SwiftUI", "swift you eye"), ("Mail", ""),
        ])
        #expect(dictionary.correct("Install Open Hood and open hut.") == "Install OpenHoot and OpenHoot.")
        #expect(dictionary.correct("请林月看一下openhoot的进展") == "请林悦看一下 OpenHoot 的进展")
        #expect(dictionary.correct("send the mail") == "send the mail", "An ordinary word keeps its case")
        #expect(dictionary.correct("reopen hoods") == "reopen hoods", "Only whole words match")
        #expect(dictionary.correct("") == "")
    }

    @Test func aWordInCapitalsLeavesTheOrdinaryWordAlone() {
        let dictionary = dictionary([("IT", ""), ("WHO", "w h o")])
        #expect(dictionary.correct("who said it is fine") == "who said it is fine")
        #expect(dictionary.correct("ask the w h o") == "ask the WHO")
    }

    @Test func aReplacementInTheOtherScriptKeepsTheSpacing() {
        let dictionary = dictionary([("Raycast", "瑞卡斯特"), ("林悦", "lin yue")])
        #expect(dictionary.correct("打开瑞卡斯特看看") == "打开 Raycast 看看")
        #expect(dictionary.correct("请 lin yue 看看") == "请林悦看看")
        #expect(dictionary.correct("ask lin yue today") == "ask 林悦 today")
        #expect(dictionary.correct("瑞卡斯特。") == "Raycast。")
    }

    @Test func theLongerFormWinsAndAReplacementIsNotCorrectedAgain() {
        let dictionary = dictionary([("canary", "can"), ("canary release", "can release"), ("can", "canary")])
        #expect(dictionary.correct("ship the can release") == "ship the canary release")
        #expect(dictionary.correct("one can") == "one canary")
    }

    @Test func aWordThatContainsAHeardFormStaysWhenItIsAlreadyRight() {
        let dictionary = dictionary([
            ("通义千问", "千问"), ("飞书文档", "书文档"), ("notion ai", "notion"), ("林月华", ""), ("林悦", "林月"),
        ])
        #expect(dictionary.correct("用通义千问写的，千问很快") == "用通义千问写的，通义千问很快")
        #expect(dictionary.correct("打开飞书文档") == "打开飞书文档")
        #expect(dictionary.correct("Open Notion AI, then notion") == "Open Notion AI, then notion ai")
        #expect(dictionary.correct("请林月华和林月看看") == "请林月华和林悦看看")
        let once = dictionary.correct("我用千问和notion 写")
        #expect(once == "我用通义千问和 notion ai 写" && dictionary.correct(once) == once)
    }

    @Test func aLongTextIsCorrectedWithoutAPause() {
        let words = (0..<100).map { ("Product\($0)X", "product number \($0) please") }
        let text = String(repeating: "we moved product number 42 please to Monday and told everyone about it. ", count: 40)
        let dictionary = dictionary(words)
        var corrected = ""
        let time = ContinuousClock().measure { corrected = dictionary.correct(text) }
        #expect(corrected.components(separatedBy: "Product42X").count == 41 && !corrected.contains("please"))
        #expect(time < .milliseconds(900), "\(time)")
    }

    @Test func proofreadingCannotUndoADictionaryWord() {
        let dictionary = dictionary([("OpenHoot", "open hood")])
        let review = DictationTranscript.AstraReview(
            edits: [
                .init(original: "OpenHoot", replacement: "Open Hood"), .init(original: "monday", replacement: "Monday"),
                .init(original: "the app", replacement: "open hood"),
            ], returnedCount: 3
        ).corrected(by: dictionary.correct)
        #expect(review.edits.map(\.replacement) == ["Monday", "OpenHoot"] && review.returnedCount == 3)
        let failed = DictationTranscript.AstraReview(failure: .timeout).corrected(by: dictionary.correct)
        #expect(failed.failure == .timeout)
    }

    @Test func aPastedListAddsNewWordsOnceInOrder() throws {
        var saved: [Data] = []
        let dictionary = DictationDictionary { saved.append($0) }
        guard case .words(let ids) = dictionary.add("Harbor Lab\n\n  Tom Zhao \nharbor lab", at: day) else {
            Issue.record("Two words should be added")
            return
        }
        #expect(ids.count == 2 && dictionary.words.map(\.word) == ["Harbor Lab", "Tom Zhao"])
        #expect(dictionary.words[0].added > dictionary.words[1].added)
        #expect(dictionary.add("TOM ZHAO") == .existing(ids[1]))
        #expect(dictionary.add("  \n") == .nothing)
        #expect(try DictationDictionary.decode(#require(saved.last)) == dictionary.words)
    }

    @Test func renamingKeepsAValidWordAndUndoBringsOneBack() throws {
        let dictionary = dictionary([("OKR", "oh k r"), ("KPI", "")])
        let id = try #require(dictionary.words.first?.id)
        dictionary.rename(id, to: "kpi", heardAs: "okay r")
        #expect(dictionary.words[0].word == "OKR" && dictionary.words[0].heardAs == ["okay r"])
        dictionary.rename(id, to: "OKRs", heardAs: "")
        #expect(dictionary.words[0].word == "OKRs" && dictionary.words[0].heardAs.isEmpty)
        dictionary.remove(id)
        #expect(dictionary.words.map(\.word) == ["KPI"])
        #expect(dictionary.undoRemove() == id && dictionary.words.map(\.word) == ["KPI", "OKRs"])
        #expect(dictionary.undoRemove() == nil)
    }

    @Test func aWordSaysWhetherItCorrectsAnything() {
        let dictionary = dictionary([("OpenHoot", ""), ("林悦", ""), ("OKR", ""), ("Mail", ""), ("KPI", "k p i")])
        #expect(dictionary.words.filter(\.corrects).map(\.word) == ["OpenHoot", "KPI"])
    }

    @Test func heardFormsReadAsAListInTheirOwnScript() {
        let dictionary = dictionary([("林悦", "林月, 林越"), ("OpenHoot", "open hood；open hut"), ("OKR", "")])
        #expect(dictionary.words.map(\.heardText) == ["林月、林越", "open hood, open hut", ""])
    }

    @Test func aListedWordIsFoundInAnyCase() {
        let dictionary = dictionary([("OKR", ""), ("KPI", "")])
        #expect(dictionary.match(" okr ")?.word == "OKR" && dictionary.match("ＫＰＩ")?.word == "KPI")
        #expect(dictionary.match("okr", except: dictionary.words[0].id) == nil && dictionary.match("") == nil)
    }

    @Test func everyWordIsCountedByItsId() {
        let dictionary = dictionary([("OKR", ""), ("林悦", "")])
        let uses = DictationDictionary.uses(of: dictionary.words, in: ["okr and OKR", "问林悦 OKR", "nothing"])
        #expect(dictionary.words.map { uses[$0.id] } == [2, 1])
    }

    @Test func usesCountTheTextsThatContainTheWord() {
        let texts = ["OpenHoot and openhoot", "用OpenHoot开会", "OpenHoots", "nothing"]
        #expect(DictationDictionary.uses("OpenHoot", in: texts) == 2)
    }
}
