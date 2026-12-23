#pragma once

#include "ggml-backend.h"
#include "review.hpp"
#include "transcribe-tokenizer.h"
#include <cmath>
#include <cstdint>
#include <vector>

namespace openhoot_review {

// Logical layout of the one-row Metal argmax output. The first word always
// remains the decoder's chosen ID even if the optional statistics are invalid.
struct Summary {
    int32_t id;
    float probability, gap, entropy;
    int32_t alternative;
};
static_assert(sizeof(Summary) == 20);

inline bool is_summary(const ggml_tensor *out) {
    return out->op == GGML_OP_ARGMAX && out->type == GGML_TYPE_I32 && ggml_nbytes(out) == sizeof(Summary);
}

// The pinned Metal backend supports a tagged, one-row reduction in its
// partitioned argmax kernels. An unsupported graph uses the stock path.
inline ggml_tensor *output(ggml_context *ctx, ggml_backend_t metal, ggml_tensor *logits, bool prefill) {
    if (metal && logits->type == GGML_TYPE_F32 && logits->ne[0] > 4096 && ggml_nrows(logits) == 1 &&
        ggml_is_contiguous(logits)) {
        auto *out = ggml_new_tensor_1d(ctx, GGML_TYPE_I32, 5);
        out->op = GGML_OP_ARGMAX;
        out->src[0] = logits;
        // The original prefill picks the first maximal ID. The step uses Metal's own tie ordering.
        out->op_params[0] = prefill ? 2 : 1;
        if (ggml_backend_supports_op(metal, out)) {
            return out;
        }
    }
    return prefill ? logits : ggml_argmax(ctx, logits);
}

class Logits {
  public:
    bool append(const transcribe::Tokenizer &tokenizer, const Summary &s) noexcept {
        const auto n = tokenizer.n_tokens();
        if (s.id < 0 || s.id >= n || s.alternative < 0 || s.alternative >= n || s.alternative == s.id ||
            !(s.probability > 0 && s.probability <= 1) || !std::isfinite(s.gap) || s.gap < 0 ||
            !std::isfinite(s.entropy) || s.entropy < 0) {
            return false;
        }
        try {
            rows.push_back(
                {tokenizer.decode(&s.id, 1), tokenizer.decode(&s.alternative, 1), s.probability, s.gap, s.entropy});
            return true;
        } catch (...) {
            return false;
        }
    }

    void record(Snapshot &snapshot, const std::string &text, size_t prefix, size_t count, int samples) noexcept {
        if (rows.size() != count || text.empty()) {
            return;
        }
        // The automatic language envelope must end on a token boundary. Do not
        // split a byte-level token or shift the suspect positions into the prefix.
        auto first = rows.begin();
        while (prefix > 0) {
            if (first == rows.end() || first->text.size() > prefix) {
                return;
            }
            prefix -= first->text.size();
            ++first;
        }
        try {
            rows.erase(rows.begin(), first);
            snapshot.record(text, rows, samples);
        } catch (...) {
            snapshot = {};
        }
    }

  private:
    std::vector<Token> rows;
};
} // namespace openhoot_review
