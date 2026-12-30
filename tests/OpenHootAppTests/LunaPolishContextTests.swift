import Testing

@testable import OpenHootDesktop

@MainActor
struct LunaPolishContextTests {
    private final class State {
        var enabled = true
        var sameField = true
        var sameLayout = true
    }

    private func captured(
        _ lines: [String], dictionary: ProofreadingDictionary = .init(), state: State = .init()
    ) async -> LunaPolishContext {
        let context = LunaPolishContext(
            dictionary: dictionary, enabled: { state.enabled }, current: { state.sameField },
            read: { .init(lines: lines, isCurrent: { state.sameLayout }) })
        await context.work?.value
        context.seal()
        return context
    }

    @Test func completeLinesAndCandidatesAreScopedToOneHandoff() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", alias: "Kite Desk", enabled: true))
        try dictionary.save(.init(term: "Willow Arc", enabled: true))
        try dictionary.learn(["CloudPier"])
        let capture = await captured(["Meet the team", "mail@example.invalid"], dictionary: dictionary)
        let payload = try #require(await capture.payload(raw: "Open Kite Desk"))
        #expect(payload.context == ["Meet the team", "mail@example.invalid"])
        #expect(payload.terms == ["KiteDeck", "Willow Arc", "CloudPier"])
        #expect(await capture.payload(raw: "Another dictation") == nil)
        #expect(await capture.current())
    }

    @Test func oneUnsupportedSpellingDoesNotBlockTheEntireRequest() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Atlas☀️", enabled: true))
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        let capture = await captured([], dictionary: dictionary)
        let payload = try #require(await capture.payload(raw: "Open the project"))
        #expect(payload.terms == ["KiteDeck"])
    }

    @Test func twentySpellingsKeepMatchesBeforeManualThenLearned() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", alias: "Kite Desk", enabled: true))
        for n in 1...21 { try dictionary.save(.init(term: "Project-\(n)", enabled: true)) }
        try dictionary.learn(["CloudPier"])
        let capture = await captured([], dictionary: dictionary)
        let payload = try #require(await capture.payload(raw: "Open Kite Desk"))
        #expect(payload.context.isEmpty)
        #expect(payload.terms.count == 20)
        #expect(payload.terms.first == "KiteDeck")
        #expect(!payload.terms.contains("Kite Desk"))
        #expect(!payload.terms.contains("CloudPier"))
        #expect(Set(payload.terms).count == 20)
    }

    @Test func exclusionsAfterRecordingAffectDictionaryTermsButNotVisibleText() async throws {
        let dictionary = ProofreadingDictionary()
        var entry = ProofreadingDictionary.Entry(term: "KiteDeck", alias: "Kite Desk", enabled: true)
        try dictionary.save(entry)
        let old = ProofreadingDictionary.Entry(term: "CloudPier", enabled: true)
        try dictionary.save(old)
        let lines = ["Use Kite Desk", "KiteDeck", "CloudPier", "Good morning"]
        let capture = await captured(lines, dictionary: dictionary)
        entry.enabled = false
        try dictionary.save(entry)
        try dictionary.remove(old.id)
        let payload = try #require(await capture.payload(raw: "Open Kite Desk"))
        #expect(payload.context == lines)
        #expect(payload.terms.isEmpty)
    }

    @Test func contentIsPreservedButARevokedSessionCannotRetry() async throws {
        let state = State()
        let lines = ["KiteDeck", "API KEY", "synthetic value"]
        let capture = await captured(lines, state: state)
        let payload = try #require(await capture.payload(raw: "Open the draft"))
        #expect(payload.context == lines)
        let revoked = await captured(["KiteDeck"], state: state)
        state.enabled = false
        #expect(await revoked.payload(raw: "Open the draft") == nil)
        state.enabled = true
        #expect(await revoked.payload(raw: "Open the draft") == nil)
        #expect(await revoked.current())
    }

    @Test func noNewReadAtReleaseAndLateLinesDoNotDelayTheDraft() async throws {
        let started = AsyncStream<Void>.makeStream()
        let pending = AsyncStream<Void>.makeStream()
        let capture = LunaPolishContext(
            dictionary: .init(), enabled: { true }, current: { true },
            read: {
                started.continuation.finish()
                for await _ in pending.stream {}
                return .init(lines: ["Late"], isCurrent: { true })
            })
        for await _ in started.stream {}
        let work = capture.work
        #expect(await capture.payload(raw: "Not sealed") == nil)
        capture.seal()
        pending.continuation.finish()
        await work?.value
        let payload = try #require(await capture.payload(raw: "Open the draft"))
        #expect(payload.context.isEmpty)
    }

    @Test func anAlreadyCapturedWindowCanFinishOCRWhileRecognitionFinishes() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        let frame = DictationContextReader.WindowFrame()
        let started = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        let capture = LunaPolishContext(
            dictionary: dictionary, enabled: { true }, frame: frame, current: { true },
            read: {
                frame.captured = true
                started.continuation.finish()
                for await _ in finish.stream {}
                return .init(lines: ["青岚"], isCurrent: { true })
            })
        for await _ in started.stream {}
        capture.seal()
        #expect(frame.sealed)
        finish.continuation.finish()
        await capture.work?.value
        let payload = try #require(await capture.payload(raw: "请青蓝看看 Kite Desk"))
        #expect(payload.context == ["青岚"])
        #expect(payload.terms == ["KiteDeck"])
    }

    @Test func anInFlightWindowResultIsUsableDuringFocusValidation() async throws {
        let frame = DictationContextReader.WindowFrame()
        let started = AsyncStream<Void>.makeStream()
        let verify = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let capture = LunaPolishContext(
            dictionary: .init(), enabled: { true }, frame: frame,
            current: {
                verify.continuation.finish()
                for await _ in release.stream {}
                return true
            },
            read: {
                frame.captured = true
                started.continuation.finish()
                for await _ in finish.stream {}
                return .init(lines: ["Rivermill"], isCurrent: { true })
            })
        for await _ in started.stream {}
        capture.seal()
        let delivery = Task { await capture.payload(raw: "river mill") }
        for await _ in verify.stream {}
        #expect(await capture.payload(raw: "duplicate") == nil)
        finish.continuation.finish()
        await capture.work?.value
        release.continuation.finish()
        #expect(await delivery.value?.context == ["Rivermill"])
    }

    @Test func rejectStaleEditorAndCheckFocusAgainAtWriteTime() async throws {
        let state = State()
        let before = await captured(["KiteDeck"], state: state)
        state.sameLayout = false
        #expect(await before.payload(raw: "Open") == nil)
        state.sameLayout = true
        let after = await captured([], state: state)
        _ = try #require(await after.payload(raw: "Open"))
        let lost = await captured([], state: state)
        state.sameField = false
        #expect(await lost.payload(raw: "Open") == nil)
        #expect(!(await after.current()))
    }

    @Test func cancellationWhileValidatingFocusDoesNotSendAndDisabledSkipsReading() async {
        let disabled = LunaPolishContext(
            dictionary: .init(), enabled: { false }, current: { true },
            read: {
                Issue.record("Do not inspect disabled captures.")
                return nil
            })
        #expect(disabled.work == nil)
        let started = AsyncStream<Void>.makeStream()
        let waiting = AsyncStream<Void>.makeStream()
        let capture = LunaPolishContext(
            dictionary: .init(), enabled: { true },
            current: {
                started.continuation.finish()
                for await _ in waiting.stream {}
                return true
            }, read: { nil })
        capture.seal()
        let delivery = Task { await capture.payload(raw: "Open") }
        for await _ in started.stream {}
        capture.cancel()
        waiting.continuation.finish()
        #expect(await delivery.value == nil)
    }
}
