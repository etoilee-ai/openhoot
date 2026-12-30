import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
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

    @MainActor
    private func emitReply(_ mic: TestMicrophone) async throws {
        for _ in 0..<100 where !mic.started { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(mic.started)
        let quiet = Data(count: Wire.frameBytes)
        for frame in Array(repeating: quiet, count: 4) + [Data(repeating: 16, count: Wire.frameBytes)]
            + Array(repeating: quiet, count: 8)
        {
            mic.emit(frame)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor
    func testConfirmationPausesDuringCaptureAndRejectsStaleReplies() async throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        let listener = SpokenReplyListener(microphone: input)
        defer { listener.begin(nil, context: nil) }
        var clips: [UUID] = []
        var starts: [UUID] = []
        var stopped: [UUID] = []
        var decided: [ReviewSpeechDecision] = []
        listener.send = {
            switch $0 {
            case .reviewSpeechStart(let id, let capturing, let card):
                XCTAssertFalse(capturing)
                XCTAssertEqual(card, self.confirmation)
                starts.append(id)
            case .reviewSpeechClip(let id, let pcm):
                XCTAssertEqual(pcm.count, 10 * Wire.frameBytes)
                clips.append(id)
            case .reviewSpeechStop(let id): stopped.append(id)
            default: break
            }
        }
        listener.onDecision = { decision, _, _ in decided.append(decision) }
        listener.connected = true
        listener.input = .idle
        listener.begin(.confirmation(UUID()), context: confirmation)
        try await emitReply(mic)
        let previous = try XCTUnwrap(clips.first)

        // Dictation and spoken tasks take exclusive ownership. An existing clip or a delayed
        // recognition result must not authorize anything after this switch.
        let capture = input.capture()
        listener.input = .capture
        XCTAssertEqual(listener.state, .paused)
        XCTAssertEqual(stopped, [previous])
        var captured = 0
        try capture.listen(
            meter: LevelMeter(), onFrame: { _ in captured += 1 },
            onFailure: { _ in XCTFail("Unexpected capture failure") })
        try await emitReply(mic)
        XCTAssertEqual(captured, 13)
        XCTAssertEqual(starts, [previous])
        XCTAssertEqual(clips, [previous])
        listener.result("确认", session: previous)
        listener.decided("确认", .confirm, session: previous)
        XCTAssertTrue(decided.isEmpty)
        capture.stop()

        listener.input = .idle
        try await emitReply(mic)
        let current = try XCTUnwrap(clips.last)
        XCTAssertNotEqual(current, previous)
        XCTAssertEqual(starts, [previous, current])
        listener.result("好的发吧。", session: current)
        listener.decided("好的发吧。", .confirm, session: previous)
        XCTAssertEqual(listener.state, .judging("好的发吧。"))
        XCTAssertTrue(decided.isEmpty)
        listener.decided("好的发吧。", .confirm, session: current)
        XCTAssertEqual(listener.state, .heard("好的发吧。"))
        XCTAssertEqual(decided, [.confirm])
        XCTAssertFalse(mic.started)
        listener.begin(nil, context: nil)
        listener.decided("好的发吧。", .confirm, session: current)
        XCTAssertEqual(decided, [.confirm])
    }

    @MainActor
    func testMeetingDiscardsAPendingDecisionAndReleasesTheMicrophone() async throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        let listener = SpokenReplyListener(microphone: input)
        var clip: UUID?
        listener.send = { if case .reviewSpeechClip(let id, _) = $0 { clip = id } }
        listener.onDecision = { _, _, _ in XCTFail("Starting a meeting must not submit a reply") }
        listener.connected = true
        listener.input = .idle
        listener.begin(.confirmation(UUID()), context: confirmation)
        try await emitReply(mic)
        let previous = try XCTUnwrap(clip)
        listener.result("Maybe", session: previous)
        XCTAssertEqual(listener.state, .judging("Maybe"))
        listener.suspendForMeeting()
        XCTAssertEqual(listener.input, .unavailable)
        let meeting = try XCTUnwrap(input.meeting())
        listener.decided("Maybe", .answer, session: previous)
        meeting.stop()
        listener.input = .idle
        XCTAssertEqual(listener.state, .ended)
        XCTAssertFalse(mic.started)
    }

    @MainActor
    func testEveryNewCardWaitsForAnIndependentCaptureToEnd() async throws {
        let mic = TestMicrophone()
        let listener = SpokenReplyListener(microphone: AudioInputCoordinator(mic))
        var messages: [AppMessage] = []
        listener.send = { messages.append($0) }
        listener.connected = true
        listener.input = .capture
        listener.begin(.confirmation(UUID()), context: confirmation)
        XCTAssertEqual(listener.state, .paused)
        listener.begin(.question(.init(taskID: "a", revision: 2)), context: question)
        XCTAssertEqual(listener.state, .paused)
        XCTAssertTrue(messages.isEmpty)
        XCTAssertFalse(mic.started)
        listener.input = .idle
        XCTAssertEqual(ReplyListening(listener.state), .preparing)
        try await emitReply(mic)
        guard case .reviewSpeechStart(_, false, let card) = messages.first else {
            return XCTFail("Missing idle question review")
        }
        XCTAssertEqual(card, question)
        XCTAssertEqual(ReplyListening(listener.state), .transcribing)
        listener.begin(.question(.init(taskID: "b", revision: 1)), context: nil)
        XCTAssertFalse(mic.started)
        XCTAssertEqual(listener.state, .unavailable)
    }

    @MainActor
    func testIdleReplyTimeoutPassesTheTranscriptOnceWithoutApproval() async throws {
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
        listener.onDecision = { decision, text, _ in
            XCTAssertEqual(decision, .answer)
            decided.append(text)
        }
        listener.connected = true
        listener.input = .idle
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(condition())
        }
        listener.begin(.confirmation(UUID()), context: confirmation)
        try await emitReply(mic)
        let session = try XCTUnwrap(clips.last)
        let reply = "先别发，帮我修改一下。"
        listener.result(reply, session: session)
        XCTAssertFalse(mic.started, "Routing a final transcript needs no more audio")
        listener.decided("确认", .confirm, session: session)
        XCTAssertTrue(decided.isEmpty, "A decision for different words must not authorize this action")
        try await waitFor { listener.state == .heard(reply) }
        XCTAssertFalse(mic.started)
        XCTAssertEqual(stopped, [session])
        listener.decided(reply, .confirm, session: session)
        listener.listenAgain()
        XCTAssertEqual(decided, [reply])
        XCTAssertFalse(mic.started)
        listener.begin(nil, context: nil)
    }

    @MainActor
    func testStartingAnotherCapturePreservesAFinishedCardReplyWithoutApproval() async throws {
        let mic = TestMicrophone()
        let listener = SpokenReplyListener(microphone: AudioInputCoordinator(mic))
        listener.connected = true
        listener.input = .idle
        var session: UUID?
        var replies: [String] = []
        listener.send = { if case .reviewSpeechClip(let id, _) = $0 { session = id } }
        listener.onDecision = { decision, text, _ in
            XCTAssertEqual(decision, .answer)
            replies.append(text)
        }
        for stopFromCore in [true, false] {
            session = nil
            listener.begin(.confirmation(UUID()), context: confirmation)
            try await emitReply(mic)
            let id = try XCTUnwrap(session)
            listener.result("先等等", session: id)
            listener.result("确认", session: id)
            listener.decided("确认", .confirm, session: id)
            XCTAssertEqual(listener.state, .judging("先等等"))
            if stopFromCore { listener.result(nil, session: id) } else { listener.input = .capture }
            listener.decided("先等等", .confirm, session: id)
            XCTAssertEqual(listener.state, .heard("先等等"))
        }
        XCTAssertEqual(replies, ["先等等", "先等等"])
    }

    @MainActor
    func testClosingTheMicrophoneDropsTheReplyAndCanListenAgain() async throws {
        let mic = TestMicrophone()
        let listener = SpokenReplyListener(microphone: AudioInputCoordinator(mic))
        defer { listener.begin(nil, context: nil) }
        listener.connected = true
        listener.input = .idle
        var session: UUID?
        listener.send = { if case .reviewSpeechClip(let id, _) = $0 { session = id } }
        listener.onDecision = { _, _, _ in XCTFail("A closed microphone must not answer") }
        listener.begin(.confirmation(UUID()), context: confirmation)
        try await emitReply(mic)
        let id = try XCTUnwrap(session)
        listener.stopListening()
        XCTAssertEqual(listener.state, .ended)
        XCTAssertFalse(mic.started)
        listener.result("确认", session: id)
        XCTAssertEqual(listener.state, .ended)
        listener.input = .capture
        listener.input = .idle
        listener.connected = false
        listener.connected = true
        XCTAssertEqual(listener.state, .ended)
        listener.listenAgain()
        XCTAssertEqual(listener.state, .preparing)
        listener.input = .capture
        listener.stopListening()
        listener.input = .idle
        XCTAssertEqual(listener.state, .ended)
    }

    /// A clip with no recognized speech reopens the listening window without sending a reply.
    @MainActor
    func testAnIdleReplyStreamsItsAudioAndRestartsTheWindowAfterAnEmptyClip() async throws {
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
        await emit([voice, quiet, quiet, quiet])
        XCTAssertEqual(ReplyListening(listener.state), .preparing)
        XCTAssertTrue(audio.isEmpty)
        await emit([quiet])
        XCTAssertEqual(ReplyListening(listener.state), .listening)
        await emit([voice, voice])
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
        XCTAssertEqual(ReplyListening(listener.state), .transcribing)
        listener.partial("确认", tentative: "发", session: session)
        XCTAssertEqual(listener.state, .hearing("确认", tentative: "发"))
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
        listener.result("  ", session: session)
        XCTAssertEqual(ReplyListening(listener.state), .preparing)
        XCTAssertTrue(mic.started)
        await emit([quiet, quiet, quiet])
        XCTAssertEqual(ReplyListening(listener.state), .preparing)
        await emit([quiet])
        XCTAssertEqual(ReplyListening(listener.state), .listening)
        await fulfillment(of: [ended], timeout: 5)
        let stoppedAt = try XCTUnwrap(endedAt)
        XCTAssertGreaterThanOrEqual(stoppedAt, decidedAt + listenWindow)
        XCTAssertEqual(windowStates, [.preparing, .listening, .ended])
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
        var results: [LocalActionDecision?] = []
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
        XCTAssertEqual(results, [.approved], "The action goes ahead at once")
        XCTAssertEqual(queue.review?.id, shown)
        XCTAssertEqual(queue.answered, .init(decision: .approved, heard: "发吧"))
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
        XCTAssertEqual(results, [.approved, nil])
        XCTAssertNil(queue.answered, "A dismissed review does not stay")
    }

    @MainActor
    func testOnlyAnExplicitReplyAnswersTheReviewOnce() async throws {
        let queue = ConnectorActionQueue()
        queue.answeredDuration = .zero
        queue.setIslandVisible(true)
        for connector in [ConnectorID.official("computer-use"), .official("other")] {
            let call = Task { await queue.confirm(.init(title: "Review", detail: "private"), connector: connector) }
            for _ in 0..<100 where queue.review == nil { try await Task.sleep(for: .milliseconds(2)) }
            let id = try XCTUnwrap(queue.review?.id)
            queue.appeared(id)
            queue.handle(.answer, heard: " ", for: id)
            XCTAssertNil(queue.answered)
            queue.handle(.cancel, heard: "cancel", for: id)
            queue.handle(.confirm, heard: "too late", for: id)
            XCTAssertEqual(queue.answered, .init(decision: .declined(userReply: "cancel"), heard: "cancel"))
            let result = await call.value
            XCTAssertEqual(result, .declined(userReply: "cancel"))
            for _ in 0..<100 where queue.review != nil { try await Task.sleep(for: .milliseconds(2)) }
        }
    }

    @MainActor
    func testConfirmationReturnsFreeRepliesOnceWithoutDeclining() async throws {
        let queue = ConnectorActionQueue()
        let connector = ConnectorID.official("computer-use")
        queue.setIslandVisible(true)
        let call = Task { await queue.confirm(.init(title: "发送", detail: "给 A"), connector: connector) }
        defer { queue.dismiss() }
        for _ in 0..<100 where queue.review == nil { try await Task.sleep(for: .milliseconds(2)) }
        let id = try XCTUnwrap(queue.review?.id)
        queue.appeared(id)
        queue.collapse()
        queue.handle(.confirm, heard: "发吧", for: id)
        queue.expand()
        queue.handle(.confirm, heard: "发吧", for: UUID())
        queue.handle(.answer, heard: "  ", for: id)
        XCTAssertNil(queue.answered)
        let reply = "先给我看一下草稿，再决定发给谁。"
        queue.handle(.answer, heard: reply, for: id)
        queue.handle(.confirm, heard: "发吧", for: id)
        let answered = try XCTUnwrap(queue.answered)
        XCTAssertEqual(answered, .init(decision: .reply(reply), heard: reply))
        let decision = await call.value
        XCTAssertEqual(decision, .reply(reply))
        XCTAssertNil(queue.replyCard(for: id))
    }

    @MainActor
    func testConfirmationButtonsPreserveTheDecisionWithoutInventingSpeech() async throws {
        for approved in [true, false] {
            let queue = ConnectorActionQueue()
            let connector = ConnectorID.official("computer-use")
            let call = Task { await queue.confirm(.init(title: "发送", detail: "给 A"), connector: connector) }
            defer { queue.dismiss() }
            for _ in 0..<100 where queue.review == nil { try await Task.sleep(for: .milliseconds(2)) }
            let reply = try XCTUnwrap(queue.review?.content.reply)
            reply.click(approved: approved)
            reply.click(approved: !approved)
            let decision = await call.value
            XCTAssertEqual(decision, approved ? .approved : .declined(userReply: nil))
            XCTAssertEqual(queue.answered?.confirmed, approved)
            XCTAssertNil(queue.answered?.heard)
        }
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
