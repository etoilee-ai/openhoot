import Foundation
import OpenHootContracts
import OpenHootPresentation
import Testing

@testable import OpenHootDesktop

@MainActor
struct DirectReviewTests {
    typealias Review = AstraDictationReview
    typealias Result = DictationTranscript.AstraReview

    @MainActor
    private final class Recorder {
        var current = true
        var enabled = true
        var calls = [String]()
        var pcm = [Data]()
        var evidence = [[String]]()
        var audioSpellings = [[String]]()
        var stops = 0
        var response = Result(edits: [])
        var onRequest: (@MainActor () async -> Void)?
        let trace = ContextTrace()

        func start(context: TemporaryDictionary? = nil) -> Review {
            let review = Review(
                enabled: { self.enabled },
                prepare: {
                    .init(
                        request: { [self] data, text, hints in
                            calls.append(text)
                            pcm.append(data)
                            evidence.append(hints.dictionaryMatches)
                            audioSpellings.append(hints.spellings)
                            await onRequest?()
                            return response
                        }, cancel: { self.stops += 1 })
                })
            review.begin(id: "test") { context }
            return review
        }
    }

    @Test(arguments: ["ready", "revoked", "unavailable"])
    func sendsTheWholeRecordingWithStoredNamesAndOnlyAvailableScreenSpellings(_ source: String) async throws {
        let log = Recorder()
        let body = ["IvyGrid, BlueDesk, Disabled"]
        let context = TemporaryDictionary(
            enabled: { true }, trace: log.trace,
            extract: { lines in
                #expect(lines == body)
                return source == "unavailable" ? nil : ["IvyGrid", "BlueDesk", "Disabled"]
            },
            read: { .init(window: body, permitted: { log.current }) })
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "BlueDesk", alias: "Blue Desk", enabled: true))
        try dictionary.save(.init(term: "Disabled", enabled: false))
        try dictionary.learn(["Briteno"])
        let review = log.start(context: context)
        let raw = "Um, begin with BlueDesk then open IvyGrid"
        let draft = "Begin with BlueDesk, then open IvyGrid."
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        await context.extraction?.value
        review.append(Data([3, 4]), id: "test")
        review.seal(id: "test")
        await context.verification?.value
        review.stageDraft(raw, id: "test")
        #expect(log.calls.isEmpty)
        if source == "revoked" { log.current = false }
        let result = await review.finish(
            id: "test", text: draft, risk: .init(score: 0.01, suspects: []), transcript: nil, dictionary: dictionary)
        #expect(result.failure == nil && result.changeCount == 0)
        #expect(log.calls == [draft] && log.pcm == [Data([1, 2, 3, 4])])
        let nearby = source == "ready" ? ["IvyGrid"] : []
        #expect(log.audioSpellings == [dictionary.enabledSpellings + nearby])
        #expect(log.evidence == [["BlueDesk"]])
        #expect(context.lines().isEmpty && context.candidates == nil)
    }

    @Test func slowExtractionCannotDelayOrOverrideTheAudioRevision() async throws {
        let log = Recorder()
        let started = AsyncStream<Void>.makeStream()
        let pending = AsyncStream<Void>.makeStream()
        let context = TemporaryDictionary(
            enabled: { true },
            extract: { _ in
                started.continuation.finish()
                for await _ in pending.stream {}
                return ["Mera"]
            },
            read: { .init(window: ["Mera"], permitted: { true }) })
        let review = log.start(context: context)
        let draft = "Um, tell Mira. Tomorrow."
        log.response = .init(polishedText: "Tell Mera tomorrow.")
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        for await _ in started.stream {}
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Brightmo", enabled: true))
        review.seal(id: "test")
        review.stageDraft(draft, id: "test")
        log.onRequest = {
            #expect(context.candidates == nil)
            pending.continuation.finish()
        }
        let result = await review.finish(
            id: "test", text: draft, risk: .init(score: 0.01, suspects: []), transcript: nil, dictionary: dictionary)
        #expect(log.calls == [draft] && log.audioSpellings == [["Brightmo"]])
        #expect(result.polishedText == "Tell Mera tomorrow.")
    }

    @Test func repeatedNamesSurviveAnIndependentChangeInsideTheirAnchor() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.learn((1...32).map { "Orbit\($0)" } + ["Brightmo"])
        let draft = "bright mode，帮把 bright mode 加进团队。"
        let log = Recorder()
        log.response = try AstraWordReviewExchange.parse(
            #"{"edits":[["帮把","帮忙把"],["bright mode","Brightmo","bright mode，"],["bright mode","Brightmo","帮把 bright mode"]]}"#,
            transcript: draft)
        let review = log.start()
        review.append(Data([1, 2]), id: "test")
        review.seal(id: "test")
        review.stageDraft(draft, id: "test")
        let result = await review.finish(
            id: "test", text: draft, risk: .init(score: 0.99, suspects: []), transcript: draft,
            dictionary: dictionary)
        #expect(log.audioSpellings == [dictionary.enabledSpellings])
        #expect(log.audioSpellings.first?.last == "Brightmo")
        var edits = try #require(DictationCorrections(original: draft, edits: result.edits))
        #expect(edits.revised == "Brightmo，帮忙把 Brightmo 加进团队。")
        #expect(edits.wordRanges(applied: true).count == 3)
        edits.exclude(0)
        #expect(edits.revised == "bright mode，帮忙把 Brightmo 加进团队。")
    }

    @Test(arguments: [Result.Failure.unavailable, .timeout, .model, .invalid])
    func failedAudioNeverRetriesOrTeachesTheDraft(_ failure: Result.Failure) async {
        let log = Recorder()
        log.response = .init(failure: failure)
        let context = TemporaryDictionary(
            enabled: { true }, extract: { _ in ["BlueDeck"] },
            read: { .init(window: ["BlueDeck"], permitted: { true }) })
        let review = log.start(context: context)
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        await context.extraction?.value
        review.seal(id: "test")
        let text = "Open BlueDeck."
        review.stageDraft(text, id: "test")
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("A failed review cannot teach names")
            return []
        }
        let result = await review.finish(
            id: "test", text: text, risk: .init(score: 0.01, suspects: []), transcript: nil,
            dictionary: dictionary, learning: learning)
        #expect(log.calls == [text] && log.stops == 1)
        #expect(result.failure == failure && result.changeCount == 0)
        learning.keep(text, in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.isEmpty)
    }

    @Test func newlyConcealedDeliveryDropsContextAndStoredNames() async throws {
        let log = Recorder()
        let dictionary = ProofreadingDictionary()
        try dictionary.learn(["Mist"])
        let context = TemporaryDictionary(
            enabled: { true }, trace: log.trace, extract: { _ in ["Misty"] },
            read: { .init(window: ["Misty"], permitted: { true }) })
        let review = log.start(context: context)
        log.response = .init(edits: [.init(original: "Mist", replacement: "Misty")])
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        await context.extraction?.value
        review.seal(id: "test")
        review.stageDraft("Mist", id: "test")
        #expect(review.usesFullReview && context.candidates == ["Misty"])
        review.discardContext()
        review.discardContext()
        #expect(!review.usesFullReview && review.contextTrace == nil && context.lines().isEmpty)
        #expect(log.calls.isEmpty)
        let result = await review.finish(
            id: "test", text: "Mist", risk: .init(score: 0.01, suspects: []), transcript: nil, dictionary: dictionary)
        #expect(log.calls == ["Mist"] && log.audioSpellings == [[]] && log.evidence == [[]])
        #expect(result.edits.map(\.replacement) == ["Misty"])
    }

    @Test(arguments: ["cancel", "conceal", "task", "complete"])
    func inFlightReviewCannotBeSubmittedTwiceAndCancelledRevisionsAreDiscarded(_ action: String) async {
        let log = Recorder()
        let hold = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        log.onRequest = { [weak log] in
            log?.onRequest = nil
            started.continuation.finish()
            for await _ in hold.stream {}
        }
        log.response = .init(polishedText: "Check Misty.")
        let review = log.start()
        review.append(Data([1, 2]), id: "test")
        review.seal(id: "test")
        review.stageDraft("Check Mist.", id: "test")
        func submit() async -> Result {
            await review.finish(
                id: "test", text: "Check Mist.", risk: .init(score: 0.01, suspects: []), transcript: nil)
        }
        let work = Task {
            defer { started.continuation.finish() }
            return await submit()
        }
        for await _ in started.stream {}
        let duplicate = await submit()
        #expect(duplicate.failure == .unavailable)
        switch action {
        case "conceal": review.discardContext()
        case "task": work.cancel()
        case "cancel": review.cancel()
        default: break
        }
        hold.continuation.finish()
        let result = await work.value
        if action == "complete" {
            #expect(result == log.response)
        } else {
            #expect(result.failure == .unavailable && result.changeCount == 0)
        }
        #expect(log.calls == ["Check Mist."] && log.stops == 1)
    }

    @Test func verifiedRevisionOnlyClassifiesTheAdoptedWordsAndRetainsUndo() async throws {
        let log = Recorder()
        let review = log.start()
        let draft = "请明天查一下 Bright Mode 的进展。"
        let final = "请明天查一下 Brightmo 的进展。"
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning { text, hints, corrections in
            #expect(text == final && hints.isEmpty)
            #expect(corrections == ["Brightmo"])
            return ["Brightmo", "进展", "Unrelated"]
        }
        log.response = try AstraWordReviewExchange.parse(
            #"{"polishedText":"请明天查一下 Brightmo 的进展。"}"#, transcript: draft)
        review.append(Data([1, 2]), id: "test")
        review.seal(id: "test")
        review.stageDraft(draft, id: "test")
        let result = await review.finish(
            id: "test", text: draft, risk: .init(score: 0.01, suspects: []), transcript: nil,
            dictionary: dictionary, learning: learning)
        #expect(result.polishedText == final && log.calls == [draft] && learning.work == nil)
        let batch = try #require(DictationCorrections(original: draft, polished: final)).forConfirmation()
        learning.keep(final, in: dictionary, corrected: batch.wordPairs.map(\.replacement))
        await learning.work?.value
        #expect(dictionary.enabledSpellings == ["Brightmo"])
        learning.undo(in: dictionary)
        #expect(dictionary.entries.isEmpty)
    }

    @Test(arguments: ["unchanged", "corrected", "rewritten"])
    func learnsOnlyRetainedWindowNamesAndCanUndoThem(_ route: String) async throws {
        let log = Recorder()
        let body = ["Mera and BlueDock", "OtherName"]
        let context = TemporaryDictionary(
            enabled: { true }, extract: { _ in ["Mera", "BlueDock", "OtherName"] },
            read: { .init(window: body, permitted: { true }) })
        let review = log.start(context: context)
        let final = "Mera，看看 BlueDock。"
        let draft = route == "unchanged" ? final : "米拉，看看 BlueDock。"
        if route == "corrected" {
            log.response = .init(edits: [.init(original: "米拉", replacement: "Mera")])
        } else if route == "rewritten" {
            log.response = .init(polishedText: final)
        }
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning { text, _, corrections in
            #expect(text == final && !corrections.contains(final))
            return ["Mera", "BlueDock"]
        }
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        await context.extraction?.value
        review.seal(id: "test")
        review.stageDraft(draft, id: "test")
        let result = await review.finish(
            id: "test", text: draft, risk: .init(score: 0.01, suspects: []), transcript: nil,
            dictionary: dictionary, learning: learning)
        #expect(result.failure == nil && log.calls == [draft])
        #expect(dictionary.entries.isEmpty)
        learning.keep(final, in: dictionary)
        await learning.work?.value
        #expect(dictionary.enabledSpellings.sorted() == ["BlueDock", "Mera"])
        #expect(dictionary.entries.allSatisfy { $0.source == .automatic })
        learning.undo(in: dictionary)
        #expect(dictionary.entries.isEmpty)
    }

    @Test func aForegroundChangeDoesNotDiscardTheRecordingOrVerifiedWindow() async throws {
        let log = Recorder()
        let body = ["Mivo Nerr and Talo Zenn"]
        var reads = 0
        let context = TemporaryDictionary(
            enabled: { true }, trace: log.trace, extract: { _ in ["Mivo Nerr"] }, verifyEditor: { log.current },
            read: {
                reads += 1
                log.current = false
                return .init(window: body, permitted: { log.enabled })
            })
        let review = log.start(context: context)
        review.append(Data([1, 2]), id: "test")
        await context.work?.value
        await context.extraction?.value
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Example", enabled: true))
        var delivered = [[String]]()
        review.seal(id: "test", dictionary: dictionary, includeSaved: true) { delivered.append($0 + $1) }
        await context.verification?.value
        #expect(delivered == [[]])
        #expect(await context.verifiedLines() == body)
        log.current = true
        log.onRequest = { [weak log] in log?.current = false }
        log.response = .init(edits: [.init(original: "米沃宁", replacement: "Mivo Nerr")])
        let text = "米沃宁发了新消息。"
        review.stageDraft(text, id: "test")
        let result = await review.finish(
            id: "test", text: text, risk: .init(score: 0.01, suspects: []), transcript: nil, dictionary: dictionary)
        #expect(reads == 1 && log.calls == [text] && log.audioSpellings == [["Example", "Mivo Nerr"]])
        #expect(result.edits.map(\.replacement) == ["Mivo Nerr"])
        #expect(context.lines().isEmpty)
    }

    @Test func capturedWindowCannotOutliveCancellationOrAccess() async {
        let log = Recorder()
        let context = TemporaryDictionary(
            enabled: { true }, read: { .init(window: ["Example"], permitted: { log.enabled }) })
        await context.work?.value
        context.seal()
        #expect(context.lines() == ["Example"])
        log.enabled = false
        #expect(context.lines().isEmpty && context.candidates == nil)
        context.cancel()
        log.enabled = true
        #expect(await context.verifiedLines().isEmpty)
    }
}
