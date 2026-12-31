import Foundation
import OpenHootContracts
import OpenHootPresentation
import Testing

struct DictationCorrectionsTests {
    @Test func completeRevisionHighlightsOnlyFinalSpellingsAtTheirActualPositions() throws {
        let draft = "嗯，雷卡和陈林宝一起看 OpenHud 的演示。"
        let revision = "👩🏽‍💻 晨琳宝看 OpenHoot 的演示。\n再看 Raycast。"
        let review = try #require(
            DictationCorrections(
                original: draft, polished: revision,
                hints: [
                    .init(original: "雷卡", replacement: "Raycast"),
                    .init(original: "陈林宝", replacement: "晨琳宝"),
                    .init(original: "OpenHud", replacement: "OpenHood"),
                ]))
        #expect(review.wordPairs.isEmpty)
        let display = review.forConfirmation()
        #expect(
            display.wordPairs.map { "\($0.original) → \($0.replacement)" } == [
                "陈林宝 → 晨琳宝", "OpenHud → OpenHoot", "雷卡 → Raycast",
            ])
        #expect(display.changes.isEmpty && display.revised == revision)
        #expect(display.wordRanges(applied: false).isEmpty)
        let ranges = display.wordRanges(applied: true)
        for pair in display.wordPairs {
            #expect(ranges[pair.id] == (revision as NSString).range(of: pair.replacement))
        }
    }

    @Test func longRevisionShowsRepeatedCorrectionsOnceAndFindsTheLastChange() throws {
        let middle = String(repeating: "后续还要核对设计稿。", count: 400)
        let draft = "交给雷卡。再问雷卡。" + middle + "最后发给 OpenHud。"
        let revised = "交给 Raycast。再问 Raycast。" + middle + "最后发给 OpenHoot。"
        let batch = try #require(DictationCorrections(original: draft, polished: revised)).forConfirmation()
        #expect(batch.wordPairs.map(\.replacement) == ["Raycast", "OpenHoot"])
        #expect(batch.wordRanges(applied: true).count == 3)
        #expect(batch.revised == revised)
    }

    @Test func absentOrUnadoptedHintsCannotClaimAnUnrelatedWord() throws {
        let hints: [DictationTranscript.AstraReview.Edit] = [
            .init(original: "Nuna", replacement: "Luna"), .init(original: "Nuna", replacement: "Nova"),
        ]
        for revision in ["Meet Nuna and Luna.", "Meet Nuna and NovaCore.", "Meet Nuna."] {
            let batch = try #require(DictationCorrections(original: "Meet Nuna!", polished: revision, hints: hints))
            #expect(batch.forConfirmation().wordPairs.isEmpty)
        }
    }

    @Test func restructuringAndPunctuationDoNotMakeWordPairs() throws {
        let batch = try #require(
            DictationCorrections(
                original: "嗯，把文稿发给我，今天发。", polished: "今天把文稿发给我。"))
        #expect(batch.forConfirmation().wordPairs.isEmpty)
        let spacing = try #require(
            DictationCorrections(original: "给Luna校对。用Astra。", polished: "给 Luna 校对。\n用 Astra。"))
        #expect(spacing.forConfirmation().wordPairs.isEmpty)
    }

    @Test func punctuationFillerRemovalAndListsDoNotCountAsWordCorrections() throws {
        for (draft, revision) in [
            ("现在热词提取这个环节的整体耗时是多少", "现在热词提取这个环节的整体耗时是多少？"),
            ("嗯，周三，不对，周四发给设计组。那个，报价页先别删。", "1. 周四发给设计组。\n2. 报价页先别删。"),
            ("Um, we should check the draft and, uh, send it out.", "We should check the draft and send it out."),
        ] {
            let batch = try #require(DictationCorrections(original: draft, polished: revision)).forConfirmation()
            #expect(batch.revised == revision)
            #expect(batch.wordPairs.isEmpty)
            #expect(batch.wordRanges(applied: true).isEmpty)
        }
    }

    @Test func repeatedProductUsesTheEditedOccurrenceAndLeavesTheStoreAlone() throws {
        let batch = try #require(
            DictationCorrections(
                original: "Google Play 上找 Play Android。", polished: "Google Play 上找 Playyy Android。"))
        let display = batch.forConfirmation()
        #expect(display.wordPairs.map(\.original) == ["Play"])
        #expect(display.wordPairs.map(\.replacement) == ["Playyy"])
        #expect(display.wordRanges(applied: true)[0] == (display.revised as NSString).range(of: "Playyy"))
    }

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
