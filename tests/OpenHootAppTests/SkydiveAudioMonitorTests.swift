import Testing

@testable import OpenHootDesktop

struct SkydiveAudioMonitorTests {
    private func audibleBurst(
        _ monitor: inout SkydiveAudioMonitor, frames: Int = 15, endingAt end: ContinuousClock.Instant
    ) {
        for frame in (0..<frames).reversed() {
            monitor.captured(level: 0.5, at: end - .milliseconds(frame * 20))
        }
    }

    @Test func missingTranscriptRequiresAPauseAndContinuedDecodingAfterInterruption() {
        let start = ContinuousClock.now
        var monitor = SkydiveAudioMonitor(afterInterruption: true, now: start)
        let end = start + .milliseconds(300)
        audibleBurst(&monitor, endingAt: end)
        monitor.processed(at: end + .milliseconds(980))
        monitor.captured(at: end + .seconds(2))
        #expect(monitor.check(at: end + .seconds(2)) == .none)
        monitor.processed(at: end + .milliseconds(2020))
        #expect(monitor.check(at: end + .milliseconds(2020)) == .noTranscript)

        // Progress after the restart clears the stall timer but must not arm a second recovery.
        monitor.processed(at: end + .seconds(3))
        audibleBurst(&monitor, endingAt: end + .seconds(4))
        monitor.captured(at: end + .seconds(6))
        monitor.processed(at: end + .seconds(6))
        #expect(monitor.check(at: end + .seconds(6)) == .none)
    }

    @Test func waitingAfterARecognizedFragmentIgnoresBackgroundSoundButStillDetectsDecoderStalls() {
        let start = ContinuousClock.now
        var monitor = SkydiveAudioMonitor(afterInterruption: true, now: start)
        audibleBurst(&monitor, endingAt: start + .seconds(1))
        // Recognition succeeded, but the command needs more speech. No microphone handoff occurred.
        monitor.receivedSpeechEvent()
        for second in 1...8 {
            let now = start + .seconds(second)
            if second == 6 { audibleBurst(&monitor, endingAt: now) }
            monitor.captured(at: now)
            monitor.processed(at: now)
            #expect(monitor.check(at: now) == .none)
        }
        let stalled = start + .seconds(14)
        monitor.captured(at: stalled)
        #expect(monitor.check(at: stalled) == .restartSpeech)
        #expect(monitor.check(at: stalled + .seconds(6)) == .stop)
    }

    @Test func continuousSpeechWaitsForAPauseAndAnySpeechEventDisarmsRecovery() {
        let start = ContinuousClock.now
        var monitor = SkydiveAudioMonitor(afterInterruption: true, now: start)
        for second in 1...30 {
            let now = start + .seconds(second)
            audibleBurst(&monitor, frames: 50, endingAt: now)
            monitor.processed(at: now)
            #expect(monitor.check(at: now) == .none)
        }
        let end = start + .seconds(30)
        monitor.processed(at: end + .seconds(1))
        monitor.captured(at: end + .milliseconds(1980))
        #expect(monitor.check(at: end + .milliseconds(1980)) == .none)
        var silentDecoder = monitor
        // Drafts, final words and explicit missed endpoints all follow the same event path.
        monitor.receivedSpeechEvent()
        #expect(monitor.check(at: end + .seconds(2)) == .none)
        #expect(silentDecoder.check(at: end + .seconds(2)) == .noTranscript)
    }

    @Test func normalListeningSilenceAndIsolatedClicksNeverStartTranscriptRecovery() {
        let start = ContinuousClock.now
        var normal = SkydiveAudioMonitor(now: start)
        var quiet = SkydiveAudioMonitor(afterInterruption: true, now: start)
        var clicks = quiet
        for second in 1...20 {
            let now = start + .seconds(second)
            if second <= 17 {
                audibleBurst(&normal, endingAt: now)
                clicks.captured(level: 1, at: now)
            } else {
                normal.captured(at: now)
                clicks.captured(at: now)
            }
            quiet.captured(at: now)
            normal.processed(at: now)
            quiet.processed(at: now)
            clicks.processed(at: now)
            #expect(normal.check(at: now) == .none)
            #expect(quiet.check(at: now) == .none)
            #expect(clicks.check(at: now) == .none)
        }
    }

    @Test func ongoingSilenceAndLongActionsAreHealthyWhenAudioIsConsumed() {
        let start = ContinuousClock.now
        var monitor = SkydiveAudioMonitor(now: start)
        for second in 1...600 {
            let now = start + .seconds(second)
            monitor.captured(at: now)
            monitor.processed(at: now)
            #expect(monitor.check(at: now) == .none)
        }
    }

    @Test func repairsOnlyTheStalledStageAndWaitsForProcessedAudio() {
        let start = ContinuousClock.now
        var monitor = SkydiveAudioMonitor(now: start)
        #expect(monitor.check(at: start + .seconds(5)) == .none)
        monitor.captured(at: start + .seconds(6))
        #expect(monitor.check(at: start + .seconds(6)) == .restartSpeech)
        #expect(monitor.check(at: start + .seconds(7)) == .none)
        monitor.processed(at: start + .seconds(8))
        #expect(monitor.check(at: start + .seconds(12)) == .none)
        #expect(monitor.check(at: start + .seconds(14)) == .restartInput)
        monitor.captured(at: start + .seconds(17))
        #expect(monitor.check(at: start + .seconds(19)) == .none)
        #expect(monitor.check(at: start + .seconds(20)) == .stop)
    }
}
