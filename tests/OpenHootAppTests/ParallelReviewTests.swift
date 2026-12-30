import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct ParallelReviewTests {
    typealias Review = AstraDictationReview
    typealias Result = DictationTranscript.AstraReview

    @MainActor
    private final class Recorder {
        var current = true
        var enabled = true
        var quick: Bool? = true
        var calls = [String]()
        var pcm = [Data]()
        var evidence = [[String]]()
        var stops = 0
        var makeResult: (String) -> Result = { _ in .init(edits: []) }
        var waitAudio: (@MainActor () async -> Void)?
        var waitLuna: (@MainActor () async -> Void)?
        let trace = ContextTrace()
        func start(parallel: Bool = true, deferred: Bool = false) -> Review {
            func session() -> Review.Session {
                .init(
                    request: { [self] data, text, hints in
                        calls.append(text)
                        pcm.append(data)
                        evidence.append(hints.dictionaryMatches)
                        await waitAudio?()
                        return makeResult(text)
                    }, cancel: { self.stops += 1 })
            }
            let review = Review(
                enabled: { self.enabled }, preparePrefix: session,
                prepare: {
                    var result = session()
                    result.luna = Review.QuickCheck(
                        request: { [self] _, _, _, _ in
                            await waitLuna?()
                            return quick.map { .init(review: $0, terms: []) }
                        }, cancel: {}, enabled: { self.enabled })
                    return result
                })
            review.begin(id: "test", deferPreparation: deferred, parallel: parallel) {
                TemporaryDictionary(
                    enabled: { self.enabled }, trace: trace, verifyEditor: { self.current }, read: { nil })
            }
            return review
        }
    }

    private func finish(_ review: Review, raw: String, polished: String? = nil, high: Bool = true) async -> Result {
        review.seal(id: "test")
        review.stageDraft(raw, id: "test")
        return await review.finish(
            id: "test", text: polished ?? raw,
            risk: .init(score: high ? 0.99 : 0.01, suspects: []), transcript: high ? raw : nil)
    }

    @Test func releaseReturnsBeforeSpeculationEvenWhenAudioIgnoresCancellation() async {
        let log = Recorder()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (hold, resume) = AsyncStream<Void>.makeStream()
        log.waitAudio = {
            signal.finish()
            await Task.detached { for await _ in hold {} }.value
        }
        log.waitLuna = { for await _ in started {} }
        log.quick = false
        log.makeResult = { _ in .init(edits: [.init(original: "First", replacement: "Wrong")]) }
        let review = log.start()
        review.append(Data([1, 2]), id: "test")
        let result = await finish(review, raw: "First", high: false)
        #expect(log.stops == 1 && log.calls == ["First"])
        #expect(result.releasedByLuna && result.edits.isEmpty)
        resume.finish()
    }

    @Test(arguments: ["release", "refer", "fallback", "low"])
    func fastAudioWaitsForDecision(_ decision: String) async {
        let log = Recorder()
        let (started, signal) = AsyncStream<Void>.makeStream()
        log.waitLuna = { for await _ in started {} }
        log.quick = decision == "refer" ? true : decision == "release" ? false : nil
        log.makeResult = { _ in
            signal.finish()
            return .init(edits: [.init(original: "Mist", replacement: "Miss")])
        }
        let review = log.start()
        review.append(Data([1, 2]), id: "test")
        let result = await finish(review, raw: "Mist", high: decision != "low")
        #expect(result.releasedByLuna == (decision == "release"))
        #expect((result.failure != nil) == (decision == "low"))
        #expect((result.edits.count == 1) == (decision == "refer" || decision == "fallback"))
    }

    @Test(arguments: ["normal", "stale", "unmapped", "revoked", "wrongID", "failed", "serial", "noFocus", "polished"])
    func prefixAndTailUseOnlyTheirOwnSamplesAndLiteralSpans(_ scenario: String) async {
        let log = Recorder()
        let first = Data(repeating: 1, count: 20 * 32_000)
        let last = Data(repeating: 2, count: 8 * 32_000)
        let prefix = "Um, Acna is the project for today."
        let raw = (scenario == "stale" ? "Another project for today." : prefix) + " Next is Welda."
        let draft: String =
            switch scenario {
            case "unmapped": "Acna and Welda."
            case "polished": "Acme is the project for today. Next is Welda."
            default: "Acna is the project for today! Next is Welda."
            }
        let review = log.start(parallel: scenario != "serial")
        log.current = scenario != "noFocus"
        log.makeResult = { text in
            if text == prefix {
                if scenario == "failed" { return .init(failure: .model) }
                return .init(edits: [.init(original: "Acna", replacement: "Acme")])
            }
            return .init(edits: [.init(original: "Welda", replacement: "Vexa")])
        }
        review.append(first, id: "test")
        let point = DictationTranscript.ReviewPrefix(text: prefix, endSample: first.count / 2)
        review.stagePrefix(point, id: scenario == "wrongID" ? "other" : "test", dictionary: nil)
        await review.prefixes?.preparing?.value
        _ = await review.prefixes?.latest?.value
        review.append(last, id: "test")
        if scenario == "revoked" {
            log.enabled = false
            review.cancel()
        }
        let result = await finish(review, raw: raw, polished: draft)
        if scenario == "revoked" {
            #expect(log.pcm == [first] && result.failure != nil)
        } else if scenario == "noFocus" {
            #expect(log.pcm.isEmpty && result.failure != nil)
        } else if scenario == "normal" || scenario == "polished" {
            #expect(log.pcm == [first, last])
            #expect(log.calls.last == "Next is Welda.")
            #expect(log.trace.entry.tailMS == 8_000)
            #expect(result.edits.map(\.replacement) == (scenario == "normal" ? ["Acme", "Vexa"] : ["Vexa"]))
        } else {
            #expect(log.pcm.last == first + last)
            #expect(log.calls.last == draft)
            #expect(result.edits.map(\.replacement) == ["Vexa"])
            if ["wrongID", "serial"].contains(scenario) { #expect(log.calls.count == 1) }
        }
    }

    @Test func cumulativeCheckpointsDoNotReplayEarlierAudioOrConfuseRepeatedTerms() async {
        let log = Recorder()
        let review = log.start()
        let part = Data(repeating: 1, count: 20 * 32_000)
        log.makeResult = { text in
            .init(edits: [.init(original: "Mist", replacement: "Miss", anchor: text == "Mist again." ? text : nil)])
        }
        var raw = ""
        for i in 1...2 {
            raw += i == 1 ? "Mist once." : " Mist again."
            review.append(part, id: "test")
            review.stagePrefix(.init(text: raw, endSample: part.count / 2 * i), id: "test", dictionary: nil)
            await review.prefixes?.preparing?.value
            _ = await review.prefixes?.latest?.value
        }
        let tail = Data([3, 4])
        review.append(tail, id: "test")
        let result = await finish(review, raw: raw + " End.")
        #expect(log.pcm == [part, part, tail])
        #expect(log.calls == ["Mist once.", "Mist again.", "End."])
        #expect(result.edits.map(\.anchor) == ["Mist again."])
    }

    @Test func locationsPreserveTheModelReplacementAndRejectAmbiguousOrChangedValues() {
        let edit = Result.Edit(original: "dyna 三六零 Go", replacement: "Dyna360 GO")
        let raw = "Try dyna 三六零 Go tomorrow."
        let found = PrefixReview.locate(edit, raw: raw, draft: "Try Dyna 360 Go tomorrow.")
        #expect(found == .init(original: "Dyna 360 Go", replacement: edit.replacement))
        for draft in ["Try Dyna 361 Go", "Dyna 360 Go and DYNA360Go", "Dyna 36 Go", "Dyna 360\nGo", "Other 360 Go"] {
            #expect(PrefixReview.locate(edit, raw: raw, draft: draft) == nil)
        }
        #expect(PrefixReview.locate(edit, raw: raw + raw, draft: raw) == nil)
        let anchored = Result.Edit(original: edit.original, replacement: edit.replacement, anchor: raw)
        #expect(PrefixReview.locate(anchored, raw: raw, draft: "Try Dyna 360 Go tomorrow.") == nil)
    }

    @Test func polishCannotMoveALiteralQuoteToAnotherFormattedOccurrence() {
        for (original, variant) in [("Luna", "luna"), ("BlueDock", "Blue Dock"), ("360", "三六零")] {
            let edit = Result.Edit(original: original, replacement: "Revised")
            let raw = "First \(original), then \(variant)."
            let shifted = "First Revised, then \(original)."
            #expect(PrefixReview.locate(edit, raw: raw, draft: shifted) == nil)
            #expect(PrefixReview.locate(edit, raw: shifted, draft: raw) == nil)
            #expect(PrefixReview.locate(edit, raw: raw, draft: raw) == edit)
        }
    }

    @Test func literalAnchorCanDisambiguateAQuoteAfterFormatting() {
        let edit = Result.Edit(original: "Luna", replacement: "Luma", anchor: "First Luna")
        let raw = "First Luna, then luna."
        #expect(PrefixReview.locate(edit, raw: raw, draft: "First Luna, then Luna.") == edit)
        #expect(PrefixReview.locate(edit, raw: raw, draft: "First Luma, then Luna.") == nil)
        #expect(PrefixReview.locate(edit, raw: raw, draft: "First luna, then Luna.") == nil)
    }

    @Test func lostFocusNeverReplaysAnIntervalWhenTheEditorReturns() async {
        let log = Recorder()
        let review = log.start()
        let part = Data(repeating: 0, count: 20 * 32_000)
        for i in 1...2 {
            log.current = i == 2
            review.append(part, id: "test")
            review.stagePrefix(
                .init(text: i == 1 ? "First" : "First second", endSample: part.count / 2 * i),
                id: "test", dictionary: nil)
            await review.prefixes?.preparing?.value
        }
        let result = await finish(review, raw: "First second")
        #expect(result.failure != nil && log.pcm.isEmpty)
    }

    @Test func dictionaryEvidenceBelongsOnlyToTheActualAudioBlock() async throws {
        let log = Recorder()
        let review = log.start()
        let dictionary = ProofreadingDictionary()
        for name in ["BlueDesk", "IvyGrid"] {
            try dictionary.save(.init(term: name, enabled: true))
        }
        let first = Data(repeating: 1, count: 20 * 32_000)
        review.append(first, id: "test")
        let prefix = "Begin with BlueDesk."
        review.stagePrefix(.init(text: prefix, endSample: first.count / 2), id: "test", dictionary: dictionary)
        await review.prefixes?.preparing?.value
        _ = await review.prefixes?.latest?.value
        review.append(Data([3, 4]), id: "test")
        review.seal(id: "test")
        let raw = prefix + " Then IvyGrid."
        review.stageDraft(raw, id: "test")
        _ = await review.finish(
            id: "test", text: raw, risk: .init(score: 0.9, suspects: []), transcript: raw, dictionary: dictionary)
        #expect(log.evidence == [["BlueDesk"], ["IvyGrid"]])
    }

    @Test func mergedBlocksCannotRedirectAnEditToAnotherOccurrence() async {
        let log = Recorder()
        let review = log.start()
        let first = "最前面的人叫小明。"
        let second = first + "第二段带来了小明再去吃午饭吧。"
        log.makeResult = { text in
            .init(edits: text == first ? [.init(original: "小明", replacement: "小敏")] : [])
        }
        let part = Data(repeating: 1, count: 20 * 32_000)
        for (i, words) in [first, second].enumerated() {
            review.append(part, id: "test")
            review.stagePrefix(.init(text: words, endSample: (i + 1) * part.count / 2), id: "test", dictionary: nil)
            await review.prefixes?.preparing?.value
            _ = await review.prefixes?.latest?.value
        }
        review.append(Data([3, 4]), id: "test")
        let result = await finish(review, raw: second + "最后再说。", polished: "最前面的人叫小敏，接下来带来了小明再去吃午饭吧。最后再说。")
        #expect(result.edits.isEmpty && log.trace.entry.prefixCount == 2)
        #expect(log.calls.last == "最后再说。")
    }
}
