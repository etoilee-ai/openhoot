// Local Metal check. Feed synthetic logits directly to the same one-row
// reduction used by Qwen prefill and generation. No speech model is needed.
#include "ggml-metal.h"
#include "review_logits.hpp"
#include <algorithm>
#include <cassert>
#include <cmath>
#include <vector>

using namespace openhoot_review;

static Summary run(ggml_backend_t metal, const std::vector<float> &scores, bool prefill, bool enabled = true) {
    auto *ctx = ggml_init({1024 * 1024, nullptr, true});
    assert(ctx);
    auto *input = ggml_new_tensor_1d(ctx, GGML_TYPE_F32, scores.size());
    auto *result = output(ctx, enabled ? metal : nullptr, input, prefill);
    assert(is_summary(result) == enabled);
    auto *graph = ggml_new_graph_custom(ctx, 32, false);
    ggml_build_forward_expand(graph, result);
    auto *buffer = ggml_backend_alloc_ctx_tensors(ctx, metal);
    assert(buffer);
    ggml_backend_tensor_set(input, scores.data(), 0, ggml_nbytes(input));
    assert(ggml_backend_graph_compute(metal, graph) == GGML_STATUS_SUCCESS);
    Summary row{};
    assert(ggml_nbytes(result) == (enabled ? sizeof(row) : sizeof(row.id)));
    ggml_backend_tensor_get(result, &row, 0, enabled ? sizeof(row) : sizeof(row.id));
    ggml_backend_buffer_free(buffer);
    ggml_free(ctx);
    return row;
}

static void check(ggml_backend_t metal, const std::vector<float> &scores) {
    const auto best = std::max_element(scores.begin(), scores.end());
    const auto first = run(metal, scores, true);
    const auto step = run(metal, scores, false);
    assert(first.id == best - scores.begin());
    assert(step.id == run(metal, scores, false, false).id);
    for (auto &s : {first, step}) {
        assert(s.alternative != s.id && s.alternative >= 0 && size_t(s.alternative) < scores.size());
        double z = 0, moment = 0, second = -INFINITY;
        for (size_t i = 0; i < scores.size(); ++i) {
            const double delta = scores[i] - *best;
            const double w = std::exp(delta);
            z += w;
            moment += w * delta;
            if (i != size_t(s.id))
                second = std::max(second, double(scores[i]));
        }
        assert(scores[s.alternative] == second && s.gap == *best - second);
        assert(std::abs(s.probability - 1.0 / z) < 1e-5);
        assert(std::abs(s.entropy - (std::log(z) - moment / z)) < 1e-4);
    }
}

static void checkMetadata() {
    transcribe::Tokenizer tokens;
    assert(tokens.load_decode_only_raw_bytes({"auto", "test", "other"}) == TRANSCRIBE_OK);
    Logits rows;
    assert(!rows.append(tokens, {0, NAN, 0, 1, 2}));
    assert(!rows.append(tokens, {1, 0.5f, 0, 1, 1}));
    assert(!rows.append(tokens, {2, 0.5f, 0, 1, 3}));
    assert(rows.append(tokens, {0, 0.5f, 0, 1, 2}));
    assert(rows.append(tokens, {1, 0.5f, 0, 1, 2}));
    Snapshot snapshot;
    rows.record(snapshot, "test", 4, 1, 16000);
    assert(!snapshot.result.count);
    rows.record(snapshot, "test", 2, 2, 16000);
    assert(!snapshot.result.count);
    rows.record(snapshot, "test", 4, 2, 16000);
    assert(snapshot.result.count == 1);
}

static void checkStockFallbacks(ggml_backend_t metal) {
    auto *ctx = ggml_init({1024 * 1024, nullptr, true});
    assert(ctx);
    auto *vocab = ggml_new_tensor_1d(ctx, GGML_TYPE_F32, 151936);
    auto *small = ggml_new_tensor_1d(ctx, GGML_TYPE_F32, 4096);
    auto *batch = ggml_new_tensor_2d(ctx, GGML_TYPE_F32, 151936, 2);
    assert(output(ctx, nullptr, vocab, true) == vocab);
    assert(output(ctx, metal, small, true) == small);
    assert(output(ctx, metal, batch, true) == batch);
    assert(ggml_nelements(output(ctx, metal, small, false)) == 1);
    assert(ggml_nelements(output(ctx, metal, batch, false)) == 2);
    ggml_free(ctx);
}

int main() {
    checkMetadata();
    auto *metal = ggml_backend_metal_init();
    assert(metal);
    checkStockFallbacks(metal);
    for (int vocab : {4097, 151936}) {
        std::vector<float> logits(vocab, -12.f);
        logits[0] = 0;
        logits.back() = -1;
        check(metal, logits);
        logits.back() = 0;
        check(metal, logits);
        logits[1] = 0;
        check(metal, logits);
        logits[0] = -2;
        logits[1] = -1;
        logits[vocab - 2] = -0.25f;
        check(metal, logits);
    }
    ggml_backend_free(metal);
}
