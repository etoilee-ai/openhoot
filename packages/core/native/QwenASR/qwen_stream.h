#pragma once

#ifndef TRANSCRIBE_H
#include <transcribe.h>
#endif

// Shared with the optional transcribe.cpp Qwen streaming implementation.
#define OPENHOOT_KIT_QWEN_STREAM 0x51575354u
#define OPENHOOT_KIT_QWEN_FIRST_PREVIEW_MS 640
#define OPENHOOT_KIT_QWEN_MIN_INTERVAL_MS 1250

struct openhoot_kit_qwen_stream_ext {
    struct transcribe_ext ext;
    int32_t first_preview_ms;
    int32_t min_interval_ms;
};

// The spans refer to the UTF-8 bytes of transcribe_full_text, before the
// application trims or formats it. A span ends just past its last byte.
struct openhoot_kit_review_span {
    int32_t begin;
    int32_t end;
    double risk;
};

struct openhoot_kit_review_risk {
    double risk;
    bool review;
    int32_t count;
    struct openhoot_kit_review_span spans[3];
};

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__arm64__) || defined(__aarch64__)
// Configure a serialized session before beginning a stream or running a clip.
// Read only after a successful run or finalize, before resetting the session.
bool openhoot_kit_qwen_set_review(struct transcribe_session *session, bool enabled);
bool openhoot_kit_qwen_risk(const struct transcribe_session *session, struct openhoot_kit_review_risk *out);
#else
// The Intel build links the upstream library without OpenHoot's Qwen extension.
static inline bool openhoot_kit_qwen_set_review(struct transcribe_session *session, bool enabled) {
    (void)session;
    (void)enabled;
    return false;
}
static inline bool openhoot_kit_qwen_risk(const struct transcribe_session *session,
                                           struct openhoot_kit_review_risk *out) {
    (void)session;
    if (out) {
        const struct openhoot_kit_review_risk empty = {0, false, 0, {{0, 0, 0}}};
        *out = empty;
    }
    return false;
}
#endif

#ifdef __cplusplus
}
#endif
