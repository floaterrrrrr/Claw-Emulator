// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <chrono>
#include <cmath>
#include <mutex>
#ifdef __APPLE__
#include <os/log.h>
#endif

namespace Claw::Perf {
using Clock = std::chrono::steady_clock;
inline double Milliseconds(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

struct Stage {
    const char* name;
    Clock::time_point start = Clock::now();
    void Next(const char* next) {
        Log();
        name = next;
        start = Clock::now();
    }
    ~Stage() { Log(); }
    void Log() const {
#ifdef __APPLE__
        os_log_debug(OS_LOG_DEFAULT, "Claw launch %{public}s %.2f ms", name, Milliseconds(start));
#endif
    }
};

struct Metric {
    unsigned count = 0;
    double total = 0, peak = 0;
    void Add(double ms) {
        if (!(ms >= 0) || !std::isfinite(ms)) return;
        ++count;
        total += ms;
        peak = std::max(peak, ms);
    }
    double Mean() const { return count ? total / count : 0; }
};

// Producers never wait on diagnostic work. Emit one fixed-size summary per
// 120 system frames, without retaining frame arrays, game IDs or file paths.
struct Window {
    Metric cpu, interval, present, flow, pipelineWait;
};

class FrameTelemetry {
    std::mutex mutex;
    Window window;
    bool first = true;
    std::atomic<bool> loadSpike{false};
public:
    // Monotonic across telemetry windows. Only the presentation link
    // reads deltas, so prewarming cannot consume its congestion signal.
    std::atomic<uint64_t> shaderStalls{};
    bool ConsumeLoadSpike() { return loadSpike.exchange(false, std::memory_order_relaxed); }
    void Reset() {
        loadSpike.store(false, std::memory_order_relaxed);
        std::lock_guard lock(mutex);
        window = {};
        first = true;
    }
    void Record(Metric Window::*metric, double ms) {
        if (metric == &Window::pipelineWait && ms > 7.5)
            shaderStalls.fetch_add(1, std::memory_order_relaxed);
        if (ms > (metric == &Window::pipelineWait ? 1.0 : 5.0))
            loadSpike.store(true, std::memory_order_relaxed);
        std::unique_lock lock(mutex, std::try_to_lock);
        if (lock) (window.*metric).Add(ms);
    }
    void GPU(double start, double end, bool motionPass = false) {
        if (start > 0 && end > start)
            Record(motionPass ? &Window::flow : &Window::present, (end - start) * 1000);
    }
    bool Frame(double cpu, double interval, Window& result) {
        if (cpu > 13.5 || interval > 19.0)
            loadSpike.store(true, std::memory_order_relaxed);
        std::unique_lock lock(mutex, std::try_to_lock);
        if (!lock) return false;
        if (!first) {
            window.cpu.Add(cpu);
            window.interval.Add(interval);
        }
        first = false; // Discard the partial frame spanning boot or pause.
        if (window.cpu.count < 120) return false;
        result = window;
        window = {};
        return true;
    }
};

inline FrameTelemetry frames;
inline void SystemFrame(double cpu, double interval) {
    Window w;
    if (!frames.Frame(cpu, interval, w)) return;
#ifdef __APPLE__
    os_log_debug(OS_LOG_DEFAULT,
        "Claw ms mean/max CPU %.2f/%.2f pacing %.2f/%.2f Metal present[%u] %.2f/%.2f "
        "motion[%u] %.2f/%.2f shader waits[%u] %.2f/%.2f",
        w.cpu.Mean(), w.cpu.peak, w.interval.Mean(), w.interval.peak,
        w.present.count, w.present.Mean(), w.present.peak, w.flow.count, w.flow.Mean(),
        w.flow.peak, w.pipelineWait.count, w.pipelineWait.Mean(), w.pipelineWait.peak);
#endif
}
} // namespace Claw::Perf
