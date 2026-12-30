import Foundation
import OpenHootContracts
import OpenHootPresentation
import Testing

struct DictationCorrectionsTests {
    @Test func exactContextMarksJustTheRepeatedWordEvenAfterAnEmojiAndAnotherEdit() throws {
        let source = "📱 甲在 Google Play 上找 Play Android。"
        var batch = try #require(
            DictationCorrections(
                original: source,
                edits: [
                    .init(original: "甲", replacement: "Alex"),
                    .init(original: "Play", replacement: "Playzz", anchor: "找 Play Android"),
                ]))
        #expect(batch.revised == "📱 Alex在 Google Play 上找 Playzz Android。")
        #expect(batch.wordRanges(applied: false)[1] == (source as NSString).range(of: "Play", options: .backwards))
        #expect(batch.wordRanges(applied: true)[1] == (batch.revised as NSString).range(of: "Playzz"))
        batch.exclude(1)
        #expect(batch.revised == "📱 Alex在 Google Play 上找 Play Android。")
    }

    @Test func highlightRangesRespectUTF16ExcludedWordsAndUnsortedProposals() throws {
        let source = "👩🏽‍💻 让 A 与芝士、Future Map 一起工作"
        var batch = try #require(
            DictationCorrections(
                original: source,
                edits: [
                    .init(original: "Future Map", replacement: "feature map"),
                    .init(original: "芝士", replacement: "知识"),
                    .init(original: "A 与", replacement: "App 🧩 与"),
                ]))
        batch.exclude(1)
        let before = batch.wordRanges(applied: false)
        let after = batch.wordRanges(applied: true)
        #expect(before.count == 2 && after.count == 2)
        #expect(before[1] == nil && after[1] == nil)
        #expect(before[2] == (source as NSString).range(of: "A 与"))
        #expect(before[0] == (source as NSString).range(of: "Future Map"))
        #expect(after[2] == (batch.revised as NSString).range(of: "App 🧩 与"))
        #expect(after[0] == (batch.revised as NSString).range(of: "feature map"))
        batch.exclude(2)
        #expect(batch.wordRanges(applied: true)[0]?.location == before[0]?.location)
    }

    @Test func longAstraBatchesRetainAllIndependentEditsAndTheirOriginalRanges() throws {
        typealias Review = DictationTranscript.AstraReview
        let edits = (0..<8).map {
            Review.Edit(original: "词\($0)", replacement: "Term \($0)")
        }
        let draft = edits.map(\.original).joined(separator: "，")
        let review = try #require(DictationCorrections(original: draft, edits: edits.reversed()))
        #expect(review.changes.count == edits.count)
        #expect(review.original == draft)
        let restored = NSMutableString(string: review.revised)
        let ranges = review.wordRanges(applied: true)
        for change in review.changes.reversed() {
            let range = try #require(ranges[change.id])
            #expect(restored.substring(with: range) == change.replacement)
            restored.replaceCharacters(in: range, with: change.original)
        }
        #expect(restored as String == draft)
        for mask in 0..<(1 << review.changes.count) {
            var batch = review
            var expected = edits.map(\.original)
            for (index, change) in review.changes.enumerated() {
                if mask & (1 << index) == 0 {
                    batch.exclude(change.id)
                } else {
                    expected[index] = change.replacement
                }
            }
            #expect(batch.revised == expected.joined(separator: "，"))
        }
    }

    @Test func astraPairsStayAnchoredToTheOriginalEvenWhenExcludedOrOutOfOrder() throws {
        let draft = "🦉 练哪个 major，再看这个 unload a 参数。"
        var batch = try #require(
            DictationCorrections(
                original: draft,
                edits: [
                    .init(original: "unload a", replacement: "unknown"),
                    .init(original: "练", replacement: "念"),
                ]))
        #expect(batch.changes.map(\.original) == ["练", "unload a"])
        #expect(batch.revised == "🦉 念哪个 major，再看这个 unknown 参数。")
        batch.exclude(batch.changes[0].id)
        #expect(batch.revised == "🦉 练哪个 major，再看这个 unknown 参数。")
    }

    @Test func astraRejectsAmbiguousOverlappingMissingOrConcealedEdits() {
        typealias Edit = DictationTranscript.AstraReview.Edit
        let draft = "内网和内网，learning rate"
        let valid = Edit(original: "learning", replacement: "training")
        let invalid: [Edit] = [
            .init(original: "内网", replacement: "network"),
            .init(original: "learning rate", replacement: "error rate"),
            .init(original: "missing", replacement: "audio"),
            .init(original: "rate", replacement: "rate"),
            .init(original: "rate", replacement: "  "),
            .init(original: "rate", replacement: "\nrun"),
            .init(original: "rate", replacement: "run\u{202E}hidden"),
            .init(original: "rate", replacement: String(repeating: "a", count: 81)),
            .init(original: "", replacement: "word"),
        ]
        #expect(DictationCorrections(original: draft, edits: []) == nil)
        for edit in invalid {
            #expect(DictationCorrections(original: draft, edits: [valid, edit]) == nil)
        }
    }

    @Test func repeatedWordsNeedDistinctQuotesAndCanBeExcludedIndependently() throws {
        let draft = "🦉 teh first, and teh last"
        let ambiguous = DictationTranscript.AstraReview.Edit(original: "teh", replacement: "the")
        #expect(DictationCorrections(original: draft, edits: [ambiguous]) == nil)
        var batch = try #require(
            DictationCorrections(
                original: draft,
                edits: [
                    .init(original: "teh first", replacement: "the first"),
                    .init(original: "teh last", replacement: "the last"),
                ]))
        let last = batch.changes[1].id
        batch.exclude(last)
        batch.exclude(last)
        #expect(batch.revised == "🦉 the first, and teh last")
        batch.exclude(batch.changes[0].id)
        #expect(batch.revised == draft)
        #expect(batch.wordRanges(applied: true).isEmpty)
    }

    @Test func onlyQuotedEditsChangeThePolishedDraftAcrossParagraphs() throws {
        let draft = "13.9 个需球，确认一下 DNA。\n\n  I use Fihma. 🦉"
        let batch = try #require(
            DictationCorrections(
                original: draft,
                edits: [
                    .init(original: "需球", replacement: "需求"),
                    .init(original: "Fihma", replacement: "Figma"),
                ]))
        #expect(batch.revised == "13.9 个需求，确认一下 DNA。\n\n  I use Figma. 🦉")
    }

    @Test func quoteBoundsApplyToIndividualTermsEvenInLongDrafts() throws {
        typealias Edit = DictationTranscript.AstraReview.Edit
        let prefix = String(repeating: "文字 word ", count: 600)
        let term = String(repeating: "甲", count: 80)
        let replacement = String(repeating: "🦉", count: 80)
        let edit = Edit(original: term, replacement: replacement)
        let batch = try #require(DictationCorrections(original: prefix + term, edits: [edit]))
        #expect(batch.revised == prefix + replacement)
        #expect(batch.wordRanges(applied: true)[0] == NSRange(location: prefix.utf16.count, length: 160))
        let oversized = Edit(original: term + "乙", replacement: "Term")
        #expect(DictationCorrections(original: oversized.original, edits: [oversized]) == nil)
    }
}
