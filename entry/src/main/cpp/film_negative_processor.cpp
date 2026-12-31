#include "film_negative_processor.h"
#include <algorithm>
#include <cmath>
#include <cstring>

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

bool FilmNegativeProcessor::ApplyRows(uint8_t* pixels, size_t width, size_t height, size_t stride, const float* m)
{
    if (!pixels || !m || !width || !height || width > stride / 4 || stride > SIZE_MAX / height) return false;
    if (stride == width * 4) {
        ApplyMatrix(pixels, pixels, width * height, m);
    } else {
        for (size_t y = 0; y < height; ++y) {
            auto* row = pixels + y * stride;
            ApplyMatrix(row, row, width, m);
        }
    }
    return true;
}

void FilmNegativeProcessor::ApplyMatrix(const uint8_t* src, uint8_t* dst, size_t count, const float* m)
{
    if (!src || !dst || !m || count == 0) return;
    const float br = 255 * m[4], bg = 255 * m[9], bb = 255 * m[14];
    const bool mono = std::equal(m, m + 5, m + 5) && std::equal(m, m + 5, m + 10);
    if (mono || (m[1] == 0 && m[2] == 0 && m[5] == 0 && m[7] == 0 && m[10] == 0 && m[11] == 0)) {
        ApplyAffine(src, dst, count, m[0], br, m[6], bg, m[12], bb, mono);
        return;
    }
    // Read the full triplet before writing so an in-place pass never reads a transformed channel.
    for (size_t i = 0; i < count; ++i, src += 4, dst += 4) {
        const float r = src[0], g = src[1], b = src[2];
        dst[0] = ClampToByte(m[0]*r + m[1]*g + m[2]*b + br);
        dst[1] = ClampToByte(m[5]*r + m[6]*g + m[7]*b + bg);
        dst[2] = ClampToByte(m[10]*r + m[11]*g + m[12]*b + bb);
        dst[3] = src[3];
    }
}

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

bool FilmNegativeProcessor::MenuRim(const uint8_t* src, size_t srcLen, uint8_t* dst, size_t dstLen,
                                     int width, int height, int stride, const RimGeometry& a)
{
    if (!src || !dst || src == dst || width < 2 || height < 2 || (width & 1) || (height & 1) ||
        stride < width || uint64_t(stride) * height * 3 / 2 > srcLen ||
        a.menuW < 48 || a.menuH < 48 || uint64_t(a.menuW) * a.menuH * 4 > dstLen ||
        !std::isfinite(a.left) || !std::isfinite(a.top) || !std::isfinite(a.width) || !std::isfinite(a.height) ||
        !(a.width > 0 && a.height > 0 && a.guideW > 0 && a.guideH > 0) ||
        a.rotation < 0 || a.rotation >= 360 || a.rotation % 90) return false;

    // Inverse map a 17 vp band along the outward normal of the rounded
    // rectangle. Leave its centre transparent for ArkUI's live backdrop blur.
    constexpr float radius = 24, band = 17;
    const float hw = a.menuW * 0.5f, hh = a.menuH * 0.5f;
    const auto* vu = src + size_t(stride) * height;
    std::memset(dst, 0, size_t(a.menuW) * a.menuH * 4);
    for (int j = 0; j < a.menuH; ++j) {
        const float y = j + 0.5f - hh;
        const float dy = std::max(0.0f, std::abs(y) - hh + radius);
        for (int i = 0; i < a.menuW; ++i) {
            const float x = i + 0.5f - hw;
            const float dx = std::max(0.0f, std::abs(x) - hw + radius);
            const float len = std::sqrt(dx * dx + dy * dy);
            const float depth = radius - len;
            if (depth < 0 || depth >= band) continue;
            const float k = 1 - depth / band;
            const float pull = 13 * k * k / len;
            const float vx = a.left + i + 0.5f + std::copysign(dx * pull, x) - a.width / 2;
            const float vy = a.top + j + 0.5f + std::copysign(dy * pull, y) - a.height / 2;
            if (std::abs(vx) >= a.guideW / 2 || std::abs(vy) >= a.guideH / 2) continue;

            float u = vx / a.width, v = vy / a.height;
            if (a.rotation == 90 || a.rotation == 270) std::swap(u, v);
            if (a.rotation == 180 || a.rotation == 270) u = -u;
            if (a.rotation == 90 || a.rotation == 180) v = -v;
            const float sx = (0.5f + u) * width, sy = (0.5f + v) * height;
            if (!(sx >= 0 && sx < width && sy >= 0 && sy < height)) continue;
            const auto col = size_t(sx), row = size_t(sy);
            const auto* chroma = vu + (row / 2) * stride + (col & ~size_t(1));
            const int luma = (int(src[row * stride + col]) - 16) * 74 + 32;
            const int cr = int(chroma[0]) - 128, cb = int(chroma[1]) - 128;
            const bool line = a.grid && (std::abs(std::abs(vx) - a.guideW / 6) < 0.75f ||
                                         std::abs(std::abs(vy) - a.guideH / 6) < 0.75f);
            auto channel = [line](int value) {
                const int rgb = std::clamp(value >> 6, 0, 255);
                return line ? 136 + rgb * 119 / 255 : rgb;
            };
            auto* p = dst + (size_t(j) * a.menuW + i) * 4;
            p[0] = channel(luma + 102 * cr);
            p[1] = channel(luma - 25 * cb - 52 * cr);
            p[2] = channel(luma + 129 * cb);
            p[3] = ClampToByte(178 * k * k * std::min(1.0f, depth));
        }
    }
    return true;
}

// Sample four points per tile directly from the NV21 preview. No full-size RGB backdrop or blur pass.
void FilmNegativeProcessor::AmbientNv21(const uint8_t* src, uint8_t* dst,
                                        int width, int height, int stride, int cStride)
{
    if (!src || !dst || width < 2 || height < 2 || (width & 1) || (height & 1) ||
        stride < width || cStride < width) return;
    const auto* vu = src + size_t(stride) * height;
    auto* center = dst + (2 * gridHeight * ambientWidth + 2 * gridWidth) * 4;
    for (size_t j = 0; j < gridHeight; ++j) {
        auto* pixel = center + j * ambientWidth * 4;
        for (size_t i = 0; i < gridWidth; ++i) {
            int y = 0, u = 0, v = 0;
            for (unsigned t = 0; t < 4; ++t) {
                const size_t row = (4*j + 1 + (t & 2)) * height / (4*gridHeight);
                const size_t col = (4*i + 1 + (t & 1)*2) * width / (4*gridWidth);
                y += src[row * stride + col];
                const auto* uv = vu + (row / 2) * cStride + (col & ~size_t(1));
                v += uv[0];
                u += uv[1];
            }
            y = (y - 64) * 74 + 128;
            v -= 512;
            u -= 512;
            *pixel++ = std::clamp((y + 102*v) >> 8, 0, 255);
            *pixel++ = std::clamp((y - 25*u - 52*v) >> 8, 0, 255);
            *pixel++ = std::clamp((y + 129*u) >> 8, 0, 255);
            *pixel++ = 255;
        }
    }
    // Pad on the same texture. The renderer interpolates across the boundary just once,
    // leaving no extra rectangular layer under the rounded viewfinder.
    const size_t pitch = ambientWidth * 4;
    auto* first = dst + 2 * gridHeight * pitch;
    for (size_t j = 0; j < gridHeight; j++) {
        auto* row = first + j * pitch;
        for (size_t i = 0; i < 2 * gridWidth; i++) {
            std::memcpy(row + 4*i, row + 8*gridWidth, 4);
            std::memcpy(row + 4*(3*gridWidth+i), row + 4*(3*gridWidth-1), 4);
        }
    }
    for (size_t j = 0; j < 2 * gridHeight; j++) {
        std::memcpy(dst + j*pitch, first, pitch);
        std::memcpy(first + (gridHeight+j)*pitch, first + (gridHeight-1)*pitch, pitch);
    }
}
