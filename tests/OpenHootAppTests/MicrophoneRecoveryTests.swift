import AVFoundation
import Synchronization
import XCTest

@testable import OpenHootDesktop

final class MicrophoneRecoveryTests: XCTestCase {
    private let signal = Data(repeating: 1, count: Wire.frameBytes)
    private let zero = Data(count: Wire.frameBytes)

    func testBluetoothPlaybackIsolatesTheSelectedInputWhenAVCaptureCanOpenIt() {
        var device = AudioInputDevice(uid: "selected", objectID: 1, name: "Selected", transport: "built_in")
        func usesSession(output: String?, supported: Bool) -> Bool {
            MicrophoneBackend.prefersCaptureSession(for: device, outputTransport: output) { uid in
                XCTAssertEqual(uid, device.uid)
                return supported
            }
        }
        XCTAssertFalse(usesSession(output: "built_in", supported: true))
        XCTAssertTrue(usesSession(output: "bluetooth", supported: true))
        XCTAssertFalse(usesSession(output: "bluetooth", supported: false))
        device.transport = "bluetooth"
        XCTAssertTrue(usesSession(output: "built_in", supported: true))
    }

    func testBluetoothRuntimeErrorRequestsRecoveryOnlyForItsLiveSession() {
        // Posting the native notification to empty sessions exercises delivery without opening a mic.
        let session = AVCaptureSession()
        let failures = Mutex(0)
        let input = CaptureSessionMicrophone(
            session: session, boundary: AudioSampleBoundary(), onChunk: { _ in },
            onInputError: { failures.withLock { $0 += 1 } })
        let error = AVCaptureSession.runtimeErrorNotification
        NotificationCenter.default.post(name: error, object: AVCaptureSession())
        XCTAssertEqual(failures.withLock { $0 }, 0)
        NotificationCenter.default.post(name: error, object: session)
        XCTAssertEqual(failures.withLock { $0 }, 1)

        input.stop()
        withExtendedLifetime(input) {
            NotificationCenter.default.post(name: error, object: session)
            XCTAssertEqual(failures.withLock { $0 }, 1)
        }
    }

    func testFailedStartsPreserveDeviceIdentityUntilRecoverySucceeds() {
        var recovery = MicrophoneRecovery()
        XCTAssertFalse(recovery.recordDevice(10))
        _ = recovery.replaceEngine()  // First start fails; no engine remains.
        _ = recovery.replaceEngine()  // Another retry fails before any PCM.
        XCTAssertFalse(recovery.recordDevice(10))  // Same microphone eventually starts.
        _ = recovery.replaceEngine()
        XCTAssertTrue(recovery.recordDevice(20))  // A real device switch is still counted.
        XCTAssertFalse(recovery.recordDevice(20))
    }

    func testNewCaptureDoesNotInheritThePreviousDeviceChangeCount() {
        var recovery = MicrophoneRecovery()
        XCTAssertFalse(recovery.recordDevice(10))
        recovery.stop()
        XCTAssertNil(recovery.deviceID)
        XCTAssertFalse(recovery.recordDevice(20))
    }

    func testNotificationBurstSchedulesOnlyOneAttempt() {
        var recovery = MicrophoneRecovery()
        let generation = recovery.replaceEngine()
        XCTAssertTrue(recovery.requestRetry(for: generation))
        for _ in 0..<100 { XCTAssertTrue(!recovery.requestRetry(for: generation)) }
        XCTAssertTrue(recovery.takeRetry(for: generation))
        XCTAssertTrue(!recovery.takeRetry(for: generation))
        XCTAssertTrue(recovery.beginAttempt())
        XCTAssertTrue(recovery.attempts == 1)
    }

    func testOldNotificationsTimersAndPCMCannotAffectAReplacement() {
        var recovery = MicrophoneRecovery()
        let old = recovery.replaceEngine()
        XCTAssertTrue(recovery.requestRetry(for: old))
        XCTAssertTrue(recovery.beginAttempt())
        let current = recovery.replaceEngine()
        XCTAssertTrue(!recovery.accepts(old))
        XCTAssertTrue(!recovery.requestRetry(for: old))
        XCTAssertTrue(!recovery.takeRetry(for: old))
        for _ in 0..<100 { XCTAssertEqual(recovery.delivered(signal, generation: old), .none) }
        XCTAssertTrue(recovery.attempts == 1)
        XCTAssertTrue(!recovery.hasProgress(generation: current))
        XCTAssertTrue(recovery.requestRetry(for: current))
    }

    func testRepeatedStartsAndBriefAudioDoNotReplenishTheRetryBudget() {
        var recovery = MicrophoneRecovery()
        for expectedAttempt in 1...3 {
            XCTAssertTrue(recovery.beginAttempt())
            let generation = recovery.replaceEngine()
            XCTAssertEqual(recovery.delivered(signal, generation: generation), .none)
            XCTAssertTrue(recovery.attempts == expectedAttempt)
        }
        XCTAssertTrue(!recovery.beginAttempt())
        XCTAssertTrue(!recovery.beginAttempt())
    }

    func testSustainedPCMAllowsRecoveryFromALaterUnrelatedRouteChange() {
        var recovery = MicrophoneRecovery()
        XCTAssertTrue(recovery.beginAttempt())
        let generation = recovery.replaceEngine()
        for _ in 0..<9 { XCTAssertEqual(recovery.delivered(signal, generation: generation), .none) }
        XCTAssertTrue(recovery.attempts == 1)
        XCTAssertEqual(recovery.delivered(signal, generation: generation), .none)
        XCTAssertTrue(recovery.attempts == 0)
        XCTAssertTrue(recovery.beginAttempt())
    }

    func testWatchdogRequiresNewAudioOnEachCheck() {
        var recovery = MicrophoneRecovery()
        let generation = recovery.replaceEngine()
        XCTAssertTrue(!recovery.hasProgress(generation: generation))
        for _ in 0..<10 { XCTAssertEqual(recovery.delivered(signal, generation: generation), .none) }
        XCTAssertTrue(recovery.hasProgress(generation: generation))
        XCTAssertTrue(!recovery.hasProgress(generation: generation))
        XCTAssertEqual(recovery.delivered(signal, generation: generation), .none)
        XCTAssertTrue(recovery.hasProgress(generation: generation))
    }

    func testStoppingInvalidatesPendingWorkAndResetsTheNextCaptureBudget() {
        var recovery = MicrophoneRecovery()
        let old = recovery.replaceEngine()
        XCTAssertTrue(recovery.requestRetry(for: old))
        XCTAssertTrue(recovery.beginAttempt())
        recovery.stop()
        XCTAssertTrue(!recovery.accepts(old))
        XCTAssertTrue(!recovery.takeRetry(for: old))
        XCTAssertTrue(recovery.attempts == 0)
        let nextCapture = recovery.replaceEngine()
        XCTAssertTrue(!recovery.requestRetry(for: old))
        XCTAssertTrue(recovery.requestRetry(for: nextCapture))
    }

    func testSkydiveShortFramesKeepTheSameTwoSecondAndOneSecondSilenceBudgets() {
        var recovery = MicrophoneRecovery()
        let silence = Data(count: 640)
        let signal = Data(repeating: 1, count: 640)
        XCTAssertTrue(recovery.beginAttempt())
        let first = recovery.replaceEngine()
        for _ in 0..<49 { XCTAssertEqual(recovery.delivered(signal, generation: first), .none) }
        XCTAssertEqual(recovery.attempts, 1)
        XCTAssertEqual(recovery.delivered(signal, generation: first), .none)
        XCTAssertEqual(recovery.attempts, 0)
        for _ in 0..<99 { XCTAssertEqual(recovery.delivered(silence, generation: first), .none) }
        XCTAssertEqual(recovery.delivered(silence, generation: first), .rebuild)
        XCTAssertTrue(recovery.beginAttempt(forSilence: true))
        let replacement = recovery.replaceEngine()
        for _ in 0..<49 { XCTAssertEqual(recovery.delivered(silence, generation: replacement), .none) }
        XCTAssertEqual(recovery.delivered(silence, generation: replacement), .fail)
    }

    func testTwoSecondsOfDigitalSilenceRebuildOnceThenOneMoreSecondFails() {
        var recovery = MicrophoneRecovery()
        let first = recovery.replaceEngine()
        for _ in 0..<19 { XCTAssertEqual(recovery.delivered(zero, generation: first), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: first), .rebuild)
        XCTAssertTrue(recovery.beginAttempt(forSilence: true))
        let replacement = recovery.replaceEngine()
        for _ in 0..<9 { XCTAssertEqual(recovery.delivered(zero, generation: replacement), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: replacement), .fail)
        XCTAssertEqual(recovery.attempts, 0, "The silence reopen has its own budget")
        recovery.stop()
        let next = recovery.replaceEngine()
        for _ in 0..<19 { XCTAssertEqual(recovery.delivered(zero, generation: next), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: next), .rebuild)
    }

    func testSilentInputGetsOneReopenAfterTheRouteRetryBudgetIsExhausted() {
        var recovery = MicrophoneRecovery()
        for _ in 0..<3 { XCTAssertTrue(recovery.beginAttempt()) }
        XCTAssertFalse(recovery.beginAttempt())
        let original = recovery.replaceEngine()
        for _ in 0..<19 { XCTAssertEqual(recovery.delivered(zero, generation: original), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: original), .rebuild)
        XCTAssertTrue(recovery.beginAttempt(forSilence: true))
        XCTAssertFalse(recovery.beginAttempt(forSilence: true))
        let reopened = recovery.replaceEngine()
        for _ in 0..<9 { XCTAssertEqual(recovery.delivered(zero, generation: reopened), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: reopened), .fail)
        XCTAssertFalse(recovery.beginAttempt())
    }

    func testFailedSilenceReopenUsesRemainingStartRetriesWithoutRearmingSilence() {
        var recovery = MicrophoneRecovery()
        XCTAssertTrue(recovery.beginAttempt())  // One earlier route failure.
        let original = recovery.replaceEngine()
        for _ in 0..<19 { XCTAssertEqual(recovery.delivered(zero, generation: original), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: original), .rebuild)
        XCTAssertTrue(recovery.beginAttempt(forSilence: true))

        for attempt in 2...3 {
            let stopped = recovery.replaceEngine()  // The start failed before delivering any PCM.
            XCTAssertTrue(recovery.canRetryStart)
            XCTAssertTrue(recovery.requestRetry(for: stopped))
            XCTAssertTrue(recovery.takeRetry(for: stopped))
            XCTAssertTrue(recovery.beginAttempt())
            XCTAssertEqual(recovery.attempts, attempt)
        }
        XCTAssertFalse(recovery.canRetryStart)
        let restarted = recovery.replaceEngine()
        for _ in 0..<9 { XCTAssertEqual(recovery.delivered(zero, generation: restarted), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: restarted), .fail)
    }

    func testFaintRoomToneBreaksDigitalSilenceAndAHealthyReplacementCanRecoverLater() {
        var recovery = MicrophoneRecovery()
        var generation = recovery.replaceEngine()
        var roomTone = zero
        roomTone[roomTone.count - 2] = 1  // One least significant bit in the last PCM16 sample.
        for _ in 0..<2 {
            for _ in 0..<19 { XCTAssertEqual(recovery.delivered(zero, generation: generation), .none) }
            XCTAssertEqual(recovery.delivered(roomTone, generation: generation), .none)
        }
        for _ in 0..<19 { XCTAssertEqual(recovery.delivered(zero, generation: generation), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: generation), .rebuild)
        generation = recovery.replaceEngine()
        XCTAssertEqual(recovery.delivered(roomTone, generation: generation), .none)
        for _ in 0..<19 { XCTAssertEqual(recovery.delivered(zero, generation: generation), .none) }
        XCTAssertEqual(recovery.delivered(zero, generation: generation), .rebuild)
    }
}
