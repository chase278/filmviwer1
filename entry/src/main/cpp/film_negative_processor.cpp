#include "film_negative_processor.h"
#include <algorithm>
#include <cmath>

#if defined(__ARM_NEON) || defined(__ARM_NEON__)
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
                                        float ab, float bb)
{
    if (src == nullptr || dst == nullptr || count == 0) {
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
    const uint8_t* s = src;
    for (size_t i = 0; i < count; i += static_cast<size_t>(step), s += 4 * step) {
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
    if (src == nullptr || dst == nullptr || width <= 0 || height <= 0) {
        return;
    }
    const int yStride = (rowStride >= width) ? rowStride : width;
    const int cStride = (chromaStride >= width) ? chromaStride : yStride;

    // 预计算色度贡献表（BT.601 全范围），定点缩放 1024 倍。
    int32_t v2r[256], u2g[256], v2g[256], u2b[256];
    for (int i = 0; i < 256; ++i) {
        const float d = static_cast<float>(i - 128);
        v2r[i] = static_cast<int32_t>(std::lround(1.402f * d * 1024.0f));
        u2g[i] = static_cast<int32_t>(std::lround(-0.344f * d * 1024.0f));
        v2g[i] = static_cast<int32_t>(std::lround(-0.714f * d * 1024.0f));
        u2b[i] = static_cast<int32_t>(std::lround(1.772f * d * 1024.0f));
    }

    const uint8_t* yPlane = src;
    const uint8_t* cPlane = src + static_cast<size_t>(yStride) * height;

    uint8_t* out = dst;
    for (int j = 0; j < height; ++j) {
        const uint8_t* yRow = yPlane + static_cast<size_t>(j) * yStride;
        const uint8_t* cRow = cPlane + static_cast<size_t>(j / 2) * cStride;

#if FV_USE_NEON
        // NEON 全向量化路径：每次处理 16 个像素。
        // 定点缩放取 6 位（1.164*64≈75）：亮度项最大 219*75=16425，
        // 蓝色通道最大 16425+113*127≈30776，均在 int16 范围内，可全程 16 位运算。
        // （原先用 1024 倍缩放，255*1192 已溢出 uint16，结果是错的。）
        int i = 0;
        for (; i + 16 <= width; i += 16, out += 64) {
            const uint8x16_t yRaw = vld1q_u8(yRow + i);

            // NV21 色度：V 在奇数位、U 在偶数位。vld2 直接把交错对拆成两路。
            // 每个 UV 对供 2 个像素，用 vzip 展开成 16 通道，与亮度一一对应。
            const uint8x8x2_t uv = vld2_u8(cRow + i);
            const uint8x16_t uExp = vcombine_u8(
                vzip_u8(uv.val[0], uv.val[0]).val[0], vzip_u8(uv.val[0], uv.val[0]).val[1]);
            const uint8x16_t vExp = vcombine_u8(
                vzip_u8(uv.val[1], uv.val[1]).val[0], vzip_u8(uv.val[1], uv.val[1]).val[1]);

            // 亮度：Y' = (Y - 16) * 1.164，先钳位避免 Y<16 时无符号下溢
            const uint8x8_t yClLo = vmax_u8(vget_low_u8(yRaw), vdup_n_u8(16));
            const uint8x8_t yClHi = vmax_u8(vget_high_u8(yRaw), vdup_n_u8(16));
            const int16x8_t yLo = vreinterpretq_s16_u16(vmulq_n_u16(vsubl_u8(yClLo, vdup_n_u8(16)), 75));
            const int16x8_t yHi = vreinterpretq_s16_u16(vmulq_n_u16(vsubl_u8(yClHi, vdup_n_u8(16)), 75));

            const int16x8_t uLo = vreinterpretq_s16_u16(vsubl_u8(vget_low_u8(uExp), vdup_n_u8(128)));
            const int16x8_t uHi = vreinterpretq_s16_u16(vsubl_u8(vget_high_u8(uExp), vdup_n_u8(128)));
            const int16x8_t vLo = vreinterpretq_s16_u16(vsubl_u8(vget_low_u8(vExp), vdup_n_u8(128)));
            const int16x8_t vHi = vreinterpretq_s16_u16(vsubl_u8(vget_high_u8(vExp), vdup_n_u8(128)));

            // BT.601 全范围，6 位定点：R += 1.402V(90)  G += -0.344U(22) -0.714V(46)  B += 1.772U(113)
            const int16x8_t rLo = vaddq_s16(yLo, vmulq_n_s16(vLo, 90));
            const int16x8_t rHi = vaddq_s16(yHi, vmulq_n_s16(vHi, 90));
            const int16x8_t gLo = vaddq_s16(yLo, vaddq_s16(vmulq_n_s16(uLo, -22), vmulq_n_s16(vLo, -46)));
            const int16x8_t gHi = vaddq_s16(yHi, vaddq_s16(vmulq_n_s16(uHi, -22), vmulq_n_s16(vHi, -46)));
            const int16x8_t bLo = vaddq_s16(yLo, vmulq_n_s16(uLo, 113));
            const int16x8_t bHi = vaddq_s16(yHi, vmulq_n_s16(uHi, 113));

            // 饱和窄化：右移 6 位并自动裁剪到 [0,255]，替代标量的比较-截断
            const uint8x8x4_t rgbaLo = {
                vqshrun_n_s16(rLo, 6), vqshrun_n_s16(gLo, 6), vqshrun_n_s16(bLo, 6), vdup_n_u8(255)
            };
            const uint8x8x4_t rgbaHi = {
                vqshrun_n_s16(rHi, 6), vqshrun_n_s16(gHi, 6), vqshrun_n_s16(bHi, 6), vdup_n_u8(255)
            };
            vst4_u8(out, rgbaLo);
            vst4_u8(out + 32, rgbaHi);
        }
        for (; i < width; ++i, out += 4) {
            const int32_t y = (static_cast<int32_t>(yRow[i]) - 16) * 1192;
            const int32_t v = cRow[(i & ~1) + 1];
            const int32_t u = cRow[(i & ~1)];
            int32_t r = (y + v2r[v]) >> 10;
            int32_t g = (y + u2g[u] + v2g[v]) >> 10;
            int32_t b = (y + u2b[u]) >> 10;
            out[0] = static_cast<uint8_t>(r < 0 ? 0 : (r > 255 ? 255 : r));
            out[1] = static_cast<uint8_t>(g < 0 ? 0 : (g > 255 ? 255 : g));
            out[2] = static_cast<uint8_t>(b < 0 ? 0 : (b > 255 ? 255 : b));
            out[3] = 255;
        }
#else
        for (int i = 0; i < width; ++i, out += 4) {
            const int32_t y = (static_cast<int32_t>(yRow[i]) - 16) * 1192;
            const int32_t v = cRow[(i & ~1) + 1];   // NV21：V 在前
            const int32_t u = cRow[(i & ~1)];       // NV21：U 在后

            int32_t r = (y + v2r[v]) >> 10;
            int32_t g = (y + u2g[u] + v2g[v]) >> 10;
            int32_t b = (y + u2b[u]) >> 10;

            out[0] = static_cast<uint8_t>(r < 0 ? 0 : (r > 255 ? 255 : r));
            out[1] = static_cast<uint8_t>(g < 0 ? 0 : (g > 255 ? 255 : g));
            out[2] = static_cast<uint8_t>(b < 0 ? 0 : (b > 255 ? 255 : b));
            out[3] = 255;
        }
#endif
    }
}
