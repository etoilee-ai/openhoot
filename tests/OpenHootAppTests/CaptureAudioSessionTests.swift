import AVFoundation
import OpenHootInterface
import Synchronization
import XCTest

@testable import OpenHootDesktop

final class CaptureAudioSessionTests: XCTestCase {
    @MainActor
    func testSkydiveUsesTwentyMillisecondsWithoutMixingRearmedListeners() async throws {
        let mic = TestMicrophone()
        let session = AudioInputCoordinator(mic).capture(frameDuration: .skydive)
        defer { session.stop() }
        try session.listen(
            meter: LevelMeter(), onFrame: { _ in XCTFail("Stale frame") },
            onFailure: { _ in XCTFail("Unexpected failure") })
        let boundary = try XCTUnwrap(mic.boundary)
        XCTAssertEqual(boundary.frameDuration, .skydive)
        var framer = PCMFramer(frameDuration: boundary.frameDuration)
        let old = boundary.start
        let oldFrames = framer.append(
            .init(bytes: Data(repeating: 0x11, count: 3520), level: 1, sampledAt: old, segmentStart: old))
        XCTAssertEqual(oldFrames.count, 5)
        for (i, frame) in oldFrames.enumerated() {
            XCTAssertEqual(frame.sampledAt, old + CMTime(value: Int64(i * 320), timescale: 16000))
            XCTAssertEqual(frame.bytes.count, 640)
            mic.emit(frame)
        }

        var received = [SampledAudioFrame]()
        try session.listen(
            meter: LevelMeter(), onFrame: { received.append($0) }, onFailure: { _ in XCTFail("Unexpected failure") })
        let fresh = boundary.start
        // A delayed tap can have already framed audio past the handoff timestamp.
        mic.emit(
            SampledAudioFrame(bytes: Data(repeating: 0x11, count: 640), sampledAt: fresh, level: 0, segmentStart: old))
        let half = Data(repeating: 0x22, count: 320)
        XCTAssertTrue(framer.append(.init(bytes: half, level: 1, sampledAt: fresh, segmentStart: fresh)).isEmpty)
        XCTAssertTrue(
            framer.append(.init(bytes: Data(repeating: 0x11, count: 640), level: 1, sampledAt: old, segmentStart: old))
                .isEmpty)
        let frames = framer.append(
            .init(bytes: half, level: 1, sampledAt: fresh + CMTime(value: 1, timescale: 100), segmentStart: fresh))
        for frame in frames { mic.emit(frame) }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(received.map(\.bytes), [Data(repeating: 0x22, count: 640)])
        XCTAssertEqual(received.first?.sampledAt, fresh)
        XCTAssertEqual(mic.starts, 1)
    }

    @MainActor
    func testOrdinaryCapturePracticeAndIdleRepliesKeepTheirHundredMillisecondFrames() throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        func check(_ session: CaptureAudioSession?) throws {
            let session = try XCTUnwrap(session)
            defer { session.stop() }
            try session.listen(meter: LevelMeter(), onFrame: { _ in }, onFailure: { _ in })
            let boundary = try XCTUnwrap(mic.boundary)
            XCTAssertEqual(boundary.frameDuration, .standard)
            XCTAssertEqual(boundary.frameDuration.bytes, 3200)
        }
        try check(input.capture())
        try check(input.practice())
        try check(input.idleReply())
    }

    @MainActor
    func testFailedStartReleasesItsClaimAndPreservesTheReasonAndText() throws {
        let failure = AudioSourceError(AudioInputError.disconnected, message: AppText("耳机已断开", "Headset unplugged"))
        let mic = TestMicrophone(firstStartFailure: failure)
        let input = AudioInputCoordinator(mic)
        let capture = input.capture()
        XCTAssertThrowsError(try capture.listen(meter: LevelMeter(), onFrame: { _ in }, onFailure: { _ in })) {
            XCTAssertEqual($0 as? AudioSourceError, failure)
        }
        XCTAssertFalse(capture.isCurrent)
        XCTAssertEqual(mic.stops, 1)
        let practice = try XCTUnwrap(input.practice())
        try practice.listen(meter: LevelMeter(), onFrame: { _ in }, onFailure: { _ in })
        capture.stop()
        XCTAssertTrue(mic.started)
        practice.stop()
    }

    @MainActor
    func testPracticeCanOnlyReleaseItsOwnMicrophoneReservation() async throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        for started in [false, true] {
            let practice = try XCTUnwrap(input.practice())
            XCTAssertNil(input.idleReply())
            func listenToPractice() throws {
                try practice.listen(
                    meter: LevelMeter(), onFrame: { _ in XCTFail("Stale practice frame") },
                    onFailure: { _ in XCTFail("Stale practice failure") })
            }
            if started {
                try listenToPractice()
                mic.emit(Data([1]))
                mic.fail(AudioSourceError(AudioInputError.silent))
            }
            let capture = input.capture()
            XCTAssertFalse(practice.isCurrent)
            XCTAssertNil(input.practice())
            XCTAssertNil(input.idleReply())
            let initialStarts = mic.starts
            let initialStops = mic.stops
            var frames: [Data] = []
            try capture.listen(
                meter: LevelMeter(), onFrame: { frames.append($0.bytes) },
                onFailure: { _ in XCTFail("Unexpected capture failure") })
            try listenToPractice()  // A permission answer can arrive after formal capture started.
            practice.stop()
            mic.emit(Data([2]))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            XCTAssertEqual(frames, [Data([2])])
            XCTAssertEqual(mic.starts, initialStarts + 1)
            XCTAssertEqual(mic.stops, initialStops)
            capture.stop()
            XCTAssertEqual(mic.stops, initialStops + 1)
        }
    }

    @MainActor
    func testHandoffDiscardsAPartialDictationFrameAtTheMicrophone() async throws {
        let mic = TestMicrophone()
        let session = AudioInputCoordinator(mic).capture()
        try session.listen(meter: LevelMeter(), onFrame: { _ in }, onFailure: { _ in })
        let boundary = try XCTUnwrap(mic.boundary)
        let converter = MicrophonePCMConverter(boundary: boundary)
        var framer = PCMFramer()
        func deliver(_ chunk: MicrophonePCMConverter.Chunk) {
            for frame in framer.append(chunk) { mic.emit(frame) }
        }
        let halfFrame = AVAudioFrameCount(Wire.frameBytes / 4)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: Wire.format, frameCapacity: halfFrame))
        buffer.frameLength = halfFrame
        let samples = try XCTUnwrap(buffer.int16ChannelData?[0])
        samples.update(repeating: 0x1111, count: Int(halfFrame))
        let dictationStart = boundary.start
        let oldHalf = try XCTUnwrap(try converter.convert(buffer, sampledAt: dictationStart))
        deliver(oldHalf)
        session.suspendFrames()
        var taskFrames: [Data] = []
        try session.listen(
            meter: LevelMeter(),
            onFrame: { frame in
                XCTAssertEqual(frame.sampledAt, boundary.start)
                taskFrames.append(frame.bytes)
            }, onFailure: { _ in })
        // A native callback captured before the switch can arrive after the new listener arms.
        XCTAssertNil(try converter.convert(buffer, sampledAt: dictationStart))
        let lastDictationSample = boundary.start - CMTime(value: 1, timescale: 16_000)
        XCTAssertNil(try converter.convert(buffer, sampledAt: lastDictationSample))
        samples.update(repeating: 0x2222, count: Int(halfFrame))
        let firstNewHalf = try XCTUnwrap(try converter.convert(buffer, sampledAt: boundary.start))
        deliver(firstNewHalf)
        deliver(oldHalf)  // Previously converted bytes can also be delayed on the microphone queue.
        let nextSample = boundary.start + CMTime(value: 1, timescale: 20)
        deliver(try XCTUnwrap(try converter.convert(buffer, sampledAt: nextSample)))
        let newAudio = Data(repeating: 0x22, count: Wire.frameBytes)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(taskFrames.count, 1)
        XCTAssertEqual(taskFrames.first?.filter { $0 == 0x11 }.count, 0)
        XCTAssertEqual(taskFrames.first, newAudio)
        XCTAssertEqual(mic.starts, 1)
        XCTAssertEqual(mic.stops, 0)
        session.stop()
    }

    @MainActor
    func testTerminalFailureDuringHandoffReachesTheNextConsumer() async throws {
        let mic = TestMicrophone()
        let session = AudioInputCoordinator(mic).capture()
        try session.listen(
            meter: LevelMeter(), onFrame: { _ in },
            onFailure: { _ in
                XCTFail("The discarded consumer received the terminal error.")
            })
        session.suspendFrames()
        let failure = AudioSourceError(AudioInputError.silent, message: AppText("耳机静音", "Headset muted"))
        mic.fail(failure)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        var failures: [AudioSourceError] = []
        try session.listen(meter: LevelMeter(), onFrame: { _ in }, onFailure: { failures.append($0) })
        XCTAssertEqual(failures, [failure])
        XCTAssertEqual(failures.first?.reason, .silent)
        XCTAssertEqual(mic.starts, 1)
        session.stop()
    }

    @MainActor
    func testQueuedFailureFromAStoppedSourceCannotFailANewRecording() async throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        var session = input.capture()
        var failures: [AudioSourceError] = []
        func listen() throws {
            try session.listen(meter: LevelMeter(), onFrame: { _ in }, onFailure: { failures.append($0) })
        }
        try listen()
        mic.fail(AudioSourceError(AudioInputError.silent))
        session.stop()
        session = input.capture()
        try listen()
        mic.fail(AudioSourceError(AudioInputError.disconnected))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(failures, [AudioSourceError(AudioInputError.disconnected)])
        session.stop()
    }

    @MainActor
    func testHandoffKeepsTheOpenSourceAndRoutesOnlyNewFramesAndFailuresToTheTask() async throws {
        let mic = TestMicrophone()
        let session = AudioInputCoordinator(mic).capture()
        let meter = LevelMeter()
        let input = expectation(description: "dictation received its frame")
        try session.listen(
            meter: meter,
            onFrame: { frame in
                XCTAssertEqual(frame.bytes, Data([1]))
                input.fulfill()
            }, onFailure: { _ in XCTFail("discarded dictation received a failure") })
        mic.emit(Data([1]))
        await fulfillment(of: [input], timeout: 1)

        let dictationTime = AudioSampleBoundary.now
        mic.emit(Data([2]), sampledAt: dictationTime)  // Already queued on the main thread.
        session.suspendFrames()
        mic.emit(Data([3]))  // The core is between consumers.
        let task = expectation(description: "task received only its own frame")
        let failure = expectation(description: "task received the source failure")
        try session.listen(
            meter: meter,
            onFrame: { frame in
                XCTAssertEqual(frame.bytes, Data([4]))
                task.fulfill()
            },
            onFailure: { problem in
                XCTAssertEqual(problem, AudioSourceError(AudioInputError.silent))
                failure.fulfill()
            })
        mic.emit(Data([5]), sampledAt: dictationTime)  // A whole old frame delivered after rearming.
        mic.emit(Data([4]))
        mic.fail(AudioSourceError(AudioInputError.silent))
        await fulfillment(of: [task, failure], timeout: 1)
        XCTAssertEqual(mic.starts, 1)
        XCTAssertEqual(mic.stops, 0)
        session.stop()
        XCTAssertEqual(mic.stops, 1)
    }
}

final class TestMicrophone: AudioSource {
    private struct State {
        var boundary: AudioSampleBoundary?
        var frame: (@Sendable (SampledAudioFrame) -> Void)?
        var failure: (@Sendable (AudioSourceError) -> Void)?
        var firstStartFailure: AudioSourceError?
        var starts = 0
        var stops = 0
    }

    private let state: Mutex<State>
    init(firstStartFailure: AudioSourceError? = nil) {
        state = Mutex(State(firstStartFailure: firstStartFailure))
    }
    let needsPermissionPrompt = false
    var started: Bool { state.withLock { $0.frame != nil } }
    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    var boundary: AudioSampleBoundary? { state.withLock { $0.boundary } }
    func authorize() async -> Bool { true }
    func start(
        boundary: AudioSampleBoundary, onFrame: @escaping @Sendable (SampledAudioFrame) -> Void,
        onFailure: @escaping @Sendable (AudioSourceError) -> Void,
        meter: LevelMeter
    ) throws {
        let failure = state.withLock {
            $0.boundary = boundary
            $0.frame = onFrame
            $0.failure = onFailure
            $0.starts += 1
            return $0.starts == 1 ? $0.firstStartFailure : nil
        }
        if let failure { throw failure }
    }
    func emit(_ frame: Data, sampledAt: CMTime = AudioSampleBoundary.now, level: Float = 0) {
        let start = state.withLock { $0.boundary?.start } ?? .zero
        emit(SampledAudioFrame(bytes: frame, sampledAt: sampledAt, level: level, segmentStart: start))
    }
    func emit(_ frame: SampledAudioFrame) {
        state.withLock { $0.frame }?(frame)
    }
    func fail(_ problem: AudioSourceError) { state.withLock { $0.failure }?(problem) }
    func stop() {
        state.withLock {
            $0.frame = nil
            $0.failure = nil
            $0.stops += 1
        }
    }
}
