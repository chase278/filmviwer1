#include "film_negative_processor.h"
#include <algorithm>
#include <cmath>
#include <numeric>

float FilmNegativeProcessor::Clamp(float v, float lo, float hi) {
    return std::max(lo, std::min(hi, v));
}

RGB FilmNegativeProcessor::SampleBaseColor(
    const uint8_t* pixels, int width, int height,
    int sampleX, int sampleY, int sampleRadius)
{
    RGB sum = {0.0f, 0.0f, 0.0f};
    int count = 0;

    int x0 = std::max(0, sampleX - sampleRadius);
    int y0 = std::max(0, sampleY - sampleRadius);
    int x1 = std::min(width - 1, sampleX + sampleRadius);
    int y1 = std::min(height - 1, sampleY + sampleRadius);

    for (int y = y0; y <= y1; y++) {
        for (int x = x0; x <= x1; x++) {
            int idx = (y * width + x) * 4;
            sum.r += pixels[idx];
            sum.g += pixels[idx + 1];
            sum.b += pixels[idx + 2];
            count++;
        }
    }

    if (count > 0) {
        sum.r /= count;
        sum.g /= count;
        sum.b /= count;
    }

    return sum;
}

std::vector<uint8_t> FilmNegativeProcessor::ProcessNegativeToPositive(
    const uint8_t* pixels, int width, int height,
    const RGB& baseColor)
{
    int pixelCount = width * height;
    std::vector<uint8_t> result(pixelCount * 4);

    // Calculate per-channel scale factors so base color becomes white
    // Avoid division by zero
    float rScale = 255.0f / std::max(1.0f, baseColor.r);
    float gScale = 255.0f / std::max(1.0f, baseColor.g);
    float bScale = 255.0f / std::max(1.0f, baseColor.b);

    // Normalize scales so luminance is preserved
    float avgScale = (rScale + gScale + bScale) / 3.0f;
    rScale /= avgScale;
    gScale /= avgScale;
    bScale /= avgScale;

    for (int i = 0; i < pixelCount; i++) {
        int idx = i * 4;
        float r = pixels[idx];
        float g = pixels[idx + 1];
        float b = pixels[idx + 2];
        uint8_t a = pixels[idx + 3];

        // Apply white balance scaling
        r *= rScale;
        g *= gScale;
        b *= bScale;

        // Invert
        r = 255.0f - r;
        g = 255.0f - g;
        b = 255.0f - b;

        result[idx]     = (uint8_t)Clamp(r, 0.0f, 255.0f);
        result[idx + 1] = (uint8_t)Clamp(g, 0.0f, 255.0f);
        result[idx + 2] = (uint8_t)Clamp(b, 0.0f, 255.0f);
        result[idx + 3] = a;
    }

    // Auto-levels: stretch histogram to full range
    uint8_t rMin = 255, rMax = 0;
    uint8_t gMin = 255, gMax = 0;
    uint8_t bMin = 255, bMax = 0;
    for (int i = 0; i < pixelCount; i++) {
        int idx = i * 4;
        rMin = std::min(rMin, result[idx]);
        rMax = std::max(rMax, result[idx]);
        gMin = std::min(gMin, result[idx + 1]);
        gMax = std::max(gMax, result[idx + 1]);
        bMin = std::min(bMin, result[idx + 2]);
        bMax = std::max(bMax, result[idx + 2]);
    }

    auto stretchChannel = [](uint8_t val, uint8_t lo, uint8_t hi) -> uint8_t {
        if (hi <= lo) return val;
        float stretched = (float)(val - lo) / (float)(hi - lo) * 255.0f;
        return (uint8_t)Clamp(stretched, 0.0f, 255.0f);
    };

    for (int i = 0; i < pixelCount; i++) {
        int idx = i * 4;
        result[idx]     = stretchChannel(result[idx], rMin, rMax);
        result[idx + 1] = stretchChannel(result[idx + 1], gMin, gMax);
        result[idx + 2] = stretchChannel(result[idx + 2], bMin, bMax);
    }

    return result;
}

std::vector<uint8_t> FilmNegativeProcessor::SimpleInvert(
    const uint8_t* pixels, int width, int height)
{
    int pixelCount = width * height;
    std::vector<uint8_t> result(pixelCount * 4);

    for (int i = 0; i < pixelCount; i++) {
        int idx = i * 4;
        result[idx]     = 255 - pixels[idx];
        result[idx + 1] = 255 - pixels[idx + 1];
        result[idx + 2] = 255 - pixels[idx + 2];
        result[idx + 3] = pixels[idx + 3];
    }

    return result;
}
