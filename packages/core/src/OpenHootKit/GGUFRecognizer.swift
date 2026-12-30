import CTranscribe
import Foundation
import OpenHootModelLibrary

protocol TranscriptionWeights: AnyObject {
    var requiresExclusiveSession: Bool { get }
    func makeRecognizer() throws -> any LocalRecognizer
}

/// The weight handle outlives any session that borrows it.
final class GGUFModel: TranscriptionWeights {
    enum StreamingMode { case windowed, qwenMetal, otherNative }

    // Native warnings can print private vocabulary to stderr. Configure the process-wide
    // logger once before any ASR or VAD model loads. Status errors still reach check().
    private static let disableNativeLogging: Void = transcribe_log_set(nil, nil)

    let handle: OpaquePointer
    let streamingMode: StreamingMode
    var requiresExclusiveSession: Bool { streamingMode == .otherNative }

    func makeRecognizer() throws -> any LocalRecognizer {
        try GGUFRecognizer(model: self, threads: 4)
    }

    init(file: URL, backend: transcribe_backend_request) throws {
        _ = Self.disableNativeLogging
        var params = transcribe_model_load_params()
        transcribe_model_load_params_init(&params)
        params.backend = backend
        var loaded: OpaquePointer?
        let status = transcribe_model_load_file(file.path, &params, &loaded)
        if status == TRANSCRIBE_ERR_BACKEND, backend == TRANSCRIBE_BACKEND_METAL {
            throw OpenHootKitError.inferenceFailed(
                "Could not load \(file.lastPathComponent) with Metal. Turn off GPU acceleration in the Dictation settings to use the CPU."
            )
        }
        try check(status, "load \(file.lastPathComponent)")
        guard let loaded else { throw OpenHootKitError.inferenceFailed("The engine returned no model.") }
        handle = loaded
        var capabilities = transcribe_capabilities()
        transcribe_capabilities_init(&capabilities)
        if transcribe_model_get_capabilities(loaded, &capabilities) == TRANSCRIBE_OK, capabilities.supports_streaming {
            streamingMode = openhoot_kit_has_qwen_stream(loaded) ? .qwenMetal : .otherNative
        } else {
            streamingMode = .windowed
        }
    }

    deinit { transcribe_model_free(handle) }
}

final class GGUFRecognizer: LocalRecognizer {
    static let qwenPreset = StreamingPreset(
        firstPreviewMs: OPENHOOT_KIT_QWEN_FIRST_PREVIEW_MS,
        minDecodeIntervalMs: OPENHOOT_KIT_QWEN_MIN_INTERVAL_MS)
    let model: GGUFModel
    private let session: OpaquePointer
    private let isCohereV2: Bool
    // Cohere's audio frontend requires two 10 ms frame hops per decode.
    var minSamplesPerDecode: Int { isCohereV2 ? AudioClip.sampleRate / 50 : 1 }
    let maxRecordingSamplesPerDecode: Int
    var maxChunkSamples: Int { min(maxRecordingSamplesPerDecode, 25 * AudioClip.sampleRate) }

    init(model: GGUFModel, threads: Int) throws {
        var params = transcribe_session_params()
        transcribe_session_params_init(&params)
        params.n_threads = Int32(threads)
        var created: OpaquePointer?
        try check(transcribe_session_init(model.handle, &params, &created), "create a session")
        guard let created else { throw OpenHootKitError.inferenceFailed("The engine returned no session.") }
        self.model = model
        isCohereV2 = String(cString: transcribe_model_arch_string(model.handle)) == "cohere_v2"
        session = created
        var limits = transcribe_session_limits()
        transcribe_session_limits_init(&limits)
        let status = transcribe_session_get_limits(created, &limits)
        let limit = status == TRANSCRIBE_OK ? Int(limits.effective_max_audio_ms) : 25_000
        maxRecordingSamplesPerDecode = (limit > 0 ? min(limit, 120_000) : 120_000) * AudioClip.sampleRate / 1_000
    }

    deinit { transcribe_session_free(session) }

    func collectDictationRisk(_ enabled: Bool, source: LocalSpeechModel.ReviewProfile.Source) {
        // Parakeet already produced token confidences during recognition.
        if source == .qwen { _ = openhoot_kit_qwen_set_review(session, enabled) }
    }

    func dictationRisk(for part: DictationRecognition, source: LocalSpeechModel.ReviewProfile.Source)
        -> LocalRecognitionRisk?
    {
        switch source {
        case .qwen: return qwenRisk(for: part.text)
        case .tokenConfidence:
            return LocalRecognitionRisk.fromTokens(part, count: Int(transcribe_n_tokens(session))) { index in
                var token = transcribe_token()
                transcribe_token_init(&token)
                guard transcribe_get_token(session, Int32(index), &token) == TRANSCRIBE_OK,
                    let raw = token.text, let text = String(validatingCString: raw)
                else { return nil }
                return (text, Int(token.word_index), Double(token.p))
            }
        }
    }

    /// Copy the exact byte sequence scored by the decoder before its next call.
    /// The caller associates it only with a final recognition, never a live preview.
    private func qwenRisk(for text: String) -> LocalRecognitionRisk? {
        var result = openhoot_kit_review_risk()
        guard openhoot_kit_qwen_risk(session, &result),
            (0...1).contains(result.risk), (0...3).contains(result.count),
            let full = transcribe_full_text(session), let original = String(validatingCString: full),
            original.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(text.utf8)
        else { return nil }
        let spans = [result.spans.0, result.spans.1, result.spans.2].prefix(Int(result.count))
        var suspects: [LocalRecognitionRisk.Position] = []
        for span in spans {
            guard span.begin >= 0, span.end > span.begin, Int(span.end) <= original.utf8.count,
                (0...1).contains(span.risk)
            else { return nil }
            suspects.append(.init(bytes: Int(span.begin)..<Int(span.end), risk: span.risk))
        }
        return LocalRecognitionRisk(text: original, score: result.risk, positions: suspects)
    }

    func decode(_ samples: ArraySlice<Float>, options: LocalSpeechModel) throws -> String {
        try decode(samples, options: options, wordTimings: false)
    }

    func recognizeDictation(
        _ samples: ArraySlice<Float>, options: LocalSpeechModel, offset: Int, vocabulary: [String]
    ) throws -> DictationRecognition {
        guard samples.count >= minSamplesPerDecode else { return DictationRecognition(text: "") }
        let text = try decode(samples, options: options, wordTimings: true, vocabulary: vocabulary)
        return DictationRecognition(text: text, words: dictationWords(offset: offset, count: samples.count))
    }

    private func decode(
        _ samples: ArraySlice<Float>, options: LocalSpeechModel, wordTimings: Bool, vocabulary: [String] = []
    ) throws -> String {
        let status = withRunParams(options, vocabulary: vocabulary) { params in
            // Overlapping audio uses the model's word clock. Other consumers only need the input range.
            if isCohereV2 && !wordTimings { params.timestamps = TRANSCRIBE_TIMESTAMPS_NONE }
            return samples.withUnsafeBufferPointer {
                transcribe_run(session, $0.baseAddress, Int32($0.count), &params)
            }
        }
        // Native truncation or repetition is an incomplete decode. Let the existing
        // chunker split the audio without publishing a partial prompt.
        let truncatedPrompt = !vocabulary.isEmpty && status == TRANSCRIBE_ERR_OUTPUT_TRUNCATED
        if wordTimings, status == TRANSCRIBE_ERR_OUTPUT_REPETITION || truncatedPrompt {
            throw OpenHootKitError.outputTruncated("")
        }
        if isCohereV2, status == TRANSCRIBE_ERR_OUTPUT_TRUNCATED {
            // transcribe.cpp publishes the decoded prefix even when its output cap is reached.
            let text = transcribe_full_text(session).map { String(cString: $0) } ?? ""
            throw OpenHootKitError.outputTruncated(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try check(status, "transcribe the audio")
        guard let text = transcribe_full_text(session) else {
            throw OpenHootKitError.inferenceFailed("The engine returned no transcript.")
        }
        return String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func dictationWords(offset: Int, count: Int) -> [DictationWord] {
        var words: [DictationWord] = []
        for index in 0..<transcribe_n_words(session) {
            var word = transcribe_word()
            transcribe_word_init(&word)
            guard transcribe_get_word(session, index, &word) == TRANSCRIBE_OK, let text = word.text,
                word.t0_ms >= 0, word.t1_ms >= word.t0_ms
            else { return [] }
            let start = min(count, Int(word.t0_ms) * AudioClip.sampleRate / 1000)
            let end = min(count, Int(word.t1_ms) * AudioClip.sampleRate / 1000)
            words.append(DictationWord(start: offset + start, end: offset + end, text: String(cString: text)))
        }
        return words.contains { $0.end > $0.start } ? words : []
    }

    func beginStream(options: LocalSpeechModel, preset: StreamingPreset?) throws {
        try check(
            withRunParams(options) {
                if model.streamingMode == .qwenMetal {
                    return openhoot_kit_begin_qwen_stream(
                        session, &$0, preset?.firstPreviewMs ?? OPENHOOT_KIT_QWEN_FIRST_PREVIEW_MS,
                        preset?.minDecodeIntervalMs ?? OPENHOOT_KIT_QWEN_MIN_INTERVAL_MS)
                }
                return openhoot_kit_begin_live_stream(
                    session, &$0, preset?.chunkMs ?? -1, preset?.lookaheadMs ?? -1,
                    preset?.minDecodeIntervalMs ?? -1)
            }, "start streaming")
    }

    func feedStream(_ samples: ArraySlice<Float>) throws -> StreamingText? {
        var update = transcribe_stream_update()
        transcribe_stream_update_init(&update)
        let status = samples.withUnsafeBufferPointer {
            transcribe_stream_feed(session, $0.baseAddress, Int32($0.count), &update)
        }
        try check(status, "process a stream chunk")
        // Identical Qwen decodes also count toward agreement. Buffer-only feeds do not.
        guard
            update.committed_changed || update.tentative_changed
                || (model.streamingMode == .qwenMetal && update.result_changed)
        else { return nil }
        return try streamText()
    }

    func finishStream() throws -> String {
        var update = transcribe_stream_update()
        transcribe_stream_update_init(&update)
        try check(transcribe_stream_finalize(session, &update), "finalize streaming")
        return try streamText().full
    }

    func resetStream() { transcribe_stream_reset(session) }

    private func streamText() throws -> StreamingText {
        var view = transcribe_stream_text()
        transcribe_stream_text_init(&view)
        try check(transcribe_stream_get_text(session, &view), "read stream text")
        // Copy borrowed strings before the next native call. Whitespace at the stable/tentative seam is significant.
        return StreamingText(
            full: view.full_text.map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "",
            committed: view.committed_text.map { String(cString: $0) } ?? "",
            tentative: view.tentative_text.map { String(cString: $0) } ?? ""
        )
    }

    private func withRunParams<T>(
        _ options: LocalSpeechModel, vocabulary: [String] = [], _ body: (inout transcribe_run_params) -> T
    ) -> T {
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        if options.itn { params.itn = TRANSCRIBE_ITN_MODE_ON }
        return options.language.withCString { language in
            params.language = options.language == "auto" ? nil : language
            guard !vocabulary.isEmpty, transcribe_model_supports(model.handle, TRANSCRIBE_FEATURE_VOCABULARY)
            else { return body(&params) }
            // The native call borrows both the pointers and their NUL-terminated UTF-8 storage.
            var bytes = [CChar]()
            let offsets = vocabulary.map { term in
                let start = bytes.count
                bytes.append(contentsOf: term.utf8CString)
                return start
            }
            return bytes.withUnsafeBufferPointer { buffer in
                let words = offsets.map { buffer.baseAddress?.advanced(by: $0) }
                return words.withUnsafeBufferPointer { pointers in
                    params.vocabulary = pointers.baseAddress
                    params.n_vocabulary = Int32(pointers.count)
                    return body(&params)
                }
            }
        }
    }
}

func check(_ status: transcribe_status, _ operation: String) throws {
    guard status != TRANSCRIBE_OK else { return }
    let reason = String(cString: transcribe_status_string(Int32(status.rawValue)))
    throw OpenHootKitError.inferenceFailed("Could not \(operation) (transcribe.cpp: \(reason)).")
}
