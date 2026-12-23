import Foundation
import OpenHootContracts
import OpenHootPresentation
import Testing

struct DictationCorrectionsTests {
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

    @Test func allSixAstraEditsStayIndependentAndAnOversizedBatchIsRejected() throws {
        typealias Review = DictationTranscript.AstraReview
        let edits = (0...Review.maximumEdits).map {
            Review.Edit(original: "词\($0)", replacement: "Term \($0)")
        }
        let draft = edits.map(\.original).joined(separator: "，")
        #expect(DictationCorrections(original: draft, edits: edits) == nil)
        let review = try #require(DictationCorrections(original: draft, edits: edits.dropLast().reversed()))
        #expect(review.changes.count == 6)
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

    @Test func oneApprovalOnlyAppliesVisibleWordPairs() throws {
        let draft = "我先把交互原形发给小舟，确认后再同步到飞叔群里。"
        var edits = try #require(
            DictationCorrections(original: draft, polished: "我先把交互原型发给小周，确认后再同步到飞书群里！"))
        #expect(edits.changes.map(\.original) == ["原形", "小舟", "飞叔"])
        #expect(edits.changes.map(\.replacement) == ["原型", "小周", "飞书"])
        let name = edits.changes[1].id
        edits.exclude(name)
        edits.exclude(name)
        #expect(edits.changes.count == 2)
        #expect(edits.original == draft)
        #expect(edits.revised == "我先把交互原型发给小舟，确认后再同步到飞书群里。")
        for change in edits.changes { edits.exclude(change.id) }
        #expect(edits.revised == draft)
    }

    @Test func duplicateWordsAndEmojiPreserveTheUnapprovedOccurrence() throws {
        let original = "🦉 teh first, and teh last"
        var review = try #require(DictationCorrections(original: original, polished: "🦉 the first and the last."))
        #expect(review.changes.count == 2)
        review.exclude(review.changes[1].id)
        #expect(review.revised == "🦉 the first, and teh last")
    }

    @Test func noPromptForLayoutOrDeletionOnlyOrARewrite() {
        for (draft, edited) in [
            ("你好", "你好！"), ("just just wait", "just wait"), ("hello", "well hello"),
            ("A sentence.", "A sentence."), ("飞书", "飞 书"),
            ("请把旧的交互原型发给产品团队", "整个计划需要重新设计"),
            ("hello", "a very different long paragraph"), ("", "new"),
            ("三十二个", "32 个"), ("跟我一起去", "和我一起去"), ("派森", "PyTorch"),
            ("Smartphone", "智能手机"), ("hello", "Hello"), ("kind", "kinds"),
            ("原形", "原文"), ("the topic", "the group"),
            ("因為", "因为"), ("天轮", "天輪"),
            ("D N A", "DNA"), ("S A A S", "SaaS"), ("Mate Book", "MateBook"),
            (String(repeating: "a", count: 5000), "x"),
        ] {
            #expect(DictationCorrections(original: draft, polished: edited) == nil)
        }
    }

    @Test func onlySimilarWordsSurviveFormattingAndParaphrasing() throws {
        let draft = "三十二个需球，跟我确认一下 D N A 和按扭。"
        let review = try #require(DictationCorrections(original: draft, polished: "32 个需求，和我确认一下 DNA 和按钮！"))
        #expect(review.changes.map(\.replacement) == ["需求", "按钮"])
        #expect(review.revised == "三十二个需求，跟我确认一下 D N A 和按钮。")
    }

    @Test func displayedSubstitutionsDoNotCarryHiddenWhitespaceOrOtherSentences() throws {
        let original = "I use Fihma.\n  Try the stroe!"
        let review = try #require(
            DictationCorrections(original: original, polished: "I use Figma! Try the store. Thanks."))
        #expect(review.revised == "I use Figma.\n  Try the store!")
    }

    @Test func aTrailingPeriodNeverAbsorbsTheLastSubstitution() throws {
        let draft = "修复这个按扭"
        let changes = try #require(DictationCorrections(original: draft, polished: "修复这个按钮。"))
        #expect(changes.changes.map(\.replacement) == ["按钮"])
        #expect(changes.revised == "修复这个按钮")
    }

    @Test func allSubsetsUseTheOriginalOffsetsEvenForDifferentLengths() throws {
        let words = ["teh", "databse", "tabl", "helo", "colour"]
        let edits = ["the", "database", "table", "hello", "color"]
        let separator = " 🦉 and "
        let original = words.joined(separator: separator)
        let polished = edits.joined(separator: separator)
        let proposed = try #require(DictationCorrections(original: original, polished: polished))
        #expect(proposed.changes.count == words.count)
        for mask in 0..<(1 << words.count) {
            var batch = proposed
            var expected = edits
            for (i, change) in proposed.changes.enumerated() where mask & (1 << i) != 0 {
                batch.exclude(change.id)
                expected[i] = words[i]
            }
            #expect(batch.revised == expected.joined(separator: separator))
        }
    }
}
