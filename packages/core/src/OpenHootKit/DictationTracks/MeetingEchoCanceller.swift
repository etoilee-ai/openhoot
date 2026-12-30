import Accelerate
import Foundation

/// Estimate and subtract delayed speaker copies before meeting mic gain, VAD and recognition.
struct MeetingEchoCanceller {
    private static let block = AudioClip.sampleRate / 10
    private static let maxDelay = AudioClip.sampleRate * 3 / 10
    private static let frame = AudioClip.sampleRate / 50
    private var pendingMic = [Float]()
    private var pendingSystem = [Float]()
    private var reference = [Float](repeating: 0, count: maxDelay + block)
    private var previousEcho = [Float]()

    private struct Path {
        let delay: Int
        let gain: Float
    }
    private var paths = [Path]()
    private var lowPass = false
    private var residualFloor: Float = 0
    private var roomDelay: Int?
    private static let transformSize = 2_048
    private let spectrum: vDSP.DiscreteFourierTransform<Float>

    init() throws {
        spectrum = try vDSP.DiscreteFourierTransform(
            count: Self.transformSize, direction: .forward, transformType: .complexComplex, ofType: Float.self)
    }

    /// Keep the same partial block on both tracks. Stop drains it without padding.
    mutating func append(microphone: [Float], system: [Float], finishing: Bool = false)
        -> [(mic: [Float], system: [Float])]
    {
        pendingMic += microphone
        pendingSystem += system
        let count = finishing ? pendingMic.count : pendingMic.count / Self.block * Self.block
        var blocks: [(mic: [Float], system: [Float])] = []
        for start in stride(from: 0, to: count, by: Self.block) {
            let span = start..<min(count, start + Self.block)
            let playback = Array(pendingSystem[span])
            reference += playback
            blocks.append((cancel(Array(pendingMic[span])), playback))
            reference.removeFirst(span.count)
        }
        pendingMic.removeFirst(count)
        pendingSystem.removeFirst(count)
        return blocks
    }

    private mutating func cancel(_ mic: [Float]) -> [Float] {
        let energy = vDSP.sumOfSquares(mic)
        guard mic.count >= Self.frame, energy > Float(mic.count) * 1e-6, vDSP.meanSquare(reference) > 1e-7 else {
            previousEcho = []
            return mic
        }

        // Also try a triangular low-pass filter for speakers that roll off the treble.
        let sums = vDSP.slidingWindowSum([0, 0] + reference + [0, 0], usingWindowLength: 3)
        let low = vDSP.multiply(1 / Float(9), vDSP.slidingWindowSum(sums, usingWindowLength: 3))
        func predict(_ paths: [Path], from signal: [Float]) -> (samples: [Float], match: Float) {
            var copy = [Float](repeating: 0, count: mic.count)
            for path in paths {
                let end = signal.count - path.delay
                copy = vDSP.add(multiplication: (signal[(end - mic.count)..<end], path.gain), copy)
            }
            // Estimate a common volume change. Don't amplify the estimate to chase a second voice.
            let dot = max(0, vDSP.dot(mic, copy))
            let gain = dot / max(vDSP.sumOfSquares(copy), 1e-10)
            let match = dot * gain / energy
            return (match > 0.8 ? vDSP.multiply(gain, copy) : copy, match)
        }

        var echo = predict(paths, from: lowPass ? low : reference)
        if echo.match < 0.99 && mic.count >= Self.block / 2 {
            // Periodic sounds can match several delays. Include one previous echo block
            // for disambiguation, but validate on the current, unfiltered mic alone.
            let target = previousEcho + mic
            for filtered in [lowPass, !lowPass] {
                let signal = filtered ? low : reference
                let window = signal.suffix(Self.maxDelay + target.count)
                guard let candidate = Self.fit(target, to: window) else { continue }
                let next = predict(candidate, from: signal)
                // Replace the room response only if it explains 90% of mic power and
                // reduces the previous error by at least 30%. Freeze it during double talk.
                guard next.match > 0.9, 1 - next.match < (1 - echo.match) * 0.7 else { continue }
                paths = candidate
                lowPass = filtered
                echo = next
                residualFloor = min(0.1, max(0.003, (1 - next.match) * 10))
                if next.match > 0.995 { break }
            }
        }
        previousEcho = echo.match > 0.9 ? mic : []
        // If a precise room response is still present, keep its residual for double talk.
        // A diffuse response can share the direct path but leave substantial late energy.
        let reliable = echo.match >= 0.2 && residualFloor < 0.05
        if !reliable, echo.match < 0.9, reverberation(mic) {
            return [Float](repeating: 0, count: mic.count)
        }
        guard !paths.isEmpty else { return mic }
        if echo.match <= 0.8 {
            // A loud reply can dominate overall energy. Test the learned paths against
            // fine waveform detail, without increasing their gain during the reply.
            let detail = Self.emphasize(mic[...])
            let predicted = Self.emphasize(echo.samples[...])
            let dot = vDSP.dot(detail, predicted)
            let gain = dot / max(vDSP.sumOfSquares(predicted), 1e-10)
            guard gain > 0, dot * gain > vDSP.sumOfSquares(detail) * 0.005 else { return mic }
            echo.samples = vDSP.multiply(min(1, gain), echo.samples)
        }

        // Leave room for distortion relative to the measured fit error. An accurate
        // prediction needs very little suppression, so even a quiet reply can break through.
        var residual = vDSP.subtract(mic, echo.samples)
        for start in stride(from: 0, to: mic.count, by: Self.frame) {
            let span = start..<min(start + Self.frame, mic.count)
            let level = vDSP.meanSquare(mic[span])
            let error = vDSP.meanSquare(residual[span])
            if error < max(1e-6, level * residualFloor) {
                residual[span] = ArraySlice(repeating: 0, count: span.count)
            } else if error > level * 1.05 {
                residual[span] = mic[span]
            }
        }
        return residual
    }

    // In a diffuse room, no small set of paths accounts for all the reflections.
    // Require both a direct acoustic path and similar energy across frequency bands.
    private mutating func reverberation(_ mic: [Float]) -> Bool {
        guard mic.count >= Self.block / 2 else { return false }
        let white = Self.emphasize(reference.suffix(Self.maxDelay + mic.count))
        let kernel = Self.emphasize(mic[...])
        let energy = vDSP.sumOfSquares(kernel)
        let explained = Self.correlate(white, kernel: kernel, energy: energy)
        var offset = Int(vDSP.indexOfMaximum(explained).0)
        // Accept a weaker peak only within half a millisecond of a previously
        // supported delay. Re-center on every match to follow clock drift.
        if let roomDelay {
            let center = Self.maxDelay - roomDelay
            let range = max(0, center - 8)...min(Self.maxDelay, center + 8)
            let near = range.lowerBound + Int(vDSP.indexOfMaximum(explained[range]).0)
            if explained[near] > 0.05 * energy { offset = near }
        }
        let delay = Self.maxDelay - offset
        let aligned = roomDelay.map { abs($0 - delay) <= 8 } ?? false
        guard explained[offset] > (aligned ? 0.05 : 0.2) * energy else { return false }
        let end = reference.count - delay
        // Include 28 ms of preceding playback for late reflections. Compare normalized
        // magnitudes in 62.5 Hz bands to allow coloration but reject a different voice.
        let size = Self.transformSize
        let playback = reference[(end - size)..<end]
        guard vDSP.meanSquare(mic) < vDSP.meanSquare(playback) * 0.5 else { return false }
        func bands(_ samples: [Float]) -> [Float] {
            let bins = spectrum.transform(real: samples, imaginary: [Float](repeating: 0, count: size))
            let power = vDSP.add(vDSP.square(bins.real), vDSP.square(bins.imaginary))
            let sums = vDSP.downsample(
                power.prefix(size / 2), decimationFactor: 8, filter: [Float](repeating: 1, count: 8))
            return vForce.sqrt(vDSP.divide(sums, max(1e-10, vDSP.sum(sums))))
        }
        let padded = mic + [Float](repeating: 0, count: size - mic.count)
        guard vDSP.dot(bands(padded), bands(Array(playback))) > 0.84 else { return false }
        roomDelay = delay
        return true
    }

    private static func emphasize(_ samples: ArraySlice<Float>) -> [Float] {
        vDSP.add(multiplication: (samples.dropLast(), -0.92), samples.dropFirst())
    }

    private static func correlate(_ signal: [Float], kernel: [Float], energy: Float) -> [Float] {
        let powers = vDSP.slidingWindowSum(vDSP.square(signal), usingWindowLength: kernel.count)
        var scores = [Float](repeating: 0, count: powers.count)
        vDSP.correlate(signal, withKernel: kernel, result: &scores)
        return vDSP.divide(vDSP.square(scores), vDSP.add(energy * 0.01, powers))
    }

    /// Matching pursuit: find the delayed copy that explains the most remaining power.
    /// Pre-emphasis sharpens the correlation peaks. Normalize each delay separately so
    /// a loud preceding syllable can't win by volume alone.
    private static func fit(_ mic: [Float], to reference: ArraySlice<Float>) -> [Path]? {
        let white = emphasize(reference)
        var residual = emphasize(mic[...])
        let energy = vDSP.sumOfSquares(residual)
        var paths = [Path]()
        for pass in 0..<10 {
            let explained = correlate(white, kernel: residual, energy: energy)
            let offset = Int(vDSP.indexOfMaximum(explained).0)
            if pass == 0 && explained[offset] < energy * 0.18 { return nil }
            if pass > 0, explained[offset] < 0.02 * energy, vDSP.sumOfSquares(residual) > 0.25 * energy { return nil }
            let copy = white[offset..<(offset + residual.count)]
            let gain = vDSP.dot(copy, residual) / max(vDSP.sumOfSquares(copy), 1e-10)
            guard abs(gain) <= 1 else { return nil }
            paths.append(Path(delay: maxDelay - offset, gain: gain))
            residual = vDSP.add(multiplication: (copy, -gain), residual)
            if vDSP.sumOfSquares(residual) < energy * 0.0005 { break }
        }
        return paths
    }
}
