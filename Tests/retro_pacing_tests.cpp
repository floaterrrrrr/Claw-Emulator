// SPDX-License-Identifier: GPL-3.0-or-later
// Refresh-by-refresh models of the DS, GBA, GB, GBC and NES display, driven by
// the production rules. The old rules must still reproduce what phones showed.
#include "Retro/PresentationPolicy.hpp"
#include <cstdlib>
#include <iostream>
#include <random>
#include <vector>

using namespace ClawRetro;

#define CHECK(value) \
    do { if (!(value)) { std::cerr << "FAIL line " << __LINE__ << ": " #value "\n"; std::exit(1); } } while (0)

constexpr double Refresh = 1.0 / 60;

struct Pacing { double lowestFPS{1000}, worstGapMS{}, meanAgeMS{}; int repeats{}, reversed{}; };

// A core finishes frames at its own rate with jitter; each refresh shows one.
static Pacing play(double rate, double jitter, bool settle, unsigned seed) {
    std::mt19937 random(seed);
    std::normal_distribution<double> noise(0, jitter);
    std::vector<double> finished;
    for (int n = 0; n < 120 * rate; ++n) finished.push_back(n / rate + 0.003 + std::abs(noise(random)));
    PresentationStatistics stats;
    Pacing result;
    std::size_t ready = 0;
    std::uint64_t presented = 0; // Sequences start at one, as in Runtime::video.
    double last = 0, ages = 0;
    int shown = 0;
    for (double now = 0.05; now < 119; now += Refresh) {
        while (ready < finished.size() && finished[ready] <= now) ++ready;
        const std::uint64_t newest = ready;
        const std::chrono::nanoseconds age(static_cast<long long>((now - finished[newest - 1]) * 1e9));
        const auto choice = settle && ShowPreviousFrame(presented, newest - 1, age, 1) ? newest - 1 : newest;
        if (choice < presented) ++result.reversed;
        if (choice <= presented) continue;
        presented = choice;
        stats.record(now, 1);
        if (last > 0) {
            result.worstGapMS = std::max(result.worstGapMS, (now - last) * 1000);
            if (now - last > Refresh * 1.5) ++result.repeats;
        }
        last = now;
        ages += now - finished[choice - 1]; ++shown;
        if (now > 2) result.lowestFPS = std::min(result.lowestFPS, stats.sample().fps);
    }
    result.meanAgeMS = ages / shown * 1000;
    return result;
}

static void nonThreeDSPacing() {
    static_assert(!ShowPreviousFrame(5, 5, std::chrono::nanoseconds(0), 1)); // Already shown.
    static_assert(ShowPreviousFrame(5, 6, std::chrono::milliseconds(3), 1));
    static_assert(!ShowPreviousFrame(5, 6, std::chrono::milliseconds(4), 1)); // The newest has settled.
    static_assert(!ShowPreviousFrame(5, 6, std::chrono::nanoseconds(0), 2)); // Fast-forward.
    static_assert(!ShowPreviousFrame(5, 6, std::chrono::nanoseconds(0), 4));
    const struct { const char* name; double rate; } systems[]{
        {"GB/GBC/GBA", 59.7275}, {"DS", 59.8261}, {"NES", 60.0988}};
    for (const auto& system : systems) {
        double before = 1000, after = 1000, added = 0;
        for (unsigned seed = 1; seed <= 5; ++seed) {
            const auto old = play(system.rate, 0.002, false, seed);
            const auto now = play(system.rate, 0.002, true, seed);
            before = std::min(before, old.lowestFPS); after = std::min(after, now.lowestFPS);
            added = std::max(added, now.meanAgeMS - old.meanAgeMS);
            CHECK(now.reversed == 0 && now.worstGapMS < 34);
            CHECK(now.repeats * 4 < old.repeats);
            // Without jitter only true drift is left: one repeat each time a slower console falls a frame behind.
            CHECK(play(system.rate, 0, true, seed).repeats <= std::ceil(120 * std::max(0.0, 60 - system.rate)));
        }
        CHECK(before < 53);
        CHECK(after >= 57);
        CHECK(added < 4.5);
        std::cout << "PASS: " << system.name << " lowest second " << before << " -> " << after
                  << " FPS, mean added delay " << added << " ms\n";
    }
}

// The second DS screen asks its layer for a drawable inside the display callback.
// A drawable comes back shortly after its replacement reaches the panel, and a
// frame must be submitted some time before a refresh to appear at it. The exact
// times are iOS's own; this range is what phones showed with two drawables:
// 48 FPS while the panel ran at 48 Hz, but only 30 once it ran at 60 Hz.
static double dualScreenFPS(int panelHz, unsigned drawables, double handBack) {
    constexpr double cutOff = 0.008;
    const double interval = 1.0 / panelHz;
    std::vector<double> returned(drawables, 0);
    std::size_t next = 0;
    std::ptrdiff_t onPanel = -1;
    int shown = 0;
    const int refreshes = panelHz * 10;
    for (int refresh = 0; refresh < refreshes; ++shown) {
        const double acquired = std::max(refresh * interval, returned[next]);
        const int target = static_cast<int>(std::floor((acquired + cutOff) / interval + 1e-9)) + 1;
        if (onPanel >= 0) returned[static_cast<std::size_t>(onPanel)] = target * interval + handBack;
        onPanel = static_cast<std::ptrdiff_t>(next);
        returned[next] = 1e9; // In use until the next frame replaces it.
        next = (next + 1) % drawables;
        refresh = target; // The callback waited this long, so the ones between were lost.
    }
    return shown / 10.0;
}

static void dualScreenPacing() {
    static_assert(SecondScreenDrawables == 3); // CAMetalLayer accepts only 2 or 3.
    for (const double handBack : {0.009, 0.010, 0.012}) {
        CHECK(dualScreenFPS(48, 2, handBack) > 47);
        CHECK(dualScreenFPS(60, 2, handBack) < 31);
        CHECK(dualScreenFPS(60, SecondScreenDrawables, handBack) > 59);
    }
    std::cout << "PASS: DS second screen with 2 drawables " << dualScreenFPS(48, 2, 0.010) << " FPS at 48 Hz and "
              << dualScreenFPS(60, 2, 0.010) << " at 60 Hz; with " << SecondScreenDrawables << ", "
              << dualScreenFPS(60, SecondScreenDrawables, 0.010) << " at 60 Hz\n";
}

int main() { nonThreeDSPacing(); dualScreenPacing(); }
