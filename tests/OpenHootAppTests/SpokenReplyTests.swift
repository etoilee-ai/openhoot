import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootInterface
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootViews

final class SpokenReplyTests: XCTestCase {
    private let confirmation = ReviewSpeechCard(kind: .confirmation, text: "发送邮件")
    private let question = ReviewSpeechCard(kind: .question, text: "发给谁？", freeAnswer: true)

    @MainActor
    func testClosingAnIdleCardAfterCaptureTakesOverCannotStopTheNewMicrophone() async throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        let listener = SpokenReplyListener(microphone: input)
        listener.connected = true
        listener.input = .idle
        listener.begin(.confirmation(UUID()), context: confirmation)
        for _ in 0..<100 where !mic.started { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(mic.started)
        let capture = input.capture()
        var frames: [Data] = []
        try capture.listen(
            meter: LevelMeter(), onFrame: { frames.append($0.bytes) },
            onFailure: { _ in XCTFail("Unexpected capture failure") })
        listener.begin(nil, context: nil)
        XCTAssertEqual(mic.starts, 2)
        XCTAssertEqual(mic.stops, 1)
        mic.emit(Data([42]))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(frames, [Data([42])])
        capture.stop()
        XCTAssertEqual(mic.stops, 2)
    }

    /// The core says what it heard, then what the model made of it; only a decision for the card
    /// on show reaches it (owner 2026-12-04).
    @MainActor
    func testConfirmationSwitchesFromLiveSonioxToAnIdleClipAndRejectsLateReplies() async throws {
        let mic = TestMicrophone()
        let listener = SpokenReplyListener(microphone: AudioInputCoordinator(mic))
        var messages: [AppMessage] = []
        var decided: [String] = []
        listener.send = { messages.append($0) }
        listener.onDecision = { decision, text, card in
            decided.append("\(card) \(text) \(decision)")
        }
        listener.connected = true
        listener.input = .capture
        let draft = ReplyCard.confirmation(UUID())
        let before = AudioSampleBoundary.now
        listener.begin(draft, context: confirmation)
        let quiet = Data(count: Wire.frameBytes)
        for _ in 0..<4 { listener.captured(SampledAudioFrame(bytes: quiet, sampledAt: before, level: 0)) }
        XCTAssertTrue(messages.isEmpty)
        for _ in 0..<4 {
            listener.captured(SampledAudioFrame(bytes: quiet, sampledAt: AudioSampleBoundary.now, level: 0))
        }
        guard case .reviewSpeechStart(let live, true, let card) = messages.last else {
            return XCTFail("Missing live review")
        }
        XCTAssertEqual(card, confirmation)
        listener.result("好的发吧。", session: live)
        XCTAssertEqual(listener.state, .judging("好的发吧。"))
        XCTAssertTrue(decided.isEmpty)
        listener.decided("好的发吧。", .confirm, session: live)
        XCTAssertEqual(decided, ["\(draft) 好的发吧。 confirm"])
        XCTAssertEqual(listener.state, .heard("好的发吧。"))
        XCTAssertFalse(mic.started)

        listener.input = .idle
        for _ in 0..<100 where !mic.started { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(mic.started)
        listener.result("确认。", session: live)
        listener.decided("确认。", .confirm, session: live)
        XCTAssertEqual(decided.count, 1)
        for frame in Array(repeating: quiet, count: 4) + [Data(repeating: 16, count: Wire.frameBytes)]
            + Array(repeating: quiet, count: 8)
        {
            mic.emit(frame)
            try await Task.sleep(for: .milliseconds(2))
        }
        guard case .reviewSpeechClip(let clip, let pcm) = messages.last else { return XCTFail("Missing idle clip") }
        XCTAssertNotEqual(clip, live)
        XCTAssertEqual(pcm.count, 10 * Wire.frameBytes)
        listener.result("算了。", session: clip)
        listener.decided("算了。", .cancel, session: clip)
        XCTAssertEqual(decided, ["\(draft) 好的发吧。 confirm", "\(draft) 算了。 cancel"])
        listener.begin(nil, context: nil)
        listener.result("确认。", session: clip)
        listener.decided("确认。", .confirm, session: clip)
        XCTAssertEqual(decided.count, 2)
        XCTAssertFalse(mic.started)
    }

    /// A question leaves a spoken task's speech to the detector: it listens only between captures,
    /// and says it listens again once the capture ends. Nothing listens while OpenHoot reads aloud
    /// (owner 2026-12-04). A card the model has nothing to read about is not listened to.
    @MainActor
    func testAQuestionListensOnlyBetweenCaptures() async throws {
        let mic = TestMicrophone()
        let listener = SpokenReplyListener(microphone: AudioInputCoordinator(mic))
        var messages: [AppMessage] = []
        listener.send = { messages.append($0) }
        listener.connected = true
        listener.input = .capture
        listener.begin(.question(taskID: "a", revision: 2), context: question)
        let quiet = Data(count: Wire.frameBytes)
        for _ in 0..<8 {
            listener.captured(SampledAudioFrame(bytes: quiet, sampledAt: AudioSampleBoundary.now, level: 0))
        }
        XCTAssertTrue(messages.isEmpty)
        XCTAssertEqual(listener.state, .paused)
        listener.input = .idle
        for _ in 0..<100 where !mic.started { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(mic.started)
        XCTAssertEqual(listener.state, .preparing)
        for _ in 0..<100 where !mic.started { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(mic.started)
        listener.begin(.question(taskID: "b", revision: 1), context: nil)
        XCTAssertFalse(mic.started)
        XCTAssertEqual(listener.state, .unavailable)
        listener.begin(nil, context: nil)
        XCTAssertFalse(mic.started)
    }

    /// Only a clear reply decides the card. An unclear one is shown and OpenHoot keeps listening; one
    /// the model could not judge, or not in time, leaves the card to its buttons until the person
    /// asks to speak again (owner 2026-12-04).
    @MainActor
    func testAnUnclearReplyKeepsListeningAndAnUnjudgedOneLeavesTheButtons() async throws {
        let mic = TestMicrophone()
        let listener = SpokenReplyListener(judgeTimeout: .milliseconds(100), microphone: AudioInputCoordinator(mic))
        var clips: [UUID] = []
        var stopped: [UUID] = []
        var decided: [String] = []
        listener.send = {
            switch $0 {
            case .reviewSpeechClip(let id, _): clips.append(id)
            case .reviewSpeechStop(let id): stopped.append(id)
            default: break
            }
        }
        listener.onDecision = { _, text, _ in decided.append(text) }
        listener.connected = true
        listener.input = .idle
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(condition())
        }
        let quiet = Data(count: Wire.frameBytes)
        func speak() async throws -> UUID {
            try await waitFor { mic.started }
            let prior = clips.count
            for frame in Array(repeating: quiet, count: 4) + [
                Data(repeating: 16, count: Wire.frameBytes)
            ] + Array(repeating: quiet, count: 8) {
                mic.emit(frame)
                try await Task.sleep(for: .milliseconds(2))
            }
            try await waitFor { clips.count > prior }
            return try XCTUnwrap(clips.last)
        }
        listener.begin(.confirmation(UUID()), context: confirmation)
        let first = try await speak()
        listener.result("等一下", session: first)
        listener.decided("等一下", .unclear, session: first)
        XCTAssertEqual(listener.state, .unclear("等一下"))
        XCTAssertTrue(mic.started)
        for _ in 0..<4 {
            mic.emit(quiet)
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(listener.state, .unclear("等一下"), "Shown until the next reply is heard")

        let second = try await speak()
        XCTAssertEqual(second, first, "Still the same listening session")
        listener.result("那个", session: second)
        try await waitFor { listener.state == .failed("那个") }
        XCTAssertFalse(mic.started)
        XCTAssertEqual(stopped, [first])
        listener.decided("那个", .confirm, session: second)
        XCTAssertTrue(decided.isEmpty, "A late decision is not acted on")

        listener.listenAgain()
        let third = try await speak()
        listener.result("确认", session: third)
        listener.decided("确认", .unavailable, session: third)
        XCTAssertEqual(listener.state, .failed("确认"))
        XCTAssertFalse(mic.started)
        XCTAssertTrue(decided.isEmpty)
        listener.begin(nil, context: nil)
    }

    /// Each utterance's audio goes to the core while it is spoken, so the card shows its words as
    /// they come; a reply the card did not act on leaves a whole listening window for the next
    /// (owner 2026-12-04).
    @MainActor
    func testAnIdleReplyStreamsItsAudioAndRestartsTheWindowAfterEachReply() async throws {
        let mic = TestMicrophone()
        let listenWindow = Duration.milliseconds(300)
        let listener = SpokenReplyListener(listenWindow: listenWindow, microphone: AudioInputCoordinator(mic))
        defer { listener.begin(nil, context: nil) }
        var audio: [(offset: Int, bytes: Int)] = []
        var clips: [(UUID, Int)] = []
        listener.send = {
            switch $0 {
            case .reviewSpeechAudio(_, let pcm, let offset): audio.append((offset, pcm.count))
            case .reviewSpeechClip(let id, let pcm): clips.append((id, pcm.count))
            default: break
            }
        }
        listener.connected = true
        listener.input = .idle
        let opened = ContinuousClock.now
        listener.begin(.confirmation(UUID()), context: confirmation)
        for _ in 0..<100 where !mic.started { try await Task.sleep(for: .milliseconds(5)) }
        let quiet = Data(count: Wire.frameBytes)
        let voice = Data(repeating: 16, count: Wire.frameBytes)
        func emit(_ frames: [Data]) async {
            for frame in frames { mic.emit(frame) }
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        await emit(Array(repeating: quiet, count: 4) + [voice, voice])
        XCTAssertEqual(audio.map(\.offset), [0, 2 * Wire.frameBytes])
        XCTAssertEqual(audio.map(\.bytes), [2 * Wire.frameBytes, Wire.frameBytes])
        guard case .listening = listener.state else { return XCTFail("Not listening") }
        listener.partial("确认", tentative: "发", session: UUID())
        XCTAssertEqual(listener.state, .listening, "Words of another session are not shown")
        await emit([quiet])
        XCTAssertEqual(audio.count, 3)
        await emit(Array(repeating: quiet, count: 7))
        let (session, bytes) = try XCTUnwrap(clips.first)
        XCTAssertEqual(bytes, audio.last.map { $0.offset + $0.bytes })
        listener.partial("确认", tentative: "发", session: session)
        XCTAssertEqual(listener.state, .hearing("确认", tentative: "发"))
        listener.result("确认发", session: session)
        XCTAssertEqual(listener.state, .judging("确认发"))
        try await Task.sleep(until: opened + listenWindow / 2)
        let ended = expectation(description: "Listening ends after the renewed window")
        var endedAt: ContinuousClock.Instant?
        var windowStates: [SpokenReplyState] = []
        listener.onState = { state in
            guard state != windowStates.last else { return }
            windowStates.append(state)
            guard state == .ended else { return }
            endedAt = .now
            ended.fulfill()
        }
        let decidedAt = ContinuousClock.now
        listener.decided("确认发", .unclear, session: session)
        XCTAssertEqual(listener.state, .unclear("确认发"))
        XCTAssertTrue(mic.started)
        await emit(Array(repeating: quiet, count: 4))
        await fulfillment(of: [ended], timeout: 5)
        let stoppedAt = try XCTUnwrap(endedAt)
        XCTAssertGreaterThanOrEqual(stoppedAt, decidedAt + listenWindow, "An unclear reply gets a full new window")
        XCTAssertEqual(
            windowStates, [.unclear("确认发"), .ended], "The unclear reply stays on the card until listening ends")
        XCTAssertFalse(mic.started)
    }

    /// An answered confirmation stays a moment, no longer listening, saying how it was answered;
    /// the next one waits for it, and the action goes ahead at once (owner 2026-12-04).
    @MainActor
    func testAnAnsweredConfirmationStaysAMomentBeforeTheNext() async throws {
        let queue = ConnectorActionQueue()
        queue.answeredDuration = .milliseconds(150)
        var visible: [UUID?] = []
        queue.onVisible = { visible.append($0) }
        queue.setIslandVisible(true)
        let connector = ConnectorID.official("computer-use")
        var decisions: [Bool] = []
        queue.onComputerUseDecision = { decisions.append($0) }
        var results: [Bool] = []
        let first = Task {
            results.append(
                await queue.confirm(.init(title: "发送", detail: "给 A"), connector: connector))
        }
        for _ in 0..<100 where queue.review == nil { try await Task.sleep(for: .milliseconds(2)) }
        let shown = try XCTUnwrap(queue.review?.id)
        queue.appeared(shown)
        XCTAssertEqual(visible, [shown])
        let second = Task {
            results.append(
                await queue.confirm(.init(title: "删除", detail: "给 B"), connector: connector))
        }
        try await Task.sleep(for: .milliseconds(10))
        queue.handle(.confirm, heard: "发吧", for: shown)
        await first.value
        XCTAssertEqual(results, [true], "The action goes ahead at once")
        XCTAssertEqual(queue.review?.id, shown)
        XCTAssertEqual(queue.answered, .init(confirmed: true, heard: "发吧"))
        XCTAssertEqual(visible, [shown, nil], "An answered card no longer listens")
        for _ in 0..<100 where queue.review?.id == shown {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(queue.answered)
        let next = try XCTUnwrap(queue.review?.id)
        XCTAssertNotEqual(next, shown)
        queue.appeared(next)
        queue.dismiss()
        await second.value
        XCTAssertEqual(results, [true, false])
        XCTAssertNil(queue.answered, "A dismissed review does not stay")
        XCTAssertEqual(decisions, [true], "Dismissing a queued action is not a user decision")
    }

    @MainActor
    func testOnlyExplicitComputerUseDecisionsReachTheSessionSummary() async throws {
        let queue = ConnectorActionQueue()
        queue.answeredDuration = .zero
        var decisions: [Bool] = []
        queue.onComputerUseDecision = { decisions.append($0) }
        queue.setIslandVisible(true)
        for connector in [ConnectorID.official("computer-use"), .official("other")] {
            let call = Task { await queue.confirm(.init(title: "Review", detail: "private"), connector: connector) }
            for _ in 0..<100 where queue.review == nil { try await Task.sleep(for: .milliseconds(2)) }
            let id = try XCTUnwrap(queue.review?.id)
            queue.appeared(id)
            queue.handle(.unclear, heard: "?", for: id)
            queue.handle(.cancel, heard: "cancel", for: id)
            queue.handle(.cancel, heard: "cancel", for: id)
            let result = await call.value
            XCTAssertFalse(result)
            for _ in 0..<100 where queue.review != nil { try await Task.sleep(for: .milliseconds(2)) }
        }
        XCTAssertEqual(decisions, [false])
    }

    func testAudioFromBeforeTheCardAndOverlongUtterancesAreDiscarded() {
        var utterance = ReplyUtterance()
        let old = Data([1])
        let quiet = Data([0])
        let command = Data([2])
        for _ in 0..<12 { XCTAssertNil(utterance.append(old, audible: true)) }
        for _ in 0..<4 { XCTAssertNil(utterance.append(quiet, audible: false)) }
        XCTAssertTrue(utterance.armed)
        XCTAssertNil(utterance.append(command, audible: true))
        for _ in 0..<7 { XCTAssertNil(utterance.append(quiet, audible: false)) }
        let complete = utterance.append(quiet, audible: false)
        XCTAssertEqual(complete, [quiet, command] + Array(repeating: quiet, count: 8))
        for _ in 0..<(ReplyUtterance.maximumFrames + 10) {
            XCTAssertNil(utterance.append(old, audible: true))
        }
        XCTAssertFalse(utterance.armed)
        for _ in 0..<8 { XCTAssertNil(utterance.append(quiet, audible: false)) }
        XCTAssertTrue(utterance.armed)
    }
}
