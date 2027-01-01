import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct AudioDraftSegmentsTests {
    @Test func tailsNeverQueueBehindTwoUnfinishedPrefixes() async throws {
        let segments = AudioDraftSegments()
        let audio = Data([0, 1, 2, 3, 4, 5, 6, 7])
        let raw = "一。二。三。四。"
        let (gate, tailStarted) = AsyncStream<Void>.makeStream()
        let (events, started) = AsyncStream<Void>.makeStream()
        var requests = [AudioDraftSegments.Request]()
        let generate: AudioDraftSegments.Generate = { request in
            requests.append(request)
            if request.final {
                #expect(request.previous == "一。二。")
                #expect(request.raw == "三。四。")
                #expect(request.pcm == Data([4, 5, 6, 7]))
                #expect(request.terms == ["KiteDeck"])
                tailStarted.finish()
                return .init(text: "3。4。")
            }
            started.yield(())
            for await _ in gate {}
            return .init(text: request.raw == "一。" ? "1。" : "2。")
        }
        // The first two are in flight. The third checkpoint must be included in the tail.
        for (index, text) in ["一。", "一。二。", "一。二。三。"].enumerated() {
            segments.stage(
                .init(text: text, endSample: index + 1), audio: audio, terms: ["Kit"],
                enabled: { true }, generate: generate)
        }
        var iterator = events.makeAsyncIterator()
        for _ in 0..<2 { _ = await iterator.next() }
        #expect(segments.hasParts)
        #expect(requests.count == 2 && requests.allSatisfy { $0.terms == ["Kit"] })
        #expect(requests.first { $0.raw == "一。" }?.pcm == Data([0, 1]))
        #expect(requests.first { $0.raw == "二。" }?.pcm == Data([2, 3]))
        segments.seal()
        await segments.finish(audio: audio, raw: raw, terms: ["KiteDeck"], enabled: { true }, generate: generate)
        #expect(requests.count == 3)
        let draft = try #require(segments.snapshot(raw: raw))
        #expect(draft.complete && draft.text == "1。2。3。4。")
    }

    @Test func revisedBoundaryReplaysOnlyFromLastMatchingSample() async throws {
        let segments = AudioDraftSegments()
        let audio = Data([0, 1, 2, 3, 4, 5])
        let raw = "约个时间。看一下新版。"
        var tails = [Data]()
        let generate: AudioDraftSegments.Generate = { request in
            if request.final {
                tails.append(request.pcm)
                #expect(request.raw == "看一下新版。")
                #expect(request.rawEnd == "约个时间。")
                return .init(text: "\n2. 看新版。")
            }
            return .init(text: request.raw == "约个时间。" ? "1. 约时间。" : "不应出现。")
        }
        for (text, sample) in [("约个时间。", 1), ("约个时间。约个地点。", 2)] {
            segments.stage(
                .init(text: text, endSample: sample), audio: audio, terms: [], enabled: { true }, generate: generate)
        }
        segments.seal()
        for _ in 0..<2 {
            await segments.finish(audio: audio, raw: raw, terms: [], enabled: { true }, generate: generate)
        }
        #expect(tails == [Data([2, 3, 4, 5])])
        let draft = try #require(segments.snapshot(raw: raw))
        #expect(draft.complete && draft.text == "1. 约时间。\n2. 看新版。")
        #expect(segments.snapshot(raw: "无关") == nil)
    }

    @Test func numberedItemsStayTogetherAndProseKeepsBlankLinesAcrossCuts() async throws {
        let segments = AudioDraftSegments()
        let audio = Data([0, 1, 2, 3, 4, 5])
        let first = "上线前有两件事。第一，测登录。"
        let second = "第二，测支付。"
        let prefix = first + "\n\n" + second
        let raw = prefix + "明天再看结果。"
        let generate: AudioDraftSegments.Generate = { request in
            if request.raw == first { return .init(text: "上线前有两件事。\n\n1. 测登录。") }
            let reply =
                request.final
                ? #"{"text":"\n\n明天再看结果。","revisions":[]}"#
                : #"{"text":"\n2. 测支付。","revisions":[]}"#
            return try? AudioDraftOutput.parse(reply, previous: request.previous)
        }
        for (index, text) in [first, prefix].enumerated() {
            segments.stage(
                .init(text: text, endSample: index + 1), audio: audio, terms: [], enabled: { true }, generate: generate)
        }
        segments.seal()
        await segments.finish(audio: audio, raw: raw, terms: [], enabled: { true }, generate: generate)
        let draft = try #require(segments.snapshot(raw: raw))
        #expect(draft.complete)
        #expect(draft.text == "上线前有两件事。\n\n1. 测登录。\n2. 测支付。\n\n明天再看结果。")
    }

    @Test(arguments: [true, false])
    func failedPartPreservesItsOwnASR(_ tailFailed: Bool) async throws {
        let segments = AudioDraftSegments()
        let raw = "look at kit deck"
        let audio = Data([1, 2, 3, 4])
        let generate: AudioDraftSegments.Generate = { request in
            if request.final == tailFailed { return nil }
            return .init(text: request.final ? "KiteDeck." : "Look at")
        }
        segments.stage(
            .init(text: "look at", endSample: 1), audio: audio, terms: [], enabled: { true }, generate: generate)
        segments.seal()
        await segments.finish(audio: audio, raw: raw, terms: [], enabled: { true }, generate: generate)
        let draft = try #require(segments.snapshot(raw: raw))
        #expect(!draft.complete)
        #expect(draft.text == (tailFailed ? "Look at kit deck" : "look at KiteDeck."))
    }

    @Test func invalidCheckpointsAndSealedCaptureDoNotStartWork() async {
        let segments = AudioDraftSegments()
        let audio = Data([1, 2])
        let generate: AudioDraftSegments.Generate = { _ in
            Issue.record("Unexpected segment request")
            return nil
        }
        for sample in [Int.min, -1, 0, 2, Int.max] {
            segments.stage(
                .init(text: "test", endSample: sample), audio: audio, terms: [], enabled: { true }, generate: generate)
        }
        segments.stage(
            .init(text: "test", endSample: 1), audio: audio, terms: [], enabled: { false }, generate: generate)
        segments.seal()
        segments.stage(
            .init(text: "test", endSample: 1), audio: audio, terms: [], enabled: { true }, generate: generate)
        #expect(!segments.hasParts)
        segments.cancel()
        await segments.finish(audio: audio, raw: "test", terms: [], enabled: { true }, generate: generate)
        #expect(segments.snapshot(raw: "test") == nil)
    }

    @Test func finalCheckpointMatchingEntireASRDoesNotResendAudio() async throws {
        let segments = AudioDraftSegments()
        let audio = Data([1, 2, 3, 4])
        var calls = 0
        let generate: AudioDraftSegments.Generate = { request in
            calls += 1
            #expect(!request.final)
            return .init(text: "Test.")
        }
        for _ in 0..<2 {
            segments.stage(
                .init(text: "test", endSample: 1), audio: audio, terms: [], enabled: { true }, generate: generate)
        }
        segments.seal()
        await segments.finish(audio: audio, raw: "test", terms: [], enabled: { true }, generate: generate)
        #expect(calls == 1)
        #expect(segments.snapshot(raw: "test")?.text == "Test.")
    }

    @Test func cancellingFinalReviewStopsBothTurns() async {
        let segments = AudioDraftSegments()
        let audio = Data([1, 2, 3, 4])
        let (events, started) = AsyncStream<Void>.makeStream()
        var cancelled = 0
        let generate: AudioDraftSegments.Generate = { _ in
            started.yield(())
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                cancelled += 1
            }
            return .init(text: "cancelled")
        }
        segments.stage(
            .init(text: "A", endSample: 1), audio: audio, terms: [], enabled: { true }, generate: generate)
        segments.seal()
        let task = Task {
            await segments.finish(audio: audio, raw: "A B", terms: [], enabled: { true }, generate: generate)
        }
        var iterator = events.makeAsyncIterator()
        for _ in 0..<2 { _ = await iterator.next() }
        task.cancel()
        await task.value
        #expect(cancelled == 2)
        #expect(segments.snapshot(raw: "A B") == nil)
    }
    @Test func correctionsCanSpanInterveningDetailsAndAHanToLatinJoin() async throws {
        let segments = AudioDraftSegments()
        let audio = Data([0, 1, 2, 3, 4, 5])
        let first = "嗯，如果通过了，周二上线，用的那个。"
        let second = "Kit。"
        let raw = first + second + "上线改周四吧，还有风险吗？"
        let (events, finished) = AsyncStream<Void>.makeStream()
        var iterator = events.makeAsyncIterator()
        let generate: AudioDraftSegments.Generate = { request in
            defer { finished.yield(()) }
            if request.raw == first { return .init(text: "如果通过，周二上线，使用") }
            if request.raw == second { return .init(text: "Kit。") }
            #expect(request.previous == "如果通过，周二上线，使用 Kit。")
            #expect(request.pcm == Data([4, 5]))
            return .init(text: "还有风险吗？", revisions: [.init(before: "周二上线", after: "周四上线")])
        }
        for (index, prefix) in [first, first + second].enumerated() {
            segments.stage(
                .init(text: prefix, endSample: index + 1), audio: audio,
                terms: [], enabled: { true }, generate: generate)
            _ = await iterator.next()
        }
        segments.seal()
        await segments.finish(audio: audio, raw: raw, terms: [], enabled: { true }, generate: generate)
        let result = try #require(segments.snapshot(raw: raw))
        #expect(result.complete && result.text == "如果通过，周四上线，使用 Kit。还有风险吗？")
    }

    @Test(arguments: [true, false])
    func aLatePrefixCanAlreadyContainTheCorrection(_ sameEnding: Bool) async throws {
        let audio = Data([1, 2, 3, 4])
        let segments = AudioDraftSegments()
        let (tailStarted, resume) = AsyncStream<Void>.makeStream()
        let generate: AudioDraftSegments.Generate = { request in
            if request.final {
                resume.finish()
                #expect(request.previous == "测试版二。")
                return .init(text: "有 3 项。", revisions: [.init(before: "测试版二。", after: "测试版 2")])
            }
            for await _ in tailStarted {}
            return .init(text: sameEnding ? "测试版 2" : "测试版 2.1")
        }
        segments.stage(
            .init(text: "测试版二。", endSample: 1), audio: audio,
            terms: [], enabled: { true }, generate: generate)
        let raw = "测试版二。有三项。"
        segments.seal()
        await segments.finish(audio: audio, raw: raw, terms: [], enabled: { true }, generate: generate)
        let result = try #require(segments.snapshot(raw: raw))
        #expect(result.text == (sameEnding ? "测试版 2 有 3 项。" : "测试版 2.1 有三项。"))
        #expect(result.complete == sameEnding)
    }

    @Test func aLatePrefixCannotDisambiguateARepeatedQuote() {
        let previous = "周二开会，周二"
        let edits = [AudioDraftOutput.Revision(before: "周二", after: "周四")]
        #expect(AudioDraftSegments.revise("星期二开会，周二", previous: previous, with: edits) == nil)
    }

    @Test func clippingContextInsideAWordPreservesEditsElsewhereInThePrefix() async throws {
        let segments = AudioDraftSegments()
        let audio = Data([1, 2, 3, 4])
        // The 4096-character suffix would start with "port" inside "report".
        let prefix = "report " + String(repeating: "a", count: 4075) + " Ship on Friday."
        let raw = prefix + " Actually, Monday."
        let generate: AudioDraftSegments.Generate = { request in
            if !request.final { return .init(text: prefix) }
            #expect(request.previous.count <= 4096)
            #expect(!request.previous.hasPrefix("port"))
            return .init(text: "", revisions: [.init(before: "Friday", after: "Monday")])
        }
        segments.stage(
            .init(text: prefix, endSample: 1), audio: audio, terms: [], enabled: { true }, generate: generate)
        segments.seal()
        await segments.finish(audio: audio, raw: raw, terms: [], enabled: { true }, generate: generate)
        let result = try #require(segments.snapshot(raw: raw))
        #expect(result.complete)
        #expect(result.text == prefix.replacingOccurrences(of: "Friday", with: "Monday"))
    }

    @Test func aLatePrefixCannotRebaseAQuoteInsideAnotherToken() {
        let numbers = [AudioDraftOutput.Revision(before: "5.", after: "6.")]
        for draft in ["Ship 15.", "Ship 15", "Ship 16.", "Ship 1.5.", "Ship 1.6.", "Ship 1,5.", "Ship 1,6."] {
            #expect(AudioDraftSegments.revise(draft, previous: "Ship 5.", with: numbers) == nil)
        }
        #expect(AudioDraftSegments.revise("Ship 15.", previous: "5.", with: numbers) == nil)
        #expect(!AudioDraftOutput.hasWholeSuffix(".5.", in: "Ship 1.5."))
        #expect(!AudioDraftOutput.hasWholeSuffix("500", in: "1,500"))
        #expect(AudioDraftSegments.revise("Send 5.", previous: "Ship 5.", with: numbers) == "Send 6.")
        #expect(AudioDraftSegments.revise("发货。5.", previous: "Ship 5.", with: numbers) == "发货。6.")
        let words = [AudioDraftOutput.Revision(before: "Kit", after: "Tools")]
        #expect(AudioDraftSegments.revise("Use MapKit", previous: "Use Kit", with: words) == nil)
        #expect(AudioDraftSegments.revise("Use MyTools", previous: "Use Kit", with: words) == nil)
        #expect(AudioDraftSegments.revise("试试Kit", previous: "Use Kit", with: words) == "试试Tools")
    }

    @Test func continuationCanFinishAnIdentifierAfterAPendingPrefixDropsItsStop() {
        let edits = [AudioDraftOutput.Revision(before: "测试版 X。", after: "测试版 X2。")]
        let previous = "快百分之十。测试版 X。"
        #expect(
            AudioDraftSegments.revise("快 10%。测试版 X", previous: previous, with: edits) == "快 10%。测试版 X2。")
        #expect(AudioDraftSegments.revise("快 10%。测试版 X3", previous: previous, with: edits) == nil)
        #expect(AudioDraftSegments.revise("快 10%。测试版 X？", previous: previous, with: edits) == nil)
    }

    @Test func aNumericGroupIsNotAnIndependentSuffixOnEitherSideOfItsSeparator() {
        let edits = [AudioDraftOutput.Revision(before: "500.", after: "600.")]
        for separator in ["\u{202F}", "\u{00A0}", "\u{2009}", " ", "’", "'"] {
            let draft = "Ship 1" + separator + "500."
            #expect(AudioDraftSegments.revise(draft, previous: "Ship 500.", with: edits) == nil)
            #expect(!AudioDraftOutput.hasWholeSuffix(separator + "500.", in: draft))
            #expect(!AudioDraftOutput.hasWholeSuffix("600.", in: "Ship 1" + separator + "600."))
        }
        #expect(AudioDraftSegments.revise("Send 500.", previous: "Ship 500.", with: edits) == "Send 600.")
        #expect(AudioDraftOutput.hasWholeSuffix(" 500.", in: "Send 500."))
        #expect(AudioDraftOutput.hasWholeSuffix("500.", in: "Day 1\n500."))
    }

    @Test func adjacentTurnsCanFinishTheSameParagraphWithoutDuplicatingIt() {
        let original = "前文。罗技正在调。"
        let edits = [AudioDraftOutput.Revision(before: "罗技正在调。", after: "\n\nLogitech 正在调整。")]
        let expected = "前文。\n\nLogitech 正在调整。"
        for ending in ["调", "调。", "调整。"] {
            let draft = "前文。\n\nLogitech 正在" + ending
            #expect(AudioDraftSegments.revise(draft, previous: original, with: edits) == expected)
        }
        #expect(AudioDraftSegments.revise("前文。\n\nLogitech 已经调整。", previous: original, with: edits) == nil)
        let number = [AudioDraftOutput.Revision(before: "Ship five.", after: "Ship 1.56.")]
        for ending in ["Ship 1.", "Ship 1.5."] {
            #expect(AudioDraftSegments.revise("Intro\n" + ending, previous: "Ship five.", with: number) == nil)
        }
    }

    @Test func resolvingRevisionsIsAtomicAndDoesNotChainReplacements() {
        let text = "周三审核，周四上线。"
        let edits = [AudioDraftOutput.Revision(before: "v2", after: "v3")]
        #expect(AudioDraftSegments.revise("Use v2.1", previous: "Use v2", with: edits) == nil)
        #expect(
            AudioDraftSegments.revise(
                "提升了 10%。测试版 X。", previous: "提升了百分之十。测试版 X。",
                with: [.init(before: "测试版 X。", after: "测试版 X2")]) == "提升了 10%。测试版 X2")
        #expect(AudioDraftSegments.revise("Keep v2. Use v2", previous: "Use v2", with: edits) == "Keep v2. Use v3")
        #expect(AudioDraftSegments.revise("Use v3", previous: "Use v2", with: edits) == "Use v3")
        #expect(AudioDraftSegments.revise("Use v3.1", previous: "Use v2", with: edits) == nil)
        #expect(AudioDraftSegments.revise("Use v3", previous: "Use v2.1", with: edits) == nil)
        #expect(
            AudioDraftSegments.revise(
                text, previous: text, with: [.init(before: "周三", after: "周四"), .init(before: "周四", after: "周五")])
                == "周四审核，周五上线。")
        #expect(AudioDraftSegments.revise(text, previous: text, with: [.init(before: "周", after: "星期")]) == nil)
        #expect(
            AudioDraftSegments.revise(
                text, previous: text, with: [.init(before: "审核", after: "评估"), .init(before: "周三审核，", after: "")])
                == nil)
        #expect(AudioDraftSegments.revise(text, previous: text, with: [.init(before: "周四上线。", after: "")]) == "周三审核，")
    }

}
