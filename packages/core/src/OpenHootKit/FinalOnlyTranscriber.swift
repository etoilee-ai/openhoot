import Foundation
import OpenHootModelLibrary

/// OpenHootKit's 0× mode uses the full recording and the model's offline context.
final class FinalOnlyTranscriber: LocalTranscriptionSession {
    private let model: LocalSpeechModel
    private let recognizer: any LocalRecognizer
    private var decodeLimit: Int
    private var samples: [Float] = []
    private var offset = 0
    private var previous = ""
    private var segments: [LiveSegmentEvent] = []
    private var incomplete = false

    init(model: LocalSpeechModel, recognizer: any LocalRecognizer) {
        self.model = model
        self.recognizer = recognizer
        decodeLimit = recognizer.maxRecordingSamplesPerDecode
    }

    func append(_ packet: [Float]) throws -> [LiveSegmentEvent] {
        samples += packet
        // OpenHoot allows longer dictations. Bound the retained PCM while keeping all text until stop.
        while samples.count > 120 * AudioClip.sampleRate { try decodePrefix() }
        return []
    }

    func finish() throws -> [LiveSegmentEvent] {
        while !samples.isEmpty { try decodePrefix() }
        if incomplete { throw IncompleteLocalTranscript(segments: segments) }
        return segments
    }

    private func decodePrefix() throws {
        try Task.checkCancellation()
        let end = samples.count <= decodeLimit ? samples.count : quietestBoundary(upTo: decodeLimit)
        let chunk = samples[..<end]
        if chunk.contains(where: { abs($0) > 0.0001 }) {
            let text: String
            do {
                text = try recognizer.decodeIfLongEnough(chunk, options: model)
            } catch OpenHootKitError.outputTruncated(let prefix) {
                // Retry the same PCM in smaller windows. Bound retries on pathological short audio.
                if end / 2 >= max(AudioClip.sampleRate, recognizer.minSamplesPerDecode) {
                    decodeLimit = end / 2
                    return
                }
                incomplete = true
                text = prefix
            }
            if !text.isEmpty {
                let separation = AudioStreamTranscriber.separator(after: previous, before: text)
                segments.append(.final(samples: offset..<(offset + end), text: separation + text))
                previous = text
            }
        }
        offset += end
        samples.removeFirst(end)
    }

    private func quietestBoundary(upTo limit: Int) -> Int {
        let minimum = recognizer.minSamplesPerDecode
        let searchSamples = 4 * AudioClip.sampleRate
        let context = min(searchSamples, limit / 2)
        let tailContext = minimum > 1 ? max(minimum, context) : minimum
        let preferredEnd = min(limit, samples.count - tailContext)
        let window = min(AudioClip.sampleRate / 50, preferredEnd)
        let earliest = max(preferredEnd - searchSamples, max(window, preferredEnd / 2))
        func energy(at boundary: Int) -> Float {
            samples[(boundary - window)..<boundary].reduce(Float.zero) { $0 + $1 * $1 }
        }
        var best = (boundary: preferredEnd, score: energy(at: preferredEnd))
        for boundary in stride(from: preferredEnd - window, through: earliest, by: -window) {
            let score = energy(at: boundary)
            if score < best.score { best = (boundary, score) }
        }

        // A later pause can win if it is quieter in proportion to the tail context it gives up.
        let latest = min(limit, samples.count - minimum)
        guard latest > preferredEnd, best.score > 0 else { return best.boundary }
        let fullContextEnergy = best.score
        for boundary in stride(from: latest, to: preferredEnd, by: -window) {
            let fractionLost = Float(boundary - preferredEnd) / Float(tailContext - minimum)
            let score = energy(at: boundary) + fractionLost * fullContextEnergy
            if score < best.score { best = (boundary, score) }
        }
        return best.boundary
    }
}
