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
