#ifndef FILM_NEGATIVE_PROCESSOR_H
#define FILM_NEGATIVE_PROCESSOR_H

#include <cstdint>
#include <cstddef>

// RGBA photo processing and NV21 preview conversion.
class FilmNegativeProcessor {
public:
    static constexpr size_t gridWidth = 24, gridHeight = 18;
    static constexpr size_t ambientWidth = gridWidth * 5, ambientHeight = gridHeight * 5;
    static void AmbientNv21(const uint8_t* src, uint8_t* dst, int width, int height, int stride, int cStride);

    struct RimGeometry {
        float left, top, width, height, guideW, guideH; // viewfinder coordinates in vp
        int rotation, menuW, menuH;
        bool grid;
    };
    // Straight-alpha RGBA. Only the curved rim samples the NV21 preview.
    static bool MenuRim(const uint8_t* src, size_t srcLen, uint8_t* dst, size_t dstLen,
                        int width, int height, int stride, const RimGeometry& area);

    // ArkUI 4×5 matrix with normalized offsets. RGB rows only, alpha is preserved.
    static void ApplyMatrix(const uint8_t* src, uint8_t* dst, size_t count, const float* m);
    // Row stride is in bytes. Do not overwrite padding in a decoder-owned image.
    static bool ApplyRows(uint8_t* pixels, size_t width, size_t height, size_t stride, const float* m);

    /**
     * 对 RGBA8888 缓冲区施加逐通道仿射变换：out = a * in + b。
     * 与 GPU 颜色矩阵严格等价（偏移量 b 为 0–255 量纲）。
     *
     * @param src   输入 RGBA8888 像素
     * @param dst   输出 RGBA8888 像素（可与 src 相同，原地处理）
     * @param count 像素个数
     * @param ar/br 红通道系数与偏移
     * @param ag/bg 绿通道系数与偏移
     * @param ab/bb 蓝通道系数与偏移
     */
    static void ApplyAffine(const uint8_t* src, uint8_t* dst, size_t count,
                            float ar, float br,
                            float ag, float bg,
                            float ab, float bb, bool mono = false);

    /**
     * 统计 RGBA8888 缓冲区的各通道直方图，用于求色阶百分位。
     * 采样步长 stride 可降低开销（预览帧统计时取 2–4）。
     *
     * @param hist  输出 3×256 的直方图计数（调用方清零）
     * @param stride 采样步长（>=1）
     * @return 实际采样像素数
     */
    static size_t BuildHistogram(const uint8_t* src, size_t count,
                                 uint32_t* hist, int stride);

    /**
     * 统计指定矩形区域的取反均值，用于片基色（橙色遮罩）采样。
     * 输出为 255 - 原值 的均值，与原实现 sampleInverted 语义一致。
     */
    static void SampleInverted(const uint8_t* src, int width, int height,
                               int x0, int y0, int x1, int y1,
                               float* outR, float* outG, float* outB);

    /**
     * NV21（YUV_420_SP）→ RGBA8888 转换。
     *
     * BT.601 limited range, NV21 (VU).
     * @param src        NV21 数据：前 width*height 字节为 Y 平面，
     *                   其后为 VU 交替的色度平面
     * @param dst        输出 RGBA8888，需至少 width*height*4 字节
     * @param width      图像宽（偶数）
     * @param height     图像高（偶数）
     * @param rowStride  Y 平面行步长（>= width）；不等于 width 时按行去填充
     * @param chromaStride 色度平面行步长（通常等于 rowStride，0 表示同 rowStride）
     */
    static void Nv21ToRgba(const uint8_t* src, uint8_t* dst,
                           int width, int height,
                           int rowStride, int chromaStride);
};

#endif // FILM_NEGATIVE_PROCESSOR_H
