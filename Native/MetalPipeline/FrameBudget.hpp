// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "../DisplayPolicy.hpp"

namespace Claw {
// Only the synthetic pair is scaled. Never enlarge a smaller viewport.
constexpr DisplaySize InterpolationGrid(DisplaySize real, bool bounded, unsigned tier = 0) {
    const unsigned w = tier == 0 ? 800 : tier == 1 ? 640 : 480;
    const unsigned h = tier == 0 ? 480 : tier == 1 ? 384 : 288;
    if (!bounded || (real.width <= w && real.height <= h)) return real;
    const double scale = std::min(double(w) / real.width, double(h) / real.height);
    return {std::max(1u, unsigned(real.width * scale + 0.5)),
            std::max(1u, unsigned(real.height * scale + 0.5))};
}

// Clamp the two axes together. A landscape viewport wider than the
// emulated screen must not change the grid's aspect or recreate MetalFX.
constexpr DisplaySize PresentationGrid(DisplaySize source, DisplaySize target, bool bounded, unsigned tier) {
    const auto real = WorkingSize(source, target);
    if (!bounded) return real;
    const auto cap = InterpolationGrid(source, true, tier);
    if (cap.width <= real.width && cap.height <= real.height) return cap;
    return InterpolationGrid(real, true, tier);
}

constexpr double MidpointBudget = 0.0075;
// Only successful 120 Hz midpoint work earns recovery credit. Time in
// menus, idle display ticks and native fallback do not count.
struct InterpolationRecovery {
    unsigned tier{}, clean{}, headroom{}, failures{};

    void Interrupt() { clean = headroom = 0; }

    double Cooldown() {
        Interrupt();
        failures = std::min(3u, failures + 1);
        return 4.0 * failures;
    }

    bool Reduce(DisplaySize source, DisplaySize target, DisplaySize current) {
        Interrupt();
        for (unsigned next = tier + 1; next <= 2; ++next) {
            if (PresentationGrid(source, target, true, next) != current) {
                tier = next;
                return true;
            }
        }
        return false;
    }

    void Midpoint(double seconds, bool healthy) {
        if (!healthy || !(seconds > 0 && seconds <= MidpointBudget)) {
            Interrupt();
            return;
        }
        if (clean < 240 && ++clean == 240) failures = 0;
        // Leave room for the increased pixel count and driver variance.
        if (!tier || seconds > 0.0038) headroom = 0;
        else if (++headroom >= 300) {
            --tier;
            headroom = 0;
        }
    }
};

// Link-owned. Count long Vulkan pipeline waits independently of shader
// prewarming's load signal. A single slow shader must not disable ProMotion.
struct ShaderPressure {
    explicit ShaderPressure(uint64_t initial = 0) : seen(initial), baseline(initial) {}
    uint64_t seen{}, baseline{};
    double window{}, until{};

    bool Observe(double now, uint64_t total) {
        if (total != seen) {
            if (total < seen || now - window > 1.0) {
                baseline = std::min(seen, total);
                window = now;
            }
            seen = total;
            if (total - baseline >= 3) {
                until = now + 1.5;
                window = now;
                baseline = total;
            }
        }
        return now < until;
    }
};

// The top Vulkan presenter is the sole producer. Check before encoding
// a copy, and advance only after a snapshot slot was actually obtained.
struct CaptureCursor {
    uint64_t epoch{}, last{};
    bool Needed(uint64_t token, uint64_t sequence) const {
        return sequence && (token != epoch || sequence > last);
    }
};

constexpr bool SameInterpolationGrid(DisplaySize before, DisplaySize after, bool enabled, bool wasEnabled) {
    return enabled && wasEnabled && before == after;
}
constexpr bool HighRefreshPair(bool enabled, double period) {
    // A request for ProMotion is not a guarantee of a 120 Hz callback.
    return enabled && period > 0 && period <= 1.0 / 110;
}

// Serial display worker only. Never infer GPU cost from wall-clock latency.
// Retry with a clean history after a tier, route, or refresh-rate change.
struct FrameBudget {
    static constexpr unsigned Warmup = 10, Limit = 5;
    unsigned samples{}, slow{}, stalls{}, missed{};
    uint64_t guest{}, shown{};
    double start{};

    bool GPU(double seconds) {
        if (samples <= Warmup) ++samples;
        if (samples <= Warmup) return false;
        slow = seconds > MidpointBudget ? slow + 1 : 0;
        return slow >= Limit;
    }

    bool Drawable(bool stalled) {
        if (samples <= Warmup) return false;
        stalls = stalled ? stalls + 1 : 0;
        return stalls >= Limit;
    }

    // Compare actual presentations with guest progress, allowing a frame
    // of phase jitter. A single delayed handler cannot end the probe.
    bool Behind(double now, uint64_t input, uint64_t output) {
        if (samples <= Warmup) return false;
        const double elapsed = now - start;
        if (start && elapsed >= 0 && elapsed < 0.1) return false;
        const bool behind = start && elapsed >= 0.1 && elapsed < 0.5 &&
            input - guest > 45 * elapsed && output - shown + 1 < input - guest;
        start = now;
        guest = input;
        shown = output;
        missed = behind ? missed + 1 : 0;
        return missed >= Limit;
    }
};
} // namespace Claw
