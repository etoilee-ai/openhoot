import Foundation
import OpenHootModelLibrary

/// A finalized window from one local decoder session. The original bytes are
/// needed to rebase locations after the app joins and formats the windows.
package struct LocalRecognitionRisk: Sendable {
    package struct Position: Sendable {
        package let bytes: Range<Int>
        package let risk: Double
    }
    package let text: String
    package let score: Double
    package let positions: [Position]
}

package enum TrackCapture: Equatable, Sendable {
    case dictation(speed: LiveTextSpeed, systemAudio: Bool)
    case meeting

    package var systemAudio: Bool {
        switch self {
        case .dictation(_, let systemAudio): systemAudio
        case .meeting: true
        }
    }

    var speed: LiveTextSpeed {
        switch self {
        case .dictation(let speed, _): speed
        case .meeting: .standard
        }
    }
}

/// Both inputs share a capture clock and a recognizer. Each track chooses its own audio cuts.
final class DictationTrackTranscriber: LocalTranscriptionSession {
    private struct Track {
        var chunks: DictationChunker
        var activity: DictationSpeechActivity?
        var transcript: DictationTranscriptTrack
        var draft: [DictationTurn] = []
    }

    let channelCount: Int
    let meeting: Bool
    private let model: LocalSpeechModel
    private let recognizer: any LocalRecognizer
    private let detector: SpeechDetector
    private let showsLiveText: Bool
    private var earlyReview: Bool
    private var samplesReceived = 0
    private var tracks: [Track]
    private var pending: [DictationTurn] = []
    private var canceller: MeetingEchoCanceller?
    private var assembler: DictationTurnAssembler
    private var recentSystem: [DictationTurn] = []
    private var echo: DictationEcho
    private var deferredTurns: [DictationTurn] = []
    private var incomplete = false
    private var finalVocabulary: [String] = []
    private(set) var reviewWindows: [LocalRecognitionRisk]?

    init(
        model: LocalSpeechModel, recognizer: any LocalRecognizer, capture: TrackCapture,
        scoreWords: Bool = false, earlyReview: Bool = false
    ) throws {
        self.model = model
        self.recognizer = recognizer
        let detector = try SpeechDetector()
        self.detector = detector
        let systemAudio = capture.systemAudio
        let speed = capture.speed
        let meeting = capture == .meeting
        self.meeting = meeting
        if meeting { canceller = try MeetingEchoCanceller() }
        assembler = DictationTurnAssembler(meeting: meeting)
        echo = DictationEcho(meeting: meeting)
        let sources: [DictationSource] = systemAudio ? [.microphone, .system] : [.microphone]
        channelCount = sources.count
        if scoreWords, !systemAudio, model.supportsAstraReview { reviewWindows = [] }
        self.earlyReview = earlyReview && !systemAudio && model.supportsAstraReview
        showsLiveText = speed != .finalOnly
        let preset = model.defaultStreamingPreset
        let baseline = preset.flatMap { $0.firstPreviewMs == nil ? nil : $0 } ?? .windowedDefault
        let cadence = baseline.scaled(by: speed, choices: [])
        tracks = try sources.map { source in
            Track(
                chunks: DictationChunker(
                    source: source, cadence: cadence,
                    meetingFrameSamples: meeting ? detector.frameSamples : nil),
                activity: cadence != nil || systemAudio ? try DictationSpeechActivity() : nil,
                transcript: DictationTranscriptTrack(source: source))
        }
    }

    func takeReviewPrefix() -> (text: String, endSample: Int)? {
        guard earlyReview, !incomplete else { return nil }
        return assembler.takeReviewPrefix()
    }

    func append(_ samples: [Float]) throws -> [LiveSegmentEvent] {
        let channels: [[Float]]
        if channelCount == 2 {
            guard samples.count.isMultiple(of: 2) else {
                throw OpenHootKitError.inferenceFailed("Incomplete audio frame.")
            }
            var microphone: [Float] = []
            var system: [Float] = []
            microphone.reserveCapacity(samples.count / 2)
            system.reserveCapacity(samples.count / 2)
            for offset in stride(from: 0, to: samples.count, by: 2) {
                microphone.append(samples[offset])
                system.append(samples[offset + 1])
            }
            // Preserve raw acoustic evidence for the turn-level checks, even when a
            // partial cancellation changes the mic envelope seen by the detector.
            echo.append(microphone: microphone, system: system)
            channels = [microphone, system]
        } else {
            channels = [samples]
        }
        samplesReceived += channels[0].count
        return try process(channels, finishing: false)
    }

    func finish() throws -> [LiveSegmentEvent] {
        try finish(vocabulary: [])
    }

    func finish(vocabulary: [String], savedVocabulary: [String] = []) throws -> [LiveSegmentEvent] {
        guard samplesReceived > 0 else { return [] }
        // Streaming drafts, previously committed chunks and multi-source audio stay unprompted.
        if channelCount == 1 {
            let context = model.supportsAstraReview ? vocabulary : []
            let saved = model.supportsSavedVocabulary ? savedVocabulary : []
            finalVocabulary = context + saved
        }
        defer { finalVocabulary = [] }
        let events = try process(Array(repeating: [], count: channelCount), finishing: true)
        if incomplete { throw IncompleteLocalTranscript(segments: events) }
        return events
    }

    private func process(_ channels: [[Float]], finishing: Bool) throws -> [LiveSegmentEvent] {
        let chunks = try windows(channels, finishing: finishing)
        var draftsChanged = false
        for i in tracks.indices {
            if try transcribe(i, chunks: chunks[i], finishing: finishing) { draftsChanged = true }
        }
        let keepFrom = tracks.map(\.chunks.bufferStart).min() ?? 0
        for i in tracks.indices { tracks[i].activity?.discard(before: keepFrom) }
        return publish(finishing: finishing, draftsChanged: draftsChanged)
    }

    private func windows(_ channels: [[Float]], finishing: Bool) throws -> [[DictationChunk]] {
        if channelCount == 2,
            var blocks = canceller?.append(
                microphone: channels[0], system: channels[1], finishing: finishing)
        {
            // Advance gain and both detectors in lockstep even for coalesced packets.
            // The detector itself may still have a tail after a whole number of blocks.
            if finishing && blocks.isEmpty { blocks.append(([], [])) }
            var chunks = Array(repeating: [DictationChunk](), count: channelCount)
            for block in blocks {
                let channels = [block.mic, block.system]
                let probabilities = try tracks.indices.map { i in
                    let input = tracks[i].chunks.meetingInput(channels[i])
                    return try tracks[i].activity!.append(input, through: samplesReceived, finishing: finishing)
                }
                for i in tracks.indices {
                    chunks[i] += tracks[i].chunks.appendMeeting(
                        channels[i], probabilities: probabilities[i], otherTrack: probabilities[1 - i],
                        finishing: finishing)
                }
            }
            return chunks
        }
        return try tracks.indices.map { i in
            let windows = tracks[i].chunks.append(channels[i], finishing: finishing)
            if tracks[i].activity != nil {
                let input = tracks[i].chunks.forRecognition(channels[i])
                try tracks[i].activity?.append(input, through: samplesReceived, finishing: finishing)
            }
            return windows
        }
    }

    private func transcribe(_ index: Int, chunks: [DictationChunk], finishing: Bool) throws -> Bool {
        let otherTrack = channelCount == 2 ? tracks[1 - index].activity?.ranges ?? [] : []
        func endsPlayback(_ preceding: Range<Int>, _ next: Range<Int>) -> Bool {
            index == 0 && echo.endsPlayback(preceding, before: next)
        }
        for chunk in chunks {
            try Task.checkCancellation()
            let speech = DictationChunk.hasSignal(chunk.samples) ? try detector.speechRanges(in: chunk.samples) : []
            let pieces = chunk.spokenPieces(speech, otherTrack: otherTrack, endsPlayback: endsPlayback)
            pending += try recognize(pieces, track: &tracks[index].transcript, draft: false)
        }
        let lastSpeech = tracks[index].activity?.lastSpeech ?? 0
        if finishing {
            pending += tracks[index].transcript.flush()
            tracks[index].draft = []
        } else if let preview = tracks[index].chunks.preview(lastSpeech: lastSpeech) {
            let start = ContinuousClock.now
            let speech = tracks[index].activity?.within(preview) ?? []
            var provisional = tracks[index].transcript
            let draft = try recognize(
                preview.spokenPieces(speech, otherTrack: otherTrack, endsPlayback: endsPlayback),
                track: &provisional, draft: true)
            let decodeMs = start.duration(to: .now) / .milliseconds(1)
            let active = tracks.filter { ($0.activity?.lastSpeech ?? 0) > $0.chunks.freshStart }.count
            tracks[index].chunks.previewed(
                through: preview.end, lastSpeech: lastSpeech, decodeMs: decodeMs * Double(active))
            if draft.isEmpty && chunks.isEmpty { return false }
            tracks[index].draft = draft
            return true
        } else if showsLiveText && !chunks.isEmpty {
            var provisional = tracks[index].transcript
            tracks[index].draft = provisional.flush()
        }
        return !chunks.isEmpty
    }

    private func recognize(
        _ pieces: [(chunk: DictationChunk, speech: Range<Int>)], track: inout DictationTranscriptTrack, draft: Bool
    ) throws -> [DictationTurn] {
        guard !pieces.isEmpty else { return track.flush() }
        var turns: [DictationTurn] = []
        for (chunk, speech) in pieces {
            guard chunk.start + speech.upperBound > chunk.freshStart else {
                turns += track.flush()
                continue
            }
            let result = try decode(chunk.samples, draft: draft)
            turns += track.accept(chunk, recognition: result, speech: speech)
        }
        return turns
    }

    /// Retry a truncated final on smaller slices of the same audio. Models without word clocks
    /// use the detected speech range and the text shared across the two overlapping decodes.
    private func decode(_ samples: [Float], draft: Bool) throws -> DictationRecognition {
        let source = !draft && reviewWindows != nil ? model.reviewProfile?.source : nil
        let scoring = recognizer as? GGUFRecognizer
        if let source { scoring?.collectDictationRisk(true, source: source) }
        defer { if let source { scoring?.collectDictationRisk(false, source: source) } }
        var offset = 0
        var limit = recognizer.maxChunkSamples
        var result = DictationRecognition(text: "")
        var allTimed = true
        while offset < samples.count {
            try Task.checkCancellation()
            let count = min(limit, samples.count - offset)
            let part: DictationRecognition
            do {
                part = try recognizer.recognizeDictation(
                    samples[offset..<(offset + count)], options: model, offset: offset, vocabulary: finalVocabulary)
            } catch OpenHootKitError.outputTruncated(let prefix) {
                if draft { return DictationRecognition(text: "") }
                if count / 2 >= max(AudioClip.sampleRate, recognizer.minSamplesPerDecode) {
                    // Round the first half up so odd lengths do not leave a third,
                    // one-sample window that the native recognizer cannot decode.
                    limit = count - count / 2
                    continue
                }
                incomplete = true
                part = DictationRecognition(text: prefix)
            }
            if !part.text.isEmpty {
                if let source, reviewWindows != nil {
                    if let window = scoring?.dictationRisk(for: part, source: source) {
                        reviewWindows?.append(window)
                    } else {
                        // Missing evidence for one piece must never make a partial score appear complete.
                        reviewWindows = nil
                        earlyReview = false
                    }
                }
                result.text += AudioStreamTranscriber.separator(after: result.text, before: part.text) + part.text
                allTimed = allTimed && !part.words.isEmpty
                result.words += part.words
            }
            offset += count
        }
        try Self.checkVocabularyDisclosure(in: result.text, vocabulary: finalVocabulary)
        if !allTimed { result.words = [] }
        return result
    }

    /// Do not deliver an entire multi-entry prompt to the editor or downstream reviewer.
    /// Ignore separators for this privacy check only. Never edit the model's words.
    static func checkVocabularyDisclosure(in text: String, vocabulary: [String]) throws {
        guard vocabulary.count > 1 else { return }
        func compact(_ value: String) -> String {
            value.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        }
        let list = compact(vocabulary.joined())
        if !list.isEmpty, compact(text).contains(list) {
            throw OpenHootKitError.inferenceFailed("The recognizer returned the entire vocabulary. Dictation stopped.")
        }
    }

    private static func chronological(_ lhs: DictationTurn, _ rhs: DictationTurn) -> Bool {
        (lhs.startSeconds, lhs.source.rawValue) < (rhs.startSeconds, rhs.source.rawValue)
    }

    private func publish(finishing: Bool, draftsChanged: Bool) -> [LiveSegmentEvent] {
        let rate = Double(AudioClip.sampleRate)
        // A hard-cut transcript without word timings stays revisable until its next window.
        let seconds =
            finishing
            ? Double(samplesReceived) / rate
            : tracks.map {
                min(Double($0.chunks.bufferStart) / rate, $0.transcript.pendingStartSeconds ?? .infinity)
            }.min() ?? 0
        pending.sort(by: Self.chronological)
        let count = finishing ? pending.count : pending.prefix { $0.endSeconds <= seconds }.count
        let ready = pending.prefix(count)
        let system = recentSystem + pending.filter { $0.source == .system }
        let pieces = ready.filter { $0.source != .microphone || !echo.isPlayback($0, system: system) }
        recentSystem.append(contentsOf: ready.filter { $0.source == .system })
        pending.removeFirst(count)
        // A long piece can already start inside the join interval but still await the other track.
        let settledThrough = min(seconds, pending.first?.startSeconds ?? seconds)
        let published = assembler.append(
            pieces, settledThrough: finishing ? .infinity : settledThrough,
            review: earlyReview && !finishing && !incomplete)
        var drafts: [DictationTurn]?
        if !finishing && showsLiveText && (draftsChanged || count > 0 || !published.isEmpty) {
            let provisional = (pending + tracks.flatMap(\.draft)).sorted(by: Self.chronological)
            let playback = recentSystem + provisional.filter { $0.source == .system }
            let visible = provisional.filter {
                $0.source != .microphone || !echo.isPreviewPlayback($0, system: playback)
            }
            var preview = assembler
            drafts = preview.append(visible, settledThrough: .infinity)
        }
        recentSystem.removeAll { $0.endSeconds < settledThrough - 1.5 }
        echo.discard(before: Int(settledThrough * Double(AudioClip.sampleRate)))
        if !showsLiveText && !finishing {
            deferredTurns += published
            return []
        }
        let settled = deferredTurns + published
        deferredTurns.removeAll()
        func paragraph(_ turn: DictationTurn, isFinal: Bool) -> LiveSegmentEvent {
            let start = Int((turn.startSeconds * rate).rounded())
            let end = Int((turn.endSeconds * rate).rounded())
            return .dictationParagraph(
                samples: start..<end, source: channelCount == 2 ? turn.source : nil, text: turn.text, isFinal: isFinal)
        }
        var events = settled.map { paragraph($0, isFinal: true) }
        if let drafts {
            events += drafts.map { paragraph($0, isFinal: false) }
            if events.isEmpty { events.append(.partial(startSample: Int((seconds * rate).rounded()), text: "")) }
        }
        return events
    }
}
