import Foundation
import OpenHootModelLibrary

protocol LocalRecognizer: AnyObject {
    var minSamplesPerDecode: Int { get }
    var maxChunkSamples: Int { get }
    var maxRecordingSamplesPerDecode: Int { get }
    func recognizeDictation(_ samples: ArraySlice<Float>, options: LocalSpeechModel, offset: Int) throws
        -> DictationRecognition
    func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String
}

extension LocalRecognizer {
    func recognizeDictation(_ samples: ArraySlice<Float>, options: LocalSpeechModel, offset: Int) throws
        -> DictationRecognition
    {
        DictationRecognition(text: try decodeIfLongEnough(samples, options: options))
    }
    var minSamplesPerDecode: Int { 1 }
    var maxRecordingSamplesPerDecode: Int { maxChunkSamples }

    func decodeIfLongEnough(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
        guard samples.count >= minSamplesPerDecode else { return "" }
        return try decode(samples, options: options)
    }
}

protocol LocalTranscriptionSession: AnyObject {
    var channelCount: Int { get }
    func append(_ samples: [Float]) throws -> [LiveSegmentEvent]
    func finish() throws -> [LiveSegmentEvent]
}

extension LocalTranscriptionSession {
    var channelCount: Int { 1 }
}

/// One live capture, serialized by LocalTranscriptionProvider. Keep the current utterance on
/// its original sample clock; OpenHoot's transcript already owns all finalized segments.
final class AudioStreamTranscriber: LocalTranscriptionSession {
    private let preset: StreamingPreset?
    private let voicePreview: StreamingPreset?
    private let options: LocalSpeechModel
    private let recognizer: any LocalRecognizer
    private let detector: SpeechDetector
    private let offlinePartials: Bool
    private let native: GGUFRecognizer?
    private var segmenter: SpeechSegmenter
    private var buffer: [Float] = []
    private var bufferStart = 0
    private var fedThrough: Int?
    private var lastPreview: (end: Int, nextDue: Int, truncated: Bool)?
    private(set) var incomplete = false
    var speaking: Bool { segmenter.active != nil }
    private var draft = StreamingText.empty
    private var previousText = ""
    private var received = 0

    init(
        model: LocalSpeechModel, recognizer: any LocalRecognizer, offlinePartials: Bool,
        minimumPauseMS: Int = 0, dictationSpeed: LiveTextSpeed? = nil, voiceSession: Bool = false
    ) throws {
        options = model
        self.recognizer = recognizer
        let gguf = recognizer as? GGUFRecognizer
        let defaultPreset: StreamingPreset
        switch gguf?.model.streamingMode {
        case .qwenMetal:
            native = offlinePartials ? gguf : nil
            defaultPreset = GGUFRecognizer.qwenPreset
        default:
            native = gguf?.model.streamingMode == .otherNative ? gguf : nil
            defaultPreset = model.defaultStreamingPreset ?? .windowedDefault
        }
        preset = dictationSpeed.flatMap { defaultPreset.scaled(by: $0, choices: model.streamingPresets ?? []) }
        // Keep dictation, review and recording settings independent. A live instruction
        // needs overlapping drafts before the end of a phrase, including on a windowed model.
        if voiceSession && (native == nil || gguf?.model.streamingMode == .qwenMetal) {
            voicePreview = StreamingPreset(firstPreviewMs: 560, minDecodeIntervalMs: 480)
        } else {
            voicePreview = nil
        }
        self.offlinePartials = offlinePartials
        detector = try SpeechDetector()
        segmenter = SpeechSegmenter(
            frameSamples: detector.frameSamples, maxSamples: recognizer.maxChunkSamples,
            minimumPauseMS: minimumPauseMS, dictation: preset != nil, voiceSession: voiceSession)
    }

    func append(_ samples: [Float]) throws -> [LiveSegmentEvent] {
        buffer.append(contentsOf: samples)
        received += samples.count
        return try process(detector.feed(samples), through: received, finishing: false)
    }

    func finish() throws -> [LiveSegmentEvent] {
        guard received > 0 else { return [] }
        let events = try process(detector.finish(), through: received, finishing: true)
        if incomplete { throw IncompleteLocalTranscript(segments: events) }
        return events
    }

    private func process(_ probabilities: [Float], through end: Int, finishing: Bool) throws -> [LiveSegmentEvent] {
        var segments = segmenter.accept(probabilities, through: end)
        if finishing { segments += segmenter.finish() }
        var events: [LiveSegmentEvent] = []
        for segment in segments {
            switch segment {
            case .window(let range):
                if let event = try seal(range) { events.append(event) }
            case .utteranceEnded(let range):
                events.append(.utteranceEnded(samples: range))
            }
        }
        if !finishing, let active = segmenter.previewWindow, try updateDraft(in: active) {
            let text = draft.displayed
            let seam = Self.separator(after: previousText, before: text)
            events.append(.partial(startSample: active.lowerBound, text: seam + text))
        }
        let keep = finishing ? end : segmenter.retainFrom
        buffer.removeFirst(keep - bufferStart)
        bufferStart = keep
        return events
    }

    private func updateDraft(in range: Range<Int>) throws -> Bool {
        if let native { return try feed(native, range: range) }
        let timing = voicePreview ?? preset ?? .windowedDefault
        let due = lastPreview?.nextDue ?? (range.lowerBound + timing.firstPreviewSamples)
        guard offlinePartials, range.upperBound >= due else { return false }
        let (result, decodeMs) = try timed { try decodeWindow(range) }
        lastPreview = (
            range.upperBound, timing.nextPreview(after: range.upperBound, decodeMs: decodeMs), result.truncated
        )
        let text = result.text
        let changed = draft.tentative != text
        draft = StreamingText(full: text, committed: "", tentative: text)
        return changed
    }

    private func decode(_ range: Range<Int>) throws -> String {
        let samples = buffer[(range.lowerBound - bufferStart)..<(range.upperBound - bufferStart)]
        return try recognizer.decodeIfLongEnough(samples, options: options)
    }

    private func decodeWindow(_ range: Range<Int>) throws -> (text: String, truncated: Bool) {
        do { return (try decode(range), false) } catch OpenHootKitError.outputTruncated(let prefix) where preset != nil
        {
            return (prefix, true)
        }
    }

    /// Feed only the not-yet-submitted PCM from this utterance.
    private func feed(_ native: GGUFRecognizer, range: Range<Int>) throws -> Bool {
        if fedThrough == nil { try native.beginStream(options: options, preset: voicePreview ?? preset) }
        let start = fedThrough ?? range.lowerBound
        guard start < range.upperBound else { return false }
        let text = try native.feedStream(buffer[(start - bufferStart)..<(range.upperBound - bufferStart)])
        fedThrough = range.upperBound
        guard let text else { return false }
        if native.model.streamingMode == .qwenMetal {
            let previous = draft.displayed
            draft = draft.updatingWindow(with: text.full)
            // OpenHoot publishes a single revisable string. A stability-only change needs no event.
            return draft.displayed != previous
        }
        let changed = text.committed != draft.committed || text.tentative != draft.tentative
        draft = text
        return changed
    }

    private func seal(_ range: Range<Int>) throws -> LiveSegmentEvent? {
        let hadDraft = !draft.committed.isEmpty || !draft.tentative.isEmpty
        let text: String
        if let native {
            text = try finishNativeStream(native, in: range)
        } else {
            let result: (text: String, truncated: Bool)
            if let preview = lastPreview, preview.end == range.upperBound {
                result = (draft.tentative, preview.truncated)
            } else {
                result = try decodeWindow(range)
            }
            text = result.text
            if result.truncated { incomplete = true }
            lastPreview = nil
        }
        draft = .empty
        // An empty final clears a previously published hypothesis for this segment.
        guard !text.isEmpty || hadDraft else { return nil }
        let seam = Self.separator(after: previousText, before: text)
        if !text.isEmpty { previousText = text }
        return .final(samples: range, text: seam + text)
    }

    private func finishNativeStream(_ native: GGUFRecognizer, in range: Range<Int>) throws -> String {
        if native.model.streamingMode == .qwenMetal, fedThrough != range.upperBound {
            // VAD can seal between feeds. Decode exactly that range once, without a last-minute preview.
            native.resetStream()
            fedThrough = nil
            return try decode(range)
        }
        _ = try feed(native, range: range)
        let final = try native.finishStream()
        native.resetStream()
        fedThrough = nil
        guard final.isEmpty, native.model.streamingMode != .qwenMetal else { return final }

        // Every sealed range contains detected speech. Retry just that range on the idle recognizer.
        do {
            return try decode(range)
        } catch OpenHootKitError.inferenceFailed {
            return final
        }
    }

    static func separator(after prefix: String, before suffix: String) -> String {
        guard let last = prefix.unicodeScalars.last, !last.properties.isWhitespace,
            let first = suffix.unicodeScalars.first, !first.properties.isWhitespace
        else { return "" }
        return first.properties.isIdeographic || (0x3000...0x30ff).contains(first.value) ? "" : " "
    }
}
