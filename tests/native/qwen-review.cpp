// Offline regression checks for the calibrated, single-pass Qwen reviewer.
// The synthetic token rows below contain no model vocabulary or recordings.
#include "review.hpp"
#include <cassert>
#include <cmath>
#include <limits>

using openhoot_review::Snapshot;
using openhoot_review::Token;

static void expectNear(double actual, double expected) { assert(std::abs(actual - expected) < 1e-8); }

static void testRiskAndWordOrdering() {
    Snapshot snapshot;
    snapshot.record("今天开会", {{"今天", "明", .999f, 8.f, .009f}, {"开会", "开", .999f, 8.f, .009f}}, 32000);
    const auto &result = snapshot.result;
    assert(result.count == 3 && !result.review);
    expectNear(result.risk, 0.268558136345817);

    const std::string text = " 先测试 Bluebay。";
    snapshot.record(text,
                    {{" 先", "那", .999f, 8.f, .009f},
                     {"测试", "跑", .999f, 8.f, .009f},
                     {" Blue", "Glue", .38f, .9f, 2.3f},
                     {"bay", "bird", .27f, .2f, 3.7f},
                     {"。", "，", .999f, 8.f, .009f}},
                    32000);
    assert(result.count == 3 && result.review);
    expectNear(result.risk, 0.935075622147259);
    expectNear(result.spans[0].risk, 0.949993768972753);
    const auto word = [&](int i) {
        const auto &span = result.spans[i];
        return text.substr(span.begin, span.end - span.begin);
    };
    assert(word(0) == "Bluebay" && word(1) == "先" && word(2) == "测");
}

static void testOriginalByteRanges() {
    Snapshot snapshot;
    snapshot.record(
        "中 Word",
        {{"\xe4", "", .89f, 3.f, .45f}, {"\xb8\xad", "", .93f, 4.f, .4f}, {" Word", "World", .97f, 5.f, .24f}}, 32000);
    const auto &result = snapshot.result;
    assert(result.count == 2);
    assert(result.spans[0].begin == 4 && result.spans[0].end == 8);
    assert(result.spans[1].begin == 0 && result.spans[1].end == 3);
    expectNear(result.risk, 0.407899608315156);

    snapshot.record("　Ｗｏｒｄ’s 256", {{"　Ｗｏｒｄ’s", "", .999f, 8.f, .009f}, {" 256", "128", .87f, 2.f, .4f}},
                    32000);
    assert(result.count == 2);
    assert(result.spans[0].begin == 20 && result.spans[0].end == 23);
    assert(result.spans[1].begin == 3 && result.spans[1].end == 19);
}

static void testInvalidDataClearsPreviousDecision() {
    const Token token{"test", "rest", .27f, .2f, 3.7f};
    const auto unavailable = [&](std::string_view text, const std::vector<Token> &rows, int samples = 32000) {
        Snapshot snapshot;
        snapshot.record("test", {token}, 32000);
        assert(snapshot.result.count == 1);
        snapshot.record(text, rows, samples);
        assert(!snapshot.result.review && snapshot.result.count == 0 && snapshot.result.risk == 0);
    };
    unavailable("test", {});
    unavailable("test", {token}, 0);
    unavailable("test", {token, token});
    unavailable("text", {token});
    unavailable("tests", {token});
    unavailable("!", {{"!", ",", .8f, 2.f, .5f}});
    unavailable("\xe4", {{"\xe4", "", .89f, 3.f, .45f}});
    unavailable("test", {{"test", "", std::numeric_limits<float>::quiet_NaN(), 1.f, 1.f}});
    unavailable("test", {{"test", "", .8f, std::numeric_limits<float>::infinity(), 1.f}});
    unavailable("test", {{"test", "", .8f, 1.f, -1.f}});
}

int main() {
    testRiskAndWordOrdering();
    testOriginalByteRanges();
    testInvalidDataClearsPreviousDecision();
}
