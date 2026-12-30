import CoreMedia
import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import XCTest

@testable import OpenHootDesktop

@MainActor
final class MeetingAudioTests: XCTestCase {
    func testDrainsPendingCallbacksBeforeReturningFromStop() async throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        let system = SyntheticPlayback()
        var ready = 0
        var packets: [Data] = []
        let audio = MeetingAudio(
            system: system, output: { packets.append($0) },
            failure: { XCTFail("Unexpected failure \($0)") })
        audio.start(microphone: input) { ready += 1 }
        await system.waitForStart()
        XCTAssertTrue(mic.started)
        XCTAssertTrue(try XCTUnwrap(mic.boundary).isMeeting)
        XCTAssertNil(input.idleReply())
        XCTAssertNil(input.practice())
        XCTAssertEqual(ready, 0)
        let origin = AudioSampleBoundary.now
        mic.emit(bytes([11, 12]), sampledAt: origin)
        await callbacks()
        XCTAssertEqual(ready, 1)
        XCTAssertTrue(packets.isEmpty)
        // Stop can run before the last queued microphone and ScreenCaptureKit callbacks reach the main queue.
        mic.emit(bytes([13, 14]), sampledAt: origin + time(2))
        system.tail = [chunk([21, 22, 23], at: origin + time(1))]
        audio.stop(deliverTail: true)
        XCTAssertEqual(packets, [bytes([11, 0, 12, 21, 13, 22, 14, 23])])
        XCTAssertFalse(mic.started)
        XCTAssertEqual(system.stops, 1)
        XCTAssertNotNil(input.idleReply())
        audio.stop(deliverTail: true)
        system.samples?([chunk([99], at: origin + time(4))])
        await callbacks()
        XCTAssertEqual(packets.count, 1)
        XCTAssertEqual(mic.stops, 1)
        XCTAssertEqual(system.stops, 1)
    }

    func testClockGapsInBothQueuedTailsInterruptOnceAndKeepGoodSamples() async throws {
        let mic = TestMicrophone()
        let system = SyntheticPlayback()
        var events: [String] = []
        var packets: [Data] = []
        let audio = MeetingAudio(
            system: system,
            output: {
                packets.append($0)
                events.append("packet")
            },
            failure: { _ in events.append("error") })
        audio.start(microphone: AudioInputCoordinator(mic))
        await system.waitForStart()
        let origin = AudioSampleBoundary.now
        mic.emit(bytes([11]), sampledAt: origin)
        await callbacks()
        let late = origin + time(6 * 16_000)
        mic.emit(bytes([12]), sampledAt: origin + time(1))
        mic.emit(bytes([99]), sampledAt: late)
        system.tail = [chunk([21, 22], at: origin), chunk([99], at: late)]
        audio.stop(deliverTail: true)
        audio.stop(deliverTail: true)
        await callbacks()
        XCTAssertEqual(packets, [bytes([11, 21, 12, 22])])
        XCTAssertEqual(events, ["packet", "error"])
        XCTAssertEqual(mic.stops, 1)
        XCTAssertEqual(system.stops, 1)
    }

    func testStopBeforeFirstScheduledDrainKeepsTheOnlyShortReply() async {
        let mic = TestMicrophone()
        let system = SyntheticPlayback()
        var packets: [Data] = []
        let audio = MeetingAudio(
            system: system, output: { packets.append($0) }, failure: { _ in XCTFail() })
        audio.start(microphone: AudioInputCoordinator(mic)) { XCTFail("Too late to report ready") }
        await system.waitForStart()
        let origin = AudioSampleBoundary.now
        system.samples?([chunk([98, 99, 21], at: origin - time(2))])
        mic.emit(bytes([11, 12]), sampledAt: origin)
        system.tail = [chunk([22], at: origin + time(1))]
        audio.stop(deliverTail: true)
        await callbacks()
        XCTAssertEqual(packets, [bytes([11, 21, 12, 22])])
    }

    func testEarlySystemCallbacksKeepOnlySamplesAtOrAfterFirstMicrophoneSample() async {
        let mic = TestMicrophone()
        let system = SyntheticPlayback()
        var packets: [Data] = []
        let audio = MeetingAudio(
            system: system, output: { packets.append($0) }, failure: { _ in XCTFail() })
        audio.start(microphone: AudioInputCoordinator(mic))
        await system.waitForStart()
        let origin = AudioSampleBoundary.now
        system.samples?([chunk([96, 97], at: origin - time(4))])
        system.samples?([chunk([98, 99, 21, 22], at: origin - time(2))])
        mic.emit(bytes([11, 12, 13]), sampledAt: origin)
        system.samples?([chunk([23], at: origin + time(2))])
        await callbacks()
        audio.stop(deliverTail: true)
        XCTAssertEqual(packets, [bytes([11, 21, 12, 22, 13, 23])])
    }

    func testSystemStartupBacklogIsBoundedEvenWhenMainQueueIsDraining() async {
        let mic = TestMicrophone()
        let system = SyntheticPlayback()
        var errors: [AudioSourceError] = []
        let audio = MeetingAudio(
            system: system, output: { _ in XCTFail("No microphone origin") }, failure: { errors.append($0) })
        audio.start(microphone: AudioInputCoordinator(mic)) { XCTFail() }
        await system.waitForStart()
        let frame = chunk(Array(repeating: 9, count: 1_600), at: AudioSampleBoundary.now)
        for _ in 0..<100 { system.samples?([frame]) }
        XCTAssertTrue(errors.isEmpty)
        system.samples?([frame])
        audio.stop(deliverTail: true)
        XCTAssertEqual(errors, [PendingAudioFrames.overflow])
    }

    func testMeetingDoesNotDisplaceDictation() throws {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        let capture = input.capture()
        try capture.listen(meter: LevelMeter(), onFrame: { _ in }, onFailure: { _ in XCTFail() })
        defer { capture.stop() }
        var errors = [AudioSourceError]()
        let audio = MeetingAudio(
            system: SyntheticPlayback(), output: { _ in XCTFail() }, failure: { errors.append($0) })
        audio.start(microphone: input)
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(capture.running)
        XCTAssertEqual(mic.stops, 0)
    }

    func testMicrophoneDeniedNeverOpensPlaybackOrClaimsToRecord() async {
        let input = AudioInputCoordinator(DeniedMeetingMicrophone())
        let system = SyntheticPlayback()
        let denied = expectation(description: "The user sees the missing permission")
        let audio = MeetingAudio(
            system: system, output: { _ in XCTFail() },
            failure: { error in
                XCTAssertTrue(error.message.english.contains("microphone"))
                denied.fulfill()
            })
        audio.start(microphone: input) { XCTFail() }
        await fulfillment(of: [denied], timeout: 0.5)
        XCTAssertNil(system.samples)
        XCTAssertNotNil(input.idleReply())
    }

    func testLongHardwareMuteStillCountsAsMeetingProgressButNoCallbacksDoNot() {
        var recovery = MicrophoneRecovery()
        let generation = recovery.replaceEngine()
        let silence = Data(repeating: 0, count: Wire.frameBytes)
        for _ in 0..<80 {
            XCTAssertEqual(recovery.delivered(silence, generation: generation, allowSilence: true), .none)
        }
        XCTAssertTrue(recovery.hasProgress(generation: generation))
        XCTAssertFalse(recovery.hasProgress(generation: generation))
    }

    func testSendsPairedPacketsWhileRecordingAndDiscardsTheCancelledTail() async {
        let mic = TestMicrophone()
        let system = SyntheticPlayback()
        var packets: [Data] = []
        let audio = MeetingAudio(
            system: system, output: { packets.append($0) },
            failure: { XCTFail("Unexpected failure \($0)") })
        audio.start(microphone: AudioInputCoordinator(mic))
        await system.waitForStart()
        let origin = AudioSampleBoundary.now
        system.samples?([chunk([99], at: origin - time(1))])
        mic.emit(bytes(Array(repeating: 4, count: 1_600)), sampledAt: origin)
        await callbacks()
        system.samples?([chunk(Array(repeating: 5, count: 1_600), at: origin)])
        await callbacks()
        XCTAssertEqual(packets, [bytes(Array(repeating: [4, 5], count: 1_600).flatMap { $0 })])
        mic.emit(bytes([6]), sampledAt: origin + time(1_600))
        system.tail = [chunk([7], at: origin + time(1_600))]
        audio.stop(deliverTail: false)
        await callbacks()
        XCTAssertEqual(packets.count, 1)
    }

    func testStalledConsumerFailsOnceWithoutAnUnboundedQueue() async {
        let mic = TestMicrophone()
        let system = SyntheticPlayback()
        var errors: [AudioSourceError] = []
        let audio = MeetingAudio(
            system: system, output: { _ in }, failure: { errors.append($0) })
        audio.start(microphone: AudioInputCoordinator(mic))
        await system.waitForStart()
        let stalled = Data(count: 11 * 32_000)
        mic.emit(stalled)
        mic.emit(stalled)
        await callbacks()
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(mic.stops, 1)
        XCTAssertEqual(system.stops, 1)
    }

    func testConvertedMeetingChunkReachesStopBeforeEngineQueueWork() async throws {
        let run = OverflowMeeting()
        await run.start()
        let boundary = try XCTUnwrap(run.mic.boundary)
        let mic = run.mic
        let source = MicrophoneSource()
        let old = source.chunkHandler(boundary: boundary, generation: 1) { _ in XCTFail("Replaced tap") }
        let current = source.chunkHandler(boundary: boundary, generation: 2) {
            mic.emit($0.bytes, sampledAt: $0.sampledAt)
        }
        let chunk = MicrophonePCMConverter.Chunk(
            bytes: bytes([11]), level: 0, sampledAt: AudioSampleBoundary.now, segmentStart: boundary.start)
        old(chunk)
        current(chunk)
        run.session.stop()
        XCTAssertEqual(run.packets, [bytes([11, 0])])
        XCTAssertEqual(run.events, ["audio", "stop"])
    }

    func testStopOvertakesSourceFailures() async throws {
        for systemFirst in [false, true] {
            let run = OverflowMeeting()
            await run.start()
            let sink = try XCTUnwrap(run.sink)
            let origin = AudioSampleBoundary.now
            run.mic.emit(bytes([11]), sampledAt: origin)
            await callbacks()
            run.session.thoughts = "Do not send"
            let problem = AudioSourceError(AudioInputError.disconnected)
            sink.queue.sync {
                sink.append(chunk([21], at: origin))
                if systemFirst { sink.report(problem) } else { run.mic.fail(problem) }
                run.mic.fail(AudioEngineQueue.notResponding)
                // Overflow before the delegate's queued report can run.
                sink.append(.init(bytes: Data(count: 100 * Wire.frameBytes), sampledAt: origin + time(1), level: 0))
            }
            run.session.stop()
            await callbacks()
            XCTAssertEqual(run.packets, [bytes([11, 21])])
            XCTAssertEqual(run.errors, [problem])
            XCTAssertEqual(run.saved?.interrupted, true)
        }
    }

    func testStopOvertakesMicrophoneOverflow() async throws {
        try await checkOverflow(.microphone, takeFirst: false)
        try await checkOverflow(.microphone, takeFirst: true)
    }

    func testStopOvertakesSystemOverflow() async throws {
        try await checkOverflow(.system, takeFirst: false)
        try await checkOverflow(.system, takeFirst: true)
    }

    func testSystemOverflowDrainsQueuedFirstMicrophoneBeforeReportingFailure() async throws {
        let run = OverflowMeeting()
        await run.start()
        let sink = try XCTUnwrap(run.sink)
        let origin = AudioSampleBoundary.now
        sink.queue.sync {
            sink.append(chunk([21], at: origin))
            sink.append(.init(bytes: Data(count: 100 * Wire.frameBytes), sampledAt: origin + time(1), level: 0))
        }
        run.mic.emit(bytes([11]), sampledAt: origin)
        await callbacks()
        XCTAssertEqual(run.packets, [bytes([11, 21])])
        XCTAssertEqual(run.events, ["audio", "overflow", "stop"])
        XCTAssertEqual(run.saved?.interrupted, true)
    }

    func testClosedScreenCallbacksCannotDrainOrFailTheNextSession() async {
        let screen = ScreenAudioSource(forMeeting: true)
        let old = screen.installSink(onSamples: { _ in XCTFail("Stale samples") }, onFailure: { _ in XCTFail() })
        old.queue.sync {
            old.append(chunk([1], at: .zero))
            old.append(.init(bytes: Data(count: 100 * Wire.frameBytes), sampledAt: time(1), level: 0))
        }
        let tail = screen.stopWithStatus()
        XCTAssertEqual(tail.frames.map(\.bytes), [bytes([1])])
        XCTAssertEqual(tail.failure?.error, PendingAudioFrames.overflow)
        var samples: [Data] = []
        let next = screen.installSink(
            onSamples: { samples += $0.map(\.bytes) }, onFailure: { _ in XCTFail() })
        next.queue.sync { next.append(chunk([2], at: .zero)) }
        await callbacks()
        XCTAssertEqual(samples, [bytes([2])])
        XCTAssertNil(screen.stopWithStatus().failure)
    }

    func testDictationScreenDrainKeepsAudioBeyondTheMeetingLimit() async {
        let screen = ScreenAudioSource()
        let sink = screen.installSink(onSamples: { _ in XCTFail() }, onFailure: { _ in XCTFail() })
        let data = Data(count: 101 * Wire.frameBytes)
        sink.queue.sync { sink.append(.init(bytes: data, sampledAt: .zero, level: 0)) }
        XCTAssertEqual(screen.stop().map(\.bytes), [data])
        await callbacks()
    }

    private func checkOverflow(_ source: DictationAudioTracks.Source, takeFirst: Bool) async throws {
        let run = OverflowMeeting()
        await run.start()
        let sink = try XCTUnwrap(run.sink)
        let origin = AudioSampleBoundary.now
        run.mic.emit(bytes([11]), sampledAt: origin)
        sink.queue.sync { sink.append(chunk([21], at: origin)) }

        // Enqueue Stop behind both ordinary takes but ahead of the failure, or
        // run Stop immediately while the first two samples are still queued.
        if takeFirst { DispatchQueue.main.async { run.session.stop() } }
        let excess = SampledAudioFrame(bytes: Data(count: 100 * Wire.frameBytes), sampledAt: origin + time(1), level: 0)
        switch source {
        case .microphone: run.mic.emit(excess.bytes, sampledAt: excess.sampledAt)
        case .system: sink.queue.sync { sink.append(excess) }
        }
        if !takeFirst { run.session.stop() }
        await callbacks()
        XCTAssertEqual(run.packets, [bytes([11, 21])])
        XCTAssertEqual(run.events, ["audio", "overflow", "stop"])
        XCTAssertEqual(run.mic.stops, 1)
        XCTAssertEqual(run.saved?.interrupted, true)
        XCTAssertEqual(run.session.phase, .ended)
    }

    func testSystemFailureDrainsOnceAndReturnsTheMicrophone() async {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        let system = SyntheticPlayback()
        var packets: [Data] = []
        var failures: [AudioSourceError] = []
        let audio = MeetingAudio(
            system: system, output: { packets.append($0) },
            failure: { error in
                XCTAssertFalse(mic.started)
                failures.append(error)
            })
        audio.start(microphone: input)
        await system.waitForStart()
        let origin = AudioSampleBoundary.now
        mic.emit(bytes([1, 2]), sampledAt: origin)
        await callbacks()
        system.tail = [chunk([99], at: origin + time(6 * 16_000))]
        let problem = AudioSourceError(AudioInputError.disconnected)
        system.failed?(problem)
        system.failed?(problem)
        XCTAssertEqual(failures, [problem])
        XCTAssertEqual(packets, [bytes([1, 0, 2, 0])])
        XCTAssertNotNil(input.idleReply())
    }

    func testBackloggedStopDoesNotPadOneChannelBeforeDrainingTheOther() async {
        let mic = TestMicrophone()
        let system = SyntheticPlayback()
        var packets: [Data] = []
        let audio = MeetingAudio(
            system: system, output: { packets.append($0) },
            failure: { XCTFail("Unexpected failure \($0)") })
        audio.start(microphone: AudioInputCoordinator(mic))
        await system.waitForStart()
        let origin = AudioSampleBoundary.now
        let block = 1_600
        for index in 0..<10 {
            mic.emit(bytes(Array(repeating: 3, count: block)), sampledAt: origin + time(Int64(index * block)))
            if index == 0 { await callbacks() }
        }
        system.tail = [chunk(Array(repeating: 8, count: 16_000), at: origin)]
        audio.stop(deliverTail: true)
        let pair = bytes(Array(repeating: [3, 8], count: block).flatMap { $0 })
        XCTAssertEqual(packets.count, 10)
        XCTAssertTrue(packets.allSatisfy { $0 == pair })
    }

    func testMicFailureAfterSystemStartNeverReportsReadyAndReleasesBoth() async {
        let problem = AudioSourceError(AudioInputError.disconnected)
        let mic = TestMicrophone(firstStartFailure: problem)
        let input = AudioInputCoordinator(mic)
        let system = SyntheticPlayback()
        var errors: [AudioSourceError] = []
        let audio = MeetingAudio(
            system: system, output: { _ in XCTFail() }, failure: { errors.append($0) })
        audio.start(microphone: input) { XCTFail() }
        await system.waitForStart()
        await callbacks()
        XCTAssertEqual(errors, [problem])
        XCTAssertNotNil(input.idleReply())
        XCTAssertEqual(system.stops, 1)
    }

    func testStopWhileSystemOpensCannotOpenTheMicAfterwards() async {
        let mic = TestMicrophone()
        let input = AudioInputCoordinator(mic)
        let system = SyntheticPlayback()
        system.holdStart = true
        let audio = MeetingAudio(
            system: system, output: { _ in XCTFail() }, failure: { _ in XCTFail() })
        audio.start(microphone: input) { XCTFail() }
        await system.waitForStart()
        audio.stop(deliverTail: false)
        system.resume?.resume()
        await callbacks()
        XCTAssertEqual(mic.starts, 0)
        XCTAssertEqual(system.stops, 1)
        XCTAssertNotNil(input.idleReply())
    }

    private func callbacks() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func bytes(_ samples: [Int16]) -> Data { samples.withUnsafeBytes { Data($0) } }
    private func time(_ samples: Int64) -> CMTime { CMTime(value: samples, timescale: 16_000) }
    private func chunk(_ samples: [Int16], at time: CMTime) -> SampledAudioFrame {
        .init(bytes: bytes(samples), sampledAt: time, level: 0)
    }
}

/// Exercise the production screen queue and meeting stop handshake without opening devices.
@MainActor
private final class OverflowMeeting: MeetingInput, SystemAudioSource {
    let mic = TestMicrophone()
    let screen = ScreenAudioSource(forMeeting: true)
    var sink: ScreenAudioSink?
    var events: [String] = []
    var packets: [Data] = []
    var saved: MeetingNote?
    var errors: [AudioSourceError] = []
    private var started: CheckedContinuation<Void, Never>?
    lazy var session = MeetingSessionModel(note: MeetingNote(), input: self) { [weak self] in self?.saved = $0 }
    private lazy var audio: MeetingAudio? = MeetingAudio(
        system: self, output: { [weak self] in self?.session.audio($0, level: 0) },
        failure: { [weak self] error in
            self?.errors.append(error)
            self?.events.append(error == PendingAudioFrames.overflow ? "overflow" : "error")
            self?.session.audioFailed(error.message)
        })

    func start() async {
        await withCheckedContinuation {
            started = $0
            session.begin(disclosing: meetingAgent)
        }
    }

    func start(
        onSamples: @escaping ([SampledAudioFrame]) -> Void, onFailure: @escaping (AudioSourceError) -> Void
    ) async throws {
        sink = screen.installSink(onSamples: onSamples, onFailure: onFailure)
        started?.resume()
        started = nil
    }

    func stopWithStatus() -> PendingAudioFrames.Tail { screen.stopWithStatus() }
    var meetingAgent: ExecutorsSnapshot.ID? { .codex }
    func reserveMeeting() -> AppText? { nil }
    func releaseMeeting() {}
    func openMeetingAudio(_ session: MeetingSessionModel) {
        audio?.start(microphone: AudioInputCoordinator(mic)) { session.audioReady() }
    }
    func closeMeetingAudio(deliverTail: Bool) {
        audio?.stop(deliverTail: deliverTail)
        audio = nil
    }
    func sendMeeting(_ message: AppMessage) {
        switch message {
        case .meetingStart(let id): session.receive(MeetingUpdate(id: id))
        case .meetingAudio(_, let data):
            packets.append(data)
            events.append("audio")
        case .meetingStop(let id):
            events.append("stop")
            session.receive(MeetingUpdate(id: id, ended: true))
        default: XCTFail()
        }
    }
}

private struct DeniedMeetingMicrophone: AudioSource {
    let needsPermissionPrompt = false
    func authorize() async -> Bool { false }
    func start(
        boundary: AudioSampleBoundary, onFrame: @escaping @Sendable (SampledAudioFrame) -> Void,
        onFailure: @escaping @Sendable (AudioSourceError) -> Void, meter: LevelMeter
    ) { XCTFail("Access was denied") }
    func stop() { XCTFail("There was no active microphone") }
}

@MainActor
private final class SyntheticPlayback: SystemAudioSource {
    typealias Chunk = SampledAudioFrame
    var samples: (([Chunk]) -> Void)?
    var failed: ((AudioSourceError) -> Void)?
    var holdStart = false
    var resume: CheckedContinuation<Void, Never>?
    var tail: [Chunk] = []
    var stops = 0
    private var started: CheckedContinuation<Void, Never>?

    func waitForStart() async {
        if samples == nil { await withCheckedContinuation { started = $0 } }
    }

    func start(onSamples: @escaping ([Chunk]) -> Void, onFailure: @escaping (AudioSourceError) -> Void) async throws {
        samples = onSamples
        failed = onFailure
        started?.resume()
        if holdStart { await withCheckedContinuation { resume = $0 } }
    }

    func stopWithStatus() -> PendingAudioFrames.Tail {
        stops += 1
        return (tail, nil)
    }
}
