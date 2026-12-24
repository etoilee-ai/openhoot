#pragma once

// Calibrated Qwen first-pass risk for Chinese, English and mixed dictation.
// All offsets are in the decoder's original UTF-8 bytes. No transcript, token
// probability or alternate spelling is kept in the snapshot.
#include <transcribe/qwen_stream.h>
#include <CoreFoundation/CoreFoundation.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <numeric>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace openhoot_review {

struct Token {
    std::string text, alt;
    float p, gap, entropy;
};

namespace detail {
// Frozen logistic readouts. The intercept is first, followed by the features
// in unit and clip order below. Calibration SHA-256 from the 1,607-clip study
// ce45d1ebbc7c41b414cd96b7bc650abfaaabf9ac6c3b9eef9139d4981ae1aade.
constexpr double unit_weights[] = {
    1.6827376417888087,    -1.0004216513535844,  1.0357416750786956,   0.007081807757706687, -0.33706077493235814,
    -0.7174856089703423,   0.6219101543226295,   -0.39863891700510007, 0.6406472938172069,   1.3396472392863847,
    -0.052763602677782365, 0.002693622959440634, -0.1125202079440795,  0.1279381920715199,   -0.255099053334517,
    -1.749187262018733,    0.35220982574652504,  -0.5654113891312676,  -0.5195256129942852,  -0.6935998738001244,
    -1.8071028505354272,   2.4747516383466555,   -0.3063021215150797,  -0.2862417651801102,  -0.3982583250874015,
    -3.2199410509942474,   0.9231049786612586,   0.11668893895617954,  0.41802098554980216,  -0.37646598476032933,
    -0.5869838330481206,   0.23303400498356555,  -0.14450171673631176, 0.8910984420338852,   -0.12716638784032824,
    0.4485045006220558,    -2.376791875887557,   -0.1877474988804645,  -0.4947053563408106,  -0.6305403424820789,
    0.9497510370906694,    -0.17553401573131158, -0.4038810139464656,  -0.39863891700510007, -0.7992174043520625,
    -0.4034892007807329,   0.5278653273190179,   0.3250922329246204};
constexpr double clip_weights[] = {
    -1.6722537583011887, 1.72072667643921,      1.0750850836398775,   0.4524544177443052,   1.4369509748559872,
    1.5615338392848594,  -0.024379812946996288, 0.019724856276411466, 0.19810777716198683,  0.24848415810012742,
    0.16641620028206638, 0.4733897127811967,    1.6854344275721316,   -0.04090613296140943, 0.015824998729092106,
    -2.596618305298978,  -0.1814304510260893};
constexpr double review_threshold = 0.6391434499231643;

using Scalars = std::u32string;
using Bytes = std::string_view;
struct Symbol {
    char32_t value;
    int begin, end;
};
struct Span {
    int begin, end, len;
    bool latin, number;
};
inline bool letter(char32_t x) { return x >= 'a' && x <= 'z'; }
inline bool digit(char32_t x) { return x >= '0' && x <= '9'; }
inline bool han(char32_t x) { return x >= 0x3400 && x <= 0x9fff; }
inline bool begins(const Scalars &x, const Scalars &prefix) {
    return x.size() >= prefix.size() && x.compare(0, prefix.size(), prefix) == 0;
}
// Normalize one scalar at a time, retaining original UTF-8 byte ranges.
inline void normalize_scalar(char32_t x, int begin, int end, std::vector<Symbol> &out) {
    UniChar buf[2];
    int n = 1;
    if (x < 0x10000)
        buf[0] = x;
    else {
        n = 2;
        CFStringGetSurrogatePairForLongCharacter(x, buf);
    }
    CFMutableStringRef text = CFStringCreateMutable(nullptr, 0);
    if (!text)
        return;
    CFStringAppendCharacters(text, buf, n);
    CFStringNormalize(text, kCFStringNormalizationFormKC);
    CFStringLowercase(text, nullptr);
    for (int j = 0; j < CFStringGetLength(text); ++j) {
        char32_t k = CFStringGetCharacterAtIndex(text, j);
        out.push_back({k == 0x2019 ? char32_t(39) : k, begin, end});
    }
    CFRelease(text);
}
inline bool symbols(Bytes raw, std::vector<Symbol> &out) {
    bool valid = true;
    for (int i = 0; i < int(raw.size());) {
        int a = i;
        uint8_t b = uint8_t(raw[i++]);
        char32_t x = b;
        if (b >= 128) {
            int n = b < 194 || b > 244 ? -1 : (b < 224 ? 1 : (b < 240 ? 2 : 3));
            if (n < 0 || i + n > int(raw.size())) {
                valid = false;
                continue;
            }
            x = b & ((1u << (6 - n)) - 1);
            int j = 0;
            for (; j < n; ++j) {
                uint8_t v = uint8_t(raw[i + j]);
                if ((v & 192) != 128)
                    break;
                x = (x << 6) | (v & 63);
            }
            if (j != n || (n == 2 && x < 2048) || (n == 3 && x < 65536) || (x >= 0xd800 && x <= 0xdfff) ||
                x > 0x10ffff) {
                valid = false;
                continue;
            }
            i += n;
        }
        if (x >= 0xff01 && x <= 0xff5e)
            x -= 0xfee0;
        if (x >= 'A' && x <= 'Z')
            x += 32;
        if (x == 0x2019)
            x = 39;
        if (x < 128 || han(x) || (x >= 0x3000 && x <= 0x303f) || (x >= 0x2010 && x <= 0x202f))
            out.push_back({x, a, i});
        else
            normalize_scalar(x, a, i, out);
    }
    return valid;
}
inline Scalars collect(Bytes raw, bool &valid, std::vector<Span> *positions = nullptr) {
    std::vector<Symbol> seq;
    seq.reserve(raw.size());
    valid = symbols(raw, seq);
    Scalars s;
    const int n = int(seq.size());
    for (int i = 0; i < n;) {
        int j = i;
        char32_t x = seq[i].value;
        if (han(x))
            ++i;
        else if (digit(x)) {
            do {
                ++i;
            } while (i < n && digit(seq[i].value));
        } else if (letter(x)) {
            ++i;
            while (i < n) {
                if (letter(seq[i].value))
                    ++i;
                else if (seq[i].value == 39 && i + 1 < n && letter(seq[i + 1].value))
                    i += 2;
                else
                    break;
            }
        } else {
            ++i;
            continue;
        }
        if (positions)
            positions->push_back({seq[j].begin, seq[i - 1].end, i - j, letter(x), digit(x)});
        for (; j < i; ++j)
            s += seq[j].value;
    }
    return s;
}
// Byte-pair fragments can straddle a Unicode scalar. Reconstruct the text
// first, then align each word with every fragment touching its byte range.
// A runner-up which spells the same prefix contributes mass to that reading.
struct Piece {
    int begin, end;
    Scalars orig, alt;
    double p, a, g, h;
    bool split, equiv, literal, punct, altpunct;
    double risk() const { return 1. - p - a * equiv; }
};
struct Unit {
    int lo, hi, weak;
    bool split, cont;
    double risk, lose;
};
template <size_t N> inline double dot(const double (&w)[N], const std::array<double, N - 1> &x) {
    double a = w[0];
    for (size_t i = 0; i < x.size(); ++i)
        a += w[i + 1] * x[i];
    return 1. / (1. + std::exp(-std::clamp(a, -50., 50.)));
}

inline openhoot_kit_review_risk score(Bytes text, const std::vector<Token> &row, int sample_count) {
    if (sample_count <= 0 || text.empty() || text.size() > 4096 || row.empty() || row.size() > 1024 ||
        text.find('\0') != Bytes::npos)
        return {};
    bool valid;
    std::vector<Span> spans;
    collect(text, valid, &spans);
    if (!valid || spans.empty())
        return {};
    const int n = int(spans.size());
    std::vector<Piece> pieces;
    pieces.reserve(row.size());
    int offset = 0;
    for (auto &t : row) {
        if (t.text.empty() || t.text.size() > text.size() - offset || t.alt.size() > 4096 || !std::isfinite(t.p) ||
            !(t.p > 0 && t.p <= 1) || !std::isfinite(t.gap) || t.gap < 0 || !std::isfinite(t.entropy) || t.entropy < 0)
            return {};
        Piece m{};
        m.begin = offset;
        offset += int(t.text.size());
        m.end = offset;
        if (text.substr(m.begin, t.text.size()) != t.text)
            return {};
        m.p = std::clamp(double(t.p), 1e-10, 1.);
        m.g = t.gap;
        m.h = t.entropy;
        m.a = m.p * std::exp(-m.g);
        bool src, alt, ok;
        m.orig = collect(t.text, src);
        m.alt = collect(t.alt, alt);
        if (!src)
            m.orig.clear();
        if (!alt)
            m.alt.clear();
        m.split = !src;
        m.punct = src && !t.text.empty() && m.orig.empty();
        m.altpunct = alt && !t.alt.empty() && m.alt.empty();
        m.literal = !m.orig.empty() && m.orig == m.alt;
        m.equiv = src && alt && (m.alt.empty() ? !t.alt.empty() : begins(collect(text.substr(m.begin, 96), ok), m.alt));
        pieces.push_back(std::move(m));
    }
    if (offset != int(text.size()))
        return {};
    // Use the weakest overlapping fragment. A multi-character token can
    // therefore inform several adjacent positions.
    std::vector<Unit> u;
    u.reserve(n);
    int start = 0;
    double avg = 0;
    for (auto &s : spans) {
        while (start < int(pieces.size()) && pieces[start].end <= s.begin)
            ++start;
        int end = start, weak = start;
        double adj = 1., prod = 1.;
        bool split = false;
        for (; end < int(pieces.size()) && pieces[end].begin < s.end; ++end) {
            const auto &f = pieces[end];
            if (f.p < pieces[weak].p)
                weak = end;
            adj = std::min(adj, f.p + f.a * f.equiv);
            prod *= f.p + f.a * f.equiv;
            split |= f.split;
        }
        if (start == end)
            return {};
        int a = pieces[start].begin;
        bool cont = a < s.begin && !collect(text.substr(a, s.begin - a), valid).empty();
        u.push_back({start, end, weak, split, cont, 1. - adj, 1. - prod});
        avg += 1. - adj;
    }
    avg /= n;
    auto local = [&](int i, int j) {
        double m = 0.;
        for (int k = std::max(0, i); k < std::min(j, n); ++k)
            m = std::max(m, u[k].risk);
        return m;
    };
    auto near = [&](int k) {
        std::array<double, 4> z{};
        if (k >= 0 && k < int(pieces.size())) {
            const auto &t = pieces[k];
            z = {t.risk(), t.h, t.a * t.equiv, double(t.p > .99)};
        }
        return z;
    };
    // The position features measure local uncertainty, adjacent context,
    // runner-up overlap, fragment boundaries and script.
    std::vector<double> values;
    values.reserve(n);
    double latin = 0;
    for (int i = 0; i < n; ++i) {
        auto &pos = spans[i];
        auto &v = u[i];
        int k = v.weak;
        auto &m = pieces[k];
        double p = m.p, a = m.a, h = m.h, c = v.risk;
        auto &y = m.orig;
        auto &z = m.alt;
        bool prefix = !y.empty() && !z.empty() && y[0] == z[0] && !m.equiv;
        bool trunc = !z.empty() && y != z && begins(y, z);
        bool extend = !y.empty() && z.size() > y.size() && begins(z, y);
        bool ascii = !z.empty() && z[0] < 128;
        auto prev = near(k - 1), next = near(k + 1);
        latin += pos.latin;
        values.push_back(dot(unit_weights, {c,
                                            h,
                                            std::min(m.g, 14.),
                                            a * m.equiv,
                                            double(m.literal),
                                            double(pos.latin),
                                            double(v.cont),
                                            local(i - 2, i),
                                            local(i + 1, i + 3),
                                            avg,
                                            prev[0],
                                            prev[1],
                                            prev[2],
                                            prev[3],
                                            next[0],
                                            next[1],
                                            next[2],
                                            next[3],
                                            1. - p,
                                            a,
                                            v.lose,
                                            1. - p - a,
                                            -std::log(std::max(1e-7, 1. - p)),
                                            double(m.equiv),
                                            double(v.split),
                                            double(pos.number),
                                            double(i == 0),
                                            double(i == n - 1),
                                            double(prefix),
                                            double(extend),
                                            double(trunc),
                                            double(m.altpunct),
                                            double(ascii),
                                            double(ascii != pos.latin),
                                            prefix * c,
                                            c * pos.latin,
                                            h * m.equiv,
                                            std::log1p(n),
                                            std::log1p(pos.len),
                                            std::log1p(v.hi - v.lo),
                                            double(i > 0 && spans[i - 1].latin),
                                            double(i + 1 < n && spans[i + 1].latin),
                                            double(i > 0 && u[i - 1].weak == k),
                                            double(i + 1 < n && u[i + 1].weak == k),
                                            double(std::min(4, int(y.size()))),
                                            local(i - 4, i),
                                            local(i + 1, i + 5)}));
    }
    std::vector<int> ids(n);
    std::iota(ids.begin(), ids.end(), 0);
    std::stable_sort(ids.begin(), ids.end(), [&](int i, int j) { return values[i] > values[j]; });
    // The clip classifier uses the whole distribution, including punctuation
    // and the lower-ranked positions. Top-three spans are separate hints.
    double sum = 0., squares = 0., tail = 0., max_any = -1., max_punct = 0., mean = 0., max_h = 0., alt_punct = 0.;
    for (int j = 0; j < n; ++j) {
        double p = values[ids[j]];
        sum += p;
        squares += p * p;
        if (j >= 3)
            tail += p;
    }
    for (auto &m : pieces) {
        max_any = std::max(max_any, m.risk());
        mean += m.risk();
        max_h = std::max(max_h, m.h);
        if (m.punct) {
            max_punct = std::max(max_punct, m.h);
            alt_punct = std::max(alt_punct, m.a);
        }
    }
    double first = values[ids[0]];
    openhoot_kit_review_risk result{};
    result.risk =
        dot(clip_weights,
            {first, n >= 2 ? values[ids[1]] : 0., n >= 3 ? values[ids[2]] : 0., sum / n, std::log1p(sum), std::log1p(n),
             squares, tail, std::min(10., -std::log(std::max(1e-6, 1. - first))), max_any, max_punct,
             mean / pieces.size(), max_h, std::log1p(sample_count / 16000.), latin / n, alt_punct});

    result.review = result.risk >= review_threshold;
    result.count = std::min(n, 3);
    for (int j = 0; j < result.count; ++j) {
        const auto i = ids[j];
        result.spans[j] = {spans[i].begin, spans[i].end, values[i]};
    }
    return result;
}
} // namespace detail

struct Snapshot {
    openhoot_kit_review_risk result{};

    void record(std::string_view text, const std::vector<Token> &rows, int sample_count) noexcept {
        // This advisory pass must not invalidate a successful decode.
        try {
            result = detail::score(text, rows, sample_count);
        } catch (...) {
            result = {};
        }
    }
};
} // namespace openhoot_review
