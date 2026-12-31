import Foundation
import OpenHootContracts
import OpenHootPresentation
import Synchronization
import Testing

@testable import OpenHootDesktop

@MainActor
struct ParallelAstraReviewTests {
    typealias Review = AstraDictationReview
    typealias Result = DictationTranscript.AstraReview
    let id = "dictation"
    @MainActor private final class Switch { var enabled = true }
    private final class Input: Sendable {
        let secure = Mutex(false)
    }

    private func waitForSignal(_ signal: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation))
        async
    {
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            signal.continuation.finish()
        }
        defer { timeout.cancel() }
        for await _ in signal.stream {}
    }

    @Test(arguments: ["frame", "prefix", "seal", "draft", "deferred"])
    func observedSecureInputDisablesOnlyThisRecording(_ phase: String) async {
        let input = Input()
        let dictionary = ProofreadingDictionary()
        var sent: [String] = []
        let review = Review(
            enabled: { true },
            prepare: {
                .init(
                    request: { _, text, _ in
                        sent.append(text)
                        return .init(edits: [])
                    }, cancel: {})
            },
            prepareSegments: { _ in
                .init(
                    generate: { part in
                        sent.append(part.raw)
                        return .init(text: part.raw)
                    }, cancel: {})
            },
            secure: { input.secure.withLock { $0 } })
        let deferred = phase == "deferred"
        review.begin(id: id, deferPreparation: deferred) { nil }
        let frame = Data([1, 2])
        review.append(frame, id: id)
        input.secure.withLock { $0 = phase == "frame" || deferred }
        review.append(frame, id: id)
        input.secure.withLock { $0 = phase == "prefix" }
        if phase == "frame" || phase == "prefix" {
            review.stagePrefix(.init(text: "A", endSample: 1), id: id, dictionary: dictionary) { true }
        }
        input.secure.withLock { $0 = phase == "seal" }
        review.seal(id: id)
        input.secure.withLock { $0 = phase == "draft" }
        if !deferred { review.stageDraft("A B", id: id, dictionary: dictionary) }
        input.secure.withLock { $0 = false }
        let risk = DictationRisk(score: 1, suspects: [])
        #expect(!review.canReview(id: id))
        let result = await review.finish(id: id, text: "A B", risk: risk, transcript: "A B")
        #expect(result.failure == .unavailable)
        #expect(sent.isEmpty)

        review.begin(id: "next") { nil }
        review.append(frame, id: "next")
        review.seal(id: "next")
        review.stageDraft("OK", id: "next", dictionary: dictionary)
        _ = await review.finish(id: "next", text: "OK", risk: risk, transcript: "OK")
        #expect(sent == ["OK"])
    }

    @Test func secureInputAfterThePrefixPreventsTailAndWholeRecordingReplay() async {
        let input = Input()
        let started = AsyncStream<Void>.makeStream()
        let dictionary = ProofreadingDictionary()
        var sent: [String] = []
        let review = Review(
            enabled: { true },
            prepare: {
                .init(
                    request: { _, _, _ in
                        Issue.record("The fallback must not resend this recording")
                        return .init(edits: [])
                    }, cancel: {})
            },
            prepareSegments: { _ in
                .init(
                    generate: { part in
                        sent.append(part.raw)
                        started.continuation.finish()
                        return .init(text: part.raw)
                    }, cancel: {})
            },
            secure: { input.secure.withLock { $0 } })
        review.begin(id: id) { nil }
        review.append(Data([1, 2, 3, 4]), id: id)
        review.stagePrefix(.init(text: "Hi", endSample: 1), id: id, dictionary: dictionary) { true }
        await waitForSignal(started)
        review.seal(id: id)
        review.stageDraft("Hi there", id: id, dictionary: dictionary)
        input.secure.withLock { $0 = true }
        let result = await review.finish(
            id: id, text: "Hi there", risk: .init(score: 1, suspects: []), transcript: "Hi there")
        #expect(result.failure == .unavailable)
        #expect(sent == ["Hi"])
    }

    @Test func aQueuedTurnRechecksSecureInputAtDispatchAndNeverReopens() throws {
        let input = Input()
        let privacy = DictationReviewPrivacy { input.secure.withLock { $0 } }
        let start: WordReviewTurn.Frame = ["id": 1, "params": ["threadId": "capture"]]
        #expect(privacy.allowsReview())
        input.secure.withLock { $0 = true }
        #expect(throws: Result.Failure.unavailable) { try WordReviewTurn(start: start, privacy: privacy) }
        input.secure.withLock { $0 = false }
        #expect(!privacy.allowsReview())
        #expect(throws: Result.Failure.unavailable) { try WordReviewTurn(start: start, privacy: privacy) }
    }

    @Test(arguments: ["single", "segments", "missing", "edits", "failed"])
    func onlyACompleteRevisionCanStartTheFirstInsertion(_ mode: String) async throws {
        let model = DictationModel()
        model.begin()
        model.finishing(reviewing: true)
        let unpolished = "Use Ray Kast. Tomorrow."
        var first = DictationTranscript(text: unpolished, id: model.id)
        first.polishing = true
        first.canDeliverReview = true
        let local = DictationTranscript(text: "Use Ray Kast tomorrow.", ended: true, id: model.id)
        let dictionary = ProofreadingDictionary()
        let review = Review(
            enabled: { true },
            prepare: {
                .init(
                    request: { _, _, _ in
                        switch mode {
                        case "edits": return .init(edits: [.init(original: "Ray Kast", replacement: "Raycast")])
                        case "failed": return .init(failure: .model)
                        default: return .init(polishedText: "Use Raycast. Tomorrow.")
                        }
                    }, cancel: {})
            },
            prepareSegments: { _ in
                .init(
                    generate: { part in
                        if part.final { return mode == "missing" ? nil : .init(text: "Tomorrow.") }
                        return .init(text: "Use Raycast.")
                    }, cancel: {})
            })
        let id = model.id
        review.begin(id: id) { nil }
        review.append(Data([1, 2, 3, 4]), id: id)
        if mode == "segments" || mode == "missing" {
            review.stagePrefix(.init(text: "Use Ray Kast.", endSample: 1), id: id, dictionary: dictionary) { true }
        }
        review.seal(id: id)
        var insertions = [String]()
        let delivered = AsyncStream<Void>.makeStream()
        review.stageDraft(
            unpolished, id: id, dictionary: dictionary,
            onComplete: { revision in
                defer { delivered.continuation.finish() }
                guard let final = model.reviewedDraft(revision, for: first, automatic: true),
                    let inserted = model.takeTextForInsertion(final)
                else { return }
                insertions.append(inserted)
            })
        if mode == "single" || mode == "segments" {
            // No local final or finish() call yet. A completed review must be enough.
            await waitForSignal(delivered)
            #expect(insertions == ["Use Raycast. Tomorrow."])
            #expect(model.takeTextForInsertion(local) == nil)
            review.cancel()
        } else {
            _ = await review.finish(id: id, text: local.text, risk: .init(score: 0, suspects: []), transcript: nil)
            #expect(insertions.isEmpty)
            #expect(model.takeTextForInsertion(local) == local.text)
        }
    }

    @Test(arguments: [false, true])
    func firstPassStartsExactlyOnceBeforeTheEditorAndKeepsItsSpellings(highRisk: Bool) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Brightmo", enabled: true))
        let called = AsyncStream<Void>.makeStream()
        let trace = ContextTrace()
        let context = TemporaryDictionary(
            enabled: { true }, trace: trace, extract: { _ in ["IvyGrid"] },
            read: { .init(window: ["IvyGrid"], permitted: { true }) })
        var calls = 0
        let raw = "Um, Brightmo and Ivy Grid"
        let draft = "Brightmo and Ivy Grid."
        let expected = Result(polishedText: "Brightmo and IvyGrid.")
        let review = Review(
            enabled: { true },
            prepare: {
                .init(
                    request: { audio, text, matches in
                        #expect(text == raw)
                        #expect(audio == Data([1, 2]))
                        #expect(matches.spellings == ["Brightmo", "IvyGrid"])
                        #expect(matches.dictionaryMatches == ["Brightmo"])
                        calls += 1
                        called.continuation.finish()
                        return expected
                    }, cancel: {})
            })
        review.begin(id: id) { context }
        review.append(Data([1, 2]), id: id)
        await context.work?.value
        await context.extraction?.value
        review.seal(id: id)
        review.stageDraft(raw, id: id, dictionary: dictionary)
        for await _ in called.stream {}
        #expect(calls == 1)
        #expect(review.hasReviewDraft(id: id))
        review.stageDraft(raw, id: id, dictionary: dictionary)
        let risk = DictationRisk(score: highRisk ? 1 : 0, suspects: [])
        let result = await review.finish(
            id: id, text: draft, risk: risk, transcript: risk.shouldReview ? raw : nil, dictionary: dictionary)
        #expect(result == expected)
        #expect(calls == 1)
        #expect(trace.entry.astraMS != nil)
        #expect(trace.timing.offsets()?["reviewReady"] != nil)
    }

    @Test(arguments: [true, false])
    func compareAstraWithTheInsertedDraftEvenWhenItAgreesWithRaw(segmented: Bool) async {
        let raw = "Send to Isla."
        let dictionary = ProofreadingDictionary()
        let review = Review(
            enabled: { true },
            prepare: {
                .init(request: { _, _, _ in .init(polishedText: raw) }, cancel: {})
            },
            prepareSegments: { _ in
                .init(generate: { _ in .init(text: raw) }, cancel: {})
            })
        review.begin(id: id)
        review.append(Data([1, 2]), id: id)
        if segmented {
            review.stagePrefix(.init(text: raw, endSample: 1), id: id, dictionary: dictionary, permitted: { true })
        }
        review.seal(id: id)
        review.stageDraft(raw, id: id, dictionary: dictionary)
        let result = await review.finish(
            id: id, text: "Send to Islaa.", risk: .init(score: 0, suspects: []), transcript: nil)
        #expect(result.polishedText == raw)
    }

    @Test func prefixAndTailUseOnlyTheirAudioAndReturnOneRevision() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Raven", enabled: true))
        let prefix = AsyncStream<Void>.makeStream()
        let tail = AsyncStream<Void>.makeStream()
        let trace = ContextTrace()
        let context = TemporaryDictionary(
            enabled: { true }, trace: trace, extract: { _ in ["IvyGrid"] },
            read: { .init(window: ["IvyGrid"], permitted: { true }) })
        var pieces = [Data]()
        var cancelled = 0
        let review = Review(
            enabled: { true },
            prepare: {
                .init(
                    request: { _, _, _ in
                        Issue.record("Never submit the whole recording again")
                        return .init(failure: .invalid)
                    }, cancel: {})
            },
            prepareSegments: { _ in
                .init(
                    generate: { part in
                        pieces.append(part.pcm)
                        #expect(part.terms == ["Raven", "IvyGrid"])
                        if !part.final {
                            #expect(part.raw == "周三开会。")
                            prefix.continuation.finish()
                            for await _ in tail.stream {}
                            return .init(text: "周三开会。")
                        }
                        #expect(part.previous == "周三开会。")
                        #expect(part.raw == "不对，周四。")
                        tail.continuation.finish()
                        return .init(text: "", revisions: [.init(before: "周三", after: "周四")])
                    }, cancel: { cancelled += 1 })
            })
        let raw = "周三开会。不对，周四。"
        review.begin(id: id) { context }
        review.append(Data([1, 2]), id: id)
        await context.work?.value
        await context.extraction?.value
        review.stagePrefix(.init(text: "周三开会。", endSample: 1), id: id, dictionary: dictionary) { true }
        for await _ in prefix.stream {}
        review.append(Data([3, 4]), id: id)
        review.seal(id: id)
        review.stageDraft(raw, id: id, dictionary: dictionary)
        let result = await review.finish(
            id: id, text: "周三开会。不对，周四。", risk: .init(score: 0, suspects: []), transcript: nil,
            dictionary: dictionary)
        #expect(pieces == [Data([1, 2]), Data([3, 4])])
        #expect(result.polishedText == "周四开会。")
        #expect(cancelled == 1)
        #expect(trace.entry.segmentsComplete == true)
        #expect(trace.entry.reviewPrefixes == 1)
    }

    @Test(arguments: ["cancel", "conceal", "disable", "another"])
    func earlyResultsCannotEscapeTheRecording(_ action: String) async {
        let state = Switch()
        let started = AsyncStream<Void>.makeStream()
        let cancelled = AsyncStream<Void>.makeStream()
        let dictionary = ProofreadingDictionary()
        var calls = 0
        let review = Review(
            enabled: { state.enabled },
            prepare: {
                .init(
                    request: { _, _, _ in
                        calls += 1
                        started.continuation.finish()
                        for await _ in cancelled.stream {}
                        return .init(polishedText: "Wrong capture")
                    }, cancel: { cancelled.continuation.finish() })
            })
        review.begin(id: id) { nil }
        review.append(Data([1, 2]), id: id)
        review.seal(id: id)
        review.stageDraft(
            "First", id: id, dictionary: dictionary,
            onComplete: { _ in Issue.record("A stale capture must never start an insertion") })
        for await _ in started.stream {}
        switch action {
        case "conceal": review.discardContext()
        case "disable": state.enabled = false
        case "another": review.begin(id: "another") { nil }
        default: review.cancel(id: id)
        }
        let result = await review.finish(id: id, text: "First.", risk: .init(score: 0, suspects: []), transcript: nil)
        #expect(result.failure != nil)
        #expect(calls == 1)
    }

    @Test func unknownEditorNeverSendsBeforeVerification() async {
        let dictionary = ProofreadingDictionary()
        var calls = 0
        let review = Review(
            enabled: { true },
            prepare: {
                calls += 1
                return .init(request: { _, _, _ in .init(edits: []) }, cancel: {})
            },
            prepareSegments: { _ in
                Issue.record("Deferred captures never open a segment session")
                return .init(generate: { _ in nil }, cancel: {})
            })
        review.begin(id: id, deferPreparation: true) { nil }
        review.append(Data([1, 2]), id: id)
        review.stagePrefix(.init(text: "Hi", endSample: 1), id: id, dictionary: dictionary) { true }
        review.seal(id: id)
        #expect(calls == 0)
        let result = await review.finish(id: id, text: "Hi", risk: .init(score: 0, suspects: []), transcript: "Hi")
        #expect(result.failure == nil)
        #expect(calls == 1)
    }
}
