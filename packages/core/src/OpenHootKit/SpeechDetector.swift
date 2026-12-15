import CTranscribe
import Foundation

/// Silero v6.2 emits one probability for each complete frame, in input order.
/// A live session owns the recurrent state, including audio split between packets.
final class SpeechDetector {
    private let model: GGUFModel
    private let session: OpaquePointer
    let frameSamples: Int

    /// SwiftPM finds resources beside a standalone test binary. Inside OpenHoot.app the helper
    /// must resolve its sibling Resources directory even when the build checkout is absent.
    private static var modelURL: URL? {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let macOS = executable.deletingLastPathComponent()
        let bundle: Bundle?
        if macOS.lastPathComponent == "MacOS", macOS.deletingLastPathComponent().lastPathComponent == "Contents" {
            bundle = Bundle(url: macOS.deletingLastPathComponent().appending(path: "Resources/OpenHootKit.bundle"))
        } else {
            bundle = Bundle.module
        }
        return bundle?.url(forResource: "silero-vad-v6.2-F32", withExtension: "gguf")
    }

    init() throws {
        guard let file = Self.modelURL else {
            throw OpenHootKitError.inferenceFailed("The OpenHootKit resource bundle is missing its speech detector.")
        }
        model = try GGUFModel(file: file, backend: TRANSCRIBE_BACKEND_CPU)
        var info = transcribe_vad_info()
        transcribe_vad_info_init(&info)
        try check(transcribe_vad_get_info(model.handle, &info), "read the speech detector format")
        guard info.sample_rate == AudioClip.sampleRate, info.frame_samples > 0 else {
            throw OpenHootKitError.inferenceFailed("The speech detector requires an incompatible audio format.")
        }
        frameSamples = Int(info.frame_samples)
        var params = transcribe_vad_session_params()
        transcribe_vad_session_params_init(&params)
        params.n_threads = 1
        var created: OpaquePointer?
        try check(transcribe_vad_session_init(model.handle, &params, &created), "create a speech detector session")
        guard let created else { throw OpenHootKitError.inferenceFailed("The speech detector returned no session.") }
        session = created
    }

    deinit { transcribe_vad_session_free(session) }

    /// Dictation windows are independent and may overlap or belong to different sources.
    func speechRanges(in samples: [Float]) throws -> [Range<Int>] {
        var params = transcribe_vad_params()
        transcribe_vad_params_init(&params)
        params.min_speech_ms = 160
        params.speech_pad_ms = 0  // Measure pauses between speech, before adding recognition context.
        let status = samples.withUnsafeBufferPointer {
            transcribe_vad_run(session, $0.baseAddress, Int32($0.count), &params)
        }
        try check(status, "detect dictation speech")
        var result = transcribe_vad_result()
        transcribe_vad_result_init(&result)
        try check(transcribe_vad_get_result(session, &result), "read dictation speech ranges")
        return try (0..<result.n_segments).compactMap { index in
            var segment = transcribe_vad_segment()
            transcribe_vad_segment_init(&segment)
            try check(transcribe_vad_get_segment(session, index, &segment), "read dictation speech range")
            let start = max(0, Int(segment.start_sample))
            let end = min(samples.count, Int(segment.end_sample))
            return start < end ? start..<end : nil
        }
    }

    func feed(_ samples: [Float]) throws -> [Float] {
        let status = samples.withUnsafeBufferPointer {
            transcribe_vad_stream_feed(session, $0.baseAddress, Int32($0.count))
        }
        try check(status, "detect speech")
        return try probabilities()
    }

    func finish() throws -> [Float] {
        try check(transcribe_vad_stream_flush(session), "flush the speech detector")
        return try probabilities()
    }

    private func probabilities() throws -> [Float] {
        var result = transcribe_vad_result()
        transcribe_vad_result_init(&result)
        try check(transcribe_vad_get_result(session, &result), "read speech probabilities")
        guard result.n_probs > 0, let values = transcribe_vad_probs(session) else { return [] }
        return Array(UnsafeBufferPointer(start: values, count: Int(result.n_probs)))
    }
}
