// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <mutex>

namespace Claw {
inline double DisplayNow() {
    using namespace std::chrono;
    return duration<double>(steady_clock::now().time_since_epoch()).count();
}

// Fixed storage covers 4x fast-forward. Producers never wait for the HUD.
// Sequence numbers remain monotonic across pauses and route changes.
class FrameEvents {
protected:
    std::array<std::atomic<double>, 512> times{};
    std::atomic<uint64_t> serial{};
public:
    void Record(double time) {
        times[serial.fetch_add(1) % times.size()].store(time, std::memory_order_relaxed);
    }
    uint64_t Sequence() const { return serial.load(); }
    unsigned Count(double now, double since = 0) const {
        unsigned n = 0;
        for (const auto& event : times) {
            const double t = event.load(std::memory_order_relaxed);
            if (t > since && t > now - 1 && t <= now) ++n;
        }
        return n;
    }
};

// EndGameFrame serializes screen-0 swaps. Publish their sequence only
// after writing the source clock, before host copies or display callbacks.
class TopScreenEvents : public FrameEvents {
public:
    // Count guest scanouts independently of swaps. Latch the count at
    // EndGameFrame, never on a later capture retry or GPU completion.
    void AdvanceLCD() { ++lcdTick; }
    struct Stamp { uint64_t sequence; double time; uint64_t lcd; };
    void Record(double time) {
        const auto index = serial.load(std::memory_order_relaxed);
        times[index % times.size()].store(time, std::memory_order_relaxed);
        swapLCD[index % times.size()].store(lcdTick.load(std::memory_order_relaxed), std::memory_order_relaxed);
        serial.store(index + 1, std::memory_order_release);
    }
    Stamp Latest() const {
        const auto sequence = serial.load(std::memory_order_acquire);
        return {sequence, sequence ? times[(sequence - 1) % times.size()].load(std::memory_order_relaxed) : 0,
                sequence ? swapLCD[(sequence - 1) % times.size()].load(std::memory_order_relaxed) : 0};
    }
private:
    std::atomic<uint64_t> lcdTick{1};
    std::array<std::atomic<uint64_t>, 512> swapLCD{};
};

// Intervals between frames since the last Take(), for the on-device
// performance log. One producer and a once-a-second reader share the lock.
class FrameIntervals {
public:
    struct Sample { unsigned frames, slow; double averageMS, worstMS; };
    void Record(double time) {
        std::lock_guard lock(mutex);
        if (last > 0 && time > last) {
            const double ms = (time - last) * 1000;
            ++value.frames;
            total += ms;
            if (ms > value.worstMS) value.worstMS = ms;
            if (ms > 34) ++value.slow; // Missed more than one 60 Hz refresh.
        }
        last = time;
    }
    Sample Take() {
        std::lock_guard lock(mutex);
        auto result = value;
        if (result.frames) result.averageMS = total / result.frames;
        value = {};
        total = 0;
        return result;
    }
    // A pause or a new session is not a slow frame.
    void Reset() {
        std::lock_guard lock(mutex);
        value = {};
        total = last = 0;
    }
private:
    std::mutex mutex;
    Sample value{};
    double total{}, last{};
};
inline FrameIntervals frameIntervals;

struct DisplayTelemetry {
    TopScreenEvents game;
    // Short-lived hint for the inline Vulkan fallback, never a frame ID.
    std::atomic<double> lowRateSource{};
    bool LowRateActive(double now) const {
        const double stamp = lowRateSource.load();
        return stamp > since.load() && now >= stamp && now - stamp < 0.100;
    }
    FrameEvents direct, real, generated;
    FrameEvents ticks, captures, saturated, overwritten, gap, drawable, budget, cut, cadence, late;
    std::atomic<unsigned> initializations{}, seeds{}, retries{};
    std::atomic<bool> refreshRequested{}, phaseResyncRequested{};

    static void DebugRecord(FrameEvents& stream, double now) {
#ifndef NDEBUG
        stream.Record(now);
#else
        (void)stream;
        (void)now;
#endif
    }
    static void DebugRecord(FrameEvents& stream) {
#ifndef NDEBUG
        stream.Record(DisplayNow());
#else
        (void)stream;
#endif
    }

    void Skipped(FrameEvents& stream, uint64_t count, double now) {
        // Bound recovery work even after a suspended display link.
        for (uint64_t i = 0; i < count && i < 120; ++i) stream.Record(now);
    }
    std::atomic<double> since{};
    void Reset() { lowRateSource.store(0); since.store(DisplayNow()); }
    void BeginSession() {
        refreshRequested.store(false);
        phaseResyncRequested.store(false);
        initializations.store(0);
        seeds.store(0);
        retries.store(0);
        Reset();
    }
    // Every reset empties the trailing second, so a count read soon after one
    // covers part of a second and makes 60 FPS look like 30. The margin over
    // one second covers poll jitter.
    static constexpr double PacingWindow = 1.1;
    // pacing repeats game, but is 0 (no sample) until the window has refilled.
    struct Sample { unsigned game, display, generated, pacing; };
    Sample Read(double now, bool overlay) const {
        const double start = since.load();
        const auto gen = overlay ? generated.Count(now, start) : 0;
        const auto swaps = game.Count(now, start);
        return {swaps, overlay ? real.Count(now, start) + gen : direct.Count(now, start), gen,
                now - start >= PacingWindow ? swaps : 0};
    }
};
inline DisplayTelemetry displayTelemetry;
} // namespace Claw
