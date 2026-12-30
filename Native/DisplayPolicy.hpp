// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <cstdint>
#include <algorithm>

namespace Claw {
enum DisplayOptions : int { Spatial = 2, FXAA = 4, FrameGeneration = 8 };
constexpr bool NeedsSpatial(int options, unsigned width, unsigned height,
                            unsigned targetWidth, unsigned targetHeight) {
    return (options & Spatial) && width && height && targetWidth > width &&
           targetHeight > height && targetWidth <= 4096 && targetHeight <= 4096;
}
constexpr bool SceneCut(uint64_t difference, unsigned samples) {
    // Sum of motion-compensated block residuals, in 8-bit luma units.
    return !samples || difference > uint64_t{samples} * 64;
}
// A pan across black or white tiles is not itself a fade. Only reset for
// a global transition into a nearly uniform extreme with a visible change.
constexpr bool SceneTransition(const uint32_t* sums, unsigned samples) {
    if (SceneCut(uint64_t{sums[0]}, samples)) return true;
    const auto prior = sums[1] / samples, current = sums[2] / samples;
    return (current <= 5 && prior >= 20) || (current >= 250 && prior <= 235) ||
           (prior <= 5 && current >= 20) || (prior >= 250 && current <= 235);
}
constexpr bool IsNearlyBlack(const uint32_t* sums, unsigned samples) {
    return samples && (sums[2] / samples) <= 5;
}
constexpr bool CanInterpolate(double interval, double displayPeriod) {
    // Need a free display tick between real frames. Don't extrapolate a pause.
    return displayPeriod > 0 && interval >= displayPeriod * 1.75 && interval <= 0.055;
}
constexpr double SixtyFPSThresholdInterval() noexcept {
    // Intervals shorter than 1/45s (~22.2ms) indicate >45 FPS (60 FPS) games.
    return 1.0 / 45.0;
}
constexpr bool IsLowFrameRateGame(double interval) noexcept {
    return interval <= 0 || interval >= SixtyFPSThresholdInterval();
}
constexpr double EffectiveInterpolationPeriod(double displayPeriod, bool allow120Hz) noexcept {
    return allow120Hz ? displayPeriod : std::max(displayPeriod, 1.0 / 60.0);
}
// A reset still encodes the new history sample, but its synthetic image
// must never reach the display. The following eligible pair can use it.
struct FramePlan {
    bool analyze{};
    bool insert{};
    bool seed{};
    constexpr bool ResetHistory() const { return seed; }
};
constexpr FramePlan PlanFrame(bool supported, bool first, bool validHistory, bool cut,
                              double interval, double period) {
    if (!supported || (!first && !CanInterpolate(interval, period))) return {};
    // Rejecting one blended image (e.g. a fade) still consumes a valid
    // pair. It must not replace the previous real image with the new one.
    const bool seed = first || !validHistory;
    return {true, !seed && !cut, seed};
}
constexpr FramePlan PlanFrame(bool supported, bool first, bool validHistory, bool cut,
                              double interval, double period, bool allow120Hz) {
    if (!supported) return {};
    if (!first && !allow120Hz && !IsLowFrameRateGame(interval)) return {};
    return PlanFrame(true, first, validHistory, cut, interval,
                     EffectiveInterpolationPeriod(period, allow120Hz));
}
constexpr bool TextureMatches(uint64_t width, uint64_t height, uint64_t format, uint64_t usage,
                              unsigned w, unsigned h, uint64_t expectedFormat, uint64_t required) {
    return w && h && width == w && height == h && format == expectedFormat &&
           (usage & required) == required;
}
struct DisplaySize {
    unsigned width{}, height{};
    bool operator==(const DisplaySize&) const = default;
};
// Interpolate and search in the same pixel grid. Spatial enlargement is last.
constexpr DisplaySize WorkingSize(DisplaySize source, DisplaySize target) {
    return {std::min(source.width, target.width), std::min(source.height, target.height)};
}

// At N's arrival the only knowable midpoint is between N-1 and N. Show
// that midpoint first, then N half an interval later. Never play time backwards.
struct MidpointClock {
    double average{}, due{};
    void Observe(double delta) {
        average = average == 0 ? delta : 0.8 * average + 0.2 * delta;
    }
    void Schedule(double tick, double period) {
        const int ticks = std::max(1, int(average / (2 * period) + 0.5));
        due = tick + ticks * period;
    }
    bool Ready(double tick, double period) const { return tick + period * 0.25 >= due; }
};

// Reserve the real image until its midpoint has been delivered.
struct PairPacer {
    enum class Output { None, Midpoint, Real };
    Output next{};
    void Publish(bool midpoint) { next = midpoint ? Output::Midpoint : Output::Real; }
    Output Tick() {
        const auto output = next;
        next = output == Output::Midpoint ? Output::Real : Output::None;
        return output;
    }
    bool CanPrepare() const { return next == Output::None; }
};

// Display ticks never advance this clock. A latest-only mailbox may skip
// top-screen IDs. Elapsed source time determines when a pair is too old.
struct TopFrameHistory {
    MidpointClock cadence;
    uint64_t sequence{}, lcd{};
    unsigned shortRun{};
    bool firstShort{};
    double time{}, encoded{}, interval{}, gap{};

    static constexpr double GapLimit(double average) {
        return IsLowFrameRateGame(average) ? 3.0 / 30 : 3.0 / 60;
    }

    bool Accept(uint64_t next, double stamp, uint64_t tick = 0) {
        if (next <= sequence || stamp <= time) return false;
        const double elapsed = stamp - time;
        const double limit = GapLimit(cadence.average);
        gap = sequence && stamp > time + limit ? elapsed : 0;
        if (!sequence || gap) {
            cadence = {};
            shortRun = 0;
            firstShort = false;
            encoded = 0;
        } else {
            // Measure cadence per screen-0 swap. A one-vblank swap
            // followed by three is common around a 30 Hz boundary. Hold
            // an established two-vblank cadence through two short swaps.
            // Three consecutive short swaps indicate a real mode change.
            const bool guest = lcd && tick > lcd;
            const double delta = guest ? double(tick - lcd) / 60 : elapsed;
            double sample = std::clamp(delta / (next - sequence), 1.0 / 60, 1.0 / 30);
            // A room may begin with the short half of a 1/3 pair. See
            // both intervals before clamping away the compensating tick.
            if (guest && firstShort && delta / (next - sequence) >= 3.0 / 60)
                cadence.average = 1.0 / 30;
            firstShort = guest && !cadence.average && tick - lcd == next - sequence;
            if (guest && cadence.average >= 1.0 / 35 && sample < SixtyFPSThresholdInterval()) {
                if (++shortRun < 3) sample = 1.0 / 30;
                else cadence = {};
            } else {
                shortRun = 0;
            }
            cadence.Observe(sample);
        }
        interval = encoded ? stamp - encoded : 0;
        sequence = next;
        lcd = tick;
        time = stamp;
        return true;
    }

    FramePlan Plan(double period, bool high) const {
        // After a prolonged display cap, seed once when encoding resumes.
        // A single skipped encode leaves the previous color usable.
        return PlanFrame(true, !cadence.average, encoded && time <= encoded + GapLimit(cadence.average),
                         false, cadence.average, period, high);
    }
};

// Wait for a brief run of steady gameplay frames after startup, game switch,
// save-state load, pause resume, or room/loading fade before arming midpoint
// insertion. While warming up, real frames still present cleanly and the
// first armed frame seeds MetalFX with shouldResetHistory = true.
struct FrameGenWarmup {
    static constexpr unsigned StartupFrames = 4;
    static constexpr unsigned TransitionFrames = 3;
    static constexpr unsigned MaxDarkRetries = 4;
    unsigned target = StartupFrames;
    unsigned steady = 0;
    unsigned darkRetries = 0;
    bool active = true;

    constexpr void Arm(unsigned frames = StartupFrames, bool resetDark = true) noexcept {
        target = frames;
        steady = 0;
        if (resetDark) darkRetries = 0;
        active = frames > 0;
    }
    constexpr bool Warming() const noexcept { return active; }

    constexpr bool Observe(bool gap, double interval, double period, bool high) noexcept {
        if (!active) return true;
        if (gap || interval <= 0) {
            steady = 0;
            return false;
        }
        const double effective = EffectiveInterpolationPeriod(period, high);
        if (!CanInterpolate(interval, effective) || (!high && !IsLowFrameRateGame(interval))) {
            steady = 0;
            return false;
        }
        if (++steady >= target) {
            active = false;
            return true;
        }
        return false;
    }

    // If an initial post-reset seed is still a black boot/loading screen,
    // defer arming briefly (bounded so dark gameplay rooms still interpolate).
    constexpr bool DeferDarkSeed(bool nearlyBlack) noexcept {
        if (!nearlyBlack || darkRetries >= MaxDarkRetries) return false;
        ++darkRetries;
        Arm(2, false);
        return true;
    }
};

// Detect sustained phase desync while Frame Gen is active (e.g. steady 30 FPS
// source stuck at 30->46/52 instead of 30->58+, or 60 FPS on 120 Hz stuck
// below 60->110) and request one rate-limited clean interpolator + display
// link re-sync. Never loops or flaps if output remains constrained.
struct PhaseLockMonitor {
    static constexpr double DegradedDuration = 2.5;
    static constexpr double ResyncCooldown = 15.0;
    static constexpr double HealthyResetDuration = 10.0;
    static constexpr unsigned MaxAttemptsPerStreak = 1;

    double degradedSince{};
    double healthySince{};
    double cooldownUntil{};
    unsigned attempts{};
    int mode{}; // 0 none, 30 low-rate, 60 high-rate

    void Reset(bool clearCooldown = false) noexcept {
        degradedSince = 0;
        healthySince = 0;
        mode = 0;
        if (clearCooldown) {
            cooldownUntil = 0;
            attempts = 0;
        }
    }

    bool Observe(double now, bool active, bool highRefresh,
                 unsigned gameFPS, unsigned displayFPS, unsigned generatedFPS) noexcept {
        if (!active) {
            degradedSince = 0;
            healthySince = 0;
            mode = 0;
            return false;
        }
        const bool steady30 = gameFPS >= 27 && gameFPS <= 33;
        const bool steady60 = highRefresh && gameFPS >= 56 && gameFPS <= 64;
        const int currentMode = steady30 ? 30 : (steady60 ? 60 : 0);
        if (!currentMode) {
            degradedSince = 0;
            healthySince = 0;
            mode = 0;
            return false;
        }
        if (mode != currentMode) {
            mode = currentMode;
            degradedSince = 0;
            healthySince = 0;
        }
        const bool degraded = currentMode == 30
            ? (displayFPS + 3 < gameFPS * 2 || generatedFPS + 4 < gameFPS)
            : (displayFPS + 10 < gameFPS * 2 || generatedFPS + 8 < gameFPS);
        if (!degraded) {
            degradedSince = 0;
            if (!healthySince) healthySince = now;
            else if (now - healthySince >= HealthyResetDuration) attempts = 0;
            return false;
        }
        healthySince = 0;
        if (attempts >= MaxAttemptsPerStreak || now < cooldownUntil) {
            degradedSince = 0;
            return false;
        }
        if (!degradedSince) {
            degradedSince = now;
            return false;
        }
        if (now - degradedSince >= DegradedDuration) {
            degradedSince = 0;
            cooldownUntil = now + ResyncCooldown;
            ++attempts;
            return true;
        }
        return false;
    }
};
} // namespace Claw
