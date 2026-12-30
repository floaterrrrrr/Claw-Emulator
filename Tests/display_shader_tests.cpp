// SPDX-License-Identifier: GPL-3.0-or-later
// Runs the real display shader on the CPU next to its frozen float version.
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <metal_stdlib>
#include <thread>

namespace fast {
#include "../App/ThreeDSDisplay.metal"
}
namespace reference {
#include "MetalHost/ThreeDSDisplayFloat.metal"
}
#include "../Native/DisplayPolicy.hpp"

using namespace metal;

#define CHECK(condition, ...)                                                                    \
    do { if (!(condition)) { std::printf("FAIL %s:%d %s: ", __FILE__, __LINE__, #condition);     \
        std::printf(__VA_ARGS__); std::puts(""); std::exit(1); } } while (0)

static Image Quantized(uint w, uint h, const std::function<float(int, int, int)>& color) {
    Image image(w, h);
    for (uint y = 0; y < h; ++y)
        for (uint x = 0; x < w; ++x)
            for (int c = 0; c < 4; ++c)
                image.At(x, y)[c] = c == 3 ? 1 : std::round(std::clamp(color(x, y, c), 0.f, 1.f) * 255) / 255;
    return image;
}

struct Flow { Image motion; uint sums[3]; unsigned writes; };

// Same grid as Dispatch() in MetalPresentation.mm: one thread per block,
// rounded up to whole 8x8 threadgroups.
static Flow NewFlow(Image& prev, Image& curr) {
    Flow out{Image(curr.width, curr.height), {}, 0};
    for (auto& v : out.motion.data) v = -99; // Every pixel must be written.
    atomic_uint sad[3];
    atomic_writes = 0;
    const uint bw = (curr.width + 7) / 8, bh = (curr.height + 7) / 8;
    std::barrier<> inner(64), step(64);
    group_barrier = &inner;
    std::vector<std::thread> threads;
    for (uint t = 0; t < 64; ++t)
        threads.emplace_back([&, t] {
            for (uint gy = 0; gy < (bh + 7) / 8; ++gy)
                for (uint gx = 0; gx < (bw + 7) / 8; ++gx) {
                    fast::clawFlow({&prev}, {&curr}, {&out.motion}, sad,
                                   uint2(gx * 8 + t % 8, gy * 8 + t / 8), t, uint2(t % 8, t / 8), uint2(8, 8));
                    step.arrive_and_wait();
                }
        });
    for (auto& thread : threads) thread.join();
    for (int i = 0; i < 3; ++i) out.sums[i] = sad[i].value;
    out.writes = atomic_writes;
    return out;
}

static Flow OldFlow(Image& prev, Image& curr) {
    Flow out{Image(curr.width, curr.height), {}, 0};
    atomic_uint sad[3];
    for (uint y = 0; y < (curr.height + 7) / 8; ++y)
        for (uint x = 0; x < (curr.width + 7) / 8; ++x)
            reference::clawFlow({&prev}, {&curr}, {&out.motion}, sad, uint2(x, y));
    for (int i = 0; i < 3; ++i) out.sums[i] = sad[i].value;
    return out;
}

static float Scene(float x, float y, int c) {
    const int cell = (int(std::floor(x / 13)) * 7 + int(std::floor(y / 11)) * 13) & 15;
    return 0.45f + 0.2f * std::sin(x * 0.11f + c) * std::cos(y * 0.07f) + 0.02f * cell;
}

static float Noise(int x, int y) {
    uint h = uint(x) * 374761393u + uint(y) * 668265263u;
    h = (h ^ (h >> 13)) * 1274126177u;
    return ((h ^ (h >> 16)) & 1023) / 1023.0f;
}

// Repeated tiles, a striped platform edge and fine grain: what tore in games.
static float Stage(float x, float y, int c) {
    const auto grain = [](float gx, float gy) {
        const float x0 = std::floor(gx), y0 = std::floor(gy), u = gx - x0, v = gy - y0;
        const int i = int(x0), j = int(y0);
        return (Noise(i, j) * (1 - u) + Noise(i + 1, j) * u) * (1 - v) +
               (Noise(i, j + 1) * (1 - u) + Noise(i + 1, j + 1) * u) * v;
    };
    float v = 0.35f + 0.3f * grain(x / 23, y / 19) + 0.12f * grain(x / 3, y / 3);
    const float band = y - 96 * std::floor(y / 96);
    if (band > 60 && band < 72) v = std::fmod(x + 9600, 14.0f) < 11 ? 0.85f : 0.2f;
    else if (band >= 72 && band < 90) v = 0.15f + 0.1f * grain(x / 5, y / 5);
    return v - 0.03f * c;
}

// Pan a stage behind a still label, then build the frame in between from the
// vectors and count pixels that differ from the true one.
static void Tearing() {
    const uint w = 400, h = 240;
    const auto label = [](float x, float y) { return x >= 160 && x < 208 && y >= 24 && y < 40; };
    const float pans[][2] = {{3, 0}, {6, 2}, {2.5f, 1.5f}, {-4, 1}, {0, 5}, {11, -5}};
    unsigned before = 0, after = 0;
    for (const auto& pan : pans) {
        const auto frame = [&](float t) {
            return Quantized(w, h, [&](int x, int y, int c) {
                if (label(x, y)) return (x / 3 + y / 4) % 2 ? 1.0f : c == 0 ? 0.8f : 0.05f;
                return Stage(x - pan[0] * t, y - pan[1] * t, c);
            });
        };
        auto prev = frame(0), curr = frame(1), truth = frame(0.5f);
        auto now = NewFlow(prev, curr), then = OldFlow(prev, curr);
        for (int i = 0; i < 3; ++i) CHECK(now.sums[i] == then.sums[i], "smoothing changed sum %d", i);
        const auto torn = [&](Image& motion) {
            unsigned count = 0;
            for (int y = 16; y < int(h) - 16; ++y)
                for (int x = 16; x < int(w) - 16; ++x) {
                    const float* v = motion.At(x, y);
                    const auto at = [&](Image& image, float s) {
                        return image.At(uint(std::lround(x + v[0] * s)), uint(std::lround(y + v[1] * s)));
                    };
                    const float *a = at(prev, 0.5f), *b = at(curr, -0.5f), *t = truth.At(x, y);
                    float error = 0;
                    for (int c = 0; c < 3; ++c) error = std::max(error, std::abs((a[c] + b[c]) / 2 - t[c]));
                    count += error > 0.12f;
                }
            return count;
        };
        const unsigned old_count = torn(then.motion), new_count = torn(now.motion);
        std::printf("pan %4.1f,%4.1f  torn pixels %5u -> %5u\n", pan[0], pan[1], old_count, new_count);
        CHECK(new_count <= old_count, "smoothing made the frame worse");
        before += old_count; after += new_count;
        // The label must not be dragged along by the stage around it.
        for (uint y = 24; y < 40; y += 8)
            for (uint x = 160; x < 208; x += 8) {
                const float *a = now.motion.At(x, y), *b = then.motion.At(x, y);
                CHECK((a[0] == 0 && a[1] == 0) || b[0] != 0 || b[1] != 0, "label block moved at %u,%u", x, y);
            }
    }
    CHECK(after * 4 <= before * 3, "torn pixels only fell from %u to %u", before, after);

    // The translated tile of metal_display_tests.mm: one moving block among still ones.
    const auto spot = [](int x, int y) {
        return x < 0 || y < 0 || x >= 8 || y >= 8 ? 0x22 / 255.0f : (170 + x * 4 + y * 2) / 255.0f; };
    auto prev = Quantized(16, 16, [&](int x, int y, int) { return spot(x, y); });
    auto curr = Quantized(16, 16, [&](int x, int y, int) { return spot(x - 8, y - 8); });
    auto lone = NewFlow(prev, curr);
    CHECK(lone.motion.At(12, 12)[0] == -8 && lone.motion.At(12, 12)[1] == -8, "small moving object lost");
}

int main() {
    const uint w = 400, h = 240;
    struct Case { const char* name; float dx, dy, gain; uint w, h; };
    const Case cases[] = {
        {"still", 0, 0, 1, w, h},          {"pan 8,8", 8, 8, 1, w, h},
        {"pan 3,-2", 3, -2, 1, w, h},      {"pan 0.5,0", 0.5f, 0, 1, w, h},
        {"pan -13,6", -13, 6, 1, w, h},    {"fade", 0, 0, 0.7f, w, h},
        {"cut to black", 0, 0, 0, w, h},   {"dark pan", 4, 1, 0.12f, w, h},
        {"odd size", 5, 2, 1, 203, 117},   {"2x size", 6, -4, 1, 800, 480},
    };
    for (const auto& c : cases) {
        const float base = c.name[0] == 'd' ? c.gain : 1; // A dark pan is dark in both frames.
        auto prev = Quantized(c.w, c.h, [&](int x, int y, int i) { return base * Scene(x, y, i); });
        auto curr = Quantized(c.w, c.h,
                              [&](int x, int y, int i) { return c.gain * Scene(x - c.dx, y - c.dy, i); });
        const auto now = NewFlow(prev, curr), then = OldFlow(prev, curr);
        const unsigned blocks = ((c.w + 7) / 8) * ((c.h + 7) / 8);
        const unsigned groups = ((c.w + 63) / 64) * ((c.h + 63) / 64);
        unsigned moved = 0; // Smoothing may change vectors, but never the sums below.
        for (uint y = 0; y < c.h; y += 8)
            for (uint x = 0; x < c.w; x += 8) {
                auto* a = const_cast<Image&>(now.motion).At(x, y);
                auto* b = const_cast<Image&>(then.motion).At(x, y);
                moved += a[0] != b[0] || a[1] != b[1];
            }
        for (float v : now.motion.data) CHECK(v != -99, "%s: unwritten vector", c.name);
        CHECK(now.writes == groups * 3, "%s: %u atomics", c.name, now.writes);
        std::printf("%-13s vectors changed %u/%u, sums %u/%u %u/%u %u/%u, atomics %u -> %u\n", c.name,
                    moved, blocks, now.sums[0], then.sums[0], now.sums[1], then.sums[1], now.sums[2],
                    then.sums[2], blocks * 3, now.writes);
        if (c.dx == 0 && c.dy == 0 && c.gain == 1) CHECK(moved == 0, "%s: still frame moved", c.name);
        for (int i = 0; i < 3; ++i)
            CHECK(now.sums[i] == then.sums[i], "%s: sum %d changed", c.name, i);
        CHECK(Claw::SceneTransition(now.sums, blocks) == Claw::SceneTransition(then.sums, blocks),
              "%s: scene cut changed", c.name);
        CHECK(Claw::IsNearlyBlack(now.sums, blocks) == Claw::IsNearlyBlack(then.sums, blocks),
              "%s: dark frame changed", c.name);
    }

    Tearing();

    // Flat frames, where the exact sums are known for every 8-bit level.
    for (int level = 0; level < 256; ++level) {
        auto flat = Quantized(72, 72, [&](int, int, int) { return level / 255.0f; });
        const auto now = NewFlow(flat, flat);
        CHECK(now.sums[0] == 0 && now.sums[1] == 81u * level && now.sums[2] == 81u * level,
              "level %d: %u %u %u", level, now.sums[0], now.sums[1], now.sums[2]);
    }

    for (uint fxaa : {0u, 1u}) {
        auto image = Quantized(w, h, [](int x, int y, int i) {
            return ((x * 3 + y * 2) / 37) % 3 == 0 ? 0.9f - 0.1f * i : Scene(x, y, i); });
        int worst = 0; unsigned changed = 0;
        for (uint scale : {1u, 2u}) {
            Image now(w * scale, h * scale), then(w * scale, h * scale);
            for (uint y = 0; y < now.height; ++y)
                for (uint x = 0; x < now.width; ++x) {
                    fast::clawColor({&image}, {&now}, fxaa, uint2(x, y));
                    reference::clawColor({&image}, {&then}, fxaa, uint2(x, y));
                }
            for (size_t i = 0; i < now.data.size(); ++i) {
                const int d = std::abs(int(std::round(now.data[i] * 255)) - int(std::round(then.data[i] * 255)));
                worst = std::max(worst, d); changed += d > 1;
            }
        }
        std::printf("color fxaa=%u: worst 8-bit difference %d, %u of %u channels off by more than one step\n", fxaa, worst,
                    changed, w * h * 20);
        // FXAA is a yes/no choice per pixel, so rounding can flip a borderline one.
        CHECK(fxaa ? changed * 10000 <= w * h * 20 && worst <= 16 : changed == 0, "color changed");
    }
    std::puts("PASS: half-precision display shader matches the float version");
}
