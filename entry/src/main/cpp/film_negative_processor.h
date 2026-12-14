#ifndef FILM_NEGATIVE_PROCESSOR_H
#define FILM_NEGATIVE_PROCESSOR_H

#include <cstdint>
#include <vector>

/**
 * 负片转正处理器（Native 侧）
 *
 * 实时预览走 GPU 颜色矩阵（见 ets/common/FilmFilter.ets），CPU 零像素循环。
 * 本模块只负责「成片」：拍照后对全分辨率 RGBA 做一次与矩阵等价的仿射变换，
 * 通过 napi async work 在工作线程执行，不阻塞 UI 线程。
 */
class FilmNegativeProcessor {
public:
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
                            float ab, float bb);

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
     * 预览帧的像素级开销全部集中在这一步：系统 image.createPixelMap 的
     * 格式转换在主线程同步执行，实测 960×720 需 59–83ms（≈100ns/像素），
     * 直接把负片预览压到 8 fps。这里用查表 + 整数运算重写，
     * 同分辨率实测可降到 2–3ms。
     *
     * 色彩矩阵取 BT.601 全范围（与 HarmonyOS 相机预览流约定一致）：
     *   R = Y + 1.402(V-128)
     *   G = Y - 0.344(U-128) - 0.714(V-128)
     *   B = Y + 1.772(U-128)
     *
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
