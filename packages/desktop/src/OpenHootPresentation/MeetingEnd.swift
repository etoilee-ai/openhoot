import Foundation
import OpenHootContracts
import OpenHootInterface

/// Counters on the current recording only. No audio or transcript is kept by the detector.
package struct MeetingActivity {
    var frames = 0
    var speech = 0
    private(set) var remoteEndMS: Double?
    var playbackSamples = 0
    var audioMS: Double { Double(frames) / 16 }
    var hasRemoteEvidence: Bool { remoteEndMS != nil || playbackSamples >= 3 * 16_000 }

    mutating func received(_ pcm: Data) {
        guard pcm.count >= 4 else { return }
        frames += pcm.count / 4
        // The second Int16 of each 16 kHz stereo pair is system playback. Sample at
        // 1 kHz for a conservative activity hint. Never use loudness as proof of speech.
        pcm.withUnsafeBytes { bytes in
            var power = 0.0
            var count = 0
            for i in stride(from: 2, to: bytes.count - 1, by: 64) {
                let sample = Double(bytes.loadUnaligned(fromByteOffset: i, as: Int16.self))
                power += sample * sample
                count += 1
            }
            if power > Double(count) * 160 * 160 { playbackSamples += pcm.count / 4 }
        }
    }

    mutating func received(_ turns: [MeetingTurn], replacing old: ArraySlice<MeetingTurn>) {
        for turn in turns where !turn.text.allSatisfy(\.isWhitespace) {
            guard
                !old.contains(where: {
                    $0.source == turn.source && $0.startMS == turn.startMS && $0.text == turn.text
                })
            else { continue }
            speech += 1
            if turn.source != .microphone { remoteEndMS = max(remoteEndMS ?? 0, turn.endMS) }
        }
    }
}

/// All deadlines use uptime. Only a fresh observation may expire a warning.
package struct MeetingEnd {
    package struct Warning: Equatable {
        package enum Kind { case call, uncertain, silence }
        package let id = UUID()
        package let kind: Kind
        private var budget: TimeInterval
        private var resumed: TimeInterval?
        private var userPaused = false
        private var audioPaused = false
        package var paused: Bool { resumed == nil }

        init(_ kind: Kind, at now: TimeInterval) {
            self.kind = kind
            budget = kind == .silence ? 30 : 10
            resumed = now
        }

        package func remaining(at now: TimeInterval) -> TimeInterval {
            max(0, budget - max(0, now - (resumed ?? now)))
        }

        mutating func pause(_ paused: Bool, at now: TimeInterval) {
            budget = remaining(at: now)
            userPaused = paused
            resumed = userPaused || audioPaused ? nil : now
        }

        // Keep Stop now available. Give the user a full countdown once audio settles,
        // without overriding a pause from hover or keyboard focus.
        mutating func holdForAudio(_ active: Bool, at now: TimeInterval) {
            guard kind == .call, active != audioPaused else { return }
            audioPaused = active
            budget = 10
            resumed = userPaused || audioPaused ? nil : now
        }
    }

    package private(set) var owner: String?
    package private(set) var warning: Warning?
    private let start: TimeInterval
    private var candidate: (owner: String, since: TimeInterval)?
    private var joined: TimeInterval?
    private var established = false
    private var lost: (at: TimeInterval, activity: MeetingActivity)?
    private var quiet: TimeInterval?
    private var lastRemote: TimeInterval?
    private var lastPlayback: TimeInterval?
    private var previous = MeetingActivity()
    private var device: UInt32?
    private var lastSample: TimeInterval?
    private var handled = false

    package init(owner: String?, at now: TimeInterval) {
        self.owner = owner
        start = now
    }

    package mutating func pause(_ paused: Bool, at now: TimeInterval) {
        warning?.pause(paused, at: now)
    }

    package mutating func keepRecording() {
        warning = nil
        handled = true
        joined = nil
        established = false
    }

    package mutating func suspend() {
        resetConfirmation()
        joined = nil
        established = false
        lastSample = nil
    }

    private mutating func resetConfirmation() {
        if !established { joined = nil }
        warning = nil
        candidate = nil
        lost = nil
        quiet = nil
    }

    package mutating func sample(_ snapshot: CallSnapshot?, activity: MeetingActivity, at now: TimeInterval) -> Bool {
        if let lastSample, now - lastSample > 3 { resetConfirmation() }
        lastSample = now
        let capturing = activity.frames != previous.frames
        let speaking = activity.speech != previous.speech
        // Recognition can finish well after hang-up. Compare the words' position on
        // the shared 16 kHz capture clock with the first missing sample.
        if let lost {
            if let end = activity.remoteEndMS, end != previous.remoteEndMS, end > lost.activity.audioMS {
                lastRemote = now
            }
            if activity.playbackSamples != previous.playbackSamples { lastPlayback = now }
        }
        previous = activity

        guard let snapshot else {
            resetConfirmation()
            return false
        }
        let switched = device != nil && device != snapshot.device
        device = snapshot.device
        if switched {
            resetConfirmation()
            if owner != nil { return false }
        }

        if owner == nil { adopt(snapshot, at: now) }
        if let owner {
            checkCall(owner, snapshot, at: now)
        } else if !capturing || activity.speech == 0 || speaking {
            quiet = nil
            warning = nil
            if speaking { handled = false }
            if speaking && capturing { quiet = now }
        } else if !handled {
            let since = quiet ?? now
            quiet = since
            if now - since >= 600, warning == nil { warning = Warning(.silence, at: now) }
        }
        guard let warning, !warning.paused, warning.remaining(at: now) <= 0 else { return false }
        keepRecording()
        return warning.kind != .uncertain
    }

    private mutating func adopt(_ snapshot: CallSnapshot, at now: TimeInterval) {
        guard snapshot.inputs.count == 1, let only = snapshot.eligible.first, CallSnapshot.adoptable.contains(only)
        else {
            candidate = nil
            return
        }
        if candidate?.owner != only {
            candidate = now - start <= 360 ? (only, now) : nil
        }
        if let candidate, now - candidate.since >= 60 {
            owner = only
            joined = candidate.since
            warning = nil
            handled = false
        }
    }

    private mutating func checkCall(_ owner: String, _ snapshot: CallSnapshot, at now: TimeInterval) {
        let control = snapshot.controls[owner]
        if control == .waiting && !established {
            resetConfirmation()
            return
        }
        if snapshot.inputs.contains(owner) || control == .live {
            // Only observed presence can establish a call. Time spent missing, asleep or
            // waiting for a device must never turn a short input test into a long call.
            if control != .waiting {
                if joined == nil || (lost != nil && !established) { joined = now }
                if control == .live || now - (joined ?? now) >= 15 {
                    established = true
                    handled = false
                }
            }
            warning = nil
            lost = nil
            lastRemote = nil
            lastPlayback = nil
            return
        }
        guard !handled, joined != nil else { return }
        // One more active poll filters a transient input gap. A verified process exit
        // already confirms departure, including when it follows the last input by a poll.
        if lost == nil { lost = (now, previous) }
        let quit = control == .gone
        guard let lost, quit || now > lost.at else { return }
        if warning == nil {
            let browser = CallSnapshot.browsers.contains(owner)
            // Keep the first loss pending for a delayed transcript or verified exit.
            // Only audio captured by that first missing sample can confirm a short call.
            let tail = previous.remoteEndMS.map { $0 <= lost.activity.audioMS } ?? false
            guard lost.activity.hasRemoteEvidence || tail || (!browser && (established || quit)) else { return }
            warning = Warning(browser ? .uncertain : .call, at: now)
        }
        let recentWords = lastRemote.map { now - $0 < 30 } ?? false
        let playback = now - lost.at < 30 && (lastPlayback.map { now - $0 < 3 } ?? false)
        warning?.holdForAudio(recentWords || playback, at: now)
    }
}
