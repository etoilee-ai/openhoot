// Qwen growing-audio drafts. The dispatcher owns run parameter strings and
// serializes access to this session. The final transcript uses the offline path.
extern "C" bool openhoot_kit_qwen_set_review(transcribe_session * session, bool enabled) {
    if (!session || !session->model || session->model->arch != &arch) {
        return false;
    }
    auto * cc = static_cast<QwenAsrSession *>(session);
    if (cc->review_enabled != enabled) {
        cc->review_enabled = enabled;
        cc->review = {};
    }
    return true;
}

extern "C" bool openhoot_kit_qwen_risk(const transcribe_session * session, openhoot_kit_review_risk * out) {
    if (!out) {
        return false;
    }
    *out = {};
    if (!session || !session->model || session->model->arch != &arch || !session->has_result ||
        !session->batch_results.empty() || session->was_truncated || session->stopped_on_repetition ||
        (session->stream_state != TRANSCRIBE_STREAM_IDLE && session->stream_state != TRANSCRIBE_STREAM_FINISHED)) {
        return false;
    }
    const auto * cc = static_cast<const QwenAsrSession *>(session);
    if (!cc->review_enabled || !cc->review.result.count) {
        return false;
    }
    *out = cc->review.result;
    return true;
}

transcribe_status stream_validate(const transcribe_session *,
                                  const transcribe_run_params *,
                                  const transcribe_stream_params * params) {
    if (!params || !params->family) {
        return TRANSCRIBE_OK;
    }
    auto st = transcribe_ext_check(params->family, OPENHOOT_KIT_QWEN_STREAM, sizeof(openhoot_kit_qwen_stream_ext));
    if (st != TRANSCRIBE_OK) {
        return st;
    }
    auto * cfg = reinterpret_cast<const openhoot_kit_qwen_stream_ext *>(params->family);
    return cfg->first_preview_ms > 0 && cfg->min_interval_ms > 0 ? TRANSCRIBE_OK : TRANSCRIBE_ERR_INVALID_ARG;
}

transcribe_status stream_begin(transcribe_session *             session,
                               const transcribe_run_params *    run,
                               const transcribe_stream_params * params) {
    auto *                    cc = static_cast<QwenAsrSession *>(session);
    cc->review = {};
    auto &                    stream = cc->stream;
    transcribe_session_limits limits{};
    transcribe_session_limits_init(&limits);
    auto st = transcribe_session_get_limits(session, &limits);
    if (st != TRANSCRIBE_OK) {
        return st;
    }
    stream                  = {};
    stream.params           = *run;
    // Replay the identical local-attention strategy with recomputed encoder and KV rows.
    stream.reuse_windows    = !transcribe::env::flag("TRANSCRIBE_QWEN_RECOMPUTE_WINDOWS");
    stream.max_samples      = std::min<int64_t>(std::numeric_limits<int>::max(), limits.effective_max_audio_ms * 16);
    const auto * cfg        = params ? reinterpret_cast<const openhoot_kit_qwen_stream_ext *>(params->family) : nullptr;
    stream.due_samples      = int64_t(cfg ? cfg->first_preview_ms : OPENHOOT_KIT_QWEN_FIRST_PREVIEW_MS) * 16;
    stream.interval_samples = int64_t(cfg ? cfg->min_interval_ms : OPENHOOT_KIT_QWEN_MIN_INTERVAL_MS) * 16;
    return TRANSCRIBE_OK;
}

transcribe_status stream_decode(QwenAsrSession * cc, bool preview) {
    cc->segments.clear();
    cc->detected_language.clear();
    cc->was_truncated         = false;
    cc->stopped_on_repetition = false;
    auto & stream             = cc->stream;
    return decode_audio(cc, stream.pcm.data(), static_cast<int>(stream.pcm.size()), &stream.params, preview);
}

transcribe_status stream_feed(transcribe_session *       session,
                              const float *              pcm,
                              int                        n,
                              transcribe_stream_update * update) {
    auto *        cc     = static_cast<QwenAsrSession *>(session);
    auto &        stream = cc->stream;
    const int64_t end    = static_cast<int64_t>(stream.pcm.size()) + n;
    if (end > stream.max_samples) {
        return TRANSCRIBE_ERR_INPUT_TOO_LONG;
    }
    if (cc->poll_abort()) {
        return TRANSCRIBE_ERR_ABORTED;
    }
    stream.pcm.insert(stream.pcm.end(), pcm, pcm + n);
    cc->stream_audio_input_us = end * 1000000 / 16000;
    if (update) {
        update->input_received_ms = cc->stream_audio_input_us / 1000;
        update->buffered_ms       = update->input_received_ms;
    }
    if (end < stream.due_samples) {
        return TRANSCRIBE_OK;
    }
    const bool    first = !cc->has_result;
    const int64_t start = ggml_time_us();
    auto          st    = stream_decode(cc, true);
    if (st != TRANSCRIBE_OK && st != TRANSCRIBE_ERR_OUTPUT_TRUNCATED && st != TRANSCRIBE_ERR_OUTPUT_REPETITION) {
        return st;
    }
    // A short first window can contain only the onset. Give it one earlier retry,
    // then resume the selected cadence. Always leave two decoder runtimes between drafts.
    const bool empty_first = first && cc->full_text.find_first_not_of(" \t\r\n") == std::string::npos;
    const auto interval    = empty_first ? stream.interval_samples / 4 : stream.interval_samples;
    stream.due_samples     = end + std::max<int64_t>(interval, (ggml_time_us() - start) * 32 / 1000);
    if (update) {
        update->result_changed = true;  // a new vote, even for two identical decoded strings
    }
    return TRANSCRIBE_OK;
}

transcribe_status stream_finalize(transcribe_session * session, transcribe_stream_update * update) {
    auto * cc     = static_cast<QwenAsrSession *>(session);
    auto & stream = cc->stream;
    if (!stream.pcm.empty() && stream.exact_samples != stream.pcm.size()) {
        const auto st = stream_decode(cc, false);
        if (st != TRANSCRIBE_OK) {
            return st;
        }
    }
    cc->stream_audio_committed_us = cc->stream_audio_input_us;
    cc->n_committed_segments      = static_cast<int>(cc->segments.size());
    if (update) {
        update->input_received_ms  = cc->stream_audio_input_us / 1000;
        update->audio_committed_ms = update->input_received_ms;
        update->buffered_ms        = 0;
    }
    return TRANSCRIBE_OK;
}

void stream_reset(transcribe_session * session) {
    auto * cc = static_cast<QwenAsrSession *>(session);
    cc->stream = {};
    cc->review = {};
}

bool accepts_ext_kind(const transcribe_model * model, transcribe_ext_slot slot, uint32_t kind) {
    return model->caps.supports_streaming && slot == TRANSCRIBE_EXT_SLOT_STREAM && kind == OPENHOOT_KIT_QWEN_STREAM;
}
