#ifndef FILM_NEGATIVE_PROCESSOR_H
#define FILM_NEGATIVE_PROCESSOR_H

#include <cstdint>
#include <vector>

struct RGB {
    float r, g, b;
};

class FilmNegativeProcessor {
public:
    // Process image: apply base color correction then invert
    // Input: raw pixel data (RGBA8888), width, height
    // baseColor: sampled film base color (orange mask)
    // Returns: new RGBA8888 buffer
    static std::vector<uint8_t> ProcessNegativeToPositive(
        const uint8_t* pixels, int width, int height,
        const RGB& baseColor);

    // Auto sample base color from center region of image
    static RGB SampleBaseColor(const uint8_t* pixels, int width, int height,
                               int sampleX, int sampleY, int sampleRadius);

    // Simple inversion without color correction (for quick preview)
    static std::vector<uint8_t> SimpleInvert(const uint8_t* pixels, int width, int height);

private:
    static float Clamp(float v, float lo, float hi);
};

#endif // FILM_NEGATIVE_PROCESSOR_H
