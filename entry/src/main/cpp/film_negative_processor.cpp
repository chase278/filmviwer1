#include "film_negative_processor.h"
#include <algorithm>
#include <cmath>

#if (defined(__ARM_NEON) || defined(__ARM_NEON__)) && !defined(FV_FORCE_SCALAR)
#include <arm_neon.h>
#define FV_USE_NEON 1
#else
#define FV_USE_NEON 0
#endif

namespace {

inline uint8_t ClampToByte(float v)
{
    if (v <= 0.0f) return 0;
    if (v >= 255.0f) return 255;
    // 四舍五入，避免截断带来的整体偏暗
    return static_cast<uint8_t>(v + 0.5f);
}

} // namespace

void FilmNegativeProcessor::ApplyAffine(const uint8_t* src, uint8_t* dst, size_t count,
                                        float ar, float br,
                                        float ag, float bg,
                                        float ab, float bb, bool mono)
{
    if (src == nullptr || dst == nullptr || count == 0) {
        return;
    }

    if (mono) {
        float r[256], g[256], b[256];
        for (int i = 0; i < 256; ++i) {
            r[i] = ar * i + br;
            g[i] = ag * i;
            b[i] = ab * i;
        }
        for (size_t i = 0; i < count; ++i, src += 4, dst += 4) {
            const uint8_t v = ClampToByte(r[src[0]] + g[src[1]] + b[src[2]]);
            dst[0] = dst[1] = dst[2] = v;
            dst[3] = src[3];
        }
        return;
    }

    // 预计算 256 项查找表：把逐像素的乘加+裁剪降为一次查表。
    // 成片分辨率可达 12MP+，LUT 能显著降低耗时。
    uint8_t lutR[256], lutG[256], lutB[256];
    for (int i = 0; i < 256; ++i) {
        const float x = static_cast<float>(i);
        lutR[i] = ClampToByte(ar * x + br);
        lutG[i] = ClampToByte(ag * x + bg);
        lutB[i] = ClampToByte(ab * x + bb);
    }

    const uint8_t* s = src;
    uint8_t* d = dst;
    for (size_t i = 0; i < count; ++i, s += 4, d += 4) {
        d[0] = lutR[s[0]];
        d[1] = lutG[s[1]];
        d[2] = lutB[s[2]];
        d[3] = s[3];
    }
}

size_t FilmNegativeProcessor::BuildHistogram(const uint8_t* src, size_t count,
                                             uint32_t* hist, int stride)
{
    if (src == nullptr || hist == nullptr || count == 0) {
        return 0;
    }
    const int step = stride < 1 ? 1 : stride;
    uint32_t* hr = hist;
    uint32_t* hg = hist + 256;
    uint32_t* hb = hist + 512;

    size_t sampled = 0;
    for (size_t i = 0; i < count; i += static_cast<size_t>(step)) {
        const uint8_t* s = src + 4 * i;
        hr[s[0]]++;
        hg[s[1]]++;
        hb[s[2]]++;
        ++sampled;
    }
    return sampled;
}

void FilmNegativeProcessor::SampleInverted(const uint8_t* src, int width, int height,
                                           int x0, int y0, int x1, int y1,
                                           float* outR, float* outG, float* outB)
{
    if (src == nullptr || width <= 0 || height <= 0 ||
        outR == nullptr || outG == nullptr || outB == nullptr) {
        return;
    }

    const int cx0 = std::max(0, std::min(x0, x1));
    const int cy0 = std::max(0, std::min(y0, y1));
    const int cx1 = std::min(width - 1, std::max(x0, x1));
    const int cy1 = std::min(height - 1, std::max(y0, y1));

    if (cx1 < cx0 || cy1 < cy0) {
        *outR = *outG = *outB = 0.0f;
        return;
    }

    uint64_t sr = 0, sg = 0, sb = 0;
    uint64_t n = 0;
    for (int y = cy0; y <= cy1; ++y) {
        const uint8_t* row = src + static_cast<size_t>(y) * width * 4;
        for (int x = cx0; x <= cx1; ++x) {
            const uint8_t* p = row + static_cast<size_t>(x) * 4;
            sr += (255u - p[0]);
            sg += (255u - p[1]);
            sb += (255u - p[2]);
            ++n;
        }
    }

    if (n == 0) {
        *outR = *outG = *outB = 0.0f;
        return;
    }
    const float inv = 1.0f / static_cast<float>(n);
    *outR = static_cast<float>(sr) * inv;
    *outG = static_cast<float>(sg) * inv;
    *outB = static_cast<float>(sb) * inv;
}

// ── NV21 → RGBA ────────────────────────────────────────────

void FilmNegativeProcessor::Nv21ToRgba(const uint8_t* src, uint8_t* dst,
                                       int width, int height,
                                       int rowStride, int chromaStride)
{
    if (!src || !dst || width <= 0 || height <= 0 || (width & 1) || (height & 1) ||
        rowStride < width || (chromaStride != 0 && chromaStride < width)) return;

    if (chromaStride == 0) chromaStride = rowStride;
    const auto* vu = src + size_t(rowStride) * height;
    // BT.601 limited range, 6 fractional bits. Same rounding for SIMD and tails.
    for (int j = 0; j < height; ++j) {
        const auto* yRow = src + size_t(j) * rowStride;
        const auto* cRow = vu + size_t(j / 2) * chromaStride;
        int i = 0;
#if FV_USE_NEON
        const auto center = vdup_n_u8(128);
        for (; i <= width - 16; i += 16, dst += 64) {
            const auto chroma = vld2_u8(cRow + i);
            const auto v = vreinterpretq_s16_u16(vsubl_u8(chroma.val[0], center));
            const auto u = vreinterpretq_s16_u16(vsubl_u8(chroma.val[1], center));
            const auto red = vmulq_n_s16(v, 102);
            const auto green = vmlaq_n_s16(vmulq_n_s16(u, -25), v, -52);
            const auto blue = vmulq_n_s16(u, 129);
            const auto luma = vld2_u8(yRow + i);
            uint8x16x4_t rgba;
            uint8x8x2_t r, g, b;
            for (int k = 0; k < 2; ++k) {
                const auto y = vmulq_n_s16(vreinterpretq_s16_u16(
                    vsubl_u8(luma.val[k], vdup_n_u8(16))), 74);
                r.val[k] = vqrshrun_n_s16(vaddq_s16(y, red), 6);
                g.val[k] = vqrshrun_n_s16(vaddq_s16(y, green), 6);
                // Saturate before narrowing for super-white luma plus high U.
                b.val[k] = vqrshrun_n_s16(vqaddq_s16(y, blue), 6);
            }
            auto interleave = [](uint8x8x2_t pair) {
                auto z = vzip_u8(pair.val[0], pair.val[1]);
                return vcombine_u8(z.val[0], z.val[1]);
            };
            rgba.val[0] = interleave(r);
            rgba.val[1] = interleave(g);
            rgba.val[2] = interleave(b);
            rgba.val[3] = vdupq_n_u8(255);
            vst4q_u8(dst, rgba);
        }
#endif
        for (; i < width; ++i, dst += 4) {
            const int y = (int(yRow[i]) - 16) * 74 + 32;
            const int v = int(cRow[i & ~1]) - 128;
            const int u = int(cRow[i | 1]) - 128;
            dst[0] = std::clamp((y + 102 * v) >> 6, 0, 255);
            dst[1] = std::clamp((y - 25 * u - 52 * v) >> 6, 0, 255);
            dst[2] = std::clamp((y + 129 * u) >> 6, 0, 255);
            dst[3] = 255;
        }
    }
}
