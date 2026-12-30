// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <cstdint>
#include <future>
#include <utility>

namespace Claw::Boot {
// An unknown budget is not permission to speculate. Neither read-ahead nor
// the extra worker is needed for correctness. Never pre-decompress a state.
constexpr bool CanOverlap(std::uint64_t available) {
    return available >= 512ULL * 1024 * 1024;
}

// The worker owns setup of display-only resources. std::async joins on
// early exits and permits serial fallback if thread creation fails.
// get() is the barrier before publishing the display or starting output.
template <typename F>
auto PrepareDisplay(bool enabled, std::uint64_t available, F make) {
    const auto policy = enabled && CanOverlap(available)
        ? std::launch::async | std::launch::deferred : std::launch::deferred;
    return std::async(policy, std::move(make));
}
} // namespace Claw::Boot
