// SPDX-License-Identifier: GPL-3.0-or-later
#include "ParallelLoader/ParallelBoot.hpp"
#include "ParallelLoader/Telemetry.hpp"
#include <cassert>
#include <iostream>
#include <limits>
#include <thread>
#include <stdexcept>

int main() {
    using namespace Claw;
    using namespace std::chrono_literals;
    constexpr auto budget = 512ULL << 20;
    static_assert(!Boot::CanOverlap(0) && !Boot::CanOverlap(budget - 1));
    static_assert(Boot::CanOverlap(budget));
    for (bool enabled : {false, true}) {
        auto job = Boot::PrepareDisplay(enabled, enabled ? budget - 1 : budget,
                                        [] { return std::this_thread::get_id(); });
        assert(job.wait_for(0s) == std::future_status::deferred);
        assert(job.get() == std::this_thread::get_id());
    }

    std::promise<void> ready;
    auto release = ready.get_future();
    auto display = Boot::PrepareDisplay(true, budget, [&] {
        release.wait();
        return 42;
    });
    // Independent work finishes before get(), including serial fallback.
    ready.set_value();
    assert(display.get() == 42);
    bool joined = false;
    {
        auto earlyExit = Boot::PrepareDisplay(true, budget, [&] { joined = true; });
        if (earlyExit.wait_for(0s) == std::future_status::deferred) earlyExit.get();
    }
    assert(joined);
    auto failure = Boot::PrepareDisplay(true, budget, [] { throw std::runtime_error("setup"); });
    bool propagated = false;
    try { failure.get(); } catch (const std::runtime_error&) { propagated = true; }
    assert(propagated);

    Perf::FrameTelemetry frames;
    Perf::Window sample;
    frames.Record(&Perf::Window::pipelineWait, 300);
    frames.Reset();
    assert(!frames.Frame(5000, 5000, sample));
    frames.Record(&Perf::Window::pipelineWait, 6);
    frames.Record(&Perf::Window::pipelineWait, 4);
    frames.GPU(0, 1);
    frames.GPU(3, 2);
    frames.GPU(1, std::numeric_limits<double>::infinity());
    frames.GPU(1, 1.125);
    frames.GPU(2, 2.25, true);
    for (int i = 0; i < 119; ++i) assert(!frames.Frame(7, 16, sample));
    assert(frames.Frame(7, 32, sample));
    assert(sample.cpu.Mean() == 7 && sample.interval.peak == 32);
    assert(sample.present.count == 1 && sample.present.Mean() == 125);
    assert(sample.flow.count == 1 && sample.flow.peak == 250);
    assert(sample.pipelineWait.count == 2 && sample.pipelineWait.Mean() == 5);
    for (int i = 0; i < 120; ++i) frames.Frame(1, 2, sample);
    assert(sample.pipelineWait.count == 0 && sample.present.count == 0);
    std::cout << "PASS: launch budgets, join, failure propagation and frame telemetry\n";
}
