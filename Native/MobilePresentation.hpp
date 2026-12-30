// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <algorithm>
#include <atomic>
#include <chrono>
#include <initializer_list>
#include <span>

namespace Claw {
inline std::atomic_bool mobile_external_presentation{false};

// Owned by the emulation worker. At 2x and 4x, publish the latest screen contents at
// most 60 times/second; never discard guest CPU/DSP ticks or rendered GPU work.
// This is presentation decimation, not a new worker or a display refresh change.
class FastForwardPresentation {
public:
    using Clock = std::chrono::steady_clock;
    bool Due(Clock::time_point now, bool force = false, unsigned maximum_fps = 60) noexcept {
        maximum_fps = std::clamp(maximum_fps, 1u, 120u);
        const auto step = std::chrono::nanoseconds(1'000'000'000ULL / maximum_fps);
        // At 120 guest ticks/s even a one-nanosecond rounding error in a
        // now + 16.667 ms gate can accidentally present every THIRD frame.
        // Keep an absolute cadence, absorb timer jitter, never bank lost ticks.
        if (!initialized || force || maximum_fps != rate || now >= next + step) {
            initialized = true;
            rate = maximum_fps;
            next = now + step;
            return true;
        }
        if (now + std::chrono::microseconds(500) < next) return false;
        next += step;
        return true;
    }
    void Reset() noexcept { initialized = false; }
private:
    unsigned rate = 0;
    bool initialized = false;
    Clock::time_point next{};
};

// Only request modes advertised by this surface. FIFO is Vulkan's required
// fallback; iOS does not expose a portable way to override its display clock.
template <typename Mode>
Mode MobilePresentationMode(std::span<const Mode> supported, Mode mailbox, Mode immediate, Mode fifo) {
    for (const auto requested : {mailbox, immediate})
        if (std::find(supported.begin(), supported.end(), requested) != supported.end()) return requested;
    return fifo;
}
} // namespace Claw
