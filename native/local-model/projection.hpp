#pragma once

// Tied output projection. Visit every vocabulary row on every token.
// Splitting the activation into two components keeps small features in the dot product.
#include <arm_neon.h>
#include <dispatch/dispatch.h>
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace pim {

template <int Width> struct Packed {
    alignas(64) int8_t hi[Width], lo[Width];
};
template <int Width>
inline float dot(const int8_t *__restrict w, const Packed<Width> *__restrict x) {
    int32x4_t h0 = {}, h1 = {}, h2 = {}, h3 = {}, l0 = {}, l1 = {}, l2 = {}, l3 = {};
    for (int i = 0; i < Width; i += 64) {
        auto v = vld1q_s8_x4(w + i);
        auto a = vld1q_s8_x4(x->hi + i);
        auto b = vld1q_s8_x4(x->lo + i);
        h0 = vdotq_s32(h0, v.val[0], a.val[0]);
        l0 = vdotq_s32(l0, v.val[0], b.val[0]);
        h1 = vdotq_s32(h1, v.val[1], a.val[1]);
        l1 = vdotq_s32(l1, v.val[1], b.val[1]);
        h2 = vdotq_s32(h2, v.val[2], a.val[2]);
        l2 = vdotq_s32(l2, v.val[2], b.val[2]);
        h3 = vdotq_s32(h3, v.val[3], a.val[3]);
        l3 = vdotq_s32(l3, v.val[3], b.val[3]);
    }
    auto high = vaddvq_s32(h0 + h1 + h2 + h3);
    auto low = vaddvq_s32(l0 + l1 + l2 + l3);
    return float(high) + float(low) * (1.0f / 254.0f);
}

template <int Width, int Vocab>
int project(const _Float16 *x, const _Float16 *norm, const int8_t *w, const _Float16 *scales,
            float *scores) {
    static_assert(Width % 64 == 0);
    constexpr int Batch = 256;
    float peak = 0, ss = 0, v[Width];
    for (int i = 0; i < Width; i++) {
        const float t = x[i];
        v[i] = t * float(norm[i]);
        if (!std::isfinite(v[i]))
            return -1;
        ss += t * t;
        peak = std::max(peak, std::abs(v[i]));
    }
    if (!(peak > 0.0f) || !std::isfinite(ss) || !std::isfinite(peak))
        return -1;
    const float gain = 127.0f / peak;
    const float inverse = 1.0f / (gain * std::sqrt(ss / Width + 1e-6f));
    Packed<Width> data;
    for (int i = 0; i < Width; i++) {
        float value = v[i] * gain;
        float rounded = std::nearbyint(value);
        data.hi[i] = int8_t(rounded);
        data.lo[i] = int8_t(std::nearbyint(254.0f * (value - rounded)));
    }
    const Packed<Width> *p = &data;
    dispatch_apply((Vocab + Batch - 1) / Batch,
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t chunk) {
                     int start = chunk * Batch;
                     int end = std::min(Vocab, start + Batch);
                     for (int j = start; j < end; j++)
                         scores[j] = dot(w + j * Width, p) * (float(scales[j]) * inverse);
                   });
    return 0;
}

} // namespace pim
