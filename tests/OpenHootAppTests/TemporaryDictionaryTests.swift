import Foundation
import OpenHootContracts
import OpenHootInterface
import Testing

@testable import OpenHootDesktop

@MainActor
struct TemporaryDictionaryTests {
    private let draft = "Mass Rec"

    @Test func persistsOnlyWholeConfirmedPrivateNamesInTheActualRevision() async throws {
        let dictionary = ProofreadingDictionary()
        let final = "Alex Sample 为 Flowww 和 Mera 做了 KiteDeck，跳过另一项修改。"
        let learning = DictionaryLearning { text, hints, corrections in
            #expect(text == final)
            #expect(hints.isEmpty)
            #expect(corrections == ["Flowww"])
            #expect(dictionary.entries.map(\.term) == ["Alex Sample", "Mera"])
            return ["Flowww", "Kite", "Alex Sample", "Mera", "Bridge", "Flowww", "KiteDeck"]
        }
        learning.stage(
            original: "Alex Sample 为 Flow 和 Mera 做了 KiteDeck，跳过另一项修改。",
            context: ["Alex Sample", "Mera", "Bridge", "Kite", "Visible but unrelated"],
            privateNames: ["Alex Sample", "Mera", "Kite", "KiteDeck", "Bridge"],
            edits: [.init(original: "Flow", replacement: "Flowww"), .init(original: "另一项", replacement: "Bridge")])
        #expect(dictionary.entries.isEmpty)
        learning.keep(final, in: dictionary)
        #expect(dictionary.entries.isEmpty)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == ["Flowww", "Alex Sample", "Mera"])
        #expect(dictionary.entries.allSatisfy { $0.source == .automatic })
        learning.keep("Bridge", in: dictionary)
        learning.undo(in: dictionary)
        #expect(dictionary.entries.isEmpty)
        try dictionary.learn(["Flowww"])
        learning.undo(in: dictionary)
        #expect(dictionary.entries.map(\.term) == ["Flowww"])
    }

    @Test func correctedNamesWithoutScreenEvidenceRespectLaterUserChoices() async throws {
        let dictionary = ProofreadingDictionary()
        let names = ["Kite Desk", "CloudPier", "Vale", "青岚", "MiraForge"]
        let learning = DictionaryLearning { _, hints, corrections in
            #expect(hints.isEmpty && corrections == ["青岚", "MiraForge"])
            return names
        }
        learning.stage(
            original: "凯特 和 云端，ValeLab、青蓝、米拉。",
            context: [], privateNames: [],
            edits: [
                .init(original: "凯特", replacement: "Kite Desk"), .init(original: "云端", replacement: "CloudPier"),
                .init(original: "青蓝", replacement: "青岚"), .init(original: "米拉", replacement: "MiraForge"),
            ])
        try dictionary.save(.init(term: "KiteDeck", alias: "Kite Desk", enabled: false))
        try dictionary.save(.init(term: "星湾", alias: "青兰", enabled: true))
        let removed = ProofreadingDictionary.Entry(term: "CloudPier", enabled: true)
        try dictionary.save(removed)
        try dictionary.remove(removed.id)
        learning.keep("Kite Desk 和 CloudPier，ValeLab、青岚、MiraForge。", in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == ["MiraForge", "星湾", "KiteDeck"])
        learning.undo(in: dictionary)
        #expect(dictionary.entries.map(\.term) == ["星湾", "KiteDeck"])
        #expect(dictionary.allowedTemporaryHints(["CloudPier", "MiraForge"]) == ["MiraForge"])
    }

    @Test func learnsWholeRetainedNamesOnceIncludingPreviouslyCorrectAndRepeatedNames() async {
        let names = ["青岚", "Mira Chen", "Kite", "Fly", "Mera", "Pip"]
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("A collected name in the final text does not require classification.")
            return nil
        }
        let dictionary = ProofreadingDictionary()
        let text = "青岚负责，给 Mira Chen 看。KiteDeck、Flyer、MeraLab、Mera、Mera 和别的项目。"
        learning.stage(original: text, context: names, privateNames: names, edits: [])
        learning.keep(text, in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == ["青岚", "Mira Chen", "Mera"])
        learning.keep("Kite、Fly 和 Pip", in: dictionary)
        #expect(dictionary.entries.map(\.term) == ["青岚", "Mira Chen", "Mera"])
        #expect(!AstraDictationReview.matchesWholeSpan("Mera", in: "Mera、Mera"))
    }

    @Test func shortNamesKeepTheirBoundariesAndShareUndoWithCorrectedNames() async {
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning { _, _, changes in
            #expect(changes == ["Orchid Bay"])
            return ["Orchid Bay"]
        }
        let draft = "请Lu看看 Lunar 和 Orchard Bay 的更新。"
        learning.stage(
            original: draft, context: ["Lu", "ar", "Other"],
            privateNames: ["Lu", "ar", "Other"],
            edits: [.init(original: "Orchard Bay", replacement: "Orchid Bay")])
        learning.keep("请Lu看看 Lunar 和 Orchid Bay 的更新。", in: dictionary)
        await learning.work?.value
        #expect(Set(dictionary.entries.map(\.term)) == ["Lu", "Orchid Bay"])
        learning.undo(in: dictionary)
        #expect(dictionary.entries.isEmpty)
    }

    @Test func directlyLearnsOnlyRetainedVisibleNamesAndRespectsExclusions() async throws {
        let dictionary = ProofreadingDictionary()
        let removed = ProofreadingDictionary.Entry(term: "BlueDesk", enabled: true)
        try dictionary.save(removed)
        try dictionary.remove(removed.id)
        try dictionary.save(.init(term: "CloudPier", enabled: false))
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("A retained correction already collected on screen needs no second decision.")
            return nil
        }
        learning.stage(
            original: "林晓、Mira Chen、BlueDesk、CloudPier、Other。",
            context: ["@Lin Xiao 和 @Mira Chen", "BlueDesk、CloudPier、Unused"],
            privateNames: ["Lin Xiao", "Mira Chen", "Lin Xiao", "BlueDesk", "CloudPier", "Other", "Unused"],
            edits: [.init(original: "林晓", replacement: "Lin Xiao")])
        learning.keep("Lin Xiao、Mira Chen、BlueDesk、CloudPier、Other。", in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == ["Lin Xiao", "Mira Chen", "CloudPier"])
        learning.undo(in: dictionary)
        #expect(dictionary.entries.map(\.term) == ["CloudPier"])
        #expect(dictionary.entries.first?.enabled == false)
    }

    @Test func aCombinedCorrectionCannotReintroduceUnmarkedScreenText() async {
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning { _, hints, corrections in
            #expect(hints.isEmpty && corrections == ["Mera 的节日设计模板和 SkyDock"])
            #expect(dictionary.entries.map(\.term) == ["Mera"])
            return ["Mera", "节日设计模板", "SkyDock"]
        }
        learning.stage(
            original: "米拉的节日涉及模板和思凯。",
            context: ["@Mera 发布了节日设计模板"], privateNames: ["Mera"],
            edits: [.init(original: "米拉的节日涉及模板和思凯", replacement: "Mera 的节日设计模板和 SkyDock")])
        learning.keep("Mera 的节日设计模板和 SkyDock。", in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == ["SkyDock", "Mera"])
        learning.undo(in: dictionary)
        #expect(dictionary.entries.isEmpty)
    }

    @Test(arguments: ["undo", "failed", "completed"])
    func directAndClassifiedNamesShareOneUndo(_ outcome: String) async {
        let dictionary = ProofreadingDictionary()
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let learning = DictionaryLearning { _, hints, corrections in
            #expect(hints.isEmpty && corrections == ["MIRA、Willow", "导出"])
            started.continuation.yield()
            for await _ in gate.stream { break }
            return outcome == "failed" ? nil : ["Mira", "MIRA", "Willow"]
        }
        learning.stage(
            original: "米拉、米拉和维洛倒出。",
            context: ["@Mira"], privateNames: ["Mira"],
            edits: [
                .init(original: "米拉", replacement: "Mira"),
                .init(original: "米拉和维洛", replacement: "MIRA、Willow"),
                .init(original: "倒出", replacement: "导出"),
            ])
        learning.keep("Mira、MIRA、Willow导出。", in: dictionary) { started.continuation.finish() }
        let pending = learning.work
        for await _ in started.stream { break }
        #expect(dictionary.entries.map(\.term) == ["Mira"])
        if outcome == "undo" { learning.undo(in: dictionary) }
        gate.continuation.finish()
        await pending?.value
        if outcome != "undo" {
            #expect(dictionary.entries.map(\.term) == (outcome == "failed" ? ["Mira"] : ["Willow", "Mira"]))
            learning.undo(in: dictionary)
        }
        #expect(dictionary.entries.isEmpty)
    }

    @Test(arguments: ["undo", "revoke", "disconnect", "continue"])
    func aLateClassificationCannotRestoreRevokedOrUndoneEntries(_ outcome: String) async {
        @MainActor final class State {
            var enabled = true
            var cancelled = false
            var finished = false
        }
        let state = State()
        let dictionary = ProofreadingDictionary()
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let learning = DictionaryLearning(
            enabled: { state.enabled }, cancel: { state.cancelled = true },
            classify: { _, _, _ in
                started.continuation.yield()
                for await _ in gate.stream { break }
                // Even a request that returns an answer after cancellation cannot write to disk.
                return ["Mera"]
            })
        learning.stage(
            original: "Mira", context: [], privateNames: [], edits: [.init(original: "Mira", replacement: "Mera")])
        learning.keep("Mera", in: dictionary) {
            state.finished = true
            started.continuation.finish()
        }
        #expect(!state.finished && dictionary.entries.isEmpty)
        for await _ in started.stream { break }
        let pending = learning.work
        #expect(pending != nil && !state.finished)
        switch outcome {
        case "undo": learning.undo(in: dictionary)
        case "revoke": state.enabled = false
        case "disconnect": learning.cancel()
        default:
            let next = DictionaryLearning { _, _, _ in ["Omar"] }
            next.stage(original: "Omar", context: ["Omar"], privateNames: ["Omar"], edits: [])
            next.keep("Omar", in: dictionary)
            await next.work?.value
            #expect(dictionary.entries.map(\.term) == ["Omar"])
        }
        gate.continuation.finish()
        await pending?.value
        #expect(state.cancelled == (outcome == "undo" || outcome == "disconnect"))
        #expect(state.finished && learning.work == nil)
        let expected = outcome == "continue" ? ["Mera", "Omar"] : []
        #expect(dictionary.entries.map(\.term) == expected)
    }

    @Test func noRetainedEvidenceOrEarlyCancellationCannotStartARequest() async {
        let dictionary = ProofreadingDictionary()
        for undo in [false, true] {
            let learning = DictionaryLearning { _, _, _ in
                Issue.record("No classifier request should be sent.")
                return []
            }
            learning.stage(
                original: "Mira", context: ["Mera"], privateNames: ["Mera"],
                edits: [.init(original: "Mira", replacement: "Mera")])
            learning.keep(undo ? "Mera" : "Mira", in: dictionary)
            if undo { learning.undo(in: dictionary) }
            await learning.work?.value
            #expect(dictionary.entries.isEmpty)
        }
    }

    @Test func contextFollowsProofreadingAndStopsWhenRevoked() async throws {
        let name = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        AppPreferences.applyProofreadingDefaults(in: prefs)
        let enabled: @MainActor () -> Bool = { AppPreferences.proofreadingEnabled(in: prefs) }
        let active = TemporaryDictionary(
            enabled: enabled,
            read: {
                .init(lines: ["Mashreq"], frontmost: { true }, isCurrent: { true })
            })
        await active.work?.value
        active.seal()
        await active.verification?.value
        #expect(active.lines() == ["Mashreq"])
        AppPreferences.setProofreading(false, in: prefs)
        #expect(active.lines().isEmpty)
        let inactive = TemporaryDictionary(
            enabled: enabled,
            read: {
                Issue.record("An inactive dictionary must not inspect the editor.")
                return nil
            })
        #expect(inactive.work == nil)
    }

    @Test func readsDuringCaptureAndValidatesBeforeUse() async {
        @MainActor final class State {
            var frontmost = true
            var permitted = true
        }
        let state = State()
        let dictionary = TemporaryDictionary(
            enabled: { state.permitted },
            read: {
                .init(lines: ["Mashreq"], frontmost: { state.frontmost }, isCurrent: { true })
            })
        await dictionary.work?.value
        #expect(dictionary.lines().isEmpty)
        dictionary.seal()
        await dictionary.verification?.value
        #expect(dictionary.lines() == ["Mashreq"])
        state.frontmost = false
        #expect(dictionary.lines().isEmpty)
        state.frontmost = true
        state.permitted = false
        #expect(dictionary.lines().isEmpty)
        dictionary.cancel()
        state.permitted = true
        #expect(dictionary.lines().isEmpty)
    }

    @Test func ignoresLateReadsAndDifferentEditorsEvenWithinTheSameApp() async {
        let late = TemporaryDictionary(
            enabled: { true },
            read: {
                .init(lines: ["Mashreq"], frontmost: { true }, isCurrent: { true })
            })
        let pending = late.work
        late.seal()
        await pending?.value
        #expect(late.lines().isEmpty)
        let stale = TemporaryDictionary(
            enabled: { true },
            read: {
                .init(lines: ["Mashreq"], frontmost: { true }, isCurrent: { false })
            })
        await stale.work?.value
        stale.seal()
        await stale.verification?.value
        #expect(stale.lines().isEmpty)
    }

    @Test func localRowsStayBoundToOneReadWithoutConsultingTheDictionary() async {
        final class State {
            var reads = 0
            var checks = 0
        }
        let state = State()
        let line = "OpenHoot Preview is ready."
        let context = TemporaryDictionary(
            enabled: { true },
            read: {
                state.reads += 1
                return .init(
                    lines: [line], frontmost: { true },
                    isCurrent: {
                        state.checks += 1
                        return true
                    })
            })
        await context.work?.value
        #expect(context.lines().isEmpty)
        context.seal()
        await context.verification?.value
        #expect(context.lines() == [line])
        #expect(state.reads == 1 && state.checks == 2)
    }

    @Test func aFocusChangeAtReleaseInvalidatesAnOtherwiseReadyReading() async {
        final class State { var current = true }
        let state = State()
        let context = TemporaryDictionary(
            enabled: { true },
            read: {
                .init(lines: ["OpenHoot Preview"], frontmost: { true }, isCurrent: { state.current })
            })
        await context.work?.value
        state.current = false
        context.seal()
        await context.verification?.value
        state.current = true
        #expect(context.lines().isEmpty)
    }

    @Test func verifiedNamesPrecedeManualAndLearnedSpellingsWithinOneLocalBudget() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "BlueDock", alias: "Blue Doc", enabled: true))
        try dictionary.save(.init(term: "RiverBay", enabled: true))
        try dictionary.save(.init(term: "Disabled", enabled: false))
        try dictionary.save(.init(term: "<|invalid", enabled: true))
        try dictionary.learn(["Aster", "Vireo"])
        let words = dictionary.localVocabulary(["Blue Dock", "blue dock", "Disabled", "Screen"])
        #expect(words.context == ["Blue Dock", "Screen"])
        #expect(words.saved == ["RiverBay", "Aster", "Vireo"])
        let many = dictionary.localVocabulary((1...19).map { "Screen\($0)" })
        #expect(many.context.count == 19)
        #expect(many.saved == ["RiverBay"])
        #expect(dictionary.localVocabulary(["Screen"], includeSaved: false).saved.isEmpty)
        let empty = dictionary.localVocabulary([])
        #expect(empty.saved == ["RiverBay", "BlueDock", "Aster", "Vireo"])
    }

    @Test(arguments: [true, false])
    func missingScreenTextRequiresAnIndependentFocusCheck(_ same: Bool) async {
        let context = TemporaryDictionary(enabled: { true }, verifyEditor: { same }, read: { nil })
        await context.work?.value
        var delivered: [[String]?] = []
        context.seal(hasSaved: true) { delivered.append($0) }
        await context.verification?.value
        #expect(delivered.count == 1)
        #expect(delivered.first == .some(same ? [] : nil))
        #expect(context.lines().isEmpty)
    }

    @Test(arguments: [true, false])
    func offlineDecoderGetsOnlyEnabledNamesForTheSameEditor(_ current: Bool) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Name", alias: "Alias", enabled: true))
        try dictionary.save(.init(term: "Excluded", enabled: false))
        let terms = await withCheckedContinuation { continuation in
            dictionary.verifyLocalTarget(check: { current }) { continuation.resume(returning: $0) }
        }
        #expect(terms == (current ? ["Name"] : []))
    }

    @Test func offlineFocusTimeoutStillStopsCaptureExactlyOnce() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Name", enabled: true))
        let terms = await withCheckedContinuation { continuation in
            dictionary.verifyLocalTarget(
                check: {
                    do { try await Task.sleep(for: .seconds(1)) } catch {}
                    return true
                }, deliver: { continuation.resume(returning: $0) })
        }
        #expect(terms.isEmpty)
    }

    @Test func cancelledVerificationCannotReleaseLocalNames() async {
        let barrier = AsyncStream<Void>.makeStream()
        defer { barrier.continuation.finish() }
        let context = TemporaryDictionary(
            enabled: { true },
            verifyEditor: {
                for await _ in barrier.stream { break }
                return true
            }, read: { nil })
        var delivered: [[String]?] = []
        context.seal(hasSaved: true) { delivered.append($0) }
        let task = context.verification
        context.cancel()
        barrier.continuation.finish()
        await task?.value
        #expect(delivered.count == 1)
        #expect(delivered.first == .some(nil))
    }

    @Test func excludesDisabledEntriesAndAliases() throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", alias: "Kite Desk", enabled: false))
        let hints = ["KiteDeck", "Kite Deck", "Kitedesk Studio", "KiteDeck Studio", "Mashreq"]
        #expect(dictionary.allowedTemporaryHints(hints) == ["Mashreq"])
    }

    @Test(arguments: ["ready", "failed", "moved", "revoked", "released", "cancelled"])
    func firstFramePreparesOnceWhileTheLocalReadIsPending(_ outcome: String) async {
        @MainActor final class State {
            var calls = [String]()
            var enabled = true
        }
        let state = State()
        let frame = DictationContextReader.WindowFrame()
        let reading = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let lines = ["BlueDock notes"]
        let context = TemporaryDictionary(
            enabled: { state.enabled }, frame: frame,
            prepareExtraction: { state.calls.append("prepare") },
            cancelExtraction: { state.calls.append("cancel") },
            extract: { body in
                #expect(body == lines)
                state.calls.append("extract")
                return ["BlueDock"]
            },
            read: {
                frame.captured = true
                reading.continuation.finish()
                for await _ in resume.stream {}
                guard outcome != "failed" else { return nil }
                return .init(lines: lines, frontmost: { true }, isCurrent: { outcome != "moved" })
            })
        let work = context.work
        for await _ in reading.stream {}
        #expect(state.calls.isEmpty)
        context.recordingStarted()
        context.recordingStarted()
        #expect(state.calls == ["prepare"] && context.extraction == nil)
        if outcome == "revoked" { state.enabled = false }
        if outcome == "cancelled" { context.cancel() }
        if outcome == "released" {
            context.seal()
            #expect(state.calls == ["prepare", "cancel"])
        }
        resume.continuation.finish()
        await work?.value
        await context.extraction?.value
        if outcome == "released" { #expect(await context.verifiedLines() == lines) }
        context.cancel()
        #expect(state.calls == ["prepare", outcome == "ready" ? "extract" : "cancel"])
    }

    @Test(arguments: ["release", "changed", "cancelSubmitted"])
    func pendingFocusCheckAndSubmittedExtractionHaveDifferentLifetimes(_ outcome: String) async {
        @MainActor final class State {
            var checks = 0
            var calls = [String]()
        }
        let state = State()
        let paused = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let context = TemporaryDictionary(
            enabled: { true },
            prepareExtraction: { state.calls.append("prepare") },
            cancelExtraction: { state.calls.append("cancel") },
            extract: { _ in
                state.calls.append("extract")
                paused.continuation.finish()
                for await _ in resume.stream {}
                return ["BlueDock"]
            },
            read: {
                .init(
                    lines: ["BlueDock"], frontmost: { true },
                    isCurrent: {
                        state.checks += 1
                        guard state.checks == 2, outcome != "cancelSubmitted" else { return true }
                        paused.continuation.finish()
                        for await _ in resume.stream {}
                        return outcome != "changed"
                    })
            })
        await context.work?.value
        #expect(state.calls.isEmpty)
        context.recordingStarted()
        let task = context.extraction
        for await _ in paused.stream {}
        if outcome == "release" {
            context.seal()
            #expect(state.calls == ["prepare", "cancel"])
        }
        if outcome == "cancelSubmitted" { context.cancel() }
        resume.continuation.finish()
        await task?.value
        await context.verification?.value
        #expect(context.candidates == nil)
        if outcome == "release" { #expect(context.lines() == ["BlueDock"]) }
        let expected = outcome == "cancelSubmitted" ? ["prepare", "extract", "cancel"] : ["prepare", "cancel"]
        #expect(state.calls == expected)
        context.cancel()
        #expect(state.calls == expected)
    }

    @Test(arguments: ["arrives", "failed", "deadline", "cancelled", "revoked", "expired"])
    func reviewWaitIsBoundedByTheOriginalPaste(_ outcome: String) async throws {
        let clock = ManualClock()
        let started = AsyncStream<Void>.makeStream()
        let reply = AsyncStream<Void>.makeStream()
        defer { reply.continuation.finish() }
        let context = TemporaryDictionary(
            enabled: { true },
            extract: { _ in
                started.continuation.finish()
                for await _ in reply.stream {}
                return outcome == "failed" ? nil : ["Lin Qiao"]
            },
            read: { .init(window: ["Lin Qiao"], permitted: { true }) })
        await context.work?.value
        context.recordingStarted()
        for await _ in started.stream {}
        context.seal()
        let paste = clock.now
        clock.advance(by: .milliseconds(outcome == "expired" ? 1_500 : 300))
        let waiter = Task { await context.waitForSubmittedExtraction(since: paste, using: clock) }
        if outcome != "expired" {
            try await eventually("pending hint deadline") { clock.sleeping == 1 }
            clock.advance(by: .milliseconds(781))
            #expect(clock.sleeping == 1)
            switch outcome {
            case "arrives", "failed": reply.continuation.finish()
            case "cancelled": waiter.cancel()
            case "revoked": context.cancel()
            default:
                clock.advance(by: .milliseconds(418))
                #expect(clock.sleeping == 1)
                clock.advance(by: .milliseconds(1))
            }
        }
        await waiter.value
        #expect(clock.sleeping == 0)
        #expect(context.candidates == (outcome == "arrives" ? ["Lin Qiao"] : nil))
        context.cancel()
    }

    @Test(arguments: ["ready", "moved", "paused", "cancelled", "stale"])
    func onlyCurrentEarlyNamesReachTheLocalDecoder(_ scenario: String) async throws {
        @MainActor final class State {
            var same = true
            var calls = [[String]]()
            var audio = [Data]()
        }
        let state = State()
        let trace = ContextTrace()
        let pause = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        defer {
            pause.continuation.finish()
            started.continuation.finish()
        }
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Excluded", enabled: false))
        try dictionary.save(.init(term: "NotOnScreen", enabled: true))
        let names = ["BlueDock", "Excluded", "RiverBay"]
        let context = TemporaryDictionary(
            enabled: { true }, trace: trace,
            cancelExtraction: { Issue.record("A submitted turn can finish after release.") },
            extract: { lines in
                #expect(lines == names)
                if scenario == "paused" {
                    started.continuation.yield(())
                    for await _ in pause.stream { break }
                }
                return names
            },
            read: { .init(lines: names, frontmost: { true }, isCurrent: { state.same }) })
        let review = AstraDictationReview(
            enabled: { true },
            prepare: {
                .init(
                    request: { audio, _, hints in
                        state.audio.append(audio)
                        #expect(hints.spellings == ["NotOnScreen", "BlueDock", "RiverBay"])
                        return .init(edits: [])
                    }, cancel: {},
                    luna: .init(
                        request: { _, _, lines, terms in
                            #expect(lines.isEmpty)
                            #expect(terms == ["NotOnScreen", "BlueDock", "RiverBay"])
                            return .init(review: true, terms: [])
                        }, cancel: {}, enabled: { true }))
            })
        review.begin(id: "a", deferPreparation: false, makeContext: { context })
        await context.work?.value
        #expect(context.extraction == nil)
        review.append(Data([0, 0]), id: "a")
        let extraction = try #require(context.extraction)
        if scenario == "paused" {
            for await _ in started.stream { break }
        } else {
            await extraction.value
        }
        if scenario == "moved" { state.same = false }
        let target = scenario == "stale" ? "b" : "a"
        review.seal(id: target, dictionary: dictionary, includeSaved: true) { context, saved in
            state.calls.append(context + saved)
        }
        if scenario == "cancelled" { review.cancel() }
        await context.verification?.value
        let expected =
            switch scenario {
            case "ready": ["BlueDock", "RiverBay", "NotOnScreen"]
            case "paused": ["NotOnScreen"]
            default: [String]()
            }
        #expect(state.calls == [expected])
        if scenario == "ready" || scenario == "paused" {
            review.stageDraft("draft", id: "a")
            let result = Task {
                await review.finish(
                    id: "a", text: "draft", risk: .init(score: 0.8, suspects: []),
                    transcript: "draft", dictionary: dictionary)
            }
            if scenario == "paused" {
                try await eventually("post-paste wait") { trace.timing.offsets()?["hintWaitStart"] != nil }
                #expect(state.audio.isEmpty)
                pause.continuation.finish()
            }
            let answer = await result.value
            #expect(answer.failure == nil)
            #expect(state.audio == [Data([0, 0])])
            #expect((trace.timing.offsets()?["hintWaitEnd"] != nil) == (scenario == "paused"))
        }
        review.cancel()
        #expect(state.calls.count == 1)
    }

    @Test(arguments: [false, true])
    func earlySpellingsCanGuideCorrectionsWithoutBeingLearned(_ refer: Bool) async {
        let terms = ["Mera", "Android", "节日设计模板"]
        let text = "Mera 更新了 Android 的节日设计模板。"
        let original = refer ? "米拉更新了 Android 的节日涉及模板。" : text
        let context = TemporaryDictionary(
            enabled: { true }, extract: { _ in terms },
            read: { .init(lines: terms, frontmost: { true }, isCurrent: { true }) })
        await context.work?.value
        context.recordingStarted()
        await context.extraction?.value
        context.seal()
        await context.verification?.value
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("The screen already supplied every correction, including the generic label.")
            return nil
        }
        let session = AstraDictationReview.Session(
            request: { _, _, hints in
                #expect(hints.spellings == terms)
                return .init(edits: [
                    .init(original: "米拉", replacement: "Mera"),
                    .init(original: "节日涉及模板", replacement: "节日设计模板"),
                ])
            }, cancel: {},
            luna: .init(
                request: { _, _, lines, spellings in
                    #expect(lines.isEmpty && spellings == terms)
                    return .init(review: refer, terms: terms, privateNames: ["Mera"])
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: original, raw: original, temporary: context, dictionary: dictionary,
            learning: learning, session: session, allowAudioFallback: false, enabled: { true })
        #expect(result.releasedByLuna == !refer)
        #expect(result.edits.count == (refer ? 2 : 0))
        learning.keep(text, in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == ["Mera"])
    }

    @Test func onlyExplicitIdeographSpaceBoundariesCanBeJoined() {
        let reply = DictationTranscript.AstraReview(edits: [.init(original: " 7 点", replacement: "栖点")])
        #expect(AstraDictationReview.validated(reply, in: "给 7 点加一个按钮。").edits.count == 1)
        #expect(AstraDictationReview.validated(reply, in: "X 7 点加一个按钮。").edits.isEmpty)
    }

    @Test func plainBodyCanBeClearedEvenIfAudioSuggestsAChange() async {
        let dictionary = ProofreadingDictionary()
        let body = ["明天见。"]
        var turns = 0
        let session = AstraDictationReview.Session(
            request: { _, draft, hints in
                #expect(draft == "好的。" && hints.spellings.isEmpty)
                return .init(edits: [.init(original: "好的", replacement: "好吧")])
            }, cancel: {},
            luna: .init(
                request: { raw, draft, lines, spellings in
                    #expect(raw == "嗯，好的。" && draft == "好的。")
                    #expect(lines == body && spellings.isEmpty)
                    turns += 1
                    return .init(review: false, terms: [])
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: "好的。", raw: "嗯，好的。", context: body,
            dictionary: dictionary, session: session, allowAudioFallback: false, enabled: { true })
        #expect(turns == 1 && result.releasedByLuna && result.edits.isEmpty && dictionary.entries.isEmpty)
    }

    @Test func timestampsAndMentionsReachOnlyLunaAndOnlyEligibleNamesAreLearned() async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", enabled: false))
        let removed = ProofreadingDictionary.Entry(term: "CloudPier", enabled: true)
        try dictionary.save(removed)
        try dictionary.remove(removed.id)
        let body = ["linwei 16:23", "Mera Dev 研发群请联系 @Helper，另有 KiteDeck 和 CloudPier。"]
        let names = ["linwei", "Mera Dev"]
        let draft = "请跟林伟说一下，Mera 的第一位开发群，KiteDeck 和 CloudPier。"
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("Both adopted corrections came from collected names.")
            return nil
        }
        let session = AstraDictationReview.Session(
            request: { _, text, hints in
                #expect(text == draft && hints.spellings.isEmpty)
                #expect(hints.dictionaryMatches.isEmpty)
                return .init(edits: [])
            }, cancel: {},
            luna: .init(
                request: { _, _, context, spellings in
                    #expect(context == body && spellings.isEmpty)
                    let candidates = names + ["KiteDeck", "CloudPier"]
                    return .init(
                        review: true, terms: candidates,
                        edits: [
                            .init(original: "林伟", replacement: names[0]),
                            .init(original: "Mera 的第一位", replacement: names[1]),
                        ], privateNames: candidates)
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: draft, raw: draft, context: body, dictionary: dictionary,
            learning: learning, session: session, allowAudioFallback: false, enabled: { true })
        #expect(result.edits.map(\.replacement) == names)
        #expect(dictionary.entries.map(\.term) == ["KiteDeck"])
        learning.keep("请跟 linwei 说一下，Mera Dev 开发群，KiteDeck 和 CloudPier。", in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.filter { $0.source == .automatic }.map(\.term) == names)
        #expect(dictionary.entries.first { $0.term == "KiteDeck" }?.enabled == false)
    }

    @Test func aConfidentListCanReachAudioWithThreeAlreadyExtractedProjectNames() async {
        let dictionary = ProofreadingDictionary()
        let names = ["Flowww", "Mera", "Bridge"]
        let input = [
            "Flowww", "进展更新。", "Mera（用户研究）", "Bridge（线下活动）", "工作记录", "界面优化",
            "使用邮箱验证码登录时，填满六位就会自动验证。 #277", "联络人", "今天的进展",
        ]
        let draft = "看一下《Flow Mira Bridge》这三个项目的进展。"
        let context = TemporaryDictionary(
            enabled: { true },
            extract: { lines in
                #expect(lines == input)
                return names
            }, read: { .init(lines: input, frontmost: { true }, isCurrent: { true }) })
        await context.work?.value
        context.recordingStarted()
        await context.extraction?.value
        context.seal()
        await context.verification?.value
        let learning = DictionaryLearning { _, hints, corrections in
            #expect(hints.isEmpty && corrections == [names.joined(separator: "、")])
            return names
        }
        let session = AstraDictationReview.Session(
            request: { _, text, hints in
                #expect(text == draft && hints.spellings == names)
                #expect(hints.dictionaryMatches.isEmpty)
                return .init(
                    edits: [.init(original: "《Flow Mira Bridge》", replacement: names.joined(separator: "、"))])
            }, cancel: {},
            luna: .init(
                request: { raw, text, body, spellings in
                    #expect(raw == text && text == draft && spellings == names)
                    #expect(body.isEmpty)
                    return .init(review: true, terms: names, privateNames: names)
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: draft, raw: draft, temporary: context, dictionary: dictionary,
            learning: learning, session: session, allowAudioFallback: false, enabled: { true })
        #expect(result.edits.map(\.replacement) == ["Flowww、Mera、Bridge"])
        #expect(dictionary.entries.isEmpty)
        learning.keep("看一下Flowww、Mera、Bridge这三个项目的进展。", in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == names)
    }

    @Test func reviewersCanCorrectSeparateChineseNamesEvenWhenBothDraftsAgree() async {
        let names = ["宋青岚", "沈知远"]
        let text = "明天请宋清蓝和沈志远确认。"
        let capture = TemporaryDictionary(
            enabled: { true },
            read: {
                .init(lines: ["宋青岚", "请沈知远明天确认。"], frontmost: { true }, isCurrent: { true })
            })
        await capture.work?.value
        capture.seal()
        await capture.verification?.value
        let dictionary = ProofreadingDictionary()
        let learning = DictionaryLearning { _, _, _ in
            Issue.record("Both names already have screen evidence.")
            return nil
        }
        #expect(capture.lines() == ["宋青岚", "请沈知远明天确认。"])
        let session = AstraDictationReview.Session(
            request: { _, _, hints in
                #expect(hints.spellings.isEmpty)
                return .init(edits: [.init(original: "沈志远", replacement: names[1])])
            }, cancel: {},
            luna: .init(
                request: { first, final, lines, spellings in
                    #expect(first == final && spellings.isEmpty)
                    #expect(lines == ["宋青岚", "请沈知远明天确认。"])
                    return .init(
                        review: true, terms: names, edits: [.init(original: "宋清蓝", replacement: names[0])],
                        privateNames: names)
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: text, raw: text, context: capture.lines(),
            dictionary: dictionary, learning: learning, session: session, allowAudioFallback: false, enabled: { true })
        #expect(!result.releasedByLuna)
        #expect(result.edits.map(\.replacement) == names)
        #expect(dictionary.entries.isEmpty)
        learning.keep("明天请宋青岚和沈知远确认。", in: dictionary)
        await learning.work?.value
        #expect(dictionary.entries.map(\.term) == names)
    }

    @Test(arguments: [true, false])
    func jointCheckGetsAllEnabledTermsAndVerifiedBody(_ release: Bool) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "Mashreq", alias: "Mass Rec", enabled: true))
        try dictionary.save(.init(term: "Unrelated", enabled: true))
        try dictionary.learn(["Orbit"])
        let context = ["请 Zoë 联系我。", "这里还有其他内容。"]
        var checks = 0
        let session = AstraDictationReview.Session(
            request: { _, text, hints in
                #expect(text == "Mass Rec")
                #expect(hints.spellings.sorted() == ["Mashreq", "Orbit", "Unrelated"])
                #expect(hints.dictionaryMatches.isEmpty)
                return .init(edits: [.init(original: "Mass Rec", replacement: "Mashreq")])
            }, cancel: {},
            luna: .init(
                request: { raw, draft, lines, spellings in
                    #expect(raw == "Mass Rec" && draft == raw)
                    #expect(lines == context && spellings.sorted() == ["Mashreq", "Orbit", "Unrelated"])
                    checks += 1
                    return .init(review: !release, terms: ["Mashreq", "Zoë", "Unverified"])
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: draft, raw: draft, context: context, dictionary: dictionary,
            session: session, allowAudioFallback: true, enabled: { true })
        #expect(checks == 1 && result.releasedByLuna == release)
        #expect(result.edits.map(\.replacement) == (release ? [] : ["Mashreq"]))
    }

    @Test(arguments: ["active", "disabled", "deleted"])
    func bothReviewersRecheckSavedAndExtractedNamesBeforeSubmission(_ change: String) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.save(.init(term: "KiteDeck", enabled: true))
        try dictionary.learn(["Luna"])
        let names = ["KiteDeck", "Luna"]
        let text = "在KiteDeck里检查Luna。"
        let context = TemporaryDictionary(
            enabled: { true }, extract: { _ in names },
            read: { .init(lines: names, frontmost: { true }, isCurrent: { true }) })
        await context.work?.value
        context.recordingStarted()
        await context.extraction?.value
        context.seal()
        await context.verification?.value
        #expect(context.candidates == names)
        for var entry in dictionary.entries {
            if change == "deleted" {
                try dictionary.remove(entry.id)
            } else if change == "disabled" {
                entry.enabled = false
                try dictionary.save(entry)
            }
        }
        let expected = change == "active" ? names : []
        var calls = [String]()
        let session = AstraDictationReview.Session(
            request: { _, _, hints in
                calls.append("audio")
                #expect(hints.spellings.sorted() == expected)
                #expect(hints.dictionaryMatches.sorted() == expected)
                #expect(hints.nearby.isEmpty)
                return .init(edits: [])
            }, cancel: {},
            luna: .init(
                request: { _, _, lines, spellings in
                    calls.append("text")
                    #expect(lines.isEmpty && spellings.sorted() == expected)
                    return .init(review: true, terms: expected)
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: text, raw: text, temporary: context, dictionary: dictionary,
            session: session, allowAudioFallback: false, enabled: { true })
        #expect(result.failure == nil && calls.sorted() == ["audio", "text"])
    }

    @Test(arguments: ["refer", "clear", "deleted", "disabled", "unselected", "unavailable"])
    func bothReviewersReceiveAnUnmatchedLearnedNameBeyondTheLocalLimit(_ scenario: String) async throws {
        let dictionary = ProofreadingDictionary()
        try dictionary.learn(["AeroDock"])
        let entry = try #require(dictionary.entries.first)
        for index in 1...24 {
            try dictionary.save(.init(term: "Name\(index)", alias: "Alias\(index)", enabled: true))
        }
        try dictionary.save(.init(term: "Hidden", enabled: false))
        let text = "帮我看一下艾罗多克的进展。"
        var calls = 0
        let session = AstraDictationReview.Session(
            request: { _, _, hints in
                #expect(hints.spellings == (1...24).reversed().map { "Name\($0)" } + [entry.term])
                return .init(edits: [.init(original: "艾罗多克", replacement: "ArrowDoc")])
            }, cancel: {},
            luna: .init(
                request: { _, _, lines, spellings in
                    calls += 1
                    #expect(lines.isEmpty)
                    #expect(spellings == (1...24).reversed().map { "Name\($0)" } + [entry.term])
                    do {
                        if scenario == "deleted" { try dictionary.remove(entry.id) }
                        if scenario == "disabled" {
                            var changed = entry
                            changed.enabled = false
                            try dictionary.save(changed)
                        }
                    } catch {
                        Issue.record(error)
                    }
                    if scenario == "unavailable" { return nil }
                    if scenario == "unselected" { return .init(review: true, terms: []) }
                    return .init(
                        review: scenario != "clear", terms: [entry.term],
                        edits: [.init(original: "艾罗多克", replacement: entry.term)])
                }, cancel: {}, enabled: { true }))
        let result = await AstraDictationReview.review(
            audio: Data([0, 0]), text: text, raw: text, dictionary: dictionary, session: session,
            allowAudioFallback: true, enabled: { true })
        #expect(calls == 1)
        let expected = scenario == "refer" || scenario == "clear" ? entry.term : "ArrowDoc"
        #expect(result.edits.map(\.replacement) == [expected])
    }
}
