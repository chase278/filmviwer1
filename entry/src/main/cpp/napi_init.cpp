#include "napi/native_api.h"
#include "film_negative_processor.h"
#include <multimedia/image_framework/image/pixelmap_native.h>
#include <dlfcn.h>
#include <cstring>
#include <cmath>
#include <string>
#include <vector>

namespace {

constexpr int kHistBins = 256;
constexpr int kHistChannels = 3;

// ── 工具函数 ────────────────────────────────────────────────

bool GetArrayBuffer(napi_env env, napi_value v, void** data, size_t* len)
{
    bool isAb = false;
    if (napi_is_arraybuffer(env, v, &isAb) != napi_ok || !isAb) {
        return false;
    }
    return napi_get_arraybuffer_info(env, v, data, len) == napi_ok && *data != nullptr;
}

bool GetDouble(napi_env env, napi_value v, double* out)
{
    return napi_get_value_double(env, v, out) == napi_ok;
}

bool GetInt32(napi_env env, napi_value v, int32_t* out)
{
    return napi_get_value_int32(env, v, out) == napi_ok;
}

napi_value MakeError(napi_env env, const char* msg)
{
    napi_value err, code, str;
    napi_create_string_utf8(env, msg, NAPI_AUTO_LENGTH, &str);
    napi_create_string_utf8(env, "FILM_ERR", NAPI_AUTO_LENGTH, &code);
    napi_create_error(env, code, str, &err);
    return err;
}

napi_value RejectDeferred(napi_env env, napi_deferred deferred, const char* msg)
{
    napi_reject_deferred(env, deferred, MakeError(env, msg));
    return nullptr;
}

// ── 异步任务：仿射变换（成片处理）────────────────────────────

struct AffineWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    // Pin the private PixelMap or the legacy ArrayBuffer until the worker finishes.
    napi_ref outRef = nullptr;
    OH_PixelmapNative* map = nullptr;
    bool applied = false;
    uint8_t* pixels = nullptr;
    size_t count = 0;
    float matrix[15] = {};
    bool ok = false;

    ~AffineWork() {
        if (map) OH_PixelmapNative_Release(map);
    }
};

// PixelMap conversion is API 12. Resolve the API 15 lock pair at runtime so
// API 12–14 devices can still load the module and use the buffer path.
bool TryFilterMap(AffineWork& w)
{
    static const auto lock = reinterpret_cast<decltype(&OH_PixelmapNative_AccessPixels)>(
        dlsym(RTLD_DEFAULT, "OH_PixelmapNative_AccessPixels"));
    static const auto unlock = reinterpret_cast<decltype(&OH_PixelmapNative_UnaccessPixels)>(
        dlsym(RTLD_DEFAULT, "OH_PixelmapNative_UnaccessPixels"));
    if (!lock || !unlock) return true;

    OH_Pixelmap_ImageInfo* info = nullptr;
    if (OH_PixelmapImageInfo_Create(&info) != IMAGE_SUCCESS || !info) return true;
    uint32_t width = 0, height = 0, stride = 0;
    int32_t format = 0;
    const bool valid = OH_PixelmapNative_GetImageInfo(w.map, info) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_GetPixelFormat(info, &format) == IMAGE_SUCCESS && format == PIXEL_FORMAT_RGBA_8888 &&
        OH_PixelmapImageInfo_GetWidth(info, &width) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_GetHeight(info, &height) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_GetRowStride(info, &stride) == IMAGE_SUCCESS;
    OH_PixelmapImageInfo_Release(info);
    void* addr = nullptr;
    if (!valid || lock(w.map, &addr) != IMAGE_SUCCESS) return true;
    w.applied = FilmNegativeProcessor::ApplyRows(static_cast<uint8_t*>(addr), width, height, stride, w.matrix);
    // An unlock failure after a write must never trigger a second inversion.
    return unlock(w.map) == IMAGE_SUCCESS;
}

void AffineExecute(napi_env, void* data)
{
    auto* w = static_cast<AffineWork*>(data);
    if (w->map) {
        w->ok = TryFilterMap(*w);
        return;
    }
    if (w->pixels == nullptr) {
        return;
    }
    FilmNegativeProcessor::ApplyMatrix(w->pixels, w->pixels, w->count, w->matrix);
    w->ok = true;
}

void AffineComplete(napi_env env, napi_status status, void* data)
{
    auto* w = static_cast<AffineWork*>(data);
    if (status == napi_ok && w->ok && w->map) {
        napi_value result = nullptr;
        napi_get_boolean(env, w->applied, &result);
        napi_resolve_deferred(env, w->deferred, result);
    } else if (status == napi_ok && w->ok) {
        napi_value outBuf = nullptr;
        void* outData = nullptr;
        size_t outLen = 0;
        if (napi_get_reference_value(env, w->outRef, &outBuf) == napi_ok && outBuf != nullptr &&
            napi_get_arraybuffer_info(env, outBuf, &outData, &outLen) == napi_ok &&
            outData == w->pixels && outLen == w->count * 4) {
            napi_resolve_deferred(env, w->deferred, outBuf);
        } else {
            RejectDeferred(env, w->deferred, "output buffer unavailable");
        }
    } else {
        RejectDeferred(env, w->deferred, "affine processing failed");
    }
    if (w->outRef != nullptr) {
        napi_delete_reference(env, w->outRef);
    }
    napi_delete_async_work(env, w->work);
    delete w;
}

// Copy the first three rows of the ArkUI matrix before starting asynchronous work.
bool CopyMatrix(napi_env env, napi_value matrix, float* out)
{
    uint32_t length = 0;
    if (napi_get_array_length(env, matrix, &length) != napi_ok || length != 20) return false;
    for (uint32_t i = 0; i < 15; ++i) {
        napi_value element = nullptr;
        double value = 0;
        if (napi_get_element(env, matrix, i, &element) != napi_ok || !GetDouble(env, element, &value) ||
            !std::isfinite(value) || std::abs(value) > 4096) return false;
        out[i] = static_cast<float>(value);
    }
    return true;
}

napi_value QueueAffine(napi_env env, AffineWork* w, napi_value owner)
{
    napi_value promise = nullptr;
    if (napi_create_reference(env, owner, 1, &w->outRef) != napi_ok ||
        napi_create_promise(env, &w->deferred, &promise) != napi_ok) {
        if (w->outRef) napi_delete_reference(env, w->outRef);
        delete w;
        napi_throw_error(env, nullptr, "cannot retain image for processing");
        return nullptr;
    }
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "filmviewer.applyAffine", NAPI_AUTO_LENGTH, &resourceName);
    if (napi_create_async_work(env, nullptr, resourceName,
                               AffineExecute, AffineComplete, w, &w->work) != napi_ok ||
        napi_queue_async_work(env, w->work) != napi_ok) {
        RejectDeferred(env, w->deferred, "applyAffine: cannot queue work");
        if (w->work) napi_delete_async_work(env, w->work);
        napi_delete_reference(env, w->outRef);
        delete w;
    }
    return promise;
}

napi_value TryApplyPixelMap(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2];
    auto* w = new AffineWork();
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok ||
        argc != 2 || !CopyMatrix(env, args[1], w->matrix)) {
        delete w;
        napi_throw_type_error(env, nullptr, "tryApplyPixelMap: expected PixelMap and 4x5 matrix");
        return nullptr;
    }
    if (OH_PixelmapNative_ConvertPixelmapNativeFromNapi(env, args[0], &w->map) != IMAGE_SUCCESS || !w->map) {
        delete w;
        napi_deferred deferred = nullptr;
        napi_value result = nullptr, promise = nullptr;
        if (napi_create_promise(env, &deferred, &promise) != napi_ok) {
            napi_throw_error(env, nullptr, "tryApplyPixelMap: cannot create promise");
            return nullptr;
        }
        napi_get_boolean(env, false, &result);
        napi_resolve_deferred(env, deferred, result);
        return promise;
    }
    return QueueAffine(env, w, args[0]);
}

napi_value ApplyAffine(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    void* data = nullptr;
    size_t byteLength = 0;
    int32_t width = 0, height = 0;
    if (argc != 4 || !GetArrayBuffer(env, args[0], &data, &byteLength) ||
        !GetInt32(env, args[1], &width) || !GetInt32(env, args[2], &height)) {
        napi_throw_type_error(env, nullptr, "applyAffine: expected RGBA, width, height, 4x5 matrix");
        return nullptr;
    }
    if (width <= 0 || height <= 0) {
        napi_throw_range_error(env, nullptr, "applyAffine: invalid size");
        return nullptr;
    }
    const size_t expected = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    if (byteLength < expected) {
        napi_throw_range_error(env, nullptr, "applyAffine: buffer too small");
        return nullptr;
    }

    auto* w = new AffineWork();
    w->count = static_cast<size_t>(width) * static_cast<size_t>(height);
    if (!CopyMatrix(env, args[3], w->matrix)) {
        delete w;
        napi_throw_type_error(env, nullptr, "applyAffine: invalid matrix");
        return nullptr;
    }

    // 输出 ArrayBuffer 必须在主线程预先创建：在 async complete 回调里创建
    // 在真机上会失败（实测 napi_create_arraybuffer 返回非 napi_ok）。
    napi_value outBuf = nullptr;
    void* outData = nullptr;
    if (napi_create_arraybuffer(env, expected, &outData, &outBuf) != napi_ok || outData == nullptr) {
        delete w;
        napi_throw_error(env, nullptr, "applyAffine: cannot allocate output buffer");
        return nullptr;
    }
    w->pixels = static_cast<uint8_t*>(outData);
    std::memcpy(w->pixels, data, expected);
    return QueueAffine(env, w, outBuf);
}

// ── 同步：NV21 → RGBA（预览帧）─────────────────────────────

/**
 * nv21ToRgba(buffer, width, height, rowStride, chromaStride): ArrayBuffer
 * NV21 → RGBA8888，同步返回。
 *
 * 刻意做成同步：查表实现在 960×720 下仅 2–3ms，远低于 async work 的线程
 * 调度开销（实测异步版本反而让每帧多出数百毫秒延迟）。
 */
napi_value Nv21ToRgba(napi_env env, napi_callback_info info)
{
    size_t argc = 5;
    napi_value args[5];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 5) {
        napi_throw_type_error(env, nullptr, "nv21ToRgba expects 5 arguments");
        return nullptr;
    }

    void* data = nullptr;
    size_t byteLength = 0;
    int32_t width = 0, height = 0, rowStride = 0, chromaStride = 0;
    if (!GetArrayBuffer(env, args[0], &data, &byteLength) ||
        !GetInt32(env, args[1], &width) || !GetInt32(env, args[2], &height) ||
        !GetInt32(env, args[3], &rowStride) || !GetInt32(env, args[4], &chromaStride)) {
        napi_throw_type_error(env, nullptr, "nv21ToRgba: invalid arguments");
        return nullptr;
    }

    if (width <= 0 || height <= 0 || (width & 1) || (height & 1) || rowStride < width ||
        (chromaStride != 0 && chromaStride < width)) {
        napi_throw_range_error(env, nullptr, "nv21ToRgba: invalid size");
        return nullptr;
    }
    const int cStride = chromaStride > 0 ? chromaStride : rowStride;
    const size_t needed = static_cast<size_t>(rowStride) * height +
                          static_cast<size_t>(cStride) * (height / 2);
    if (byteLength < needed) {
        napi_throw_range_error(env, nullptr, "nv21ToRgba: buffer too small");
        return nullptr;
    }

    const size_t outBytes = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;

    napi_value outBuf = nullptr;
    void* outData = nullptr;
    if (napi_create_arraybuffer(env, outBytes, &outData, &outBuf) != napi_ok || outData == nullptr) {
        napi_throw_error(env, nullptr, "nv21ToRgba: cannot allocate output buffer");
        return nullptr;
    }

    FilmNegativeProcessor::Nv21ToRgba(
        static_cast<const uint8_t*>(data), static_cast<uint8_t*>(outData),
        width, height, rowStride, cStride);
    return outBuf;
}

/**
 * nv21ToRgbaInto(src, dst, width, height, rowStride, chromaStride): void
 *
 * 与 nv21ToRgba 相同的转换，但写入调用方提供的 dst 缓冲区。
 *
 * 预览链路每帧都要产出 width*height*4 字节（960×720 约 2.76MB）。
 * 每帧 napi_create_arraybuffer 会向系统申请一块全新匿名内存并触发
 * 缺页中断，实测占每帧耗时的相当一部分；复用同一块缓冲后这部分开销归零。
 * ArkTS 侧持有该缓冲并循环使用，因此这里不返回新对象。
 */
napi_value Nv21ToRgbaInto(napi_env env, napi_callback_info info)
{
    size_t argc = 7;
    napi_value args[7];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 6) {
        napi_throw_type_error(env, nullptr, "nv21ToRgbaInto expects 6 arguments");
        return nullptr;
    }

    void* src = nullptr;
    void* dst = nullptr;
    size_t srcLen = 0;
    size_t dstLen = 0;
    int32_t width = 0, height = 0, rowStride = 0, chromaStride = 0;
    if (!GetArrayBuffer(env, args[0], &src, &srcLen) ||
        !GetArrayBuffer(env, args[1], &dst, &dstLen) ||
        !GetInt32(env, args[2], &width) || !GetInt32(env, args[3], &height) ||
        !GetInt32(env, args[4], &rowStride) || !GetInt32(env, args[5], &chromaStride)) {
        napi_throw_type_error(env, nullptr, "nv21ToRgbaInto: invalid arguments");
        return nullptr;
    }

    if (width <= 0 || height <= 0 || (width & 1) || (height & 1) || rowStride < width ||
        (chromaStride != 0 && chromaStride < width)) {
        napi_throw_range_error(env, nullptr, "nv21ToRgbaInto: invalid size");
        return nullptr;
    }
    const int cStride = chromaStride > 0 ? chromaStride : rowStride;
    const size_t needed = static_cast<size_t>(rowStride) * height +
                          static_cast<size_t>(cStride) * (height / 2);
    bool ambient = false;
    if (argc == 7) napi_get_value_bool(env, args[6], &ambient);
    const size_t outBytes = ambient ?
        FilmNegativeProcessor::ambientWidth * FilmNegativeProcessor::ambientHeight * 4 :
        static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    if (src == dst || srcLen < needed) {
        napi_throw_range_error(env, nullptr, "nv21ToRgbaInto: source buffer too small");
        return nullptr;
    }
    if (dstLen < outBytes) {
        napi_throw_range_error(env, nullptr, "nv21ToRgbaInto: destination buffer too small");
        return nullptr;
    }

    const auto convert = ambient ? FilmNegativeProcessor::AmbientNv21 : FilmNegativeProcessor::Nv21ToRgba;
    convert(
        static_cast<const uint8_t*>(src), static_cast<uint8_t*>(dst),
        width, height, rowStride, cStride);

    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    return undefined;
}

napi_value MenuRim(napi_env env, napi_callback_info info)
{
    size_t argc = 6;
    napi_value args[6], value = nullptr;
    void *src = nullptr, *dst = nullptr;
    size_t srcLen = 0, dstLen = 0;
    int32_t w = 0, h = 0, stride = 0;
    FilmNegativeProcessor::RimGeometry a{};
    auto number = [&](const char* key, float& out) {
        double x = 0;
        if (napi_get_named_property(env, args[5], key, &value) != napi_ok || !GetDouble(env, value, &x)) return false;
        out = static_cast<float>(x);
        return std::isfinite(out);
    };
    auto integer = [&](const char* key, int& out) {
        return napi_get_named_property(env, args[5], key, &value) == napi_ok && GetInt32(env, value, &out);
    };
    const bool ok = napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) == napi_ok && argc == 6 &&
        GetArrayBuffer(env, args[0], &src, &srcLen) && GetArrayBuffer(env, args[1], &dst, &dstLen) &&
        GetInt32(env, args[2], &w) && GetInt32(env, args[3], &h) && GetInt32(env, args[4], &stride) &&
        number("left", a.left) && number("top", a.top) && number("width", a.width) && number("height", a.height) &&
        number("guideW", a.guideW) && number("guideH", a.guideH) && integer("rotation", a.rotation) &&
        integer("menuW", a.menuW) && integer("menuH", a.menuH) &&
        napi_get_named_property(env, args[5], "grid", &value) == napi_ok &&
        napi_get_value_bool(env, value, &a.grid) == napi_ok &&
        FilmNegativeProcessor::MenuRim(static_cast<const uint8_t*>(src), srcLen, static_cast<uint8_t*>(dst), dstLen,
                                       w, h, stride, a);
    napi_get_boolean(env, ok, &value);
    return value;
}

// ── 异步任务：直方图统计（色阶百分位）────────────────────────

struct HistogramWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    /** 预先在主线程创建好的输出 ArrayBuffer 引用 */
    napi_ref outRef = nullptr;
    std::vector<uint8_t> src;
    int stride = 1;
    uint32_t hist[kHistChannels * kHistBins] = {0};
    size_t sampled = 0;
};

void HistogramExecute(napi_env, void* data)
{
    auto* w = static_cast<HistogramWork*>(data);
    if (w->src.empty()) {
        return;
    }
    const size_t count = w->src.size() / 4;
    w->sampled = FilmNegativeProcessor::BuildHistogram(
        w->src.data(), count, w->hist, w->stride);
}

void HistogramComplete(napi_env env, napi_status status, void* data)
{
    auto* w = static_cast<HistogramWork*>(data);
    if (status != napi_ok || w->sampled == 0) {
        RejectDeferred(env, w->deferred, "histogram failed");
    } else {
        napi_value out = nullptr;
        void* outData = nullptr;
        size_t outLen = 0;
        if (napi_get_reference_value(env, w->outRef, &out) == napi_ok && out != nullptr &&
            napi_get_arraybuffer_info(env, out, &outData, &outLen) == napi_ok &&
            outData != nullptr && outLen >= sizeof(w->hist)) {
            std::memcpy(outData, w->hist, sizeof(w->hist));
            napi_resolve_deferred(env, w->deferred, out);
        } else {
            RejectDeferred(env, w->deferred, "histogram buffer unavailable");
        }
    }
    if (w->outRef != nullptr) {
        napi_delete_reference(env, w->outRef);
    }
    napi_delete_async_work(env, w->work);
    delete w;
}

/**
 * buildHistogram(buffer, stride): Promise<ArrayBuffer>
 * 返回 3×256 个 uint32（红/绿/蓝各 256 桶），在工作线程统计。
 */
napi_value BuildHistogram(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) {
        napi_throw_type_error(env, nullptr, "buildHistogram expects 2 arguments");
        return nullptr;
    }

    void* data = nullptr;
    size_t byteLength = 0;
    int32_t stride = 1;
    if (!GetArrayBuffer(env, args[0], &data, &byteLength) ||
        !GetInt32(env, args[1], &stride)) {
        napi_throw_type_error(env, nullptr, "buildHistogram: invalid arguments");
        return nullptr;
    }
    if (byteLength < 4) {
        napi_throw_range_error(env, nullptr, "buildHistogram: buffer too small");
        return nullptr;
    }

    auto* w = new HistogramWork();
    w->stride = stride < 1 ? 1 : stride;
    w->src.assign(static_cast<uint8_t*>(data), static_cast<uint8_t*>(data) + byteLength);

    napi_value promise = nullptr;
    if (napi_create_promise(env, &w->deferred, &promise) != napi_ok) {
        delete w;
        napi_throw_error(env, nullptr, "buildHistogram: cannot create promise");
        return nullptr;
    }

    // 输出 ArrayBuffer 必须在主线程预先创建：在 async complete 回调里创建
    // 在真机上会失败（实测报 "histogram alloc failed"）。
    napi_value outBuf = nullptr;
    void* outData = nullptr;
    if (napi_create_arraybuffer(env, sizeof(w->hist), &outData, &outBuf) != napi_ok || outData == nullptr) {
        delete w;
        napi_throw_error(env, nullptr, "buildHistogram: cannot allocate output buffer");
        return nullptr;
    }
    if (napi_create_reference(env, outBuf, 1, &w->outRef) != napi_ok) {
        delete w;
        napi_throw_error(env, nullptr, "buildHistogram: cannot retain output buffer");
        return nullptr;
    }

    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "filmviewer.buildHistogram", NAPI_AUTO_LENGTH, &resourceName);
    if (napi_create_async_work(env, nullptr, resourceName,
                               HistogramExecute, HistogramComplete, w, &w->work) != napi_ok ||
        napi_queue_async_work(env, w->work) != napi_ok) {
        RejectDeferred(env, w->deferred, "buildHistogram: cannot queue work");
        if (w->work != nullptr) {
            napi_delete_async_work(env, w->work);
        }
        if (w->outRef != nullptr) {
            napi_delete_reference(env, w->outRef);
        }
        delete w;
    }
    return promise;
}

// ── 同步：片基色采样（区域很小，无需异步）────────────────────

/**
 * sampleInverted(buffer, width, height, x0, y0, x1, y1): { r, g, b }
 * 返回指定矩形区域内 255 - 原值 的均值，用于片基色（橙色遮罩）采样。
 */
napi_value SampleInverted(napi_env env, napi_callback_info info)
{
    size_t argc = 7;
    napi_value args[7];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 7) {
        napi_throw_type_error(env, nullptr, "sampleInverted expects 7 arguments");
        return nullptr;
    }

    void* data = nullptr;
    size_t byteLength = 0;
    int32_t width = 0, height = 0, x0 = 0, y0 = 0, x1 = 0, y1 = 0;
    if (!GetArrayBuffer(env, args[0], &data, &byteLength) ||
        !GetInt32(env, args[1], &width) || !GetInt32(env, args[2], &height) ||
        !GetInt32(env, args[3], &x0) || !GetInt32(env, args[4], &y0) ||
        !GetInt32(env, args[5], &x1) || !GetInt32(env, args[6], &y1)) {
        napi_throw_type_error(env, nullptr, "sampleInverted: invalid arguments");
        return nullptr;
    }

    const size_t expected = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    if (width <= 0 || height <= 0 || byteLength < expected) {
        napi_throw_range_error(env, nullptr, "sampleInverted: buffer too small");
        return nullptr;
    }

    float r = 0, g = 0, b = 0;
    FilmNegativeProcessor::SampleInverted(
        static_cast<uint8_t*>(data), width, height, x0, y0, x1, y1, &r, &g, &b);

    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_value vr, vg, vb;
    napi_create_double(env, r, &vr);
    napi_create_double(env, g, &vg);
    napi_create_double(env, b, &vb);
    napi_set_named_property(env, obj, "r", vr);
    napi_set_named_property(env, obj, "g", vg);
    napi_set_named_property(env, obj, "b", vb);
    return obj;
}

} // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"applyAffine", nullptr, ApplyAffine, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"tryApplyPixelMap", nullptr, TryApplyPixelMap, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"buildHistogram", nullptr, BuildHistogram, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sampleInverted", nullptr, SampleInverted, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"nv21ToRgba", nullptr, Nv21ToRgba, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"nv21ToRgbaInto", nullptr, Nv21ToRgbaInto, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"menuRim", nullptr, MenuRim, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module filmModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "filmviewer_napi",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterFilmViewerModule(void)
{
    napi_module_register(&filmModule);
}
