import Foundation
import OpenHootContracts
import OpenHootInterface

/// Counters on the current recording only. No audio or transcript is kept by the detector.
package struct MeetingActivity {
    var packets = 0
    var speech = 0
    var remote = 0
    var playbackSamples = 0

    mutating func received(_ pcm: Data) {
        guard pcm.count >= 4 else { return }
        packets += 1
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
            if turn.source != .microphone { remote += 1 }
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
            resumed = paused ? nil : now
        }
    }

    package private(set) var owner: String?
    package private(set) var warning: Warning?
    private let start: TimeInterval
    private var candidate: (owner: String, since: TimeInterval)?
    private var joined: TimeInterval?
    private var established = false
    private var lost: TimeInterval?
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
        let capturing = activity.packets != previous.packets
        let speaking = activity.speech != previous.speech
        if activity.remote != previous.remote { lastRemote = now }
        if activity.playbackSamples != previous.playbackSamples { lastPlayback = now }
        previous = activity

        guard let snapshot else {
            resetConfirmation()
            return false
        }
        if let device, device != snapshot.device { resetConfirmation() }
        device = snapshot.device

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
        guard let warning, warning.remaining(at: now) <= 0 else { return false }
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
        if snapshot.inputs.contains(owner) || control == .live {
            // Only observed presence can establish a call. Time spent missing, asleep or
            // waiting for a device must never turn a short input test into a long call.
            if control == .waiting && !established {
                joined = nil
            } else if control != .waiting {
                if joined == nil { joined = now }
                if control == .live || now - (joined ?? now) >= 15 {
                    established = true
                    handled = false
                }
            }
            warning = nil
            lost = nil
            return
        }
        guard !handled, joined != nil else { return }
        let since = lost ?? now
        lost = since
        let browser = CallSnapshot.browsers.contains(owner)
        let remoteEvidence = previous.remote > 0 || previous.playbackSamples >= 3 * 16_000
        guard !browser || remoteEvidence else { return }
        let quit = control == .gone
        // A short microphone test or an abandoned preview is not an established call.
        guard established || quit || remoteEvidence else {
            joined = nil
            return
        }
        let fast =
            quit
            || (remoteEvidence
                && ["com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp"].contains(owner))
        let delay = fast ? 2.0 : (browser || !remoteEvidence ? 5.5 : 3.5)
        let recentWords = lastRemote.map { now - $0 < 30 } ?? false
        let playback = now - since < 30 && (lastPlayback.map { now - $0 < 3 } ?? false)
        guard !recentWords, !playback, now - since >= delay else {
            warning = nil
            return
        }
        if warning == nil { warning = Warning(browser ? .uncertain : .call, at: now) }
    }
}
