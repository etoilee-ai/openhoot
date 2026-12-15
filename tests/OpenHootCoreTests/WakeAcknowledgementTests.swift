import XCTest

@testable import OpenHootDomain

final class WakeAcknowledgementTests: XCTestCase {
    func testCallerSpeechKeepsTheWakeUpToItsLongestWaitAndNoLonger() throws {
        var wake = WakeAcknowledgement()
        XCTAssertTrue(
            wake.update([.init(speaker: "S1", text: "Hey Catch")], endpoint: false, now: 0))
        let original = try XCTUnwrap(wake.turn)
        let last = WakeAcknowledgement.longestWait - 1_000
        for time in stride(from: 1_000, through: last, by: 1_000) {
            XCTAssertFalse(
                wake.update(
                    [.init(speaker: "S1", text: "Hey Catch request \(time)")], endpoint: false,
                    now: time))
            XCTAssertFalse(wake.tick(now: time))
            let talking = SpeechToken(text: "还在说", isFinal: false, speaker: "S1")
            XCTAssertFalse(wake.finishedAtEndpoint(after: [talking]))
        }
        XCTAssertEqual(wake.turn, original)
        XCTAssertFalse(wake.tick(now: WakeAcknowledgement.longestWait))
        XCTAssertNil(wake.turn)
        XCTAssertFalse(
            wake.update(
                [.init(speaker: "S1", text: "Hey Catch request still continuing")], endpoint: false,
                now: WakeAcknowledgement.longestWait + 1_000))
        XCTAssertNil(wake.turn)
    }

    func testAnEndpointAtWhichTheCallerIsStillTalkingKeepsListening() {
        var wake = WakeAcknowledgement()
        let call = Speech(speaker: "S1", text: "Hey Catch，")
        XCTAssertTrue(wake.update([call], endpoint: false, now: 0))
        // The name alone is no request.
        XCTAssertFalse(wake.finishedAtEndpoint(after: []))
        let first = Speech(speaker: "S1", text: "Hey Catch，能不能把我上周的工作总结一下？")
        let more = Speech(speaker: "S1", text: "分别统计三款工具的工作量，")
        // The endpoint fell at a breath: the caller's next words are already being transcribed.
        wake.update([first, more], endpoint: true, now: 800)
        let next = SpeechToken(text: "分别统计", isFinal: false, speaker: "S1")
        XCTAssertFalse(wake.finishedAtEndpoint(after: [next]))
        // Their next endpoint, with nothing of theirs after it, finishes the request once.
        wake.update([first, more], endpoint: true, now: 1_800)
        XCTAssertTrue(wake.finishedAtEndpoint(after: []))
        XCTAssertFalse(wake.finishedAtEndpoint(after: []), "one judgement per request")
        XCTAssertTrue(wake.settled)
        XCTAssertFalse(wake.resumed)
        // Somebody else talking on, and their endpoints, are not the caller going on.
        let other = Speech(speaker: "S2", text: "好的，我也想看。")
        wake.update([first, more, other], endpoint: true, now: 2_500)
        XCTAssertFalse(wake.finishedAtEndpoint(after: []))
        XCTAssertTrue(wake.settled)
        // The caller goes on after the judged endpoint: the next endpoint judges it again.
        let last = Speech(speaker: "S1", text: "然后用 HTML 展示。")
        wake.update([first, more, other, last], endpoint: false, now: 3_000)
        XCTAssertTrue(wake.resumed)
        XCTAssertFalse(wake.settled)
        // Other people's words after an endpoint are not the caller still talking.
        XCTAssertTrue(
            wake.finishedAtEndpoint(after: [.init(text: "嗯，对", isFinal: false, speaker: "S2")]))
        XCTAssertFalse(wake.resumed)
    }

    func testAnUnlabelledCallOrRunCountsAsTheCaller() {
        // Without a label on the call, anybody's words may be the caller's.
        var unlabelled = WakeAcknowledgement()
        let call = Speech(text: "Hey Catch。")
        XCTAssertTrue(unlabelled.update([call], endpoint: true, now: 0))
        let request = Speech(speaker: "S2", text: "帮我查一下昨天的事件数。")
        unlabelled.update([call, request], endpoint: true, now: 1_000)
        let another = SpeechToken(text: "按", isFinal: false, speaker: "S3")
        XCTAssertFalse(unlabelled.finishedAtEndpoint(after: [another]))
        XCTAssertTrue(unlabelled.finishedAtEndpoint(after: []))

        // A run without a label is not proof that somebody else is talking.
        var labelled = WakeAcknowledgement()
        let named = Speech(speaker: "S1", text: "Hey Catch。")
        XCTAssertTrue(labelled.update([named], endpoint: true, now: 0))
        let unnamed = Speech(text: "帮我查一下昨天的事件数。")
        labelled.update([named, unnamed], endpoint: true, now: 1_000)
        XCTAssertFalse(labelled.finishedAtEndpoint(after: [.init(text: "按版本", isFinal: false)]))
        XCTAssertTrue(labelled.finishedAtEndpoint(after: []))
    }

    func testOthersTalkingNeitherEndsNorExtendsTheWake() {
        var wake = WakeAcknowledgement()
        let call = Speech(speaker: "S2", text: "Hey Catch.")
        XCTAssertTrue(wake.update([call], endpoint: true, now: 0))
        let id = wake.turn?.id
        // Somebody else answers at once, and the call itself is revised: neither ends the wait,
        // and neither is the caller asking for something.
        wake.update(
            [call, .init(speaker: "S1", text: "所以我们现在得到了输出的点是错的。")], endpoint: true,
            now: 1_000)
        wake.update([.init(speaker: "S2", text: "Hey coach.")], endpoint: true, now: 2_000)
        XCTAssertEqual(wake.turn?.id, id)
        XCTAssertFalse(wake.finishedAtEndpoint(after: []))
        wake.tick(now: WakeAcknowledgement.quietLimit - 1)
        XCTAssertEqual(wake.turn?.id, id)
        wake.tick(now: WakeAcknowledgement.quietLimit)
        XCTAssertNil(wake.turn)
    }

    func testAJudgementOfTheRequestHoldsTheWakeUntilItsAnswer() throws {
        var wake = WakeAcknowledgement()
        let speech = [Speech(speaker: "S1", text: "Hey Catch, write a note.")]
        XCTAssertTrue(wake.update(speech, endpoint: false, now: 0))
        let turn = try XCTUnwrap(wake.turn)
        XCTAssertTrue(wake.finishedAtEndpoint(after: []))
        wake.judging = true
        // The answer is slow; the caller says nothing more meanwhile.
        XCTAssertFalse(wake.tick(now: 6_000))
        XCTAssertEqual(wake.turn, turn)
        // An answer without a task: the quiet limit applies again.
        wake.judging = false
        wake.tick(now: 6_100)
        XCTAssertNil(wake.turn)

        // A request in flight that judged nothing of the caller's does not hold the wake.
        var unasked = WakeAcknowledgement()
        XCTAssertTrue(
            unasked.update([.init(speaker: "S1", text: "Hey Catch")], endpoint: false, now: 0))
        unasked.judging = true
        unasked.tick(now: WakeAcknowledgement.quietLimit)
        XCTAssertNil(unasked.turn)
    }

    func testARepeatedCallListensToTheLatestCaller() {
        var wake = WakeAcknowledgement()
        let first = Speech(speaker: "S1", text: "Hey Catch。")
        XCTAssertTrue(wake.update([first], endpoint: true, now: 0))
        let second = Speech(speaker: "S2", text: "嘿 Catch。")
        XCTAssertFalse(wake.update([first, second], endpoint: true, now: 500))
        // The first caller talking is no longer the request the wake waits for.
        let earlier = Speech(speaker: "S1", text: "我先说一下背景。")
        wake.update([first, second, earlier], endpoint: true, now: 1_000)
        XCTAssertFalse(wake.finishedAtEndpoint(after: []))
        let request = Speech(speaker: "S2", text: "帮我记一下今天的结论。")
        wake.update([first, second, earlier, request], endpoint: true, now: 3_000)
        XCTAssertTrue(wake.finishedAtEndpoint(after: []))
    }

    func testQuietAfterTheWakeOrAfterTheLastWordsEndsIt() {
        var silent = WakeAcknowledgement()
        let call = [Speech(text: "Hey Catch")]
        XCTAssertTrue(silent.update(call, endpoint: false, now: 0))
        // Unchanged provider frames are not speech.
        XCTAssertFalse(silent.update(call, endpoint: true, now: 2_000))
        silent.tick(now: WakeAcknowledgement.quietLimit - 1)
        XCTAssertNotNil(silent.turn)
        silent.tick(now: WakeAcknowledgement.quietLimit)
        XCTAssertNil(silent.turn)

        var spoken = WakeAcknowledgement()
        XCTAssertTrue(spoken.update(call, endpoint: false, now: 0))
        spoken.update([.init(text: "Hey Catch 帮我")], endpoint: false, now: 3_000)
        spoken.tick(now: 3_000 + WakeAcknowledgement.quietLimit - 1)
        XCTAssertNotNil(spoken.turn)
        spoken.tick(now: 3_000 + WakeAcknowledgement.quietLimit)
        XCTAssertNil(spoken.turn)
    }

    func testAnOpenHootTaskListensWithoutTheNameAndOnlyItsLongestWaitEndsIt() throws {
        var wake = WakeAcknowledgement()
        let id = wake.invoke(at: 0, now: 0)
        XCTAssertEqual(wake.turn?.id, id)
        // Anyone's words are the request; an endpoint after them asks about it.
        let request = [
            Speech(speaker: "S1", text: "帮我查一下"), Speech(speaker: "S2", text: "上周的活跃用户。"),
        ]
        XCTAssertFalse(wake.update(request, endpoint: true, now: 1_000), "No new acknowledgement")
        XCTAssertTrue(wake.finishedAtEndpoint(after: []))
        XCTAssertEqual(wake.turn?.id, id)
        // Unlike after a call, quiet does not end it (owner 2026-12-06): words that stop changing
        // are not silence, and a local model's words can lag the speaker by seconds.
        wake.tick(now: 1_000 + WakeAcknowledgement.quietLimit)
        XCTAssertEqual(wake.turn?.id, id)

        var silent = WakeAcknowledgement()
        _ = silent.invoke(at: 0, now: 0)
        silent.tick(now: WakeAcknowledgement.quietLimit)
        XCTAssertNotNil(silent.turn, "Nothing said yet: still listening")
        silent.tick(now: WakeAcknowledgement.longestWait)
        XCTAssertNil(silent.turn, "The longest wait still ends it")
        // A call after a spoken task ended is quiet-limited again.
        silent.update([Speech(text: "Hey Catch")], endpoint: true, now: 70_000)
        XCTAssertNotNil(silent.turn)
        silent.tick(now: 70_000 + WakeAcknowledgement.quietLimit)
        XCTAssertNil(silent.turn)
    }

    func testRepeatedCallsKeepTheSameIDAndRefreshTheQuietLimit() throws {
        var wake = WakeAcknowledgement()
        var speech = [Speech(speaker: "S1", text: "Hey Catch。")]
        XCTAssertTrue(wake.update(speech, endpoint: true, now: 0))
        let first = try XCTUnwrap(wake.turn)
        speech.append(.init(speaker: "S1", text: "嘿 Catch。"))
        XCTAssertFalse(wake.update(speech, endpoint: true, now: 200))
        let repeated = try XCTUnwrap(wake.turn)
        XCTAssertEqual(repeated.id, first.id)
        XCTAssertNotEqual(repeated, first)
        speech.append(.init(speaker: "S1", text: "Catch。"))
        XCTAssertFalse(wake.update(speech, endpoint: true, now: 400))
        XCTAssertEqual(wake.turn?.id, first.id)
        speech.append(.init(speaker: "S1", text: "嘿 Catch。"))
        XCTAssertFalse(wake.update(speech, endpoint: true, now: 3_000))
        XCTAssertEqual(wake.turn?.id, first.id)
        XCTAssertFalse(wake.tick(now: 3_000 + WakeAcknowledgement.quietLimit - 1))
        XCTAssertNotNil(wake.turn)
        XCTAssertFalse(wake.tick(now: 3_000 + WakeAcknowledgement.quietLimit))
        XCTAssertNil(wake.turn)
        speech.append(.init(speaker: "S1", text: "Hey Catch。"))
        XCTAssertTrue(wake.update(speech, endpoint: true, now: 7_100))
        XCTAssertNotEqual(wake.turn?.id, first.id)
    }

    func testPendingRepeatedNameCannotRestartListeningAfterTheLongestWait() {
        var wake = WakeAcknowledgement()
        let first = Speech(text: "Hey Catch。")
        XCTAssertTrue(wake.update([first], endpoint: true, now: 0))
        let longest = WakeAcknowledgement.longestWait
        let last = longest - 3_000
        for time in stride(from: 3_000, through: last, by: 3_000) {
            wake.update([first, Speech(text: "继续说 \(Int(time))。")], endpoint: true, now: time)
        }
        let repeated = [first, Speech(text: "继续说 \(Int(last))。"), Speech(text: "Catch")]
        XCTAssertFalse(wake.update(repeated, endpoint: false, now: longest - 100))
        XCTAssertNotNil(wake.turn)
        XCTAssertFalse(wake.tick(now: longest))
        XCTAssertNil(wake.turn)
        XCTAssertFalse(wake.tick(now: longest + 200))
        XCTAssertFalse(wake.update(repeated, endpoint: true, now: longest + 300))
        XCTAssertNil(wake.turn)
    }

    func testAnotherSpeakerJoinsTheLiveWaitAndACancelledWaitGetsANewAcknowledgement() {
        for cancelled in [false, true] {
            var wake = WakeAcknowledgement()
            let first = Speech(speaker: "S1", text: "Hey Catch。")
            XCTAssertTrue(wake.update([first], endpoint: true, now: 0))
            let id = wake.turn?.id
            if cancelled { wake.cancel() }
            let again = [first, Speech(speaker: "S2", text: "Hey Catch。")]
            XCTAssertEqual(wake.update(again, endpoint: true, now: 200), cancelled)
            XCTAssertEqual(wake.turn?.id == id, !cancelled)
        }
    }

    func testHesitationBeforeTheNameAndANameSplitAcrossRunsStillWake() {
        for text in [
            "呃， Hey Catch, 呃，是那个项目", "嗯嗯，嘿 Catch 帮我记一下", "uh, Hey Catch, check the build",
            "Hey, Catch, check the build",
        ] {
            var wake = WakeAcknowledgement()
            let speech = [Speech(speaker: "S1", text: text)]
            XCTAssertTrue(wake.update(speech, endpoint: false, now: 0), text)
        }
        // Speaker labels split the name: "嘿 Cat" from one label, "ch。" from another.
        var split = WakeAcknowledgement()
        let before = Speech(speaker: "S1", text: "嗯。")
        let half = Speech(speaker: "S3", text: "嘿 Cat")
        XCTAssertFalse(split.update([before, half], endpoint: false, now: 0))
        let rest = Speech(speaker: "S1", text: "ch。")
        XCTAssertTrue(split.update([before, half, rest], endpoint: true, now: 300))
        XCTAssertEqual(split.turn?.start, TaskLedger.words(before.text).count)
        for text in ["呃，我们用 Catch 吗", "啊 catch 住了", "嗯，他说 Hey Catch"] {
            var wake = WakeAcknowledgement()
            XCTAssertFalse(wake.update([.init(text: text)], endpoint: true, now: 0), text)
            XCTAssertFalse(wake.tick(now: 1_000), text)
        }
        // A finished sentence is never read together with the next run.
        var finished = WakeAcknowledgement()
        XCTAssertFalse(
            finished.update([.init(text: "嘿。"), .init(text: "Catch 住了")], endpoint: true, now: 0))
    }

    func testARevisionBeforeTheNameMovesTheWakeWithIt() throws {
        var wake = WakeAcknowledgement()
        let call = [Speech(speaker: "S1", text: "um um um, Hey Catch")]
        XCTAssertTrue(wake.update(call, endpoint: false, now: 0))
        let first = try XCTUnwrap(wake.turn)
        XCTAssertEqual(first.start, TaskLedger.words("um um um,").count)
        // The provisional hesitation is corrected to fewer words as the request follows.
        let revised = [Speech(speaker: "S1", text: "um, Hey Catch, help")]
        XCTAssertFalse(wake.update(revised, endpoint: true, now: 500))
        let moved = try XCTUnwrap(wake.turn)
        XCTAssertEqual(moved.id, first.id)
        XCTAssertEqual(moved.start, TaskLedger.words("um,").count)
        XCTAssertEqual(moved.end, moved.start + TaskLedger.words("Hey Catch").count)
    }

    func testChineseHeyTranscriptionAcknowledgesImmediatelyAndOnlyOnce() {
        for name in ["嘿 Catch", "嘿Catch", "嘿 catch"] {
            var wake = WakeAcknowledgement()
            XCTAssertTrue(wake.update([.init(speaker: "S1", text: name)], endpoint: false, now: 0), name)
            XCTAssertFalse(wake.tick(now: 300), name)
            XCTAssertFalse(wake.update([.init(speaker: "S1", text: name + "。")], endpoint: true, now: 500), name)
            XCTAssertNotNil(wake.turn, name)

            var command = WakeAcknowledgement()
            XCTAssertTrue(command.update([.init(text: name + " 帮我记一下")], endpoint: false, now: 0), name)
        }
        for text in ["嘿", "嘿 coach", "嘿 Catching", "他说嘿 Catch", "我在说嘿 Catch"] {
            var wake = WakeAcknowledgement()
            XCTAssertFalse(wake.update([.init(text: text)], endpoint: true, now: 0), text)
            XCTAssertFalse(wake.tick(now: 1_000), text)
        }
    }

    func testExplicitWakeIsImmediateAndFinalizationDoesNotRepeatIt() {
        var wake = WakeAcknowledgement()
        let speech = [Speech(speaker: "S1", text: "Hey Catch")]
        XCTAssertTrue(wake.update(speech, endpoint: false, now: 0))
        XCTAssertFalse(wake.update(speech, endpoint: true, now: 100))
        XCTAssertFalse(wake.update([.init(speaker: "S1", text: "Hey Catch, write a note.")], endpoint: true, now: 200))
        XCTAssertNotNil(wake.turn)
    }

    func testBareNameWaitsForStabilityOrEndpointAndRejectsOrdinaryUse() {
        var wake = WakeAcknowledgement()
        XCTAssertFalse(wake.update([.init(text: "Catch")], endpoint: false, now: 0))
        XCTAssertFalse(wake.tick(now: 299))
        XCTAssertTrue(wake.tick(now: 300))
        for text in ["catch a ball", "catching", "We use Catch", "cache", "Cash", "开始", "They said hey catch"] {
            var negative = WakeAcknowledgement()
            XCTAssertFalse(negative.update([.init(text: text)], endpoint: true, now: 0), text)
        }
        var endpoint = WakeAcknowledgement()
        XCTAssertTrue(endpoint.update([.init(text: "Catch")], endpoint: true, now: 0))
        var addressed = WakeAcknowledgement()
        XCTAssertTrue(addressed.update([.init(text: "Catch，帮我记一下")], endpoint: false, now: 0))
    }

    func testCorrectionCancelsACandidateButNotAnAcknowledgement() {
        var wake = WakeAcknowledgement()
        XCTAssertFalse(wake.update([.init(text: "Catch")], endpoint: false, now: 0))
        XCTAssertFalse(wake.update([.init(text: "catch a ball")], endpoint: false, now: 400))
        XCTAssertNil(wake.turn)
        XCTAssertTrue(wake.update([.init(text: "Hey Catch")], endpoint: false, now: 500))
        let id = wake.turn?.id
        wake.update([.init(text: "Hey coach")], endpoint: false, now: 600)
        XCTAssertEqual(wake.turn?.id, id)
        XCTAssertFalse(wake.update([.init(text: "Hey Catch")], endpoint: false, now: 700))
    }

    func testTimeoutAndCancelDoNotReplayOldWake() {
        for reason in ["timeout", "cancel"] {
            var wake = WakeAcknowledgement()
            let speech = [Speech(speaker: "S1", text: "Hey Catch.")]
            XCTAssertTrue(wake.update(speech, endpoint: true, now: 0))
            if reason == "cancel" {
                wake.cancel()
            } else {
                wake.tick(now: WakeAcknowledgement.quietLimit)
            }
            XCTAssertNil(wake.turn, reason)
            XCTAssertFalse(wake.update(speech, endpoint: true, now: 31_000), reason)
            XCTAssertTrue(
                wake.update(speech + [.init(text: "Hey Catch")], endpoint: false, now: 32_000),
                reason)
        }
    }

    func testRelisteningRestartsTheQuietLimitButNotTheLongestWait() throws {
        var wake = WakeAcknowledgement()
        let id = wake.invoke(at: 0, now: 0)
        let request = Speech(text: "帮我查一下上周的活跃用户。")
        wake.update([request], endpoint: true, now: 1_000)
        XCTAssertTrue(wake.finishedAtEndpoint(after: []))
        // A reconnect withdrew that judgement: the same words are judged again at the next
        // endpoint, and the caller has a fresh quiet limit.
        wake.relisten(now: 4_000)
        wake.update([request], endpoint: true, now: 4_500)
        XCTAssertTrue(wake.finishedAtEndpoint(after: []))
        XCTAssertFalse(wake.tick(now: 4_000 + WakeAcknowledgement.quietLimit - 1))
        XCTAssertEqual(wake.turn?.id, id)
        wake.relisten(now: WakeAcknowledgement.longestWait - 1)
        XCTAssertEqual(wake.turn?.id, id)
        XCTAssertFalse(wake.tick(now: WakeAcknowledgement.longestWait))
        XCTAssertNil(wake.turn, "Relistening never outlasts the longest wait")
        wake.relisten(now: WakeAcknowledgement.longestWait + 1)
        XCTAssertNil(wake.turn, "Nothing to relisten to once it ended")
    }
}
