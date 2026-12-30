// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <functional>
#include <cmath>
#include "common/common_types.h"

namespace Core::Timing {
class Timer {
public:
    s64 downcount{};
    u64 ticks{};
    double cpu_clock_scale = 1.0;
    std::function<void()> on_ticks;

    // Inverse of AddTicks: the first whole guest tick count that
    // exhausts the current (scaled) timer downcount.
    u64 GetInstructionBudget() const {
        if (downcount <= 0)
            return 0;
        if (cpu_clock_scale == 1.0)
            return static_cast<u64>(downcount);
        return static_cast<u64>(std::ceil(downcount / cpu_clock_scale));
    }

    s64 GetDowncount() const {
        return downcount;
    }
    void SetDowncount(s64 budget) {
        downcount = budget;
    }
    void AddTicks(u64 cost) {
        ticks += cost;
        downcount -= static_cast<s64>(cost * cpu_clock_scale);
        if (on_ticks)
            on_ticks();
    }
};
} // namespace Core::Timing
