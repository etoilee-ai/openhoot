import Accelerate
import Foundation

/// Compare the two 20 ms energy envelopes before suppressing speaker bleed.
/// When the room response is ambiguous, compare the words from the same time span.
struct DictationEcho {
    private enum Signal { case playback, local, uncertain }
    private let frame = AudioClip.sampleRate / 50
    private let contextFrames = 250  // Five seconds on either side of the turn.
    private let couplingFrames = 3_000  // Up to one minute of evidence on either side of the room-delay estimate.
    private let lags = -15...60
    private let systemActiveDB: Float = -55
    private var firstFrame = 0, count = 0
    private var micEnergy: Float = 0, systemEnergy: Float = 0
    private var levels: [(mic: Float, system: Float)] = []
    private var alignment: (block: Int, through: Int, lag: Int?)?

    private let meeting: Bool

    // Only the unsettled meeting audio needs a waveform, at 4 kHz on the shared capture clock.
    private static let reduction = 4
    private static let previewRate = AudioClip.sampleRate / reduction
    private static let previewDelay = previewRate * 3 / 10  // Up to 300 ms of preceding playback.
    private var previewStart = 0
    private var previewMic = [Float]()
    private var previewSystem = [Float]()
    private var micSum: Float = 0, systemSum: Float = 0

    init(meeting: Bool = false) { self.meeting = meeting }

    mutating func append(microphone: [Float], system: [Float]) {
        for i in microphone.indices {
            micEnergy += microphone[i] * microphone[i]
            systemEnergy += system[i] * system[i]
            count += 1
            if meeting {
                micSum += microphone[i]
                systemSum += system[i]
                if count.isMultiple(of: Self.reduction) {
                    previewMic.append(micSum / Float(Self.reduction))
                    previewSystem.append(systemSum / Float(Self.reduction))
                    micSum = 0
                    systemSum = 0
                }
            }
            if count == frame {
                levels.append(
                    (
                        10 * log10(max(1e-10, micEnergy / Float(frame))),
                        10 * log10(max(1e-10, systemEnergy / Float(frame)))
                    ))
                count = 0
                micEnergy = 0
                systemEnergy = 0
            }
        }
    }

    mutating func discard(before sample: Int) {
        let drop = min(levels.count, max(0, sample / frame - couplingFrames - 250 - lags.upperBound - firstFrame))
        levels.removeFirst(drop)
        firstFrame += drop
        let settled = min(previewMic.count, sample / Self.reduction - previewStart - Self.previewDelay)
        if settled > 0 {
            previewMic.removeFirst(settled)
            previewSystem.removeFirst(settled)
            previewStart += settled
        }
    }

    /// An untimed decoder can't separate a reply from a delayed copy once it has heard both.
    /// Check each side of a detected pause on the original, unamplified capture clock.
    mutating func endsPlayback(_ preceding: Range<Int>, before next: Range<Int>) -> Bool {
        guard meeting else { return false }
        let rate = Double(AudioClip.sampleRate)
        return signal(from: Double(preceding.lowerBound) / rate, to: Double(preceding.upperBound) / rate) == .playback
            && signal(from: Double(next.lowerBound) / rate, to: Double(next.upperBound) / rate) != .playback
    }

    private mutating func signal(from startSeconds: Double, to endSeconds: Double) -> Signal {
        let start = max(0, Int(startSeconds * 50) - firstFrame)
        let end = min(levels.count, Int((endSeconds * 50).rounded(.up)) - firstFrame)
        guard start < end, let lag = playbackLag(around: firstFrame + (start + end) / 2) else { return .uncertain }
        let signal = assess(start..<end, lag: lag)
        guard meeting, signal == .playback else { return signal }
        // A quiet second voice can sit under a delayed copy. Require a strong match
        // within this turn to suppress it on sound alone.
        let match = correlation(in: start..<end, lag: lag, minimum: 12, matchLevelChanges: true)
        return match >= 0.8 ? .playback : .uncertain
    }

    mutating func isPreviewPlayback(_ turn: DictationTurn, system: [DictationTurn]) -> Bool {
        if isPlayback(turn, system: system) { return true }
        guard meeting else { return false }

        // The mic can open mid-sentence, before either a room delay or matching system words
        // are available. Fit delayed copies of the actual playback within this draft alone.
        let rate = Double(Self.previewRate)
        let start = Int((turn.startSeconds * rate).rounded()) - previewStart
        let end = Int((turn.endSeconds * rate).rounded()) - previewStart
        guard start >= 0, start < end, end <= previewMic.count else { return false }
        guard let onset = previewMic[start..<end].firstIndex(where: { $0 != 0 }),
            onset > 0, end - onset >= Self.previewRate / 4
        else { return false }
        let reference = previewSystem[max(0, onset - Self.previewDelay)..<end]
        guard vDSP.sumOfSquares(reference) > Float(end - onset) * 1e-6 else { return false }
        let mic = Array(previewMic[onset..<end])
        let energy = vDSP.sumOfSquares(mic)
        guard energy > Float(mic.count) * 1e-6 else { return false }
        var residual = mic
        // Subtract the strongest remaining reflection each pass. The first path must
        // explain at least 20% of mic energy, and the combined paths at least 95%.
        for pass in 0..<8 {
            let scores = vDSP.correlate(reference, withKernel: residual)
            let peak = Int(vDSP.indexOfMaximumMagnitude(scores).0)
            let offset = reference.startIndex + peak
            let path = reference[offset..<(offset + mic.count)]
            let power = vDSP.sumOfSquares(path)
            guard power > Float(mic.count) * 1e-6 else { return false }
            let gain = scores[peak] / power
            if pass == 0, power < energy || scores[peak] * gain < energy * 0.2 { return false }
            residual = vDSP.add(multiplication: (path, -gain), residual)
            if vDSP.sumOfSquares(residual) <= energy * 0.05, hasQuietResidual(residual, comparedTo: mic) { return true }
        }
        return false
    }

    // Check 200 ms spans separately so a brief interruption isn't averaged into a long echo.
    private func hasQuietResidual(_ residual: [Float], comparedTo mic: [Float]) -> Bool {
        let window = Self.previewRate / 5
        for i in stride(from: 0, to: mic.count, by: window) {
            let offset = min(i, mic.count - window)
            let span = offset..<(offset + window)
            if vDSP.meanSquare(residual[span]) > max(1e-6, vDSP.meanSquare(mic[span]) * 0.1) { return false }
        }
        return true
    }

    mutating func isPlayback(_ turn: DictationTurn, system: [DictationTurn]) -> Bool {
        let signal = signal(from: turn.startSeconds, to: turn.endSeconds)
        if signal == .playback { return true }

        // Without a convincing acoustic match, a response after the other person stopped is its own turn.
        let nearby = system.filter { $0.startSeconds < turn.endSeconds && $0.endSeconds > turn.startSeconds }
        guard !nearby.isEmpty, turn.endSeconds > turn.startSeconds else { return false }
        let spoken = DictationTrackText.units(turn.text).map(\.key)
        guard spoken.count >= 4 else { return false }
        if signal == .local {
            // Strong local sound only yields to a long verbatim copy with plausible start AND end times.
            return spoken.count >= 6
                && nearby.contains { remote in
                    let delay = turn.startSeconds - remote.startSeconds
                    return (0.3...1.5).contains(delay) && abs(turn.endSeconds - remote.endSeconds) <= 1.5
                        && Self.containsCopy(spoken, in: DictationTrackText.units(remote.text).map(\.key), maxEdits: 0)
                }
        }
        // Small VAD timing errors can make consecutive replies overlap by a frame. Count shared time only once,
        // even when nearby system drafts and settled pieces cover the same interval.
        var covered = 0.0
        var through = turn.startSeconds
        for remote in nearby {
            let end = min(turn.endSeconds, remote.endSeconds)
            covered += max(0, end - max(through, remote.startSeconds))
            through = max(through, end)
        }
        guard covered >= (turn.endSeconds - turn.startSeconds) / 2 else { return false }
        let remote = nearby.flatMap { DictationTrackText.units($0.text).map(\.key) }
        return Self.containsCopy(spoken, in: remote, maxEdits: spoken.count / 5)
    }

    private func assess(_ turn: Range<Int>, lag: Int) -> Signal {
        let start = turn.lowerBound
        let end = turn.upperBound
        let context = max(0, start - contextFrames)..<min(levels.count, end + contextFrames)
        let floor = percentile(levels[context].map(\.mic), 0.1)
        // Estimate speaker gain outside the utterance so someone talking over playback doesn't set it.
        let before = playbackGain(in: context.lowerBound..<start, lag: lag, minimum: 10)
        let after = playbackGain(in: end..<context.upperBound, lag: lag, minimum: 10)
        guard let gain = [before, after].compactMap({ $0 }).max() ?? playbackGain(in: context, lag: lag, minimum: 1)
        else { return .uncertain }

        var active = 0
        var remote = 0
        var activeDuringPlayback = 0
        var local: [Int] = []
        var from = 0
        for index in start..<end {
            let reference = playbackLevel(at: index - lag)
            if reference > systemActiveDB { remote += 1 }
            let mic = levels[index].mic
            guard mic > floor + 6 else { continue }
            active += 1
            if reference > systemActiveDB { activeDuringPlayback += 1 }
            if mic > max(floor, gain + reference) + 9 {
                local.append(index)
                while local[from] <= index - 50 { from += 1 }
                if local.count - from >= 25 { return .local }  // Half a second of independent speech within a second.
            }
        }
        if active < 10 {
            return remote * 2 >= end - start && local.isEmpty ? .playback : .uncertain
        }
        if local.count * 2 >= active { return .local }
        return activeDuringPlayback * 5 >= active * 4 && local.count * 5 <= active ? .playback : .uncertain
    }

    private func playbackGain(in span: Range<Int>, lag: Int, minimum: Int) -> Float? {
        let voiced = span.filter { levels.indices.contains($0 - lag) && levels[$0 - lag].system > systemActiveDB }
        guard voiced.count >= minimum else { return nil }
        let loud = percentile(voiced.map { levels[$0 - lag].system }, 0.5)
        let gains = voiced.filter { levels[$0 - lag].system >= loud }.map {
            levels[$0].mic - playbackLevel(at: $0 - lag)
        }
        return percentile(gains, 0.35)
    }

    private mutating func playbackLag(around absoluteFrame: Int) -> Int? {
        let block = absoluteFrame / 500
        let center = block * 500 + 250 - firstFrame
        let context = max(0, center - couplingFrames)..<min(levels.count, center + couplingFrames)
        let through = firstFrame + min(levels.count, context.upperBound - lags.lowerBound)
        if let alignment, alignment.block == block, alignment.through == through { return alignment.lag }
        var bestLag: Int?
        var bestScore = 0.2
        for lag in lags {
            let score = correlation(in: context, lag: lag, minimum: 25)
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }
        alignment = (block, through, bestLag)
        return bestLag
    }

    private func correlation(
        in context: Range<Int>, lag: Int, minimum: Int, matchLevelChanges: Bool = false
    ) -> Double {
        let lo = max(context.lowerBound, lag)
        let hi = min(context.upperBound, levels.count + lag)
        guard hi > lo else { return 0 }
        var xx = 0.0
        var yy = 0.0
        var xy = 0.0
        var xSum = 0.0
        var ySum = 0.0
        var count = 0
        for index in lo..<hi where levels[index - lag].system > systemActiveDB {
            let x = Double(levels[index].mic)
            let y = Double(levels[index - lag].system)
            xx += x * x
            yy += y * y
            xy += x * y
            xSum += x
            ySum += y
            count += 1
        }
        guard count >= minimum else { return 0 }
        let n = Double(count)
        let xVariance = xx - xSum * xSum / n
        let yVariance = yy - ySum * ySum / n
        guard xVariance > n, yVariance > n else { return 0 }  // Flat envelopes cannot establish a delay.
        let covariance = xy - xSum * ySum / n
        // A fixed speaker gain shifts the mean in dB. After removing it, an echo
        // should rise and fall by the same amounts. Two voices may just fade together.
        if matchLevelChanges { return 2 * covariance / (xVariance + yVariance) }
        return covariance / sqrt(xVariance * yVariance)
    }

    private func playbackLevel(at source: Int) -> Float {
        // The acoustic path can straddle a frame, followed by up to 160 ms of reverberation.
        var level: Float = -100
        for offset in -1...8 where levels.indices.contains(source - offset) {
            level = max(level, levels[source - offset].system - 1.5 * Float(abs(offset)))
        }
        return level
    }

    private func percentile(_ values: [Float], _ fraction: Double) -> Float {
        let sorted = values.sorted()
        return sorted[Int(Double(sorted.count - 1) * fraction)]
    }

    /// Minimum edit distance from the entire mic phrase to a contiguous part of the remote transcript.
    /// Remote words before or after the phrase are free. Order and additional mic words matter.
    private static func containsCopy(_ spoken: [String], in remote: [String], maxEdits: Int) -> Bool {
        guard remote.count >= spoken.count - maxEdits else { return false }
        var previous = [Int](repeating: 0, count: remote.count + 1)
        var row = previous
        for (i, word) in spoken.enumerated() {
            row[0] = i + 1
            for j in remote.indices {
                let substitution = previous[j] + (word == remote[j] ? 0 : 1)
                row[j + 1] = min(substitution, previous[j + 1] + 1, row[j] + 1)
            }
            swap(&row, &previous)
        }
        return previous.contains { $0 <= maxEdits }
    }
}
