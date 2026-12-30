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
        var suggestions = [Result.Edit]()
        var selected = [String]()
        var checks = [[String]]()
        var calls = [String]()
        var pcm = [Data]()
        var evidence = [[String]]()
        var stops = 0
        var makeResult: (String) -> Result = { _ in .init(edits: []) }
        var waitAudio: (@MainActor () async -> Void)?
        var waitLuna: (@MainActor () async -> Void)?
        let trace = ContextTrace()
        enum Expiry { case afterLuna, afterAudio }

        func start(
            parallel: Bool = true, deferred: Bool = false, budget: Duration = .seconds(3),
            context: TemporaryDictionary? = nil, expire: Expiry? = nil
        ) -> Review {
            // Trigger expiry from a completed stub, independent of MainActor scheduling under parallel tests.
            let alarm = AsyncStream<Void>.makeStream()
            func session() -> Review.Session {
                .init(
                    request: { [self] data, text, hints in
                        calls.append(text)
                        pcm.append(data)
                        evidence.append(hints.dictionaryMatches)
                        await waitAudio?()
                        if expire == .afterAudio { alarm.continuation.finish() }
                        return makeResult(text)
                    }, cancel: { self.stops += 1 })
            }
            let review = Review(
                enabled: { self.enabled }, preparePrefix: session, parallelBudget: budget,
                prepare: {
                    var result = session()
                    if expire != nil { result.waitUntil = { _ in for await _ in alarm.stream {} } }
                    result.luna = Review.QuickCheck(
                        request: { [self] _, _, body, _ in
                            checks.append(body)
                            await waitLuna?()
                            if expire == .afterLuna { alarm.continuation.finish() }
                            return quick.map { .init(review: $0, terms: selected, edits: suggestions) }
                        }, cancel: {}, enabled: { self.enabled })
                    return result
                })
            review.begin(id: "test", deferPreparation: deferred, parallel: parallel) {
                context
                    ?? TemporaryDictionary(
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

    @Test(arguments: ["release", "empty", "failure", "late"])
    func keepsValidatedTextEditsWithoutWaitingForCancelledAudio(_ outcome: String) async {
        let log = Recorder()
        log.quick = outcome != "release"
        log.suggestions = [
            .init(original: "Mist", replacement: "Miss"),
            .init(original: "Int", replacement: "Wrong"),
            .init(original: "Elsewhere", replacement: "Not in draft"),
        ]
        let hold = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish() }
        if outcome == "late" || outcome == "release" {
            log.waitAudio = { await Task.detached { for await _ in hold.stream {} }.value }
        }
        log.makeResult = { _ in
            if outcome == "failure" { return .init(failure: .model) }
            if outcome == "empty" { return .init(edits: []) }
            return .init(edits: [.init(original: "Mist", replacement: "Late")])
        }
        let review = log.start(expire: outcome == "late" ? .afterLuna : nil)
        review.append(Data([1, 2]), id: "test")
        let result = await finish(review, raw: "Mist International.", high: false)
        #expect(result.failure == nil && !result.releasedByLuna)
        #expect(result.edits == [log.suggestions[0]])
        #expect(log.stops == 1)
    }

    @Test func missingGateCannotAuthorizeFastAudioEvenAtHighRisk() async {
        let log = Recorder()
        let hold = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish() }
        log.waitLuna = { await Task.detached { for await _ in hold.stream {} }.value }
        log.makeResult = { _ in .init(edits: [.init(original: "Mist", replacement: "Miss")]) }
        let review = log.start(expire: .afterAudio)
        review.append(Data([1, 2]), id: "test")
        let result = await finish(review, raw: "Mist")
        #expect(result.edits.isEmpty && result.failure == .timeout && !result.releasedByLuna)
        #expect(log.calls == ["Mist"] && log.trace.entry.lunaDecision == "timeout")
    }

    @Test(arguments: [true, false])
    func elapsedTimeSinceReleaseCountsOnlyForParallelReview(_ parallel: Bool) async {
        let log = Recorder()
        let review = log.start(parallel: parallel, budget: .milliseconds(10))
        log.makeResult = { _ in .init(edits: [.init(original: "Mist", replacement: "Miss")]) }
        review.append(Data([1, 2]), id: "test")
        review.seal(id: "test")
        try? await Task.sleep(for: .milliseconds(20))
        review.stageDraft("Mist", id: "test")
        let result = await review.finish(
            id: "test", text: "Mist", risk: .init(score: 0.01, suspects: []), transcript: nil)
        #expect(result.failure == (parallel ? .timeout : nil))
        #expect(result.edits.isEmpty == parallel)
        #expect(log.calls.isEmpty == parallel && log.checks.isEmpty == parallel)
    }

    @Test func unansweredAudioReferralDoesNotValidateTheDraftForLearning() async {
        let log = Recorder()
        let body = ["BlueDeck"]
        let context = TemporaryDictionary(
            enabled: { true }, read: { .init(lines: body, frontmost: { true }, isCurrent: { true }) })
        let review = log.start(context: context, expire: .afterLuna)
        let hold = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish() }
        log.waitAudio = { await Task.detached { for await _ in hold.stream {} }.value }
        log.selected = body
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        review.seal(id: "test")
        await context.verification?.value
        let text = "Open BlueDeck."
        review.stageDraft(text, id: "test")
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning(classify: { _, _, _ in
            Issue.record("An expired check cannot teach names.")
            return []
        })
        let result = await review.finish(
            id: "test", text: text, risk: .init(score: 0.01, suspects: []), transcript: nil,
            dictionary: dictionary, learning: learning)
        #expect(log.checks == [body])
        #expect(result.failure == .timeout && result.edits.isEmpty && !result.releasedByLuna)
        learning.keep(text, in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.isEmpty)
    }

    @Test(arguments: [false, true])
    func concealedDeliveryDropsParallelCorrectionsAndUsesOnlyTheSerialGate(_ refer: Bool) async {
        let log = Recorder()
        let review = log.start()
        log.quick = refer
        log.suggestions = [.init(original: "Mist", replacement: "Wrong")]
        log.makeResult = { _ in .init(edits: [.init(original: "Mist", replacement: "Miss")]) }
        review.append(Data([1, 2]), id: "test")
        review.seal(id: "test")
        review.stageDraft("Mist", id: "test")
        #expect(review.usingParallelReview && log.stops == 0)
        review.discardContext()
        review.discardContext()
        #expect(!review.usingParallelReview && review.contextTrace == nil && log.stops == 1)
        #expect(log.calls.isEmpty && log.checks.isEmpty)
        let result = await review.finish(
            id: "test", text: "Mist", risk: .init(score: 0.01, suspects: []), transcript: nil)
        #expect(log.stops == 2 && log.checks == [[]])
        #expect(log.calls == (refer ? ["Mist"] : []))
        #expect(result.releasedByLuna == !refer)
        #expect(result.edits.map(\.replacement) == (refer ? ["Miss"] : []))
    }

    @Test(arguments: [false, true])
    func cancellingAnActiveCheckDiscardsBothAnswers(_ concealed: Bool) async {
        let log = Recorder()
        let hold = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish() }
        log.waitAudio = { await Task.detached { for await _ in hold.stream {} }.value }
        log.waitLuna = { entered.continuation.finish() }
        log.suggestions = [.init(original: "Mist", replacement: "Miss")]
        let review = log.start()
        review.append(Data([1, 2]), id: "test")
        let work = Task { await finish(review, raw: "Mist") }
        for await _ in entered.stream {}
        if concealed { review.discardContext() } else { review.cancel() }
        let result = await work.value
        #expect(result.failure == .unavailable && result.edits.isEmpty)
        #expect(log.stops == 1)
    }

    @Test(arguments: ["late", "failed"])
    func verifiedLongPrefixSurvivesAnUnavailableTail(_ outcome: String) async {
        let log = Recorder()
        let review = log.start(expire: outcome == "late" ? .afterLuna : nil)
        let prefix = "First Mist."
        let part = Data(repeating: 1, count: 20 * 32_000)
        log.makeResult = { text in
            text == prefix ? .init(edits: [.init(original: "Mist", replacement: "Miss")]) : .init(failure: .model)
        }
        review.append(part, id: "test")
        review.stagePrefix(.init(text: prefix, endSample: part.count / 2), id: "test", dictionary: nil)
        await review.prefixes?.preparing?.value
        _ = await review.prefixes?.latest?.value
        let hold = AsyncStream<Void>.makeStream()
        defer { hold.continuation.finish() }
        if outcome == "late" {
            log.waitAudio = { await Task.detached { for await _ in hold.stream {} }.value }
        }
        log.suggestions = [.init(original: "Secon", replacement: "Second")]
        review.append(Data([3, 4]), id: "test")
        let result = await finish(review, raw: prefix + " Secon.")
        #expect(log.calls == [prefix, "Secon."])
        #expect(result.edits.map(\.replacement) == ["Miss", "Second"])
    }

    @Test func removedSpellingCannotOverruleConflictingAudio() async throws {
        let log = Recorder()
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "BlueDeck", enabled: true))
        let key = try #require(dictionary.entries.first?.id)
        log.selected = ["BlueDeck"]
        log.suggestions = [.init(original: "BluDesk", replacement: "BlueDeck")]
        log.waitLuna = { try? dictionary.remove(key) }
        log.makeResult = { _ in .init(edits: [.init(original: "BluDesk", replacement: "BlueDisc")]) }
        let review = log.start()
        let text = "Open BluDesk"
        review.append(Data([1, 2]), id: "test")
        review.seal(id: "test")
        review.stageDraft(text, id: "test")
        let result = await review.finish(
            id: "test", text: text, risk: .init(score: 0.01, suspects: []), transcript: nil,
            dictionary: dictionary)
        #expect(dictionary.entries.isEmpty)
        #expect(result.edits.map(\.replacement) == ["BlueDisc"])
    }

    @Test func verifiedSpellingsWinConflictsWhileOtherTextFixesComplementAudio() async throws {
        let log = Recorder()
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "BlueDeck", enabled: true))
        let body = ["A note from IvyBridge"]
        let context = TemporaryDictionary(
            enabled: { true }, extractDuringRecording: false,
            extract: { _ in
                Issue.record("The combined check takes the verified window text directly.")
                return []
            }, verifyEditor: { true },
            read: {
                .init(lines: body, frontmost: { true }, isCurrent: { true })
            })
        let review = log.start(context: context)
        let text = "Open BluDesk for IvyBreach and then then cloose it."
        log.selected = ["IvyBridge"]
        log.suggestions = [
            .init(original: "cloose", replacement: "choose"),
            .init(original: "then then", replacement: "then"),
            .init(original: "IvyBreach", replacement: "IvyBridge"),
            .init(original: "BluDesk", replacement: "BlueDeck"),
        ]
        log.makeResult = { _ in
            .init(edits: [
                .init(original: "BluDesk", replacement: "BlueDisc"),
                .init(original: "for IvyBreach", replacement: "for IvyReach"),
                .init(original: "cloose", replacement: "close"),
            ])
        }
        let learning = DictionaryLearning(classify: { draft, _, kept in
            #expect(draft == "Open BlueDeck for IvyBridge and then close it.")
            #expect(kept == ["BlueDeck", "IvyBridge", "close"])
            return ["IvyBridge"]
        })
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        review.seal(id: "test")
        await context.verification?.value
        review.stageDraft(text, id: "test")
        let result = await review.finish(
            id: "test", text: text, risk: .init(score: 0.01, suspects: []), transcript: nil,
            dictionary: dictionary, learning: learning)
        #expect(log.checks == [body])
        #expect(result.edits.map(\.replacement) == ["BlueDeck", "IvyBridge", "then", "close"])
        #expect(dictionary.entries.count == 1)
        learning.keep("Open BlueDeck for IvyBridge and then close it.", in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.contains { $0.term == "IvyBridge" })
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
