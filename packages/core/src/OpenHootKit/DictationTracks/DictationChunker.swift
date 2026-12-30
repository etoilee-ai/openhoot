import Accelerate
import Foundation
import OpenHootModelLibrary

/// All positions use one track's 16 kHz capture clock, independent of packet boundaries.
struct DictationChunk {
    let start: Int
    let freshStart: Int
    let end: Int
    let trailingOverlap: Int
    let samples: [Float]

    static func hasSignal(_ samples: [Float]) -> Bool {
        let frame = AudioClip.sampleRate / 50
        for start in stride(from: 0, to: samples.count, by: frame) {
            let block = samples[start..<min(start + frame, samples.count)]
            if vDSP.meanSquare(block) >= 1e-6 { return true }
        }
        return false
    }
}

/// Use the second loudest 20 ms frame of each second so a single click does not set the mic gain.
private struct MicrophoneLevel {
    private var loudest: Float = -120, second: Float = -120
    private var recent: [Float] = []
    private var frames = 0

    mutating func observe(_ db: Float) {
        if db >= loudest {
            second = loudest
            loudest = db
        } else if db > second {
            second = db
        }
        frames += 1
        if frames == 50 {
            recent.append(second)
            if recent.count > 60 { recent.removeFirst() }
            frames = 0
            loudest = -120
            second = -120
        }
    }

    func raise(_ samples: inout [Float]) {
        let level = max(second, recent.max() ?? -120)
        guard level >= -60, level < -35, DictationChunk.hasSignal(samples) else { return }
        let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
        let gain = min(pow(10, min(30, -20 - level) / 20), 0.891 / peak)
        if gain > 1 { for index in samples.indices { samples[index] *= gain } }
    }
}

/// Each track measures pauses on consecutive 20 ms frames, even when capture packets split a frame.
struct DictationChunker {
    private static let rate = AudioClip.sampleRate
    private static let frame = rate / 50
    private var buffer: [Float] = []
    private(set) var bufferStart = 0
    private(set) var freshStart = 0
    private var analyzed = 0
    private var floorDB: Float?
    private var heardSpeech = false
    private var silentFrames = 0
    private var earlyPause: Int?
    private var microphoneLevel: MicrophoneLevel?
    private let cadence: StreamingPreset?
    private var nextPreview = 0
    private var lastPreviewSpeech = 0

    private var meeting: SpeechSegmenter?
    private var gainTail = [Float]()

    init(source: DictationSource, cadence: StreamingPreset?, meetingFrameSamples: Int? = nil) {
        meeting = meetingFrameSamples.map(SpeechSegmenter.init(meetingFrameSamples:))
        self.cadence = cadence
        if source == .microphone { microphoneLevel = MicrophoneLevel() }
    }

    mutating func append(_ samples: [Float], finishing: Bool) -> [DictationChunk] {
        buffer.append(contentsOf: samples)
        let end = bufferStart + buffer.count
        var chunks: [DictationChunk] = []
        while analyzed + Self.frame <= end {
            let offset = analyzed - bufferStart
            let frame = buffer[offset..<(offset + Self.frame)]
            let level = Self.levelDB(frame)
            if microphoneLevel != nil {
                microphoneLevel?.observe(10 * log10(max(vDSP.meanSquare(frame), 1e-12)))
            }
            analyzed += Self.frame
            if let pause = observePause(level), pause >= freshStart + 3 * Self.rate {
                if pause >= freshStart + 6 * Self.rate {
                    chunks.append(take(through: pause, overlap: 0))
                } else {
                    earlyPause = pause
                }
            }
            let limit = freshStart + 14 * Self.rate
            if analyzed >= limit {
                if let cut = breathBoundary(through: limit) ?? earlyPause {
                    chunks.append(take(through: cut, overlap: 0))
                } else {
                    chunks.append(take(through: limit, overlap: 2 * Self.rate))
                }
            }
        }
        // A hard cut leaves two seconds of context for recognizing even a very short ending.
        if finishing, end > freshStart, buffer.count >= Self.rate * 3 / 10 {
            chunks.append(take(through: end, overlap: 0))
        }
        return chunks
    }

    /// Never amplify the raw signal used for echo detection.
    mutating func meetingInput(_ samples: [Float]) -> [Float] {
        guard microphoneLevel != nil else { return samples }
        gainTail += samples
        let count = gainTail.count / Self.frame * Self.frame
        for offset in stride(from: 0, to: count, by: Self.frame) {
            let frame = gainTail[offset..<(offset + Self.frame)]
            microphoneLevel?.observe(10 * log10(max(vDSP.meanSquare(frame), 1e-12)))
        }
        gainTail.removeFirst(count)
        return forRecognition(samples)
    }

    /// Both tracks' detectors advance together before either track chooses where to cut.
    mutating func appendMeeting(
        _ samples: [Float], probabilities: [Float], otherTrack: [Float], finishing: Bool
    ) -> [DictationChunk] {
        buffer.append(contentsOf: samples)
        analyzed += samples.count
        var chunks: [DictationChunk] = []
        let events = meeting!.accept(probabilities, through: analyzed, otherTrack: otherTrack)
        for case .window(let window) in events {
            consume(window, closed: true, into: &chunks)
        }
        if let active = meeting?.active {
            consume(active, closed: finishing, into: &chunks)
        }
        discard(before: finishing ? analyzed : meeting!.retainFrom)
        return chunks
    }

    private mutating func consume(_ speech: Range<Int>, closed: Bool, into chunks: inout [DictationChunk]) {
        discard(before: speech.lowerBound)
        while speech.upperBound - freshStart >= 14 * Self.rate {
            let end = freshStart + 14 * Self.rate
            if let breath = breathBoundary(through: end) {
                chunks.append(take(through: breath, overlap: 0))
            } else {
                chunks.append(take(through: end, overlap: closed && end == speech.upperBound ? 0 : 2 * Self.rate))
            }
        }
        if closed && speech.upperBound > freshStart {
            chunks.append(take(through: speech.upperBound, overlap: 0))
        }
    }

    private mutating func discard(before start: Int) {
        guard start > bufferStart else { return }
        buffer.removeFirst(start - bufferStart)
        bufferStart = start
        freshStart = max(freshStart, start)
    }

    private mutating func observePause(_ level: Float) -> Int? {
        let floor: Float
        if let floorDB, level >= floorDB {
            floor = floorDB + 0.06
        } else {
            floor = max(-90, level)
        }
        floorDB = floor
        if level > max(-55, floor + 12) {
            heardSpeech = true
            silentFrames = 0
            return nil
        }
        silentFrames += 1
        let length = analyzed - freshStart
        let requiredFrames = length >= 8 * Self.rate ? 24 : 30  // 480 ms or 600 ms.
        guard heardSpeech, length >= 3 * Self.rate, silentFrames >= requiredFrames else { return nil }
        let midpoint = analyzed - silentFrames * Self.frame / 2
        heardSpeech = false
        silentFrames = 0
        return midpoint
    }

    /// Remove the steady microphone offset before measuring the frame against the room noise.
    private static func levelDB(_ frame: ArraySlice<Float>) -> Float {
        var mean: Float = 0
        var deviation: Float = 0
        frame.withUnsafeBufferPointer { samples in
            if let base = samples.baseAddress {
                vDSP_normalize(base, 1, nil, 1, &mean, &deviation, vDSP_Length(samples.count))
            }
        }
        return deviation.isFinite ? 20 * log10(max(deviation, 1e-9)) : 0
    }

    /// At the ceiling, prefer the quietest sustained breath after six seconds.
    /// Equally quiet candidates favor the longer breath, then the earlier one.
    private func breathBoundary(through end: Int) -> Int? {
        let levels = stride(from: freshStart - bufferStart, to: end - bufferStart, by: Self.frame).map {
            Self.levelDB(buffer[$0..<($0 + Self.frame)])
        }
        let active = levels.sorted()[levels.count * 4 / 5]
        guard active > -55 else { return nil }
        var best: (level: Int, width: Int, cut: Int)?
        var index = 6 * Self.rate / Self.frame
        while index < levels.count {
            guard levels[index] <= active - 10 else {
                index += 1
                continue
            }
            let start = index
            while index < levels.count && levels[index] <= active - 10 { index += 1 }
            let width = index - start
            guard width >= 8 else { continue }
            let middle = start + width / 2
            let center = levels[(middle - 4)..<(middle + 4)]
            let score = Int((center.reduce(Float.zero) { $0 + max($1, -80) } * 10 / 8).rounded())
            if let best, (best.level, -best.width) <= (score, -width) { continue }
            best = (score, width, freshStart + middle * Self.frame)
        }
        return best?.cut
    }

    func preview(lastSpeech: Int) -> DictationChunk? {
        guard let cadence, lastSpeech > max(freshStart, lastPreviewSpeech),
            analyzed >= max(nextPreview, freshStart + cadence.firstPreviewSamples)
        else { return nil }
        return window(through: analyzed, overlap: 0)
    }

    mutating func previewed(through end: Int, lastSpeech: Int, decodeMs: Double) {
        lastPreviewSpeech = lastSpeech
        nextPreview = cadence?.nextPreview(after: end, decodeMs: decodeMs) ?? end
    }

    func forRecognition(_ samples: [Float]) -> [Float] {
        var input = samples
        microphoneLevel?.raise(&input)
        return input
    }

    private func window(through end: Int, overlap: Int) -> DictationChunk {
        DictationChunk(
            start: bufferStart, freshStart: freshStart, end: end, trailingOverlap: overlap,
            samples: forRecognition(Array(buffer.prefix(end - bufferStart))))
    }

    private mutating func take(through end: Int, overlap: Int) -> DictationChunk {
        let chunk = window(through: end, overlap: overlap)
        buffer.removeFirst(end - overlap - bufferStart)
        bufferStart = end - overlap
        freshStart = end
        earlyPause = nil
        nextPreview = 0
        lastPreviewSpeech = end
        return chunk
    }
}
