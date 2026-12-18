/// Tracks consumed audio independently of words, desktop actions and model replies.
/// A quiet microphone still produces frames and recognition progress.
package struct SkydiveAudioMonitor {
    package enum Action { case none, restartInput, restartSpeech, noTranscript, stop }

    private var lastFrame: ContinuousClock.Instant
    private var lastProgress: ContinuousClock.Instant
    private var recovery: ContinuousClock.Instant?
    private var checkingHandoff: Bool
    private var audibleFrames = 0
    private var lastAudible: ContinuousClock.Instant?

    package init(afterInterruption: Bool = false, now: ContinuousClock.Instant = .now) {
        lastFrame = now
        lastProgress = now
        checkingHandoff = afterInterruption
    }

    package mutating func captured(level: Float = 0, at now: ContinuousClock.Instant = .now) {
        lastFrame = now
        guard checkingHandoff, level > 0.24 else { return }
        // 20 ms microphone frames. Never count a series of isolated clicks as an utterance.
        if let lastAudible, now - lastAudible > .milliseconds(350), audibleFrames < 15 {
            audibleFrames = 0
        }
        audibleFrames += 1
        lastAudible = now
    }

    /// A speech event proves the replacement recognizer is receiving input.
    /// Waiting for another phrase keeps the same recognizer and does not rearm this check.
    package mutating func receivedSpeechEvent() {
        checkingHandoff = false
    }

    package mutating func processed(at now: ContinuousClock.Instant = .now) {
        lastProgress = now
        recovery = nil
    }

    package mutating func check(at now: ContinuousClock.Instant = .now) -> Action {
        if let recovery { return now - recovery >= .seconds(6) ? .stop : .none }
        // Check once after interruption. The helper handles confirmed speech
        // that fails to produce words, including replies to incomplete commands.
        if checkingHandoff, audibleFrames >= 15, let lastAudible,
            now - lastAudible >= .seconds(2), lastProgress - lastAudible >= .seconds(1),
            now - lastFrame < .seconds(1), now - lastProgress < .seconds(2)
        {
            checkingHandoff = false
            recovery = now
            return .noTranscript
        }
        guard now - lastProgress >= .seconds(6) else { return .none }
        recovery = now
        return now - lastFrame >= .seconds(3) ? .restartInput : .restartSpeech
    }
}
