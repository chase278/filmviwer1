#include "napi/native_api.h"
#include "film_negative_processor.h"
#include <cstring>

// NAPI wrapper: processNegativeToPositive(pixelBuffer: ArrayBuffer, width: number, height: number, rBase: number, gBase: number, bBase: number): ArrayBuffer
static napi_value ProcessNegativeToPositive(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    void* data = nullptr;
    size_t byteLength = 0;
    napi_get_arraybuffer_info(env, args[0], &data, &byteLength);

    int32_t width, height;
    double rBase, gBase, bBase;
    napi_get_value_int32(env, args[1], &width);
    napi_get_value_int32(env, args[2], &height);
    napi_get_value_double(env, args[3], &rBase);
    napi_get_value_double(env, args[4], &gBase);
    napi_get_value_double(env, args[5], &bBase);

    RGB baseColor = {(float)rBase, (float)gBase, (float)bBase};

    std::vector<uint8_t> result = FilmNegativeProcessor::ProcessNegativeToPositive(
        static_cast<uint8_t*>(data), width, height, baseColor);

    napi_value outputBuffer;
    void* outputData = nullptr;
    napi_create_arraybuffer(env, result.size(), &outputData, &outputBuffer);
    std::memcpy(outputData, result.data(), result.size());

    return outputBuffer;
}

// NAPI wrapper: simpleInvert(pixelBuffer: ArrayBuffer, width: number, height: number): ArrayBuffer
static napi_value SimpleInvert(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    void* data = nullptr;
    size_t byteLength = 0;
    napi_get_arraybuffer_info(env, args[0], &data, &byteLength);

    int32_t width, height;
    napi_get_value_int32(env, args[1], &width);
    napi_get_value_int32(env, args[2], &height);

    std::vector<uint8_t> result = FilmNegativeProcessor::SimpleInvert(
        static_cast<uint8_t*>(data), width, height);

    napi_value outputBuffer;
    void* outputData = nullptr;
    napi_create_arraybuffer(env, result.size(), &outputData, &outputBuffer);
    std::memcpy(outputData, result.data(), result.size());

    return outputBuffer;
}

// NAPI wrapper: sampleBaseColor(pixelBuffer: ArrayBuffer, width: number, height: number, sampleX: number, sampleY: number, sampleRadius: number): {r: number, g: number, b: number}
static napi_value SampleBaseColor(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value args[6];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    void* data = nullptr;
    size_t byteLength = 0;
    napi_get_arraybuffer_info(env, args[0], &data, &byteLength);

    int32_t width, height, sampleX, sampleY, sampleRadius;
    napi_get_value_int32(env, args[1], &width);
    napi_get_value_int32(env, args[2], &height);
    napi_get_value_int32(env, args[3], &sampleX);
    napi_get_value_int32(env, args[4], &sampleY);
    napi_get_value_int32(env, args[5], &sampleRadius);

    RGB result = FilmNegativeProcessor::SampleBaseColor(
        static_cast<uint8_t*>(data), width, height, sampleX, sampleY, sampleRadius);

    napi_value obj;
    napi_create_object(env, &obj);

    napi_value rVal, gVal, bVal;
    napi_create_double(env, result.r, &rVal);
    napi_create_double(env, result.g, &gVal);
    napi_create_double(env, result.b, &bVal);

    napi_set_named_property(env, obj, "r", rVal);
    napi_set_named_property(env, obj, "g", gVal);
    napi_set_named_property(env, obj, "b", bVal);

    return obj;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"processNegativeToPositive", nullptr, ProcessNegativeToPositive, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"simpleInvert", nullptr, SimpleInvert, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sampleBaseColor", nullptr, SampleBaseColor, nullptr, nullptr, nullptr, napi_default, nullptr},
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

extern "C" __attribute__((constructor)) void RegisterFilmViewerModule(void) {
    napi_module_register(&filmModule);
}
