#include <transcribe.h>
#if TRANSCRIBE_VERSION_NUMBER < 600
#error "Cohere Transcribe 2 requires transcribe.cpp 0.6.0 or later."
#endif

#include <transcribe/moonshine_streaming.h>
#include <transcribe/parakeet.h>
#include <transcribe/qwen_stream.h>
#include <transcribe/vad.h>
#include <transcribe/voxtral_realtime.h>

static inline bool openhoot_kit_has_qwen_stream(const struct transcribe_model *model) {
    return transcribe_model_accepts_ext_kind(model, TRANSCRIBE_EXT_SLOT_STREAM, OPENHOOT_KIT_QWEN_STREAM);
}

static inline transcribe_status openhoot_kit_begin_qwen_stream(struct transcribe_session *session,
                                                               const struct transcribe_run_params *run,
                                                               int32_t first_preview_ms, int32_t interval_ms) {
    struct openhoot_kit_qwen_stream_ext settings = {
        {sizeof(settings), OPENHOOT_KIT_QWEN_STREAM}, first_preview_ms, interval_ms};
    struct transcribe_stream_params stream;
    transcribe_stream_params_init(&stream);
    stream.family = &settings.ext;
    stream.commit_policy = TRANSCRIBE_STREAM_COMMIT_ON_FINALIZE;
    return transcribe_stream_begin(session, run, &stream);
}

static inline transcribe_status openhoot_kit_begin_with_ext(struct transcribe_session *session,
                                                            const struct transcribe_run_params *run,
                                                            const struct transcribe_ext *family) {
    struct transcribe_stream_params stream;
    transcribe_stream_params_init(&stream);
    stream.family = family;
    return transcribe_stream_begin(session, run, &stream);
}

// The catalog uses milliseconds. Only the cache-aware and Voxtral extensions count 80 ms frames.
static inline transcribe_status openhoot_kit_begin_live_stream(struct transcribe_session *session,
                                                               const struct transcribe_run_params *run,
                                                               int32_t chunk_ms, int32_t lookahead_ms,
                                                               int32_t min_decode_interval_ms) {
    if (chunk_ms >= 0) {
        struct transcribe_parakeet_buffered_stream_ext settings;
        transcribe_parakeet_buffered_stream_ext_init(&settings);
        settings.chunk_ms = chunk_ms;
        settings.right_ms = lookahead_ms;
        return openhoot_kit_begin_with_ext(session, run, &settings.ext);
    }
    if (lookahead_ms >= 0 && min_decode_interval_ms >= 0) {
        struct transcribe_voxtral_realtime_stream_ext settings;
        transcribe_voxtral_realtime_stream_ext_init(&settings);
        settings.num_delay_tokens = lookahead_ms / 80;
        settings.min_decode_interval_ms = min_decode_interval_ms;
        return openhoot_kit_begin_with_ext(session, run, &settings.ext);
    }
    if (lookahead_ms >= 0) {
        struct transcribe_parakeet_stream_ext settings;
        transcribe_parakeet_stream_ext_init(&settings);
        settings.att_context_right = lookahead_ms / 80;
        return openhoot_kit_begin_with_ext(session, run, &settings.ext);
    }
    if (min_decode_interval_ms >= 0) {
        struct transcribe_moonshine_streaming_stream_ext settings;
        transcribe_moonshine_streaming_stream_ext_init(&settings);
        settings.min_decode_interval_ms = min_decode_interval_ms;
        return openhoot_kit_begin_with_ext(session, run, &settings.ext);
    }
    return openhoot_kit_begin_with_ext(session, run, NULL);
}
