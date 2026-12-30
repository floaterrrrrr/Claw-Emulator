// SPDX-License-Identifier: GPL-3.0-or-later
#include "SpatialUpscaleConfig.hpp"
#include "SpatialExtent.hpp"
#include "DisplayPolicy.hpp"
#include "MetalPipeline/FrameBudget.hpp"
#include "DisplayTelemetry.hpp"
#include <cassert>
#include <cmath>
#include <iostream>

// Only the lifetime token is needed by the platform-independent config.
namespace Claw { struct MetalPresentation {}; }

// Drive the same midpoint clock and plan as the presentation worker.
// A single input event produces one deferred real and at most one midpoint.
static void TestCadence(int gameHz, int refreshHz) {
    using namespace Claw;
    MidpointClock clock;
    DisplayTelemetry events;
    bool pending = false, history = false;
    const int stride = refreshHz / gameHz;
    const double period = 1.0 / refreshHz;
    int lastTick = -1, lastPosition = -1;
    for (int tick = 0; tick < refreshHz * 4; ++tick) {
        const double now = 1 + tick * period;
        const bool arrival = tick % stride == 0;
        if (arrival) events.game.Record(now);
        int position;
        if (pending) {
            assert(!arrival);
            if (!clock.Ready(now, period)) continue;
            assert(tick - lastTick == stride / 2);
            position = 2 * (tick / stride);
            events.real.Record(now);
            pending = false;
        } else {
            if (!arrival) continue;
            if (tick) clock.Observe(1.0 / gameHz);
            const auto plan = PlanFrame(true, !tick, history, false, clock.average, period);
            history = plan.analyze;
            position = 2 * (tick / stride);
            if (plan.insert) {
                --position;
                clock.Schedule(now, period);
                events.generated.Record(now);
                pending = true;
            } else events.real.Record(now);
        }
        assert(position == lastPosition + (stride == 1 && tick ? 2 : 1));
        assert(lastTick < tick);
        lastTick = tick;
        lastPosition = position;
    }
    const auto sample = events.Read(5 - period * 0.5, true);
    assert(sample.game == unsigned(gameHz));
    assert(sample.generated == unsigned(stride > 1 ? gameHz : 0));
    assert(sample.display == sample.game + sample.generated);
    assert(events.game.Sequence() == unsigned(4 * gameHz));
    assert(events.Read(6, true).display == 0);
    events.direct.Record(5);
    const auto direct = events.Read(5, false);
    assert(direct.display == 1 && !direct.generated);
    events.since.store(5);
    assert(events.Read(5, true).game == 0 && !events.Read(5, false).display);
}

// Model scanout separately from capture and GPU completion. The guest can
// swap the next top image while the preceding real is waiting to scan out.
// 8e6bc43 rejected healthy pairs by age at both boundaries (33/50 ms).
static void TestLowRateDelivery() {
    using namespace Claw;
    constexpr double step = 1.0 / 60;
    for (bool jitter : {false, true}) {
        DisplayTelemetry events;
        CaptureCursor cursor;
        TopFrameHistory history;
        bool pending = false;
        unsigned captured = 0, real = 0, emitted = 0, seeds = 0, windows = 0;
        double lastScan = 0, reserved = 0;
        uint64_t held = 0;
        // The core can be ahead of presentation. Record independent swap
        // timestamps for the rolling HUD sample and carry the captured ID
        // on each image (a newer game swap must not invalidate that ID).
        TopScreenEvents source;
        const auto areaStart = [=](int area) { return 1 + area * (5 + (jitter ? 0.2 : 0)); };
        const auto age = [=](int tick) { return jitter && tick % 4 ? 0.055 : 0.045; };
        for (int area = 0; area < 2; ++area)
            for (int tick = 0; tick < 300; tick += 2)
                events.game.Record(areaStart(area) + tick * step - age(tick));
        // Two normal areas separated by a room load with no guest frames.
        // Do not expect generated frames during loading or on the new seed.
        for (int area = 0; area < 2; ++area) {
            const double start = areaStart(area);
            if (area && jitter) {
                for (int i = 0; i < 12; ++i) source.AdvanceLCD();
            }
            for (int tick = 0; tick < 300; ++tick) {
                const double vsync = start + tick * step;
                source.AdvanceLCD();
                const bool swap = tick % 2 == 0;
                // Continuous motion, static bottom. Vary upstream time
                // independently of the 60 Hz display and drawable wait.
                if (swap) source.Record(vsync - age(tick));
                const auto top = source.Latest();
                assert(cursor.Needed(1, top.sequence) == swap);
                bool midpoint = false;
                if (pending) {
                    assert(!swap && held == top.sequence && history.cadence.Ready(vsync, step));
                    assert(std::abs(vsync - reserved - step) < 1e-8);
                    pending = false;
                } else if (swap) {
                    cursor = {1, top.sequence};
                    ++captured;
                    assert(history.Accept(top.sequence, top.time, top.lcd));
                    const auto plan = history.Plan(step, false);
                    const bool seed = tick == 0 && (!area || jitter);
                    assert(plan.analyze && plan.ResetHistory() == seed && plan.insert == !seed);
                    seeds += seed;
                    history.encoded = history.time;
                    if (plan.insert) {
                        history.cadence.Schedule(vsync, step);
                        reserved = vsync;
                        held = top.sequence;
                        pending = midpoint = true;
                    }
                } else {
                    // Only the initial seed or a genuine cut has no midpoint.
                    assert(tick == 1 && (!area || jitter));
                    continue;
                }
                // A real drawable becomes available before this target vsync.
                // Neither stream may be filtered by the age of the guest swap.
                const double gpuReady = vsync - 0.012;
                const double acquired = gpuReady + (jitter && tick % 3 ? 0.009 : 0.003);
                assert(acquired < vsync);
                // A seed presents immediately. Every subsequent real is
                // held one slot and crosses the old 50 ms rejection age.
                if (!swap) assert(acquired - top.time > 3 * step);
                if (midpoint) assert(acquired - top.time > 2 * step);
                assert(vsync > lastScan);
                lastScan = vsync;
                if (midpoint) {
                    assert(top.sequence == real + 1);
                    events.generated.Record(vsync);
                    ++emitted;
                } else {
                    assert(top.sequence == real + 1);
                    events.real.Record(vsync);
                    ++real;
                }
                // Check every rolling one-second window after the seed.
                if (tick >= 62) {
                    const auto sample = events.Read(vsync + 0.0001, true);
                    assert(sample.generated == 30 && sample.display == 60);
                    // The next room can start loading before the final scanout.
                    if (tick < 296) assert(sample.game == 30);
                    assert(events.real.Count(vsync + 0.0001) == 30);
                    ++windows;
                }
            }
        }
        assert(windows == 476 && !pending && captured == 300 && real == captured);
        assert(seeds == (jitter ? 2u : 1u) && emitted == captured - seeds);
    }

    // One/three-vblank alternation must not remove every other midpoint.
    // Still leave low-rate mode promptly when a game actually goes to 60.
    TopFrameHistory h;
    uint64_t lcd = 1;
    for (int i = 0; i < 64; ++i) {
        lcd += i < 2 ? 2 : (i % 2 ? 3 : 1);
        assert(h.Accept(i + 1, 1.0 + lcd * step, lcd));
        assert(h.Plan(step, false).insert == (i > 0));
        h.encoded = h.time;
    }
    for (int i = 0; i < 3; ++i) {
        ++lcd;
        assert(h.Accept(65 + i, 1.0 + lcd * step, lcd));
    }
    assert(!h.Plan(step, false).analyze && h.Plan(step / 2, true).analyze);
    // A single late combat frame in a sustained 60 Hz sequence
    // must not trigger the room-start rule.
    for (int i = 0; i < 20; ++i) {
        lcd += i == 15 ? 3 : 1;
        assert(h.Accept(68 + i, 1.0 + lcd * step, lcd));
        assert(!IsLowFrameRateGame(h.cadence.average));
    }
    // A room opening on the short half of the pattern should acquire
    // the two-scanout cadence once both halves have been observed.
    h = {};
    for (int i = 0; i < 30; ++i) {
        lcd += i % 2 ? 1 : 3;
        assert(h.Accept(i + 1, 1.0 + lcd * step, lcd));
        auto plan = h.Plan(step, false);
        if (i >= 2) assert(plan.insert);
        if (plan.analyze) h.encoded = h.time;
    }
    DisplayTelemetry events;
    events.lowRateSource.store(1);
    assert(events.LowRateActive(1.033) && !events.LowRateActive(1.101));
    events.Reset();
    assert(!events.LowRateActive(1.04));
    std::cout << "PASS: steady and jittered 30->60, delayed draws, 600 real scanouts, room recovery and cadence hysteresis\n";
}

// Model the top mailbox and the two presentation ticks per eligible pair.
// Eight 16ms intervals followed by one 22ms interval total 150ms (60 Hz).
static void TestTopHistory() {
    using namespace Claw;
    constexpr double period = 1.0 / 120;
    DisplayTelemetry events;
    TopFrameHistory history;
    bool pending = false;
    double next = 0.999;
    unsigned seeds = 0, pairs = 0;
    for (int tick = 0; tick < 480; ++tick) {
        const double now = 1 + tick * period;
        if (now < next) {
            // Empty tick, or an unchanged top resubmitted by a lower swap.
            const auto top = events.game.Latest();
            const auto prior = history.encoded;
            if (tick % 4 == 1) assert(!history.Accept(top.sequence, top.time));
            assert(history.encoded == prior && !history.gap);
            if (pending) {
                assert(history.cadence.Ready(now, period));
                events.real.Record(now);
                pending = false;
            }
            continue;
        }
        assert(!pending);
        events.game.Record(next);
        const auto top = events.game.Latest();
        assert(top.time == next && history.Accept(top.sequence, top.time));
        next += top.sequence % 9 == 0 ? 0.022 : 0.016;
        assert(!history.gap);
        const auto plan = history.Plan(period, true);
        assert(plan.analyze && plan.ResetHistory() == (tick == 0));
        history.encoded = history.time;
        if (plan.insert) {
            ++pairs;
            history.cadence.Schedule(now, period);
            events.generated.Record(now);
            pending = true;
        } else {
            ++seeds;
            events.real.Record(now);
        }
    }
    const auto sample = events.Read(5 - period / 2, true);
    assert(!pending && seeds == 1 && pairs == 239);
    assert(sample.game == 60 && sample.generated == 60 && sample.display == 120);

    // The worker may see only the latest of two completed top snapshots.
    // An ID jump at 33ms used to force a seed despite valid prior color.
    const auto old = history.time;
    events.game.Record(old + 1.0 / 60);
    events.game.Record(old + 2.0 / 60);
    const auto top = events.game.Latest();
    assert(history.Accept(top.sequence, top.time));
    assert(!history.gap && history.Plan(period, true).insert);
    assert(std::abs(history.interval - 2.0 / 60) < 1e-9);
    history.encoded = history.time;
    assert(!history.Accept(top.sequence - 1, old + 1.0 / 60));
    assert(!history.Accept(top.sequence, top.time + 0.200));
    assert(history.encoded == top.time && !history.gap);
    assert(history.Accept(top.sequence + 3, top.time + 0.049));
    assert(history.Plan(period, true).insert && !history.gap);
    history.encoded = history.time;

    // A real stall is measured, seeded exactly once, then recovers.
    assert(history.Accept(top.sequence + 4, top.time + 0.129));
    assert(std::abs(history.gap - 0.080) < 1e-9);
    assert(history.Plan(period, true).ResetHistory());
    history.encoded = history.time;
    assert(history.Accept(top.sequence + 5, top.time + 0.146));
    assert(history.Plan(period, true).insert && !history.gap);
    history.encoded = history.time;
    // One real-only link callback must not erase the previous encoded image.
    assert(history.Accept(top.sequence + 6, top.time + 0.162));
    assert(!history.Plan(1.0 / 60, false).analyze);
    assert(history.Accept(top.sequence + 7, top.time + 0.179));
    assert(history.Plan(period, true).insert);
    assert(std::abs(history.interval - 0.033) < 1e-9);

    history.encoded = history.time;
    assert(history.Accept(top.sequence + 10, history.time + 0.050));
    assert(!history.gap && history.Plan(period, true).insert);
    history.encoded = history.time;
    assert(history.Accept(top.sequence + 13, history.time + 0.051));
    assert(history.gap && history.Plan(period, true).ResetHistory());

    history = {}; // viewport or display session reset
    assert(history.Accept(1, 1) && history.Plan(period, true).ResetHistory());
    history.encoded = history.time;
    assert(history.Accept(2, 1.033) && history.Plan(1.0 / 60, false).insert);
    history.encoded = history.time;
    assert(history.Accept(4, 1.100) && !history.gap && history.Plan(1.0 / 60, false).insert);
    std::cout << "PASS: jittered 60 Hz top swaps, 120 simulated presents/s, no false gaps, stall recovery\n";
}

// A mailbox may change while preparation, delivery or both are in flight.
// Exercise the production pacer with nonzero callback and drawable latency.
static void TestPacedDelivery() {
    using namespace Claw;
    constexpr double period = 1.0 / 120;
    constexpr double intervals[] = {0.0155, 0.016, 0.0185}; // three swaps per 50 ms
    for (int phase = 0; phase < 9; ++phase) {
        PairPacer pacer;
        TopFrameHistory history;
        DisplayTelemetry events;
        double arrival = 1 - phase * 0.001, prepared = 0, delivered = 0;
        unsigned midpoints = 0, reals = 0;
        int midpointTick = -1;
        uint64_t outputID = 0, lastReal = 0;
        bool insert = false;
        for (int tick = 0; tick < 1200; ++tick) {
            const double now = 1 + tick * period;
            while (arrival <= now) {
                events.game.Record(arrival);
                arrival += intervals[(events.game.Sequence() - 1) % 3];
            }
            if (prepared && prepared <= now) {
                assert(pacer.CanPrepare());
                pacer.Publish(insert);
                prepared = 0;
            }
            if (prepared || delivered > now) continue;
            const auto next = pacer.Tick();
            if (next != PairPacer::Output::None) {
                delivered = now + 0.003;
                if (next == PairPacer::Output::Midpoint) {
                    assert(!pacer.CanPrepare() && outputID > lastReal);
                    midpointTick = tick;
                    ++midpoints;
                    events.generated.Record(delivered);
                } else {
                    if (lastReal) assert(tick == midpointTick + 1);
                    assert(outputID > lastReal);
                    lastReal = outputID;
                    ++reals;
                    events.real.Record(delivered);
                }
            }
            if (!pacer.CanPrepare()) continue;
            const auto source = events.game.Latest();
            if (!history.Accept(source.sequence, source.time)) continue;
            const auto plan = history.Plan(period, true);
            assert(plan.analyze && !history.gap);
            insert = plan.insert;
            outputID = source.sequence;
            history.encoded = history.time;
            // Real delivery and preparation overlap. Their sum exceeds a tick.
            prepared = now + 0.0055 + (outputID % 3) * 0.0008;
        }
        assert(reals + midpoints >= 1150 && reals >= 575 && midpoints >= 575);
        const auto last = events.Read(11 - 0.0001, true);
        assert(last.display >= 115 && last.generated >= 57);
        std::cout << "PASS: 10s phase " << phase << " ms, real " << reals
                  << ", emitted " << midpoints << ", last second " << last.display << " FPS\n";
    }
    // A newer ready source on the midpoint tick cannot preempt either output.
    PairPacer pair;
    pair.Publish(true);
    assert(!pair.CanPrepare() && pair.Tick() == PairPacer::Output::Midpoint);
    assert(!pair.CanPrepare() && pair.Tick() == PairPacer::Output::Real);
    assert(pair.CanPrepare() && pair.Tick() == PairPacer::Output::None);
    DisplayTelemetry counters;
    counters.Skipped(counters.budget, 4, 1);
    counters.overwritten.Record(1.1);
    counters.generated.Record(1.2);
    assert(counters.budget.Count(1.9) == 4 && counters.budget.Count(2) == 0);
    assert(counters.overwritten.Count(2) == 1 && counters.generated.Count(2) == 1);
}

static void TestRotationAndPressure() {
    using namespace Claw;
    constexpr DisplaySize source{1600, 960};
    for (bool reduced : {false, true}) {
        const auto portrait = PresentationGrid(source, {1188, 713}, true, reduced);
        const auto landscape = PresentationGrid(source, {2000, 860}, true, reduced);
        assert(portrait == InterpolationGrid(source, true, reduced));
        assert(SameInterpolationGrid(portrait, landscape, true, true));
        assert(!SameInterpolationGrid(portrait, landscape, false, true));
        const auto small = PresentationGrid(source, {400, 240}, true, reduced);
        assert(!SameInterpolationGrid(portrait, small, true, true));
    }
    CaptureCursor cursor;
    unsigned captures = 0;
    for (uint64_t tick = 0; tick < 120; ++tick) {
        const auto id = 1 + tick / 4;
        if (cursor.Needed(1, id)) {
            cursor = {1, id};
            ++captures;
        }
    }
    assert(captures == 30 && !cursor.Needed(1, 29));
    assert(cursor.Needed(2, 30) && !cursor.Needed(2, 0));

    DisplayTelemetry counters;
    ++counters.initializations;
    ++counters.seeds;
    ++counters.retries;
    counters.Reset();
    assert(counters.initializations == 1 && counters.seeds == 1 && counters.retries == 1);
    counters.BeginSession();
    assert(!counters.initializations && !counters.seeds && !counters.retries);

    ShaderPressure nextSession(50);
    assert(!nextSession.Observe(1, 50) && !nextSession.Observe(1.1, 51));
    ShaderPressure pressure;
    assert(!pressure.Observe(1, 1));
    assert(!pressure.Observe(3, 2));
    assert(!pressure.Observe(3.1, 3));
    assert(pressure.Observe(3.2, 4));
    // A single late shader cannot keep extending the cooldown.
    assert(pressure.Observe(4.4, 5));
    const bool high = !pressure.Observe(4.6, 5);
    assert(!high && !PlanFrame(true, false, true, false, 1./60, 1./120, high).insert);
    assert(PlanFrame(true, false, true, false, 1./30, 1./120, high).insert);
    assert(!pressure.Observe(4.8, 5));
    assert(pressure.Observe(5.1, 8));
    assert(!pressure.Observe(6.7, 9));

    InterpolationRecovery recovery;
    constexpr DisplaySize target{1188, 713};
    for (unsigned burst = 0; burst < 3; ++burst) {
        FrameBudget budget;
        for (unsigned i = 0; i < FrameBudget::Warmup; ++i) assert(!budget.GPU(0.002));
        for (unsigned i = 1; i < FrameBudget::Limit; ++i) assert(!budget.GPU(0.009));
        assert(budget.GPU(0.009));
        const auto grid = PresentationGrid(source, target, true, recovery.tier);
        assert(recovery.Reduce(source, target, grid) == (burst < 2));
    }
    constexpr DisplaySize light{480, 288};
    assert(PresentationGrid(source, target, true, recovery.tier) == light);
    assert(recovery.Cooldown() == 4 && recovery.Cooldown() == 8);
    for (int i = 0; i < 30; ++i) assert(recovery.Cooldown() == 12);

    // Smash-style recovery. One seed then alternating real and synthetic
    // presentations even as sparse shader waits continue in combat.
    TopFrameHistory history;
    PairPacer pacer;
    unsigned shown = 0;
    for (int frame = 0; frame < 601; ++frame) {
        const double now = 20 + frame / 60.;
        const bool ready = !pressure.Observe(now, 9 + frame / 60);
        assert(history.Accept(frame + 1, now));
        const auto plan = history.Plan(1./120, ready);
        assert(plan.analyze && plan.insert == (frame != 0));
        history.encoded = now;
        pacer.Publish(plan.insert);
        if (plan.insert) {
            recovery.Midpoint(0.002, true);
            assert(pacer.Tick() == PairPacer::Output::Midpoint);
            ++shown;
        }
        assert(pacer.Tick() == PairPacer::Output::Real);
        if (frame) ++shown;
        if (frame == 240) assert(!recovery.failures);
        if (frame == 300) assert(recovery.tier == 1);
    }
    assert(shown == 1200 && !recovery.tier && recovery.Cooldown() == 4);
}

// Verify clean startup, game-switch, save-restore and room-fade warmup
// behavior, plus rate-limited self-healing for steady degraded midpoints.
static void TestWarmupAndPhaseLock() {
    using namespace Claw;
    constexpr double step60 = 1.0 / 60;
    constexpr double step30 = 1.0 / 30;
    constexpr double step120 = 1.0 / 120;

    // Before cadence settles (average == 0), GapLimit must tolerate 30 FPS
    // boot/fade intervals up to 100 ms instead of false-gapping at 50 ms.
    static_assert(TopFrameHistory::GapLimit(0.0) >= 3.0 / 30 - 1e-9);
    static_assert(TopFrameHistory::GapLimit(step30) >= 3.0 / 30 - 1e-9);
    static_assert(TopFrameHistory::GapLimit(step60) <= 3.0 / 60 + 1e-9);

    // Boot/game-switch startup: jittered frames and gaps must not arm Frame Gen
    // early; once StartupFrames steady 30 FPS frames arrive, the first armed
    // frame must seed with shouldResetHistory = true, then emit clean midpoints.
    TopFrameHistory history;
    FrameGenWarmup warmup;
    assert(warmup.Warming());
    double t = 1.0;
    uint64_t seq = 1;
    // Initial boot frame (average == 0) cannot arm.
    assert(history.Accept(seq++, t));
    assert(!warmup.Observe(history.gap > 0, history.cadence.average, step60, false));
    // Slow boot frame (75 ms) is within startup GapLimit(0) == 100 ms, not a gap,
    // and begins establishing 30 FPS cadence once steady frames follow.
    t += 0.075;
    assert(history.Accept(seq++, t) && !history.gap);
    // Simulate a loading stall gap (200 ms) mid-warmup: resets steady progress.
    t += 0.200;
    assert(history.Accept(seq++, t) && history.gap > 0);
    assert(!warmup.Observe(history.gap > 0, history.cadence.average, step60, false));
    assert(warmup.steady == 0 && warmup.Warming());
    // Now deliver steady 30 FPS gameplay frames.
    bool armed = false;
    unsigned steadyCount = 0;
    for (unsigned i = 0; i < FrameGenWarmup::StartupFrames; ++i) {
        t += step30;
        assert(history.Accept(seq++, t) && !history.gap);
        armed = warmup.Observe(history.gap > 0, history.cadence.average, step60, false);
        ++steadyCount;
        assert(armed == (steadyCount == FrameGenWarmup::StartupFrames));
    }
    assert(armed && !warmup.Warming());
    // First armed frame must seed cleanly (shouldResetHistory = true, insert = false).
    const auto seedPlan = history.Plan(step60, false);
    assert(seedPlan.analyze && seedPlan.ResetHistory() && !seedPlan.insert);
    // If that seed frame is still a black boot screen, defer briefly (bounded).
    constexpr uint32_t darkFrame[]{0, 4 * 2, 4 * 2};
    constexpr uint32_t litFrame[]{4 * 4, 4 * 90, 4 * 92};
    static_assert(IsNearlyBlack(darkFrame, 4) && !IsNearlyBlack(litFrame, 4));
    for (unsigned r = 0; r < FrameGenWarmup::MaxDarkRetries; ++r) {
        assert(warmup.DeferDarkSeed(IsNearlyBlack(darkFrame, 4)));
        assert(warmup.Warming());
    }
    // Bounded so genuinely dark gameplay caves still enable Frame Gen.
    assert(!warmup.DeferDarkSeed(IsNearlyBlack(darkFrame, 4)));
    warmup.Arm(0); // Complete seed on lit frame.
    history.encoded = history.time;
    t += step30;
    assert(history.Accept(seq++, t) && !history.gap);
    const auto livePlan = history.Plan(step60, false);
    assert(livePlan.analyze && !livePlan.ResetHistory() && livePlan.insert);

    // Room/loading fade exit (black -> lit) must trigger SceneTransition and
    // re-arm a short transition warmup that re-seeds with shouldResetHistory = true.
    constexpr uint32_t fadeIn[]{4 * 10, 4 * 2, 4 * 45};
    static_assert(SceneTransition(fadeIn, 4));
    history.encoded = 0;
    warmup.Arm(FrameGenWarmup::TransitionFrames);
    for (unsigned i = 1; i <= FrameGenWarmup::TransitionFrames; ++i) {
        t += step30;
        assert(history.Accept(seq++, t));
        assert(warmup.Observe(history.gap > 0, history.cadence.average, step60, false) ==
               (i == FrameGenWarmup::TransitionFrames));
    }
    const auto postFadeSeed = history.Plan(step60, false);
    assert(postFadeSeed.analyze && postFadeSeed.ResetHistory() && !postFadeSeed.insert);

    // 60 FPS startup on 120 Hz also warms up cleanly in StartupFrames (~67 ms).
    TopFrameHistory h60;
    FrameGenWarmup w60;
    double t60 = 10.0;
    assert(h60.Accept(1, t60));
    assert(!w60.Observe(h60.gap > 0, h60.cadence.average, step120, true));
    for (unsigned i = 1; i <= FrameGenWarmup::StartupFrames; ++i) {
        t60 += step60;
        assert(h60.Accept(1 + i, t60));
        assert(w60.Observe(h60.gap > 0, h60.cadence.average, step120, true) ==
               (i == FrameGenWarmup::StartupFrames));
    }
    assert(h60.Plan(step120, true).ResetHistory());

    // Self-healing PhaseLockMonitor: steady 30 FPS degraded to 30->46 / 30->52
    // must trigger exactly ONE resync after DegradedDuration (2.5 s) and never loop.
    PhaseLockMonitor monitor;
    double now = 10.0;
    // Healthy 30->58..60 never triggers.
    for (int i = 0; i < 12; ++i, now += 0.5) {
        assert(!monitor.Observe(now, true, false, 30, 58 + (i % 3), 28 + (i % 3)));
    }
    // Unsteady source FPS (e.g. loading slowdown to 20 FPS) never triggers.
    for (int i = 0; i < 10; ++i, now += 0.5) {
        assert(!monitor.Observe(now, true, false, 20, 30, 10));
    }
    // Steady 30 FPS stuck at 30->46 / 30->52 triggers once at +2.5 s.
    unsigned triggers = 0;
    for (int i = 0; i < 6; ++i, now += 0.5) {
        const unsigned display = (i % 2 == 0) ? 46 : 52;
        if (monitor.Observe(now, true, false, 30, display, display - 30)) ++triggers;
    }
    assert(triggers == 1 && monitor.attempts == 1);
    // If still degraded after the self-heal resync, it MUST NOT loop or flap.
    for (int i = 0; i < 60; ++i, now += 0.5) {
        assert(!monitor.Observe(now, true, false, 30, 48, 18));
    }
    // Once healthy for >= HealthyResetDuration (10 s), attempt budget resets
    // so a future independent desync can self-heal again.
    for (int i = 0; i < 22; ++i, now += 0.5) {
        assert(!monitor.Observe(now, true, false, 30, 60, 30));
    }
    assert(monitor.attempts == 0);
    // A subsequent 60 FPS on 120 Hz degraded to 60->95 self-heals once.
    triggers = 0;
    for (int i = 0; i < 8; ++i, now += 0.5) {
        if (monitor.Observe(now, true, true, 60, 95, 35)) ++triggers;
    }
    assert(triggers == 1);
    // 60 FPS on 60 Hz (highRefresh == false) is native 60 and never triggers.
    monitor.Reset(true);
    for (int i = 0; i < 12; ++i, now += 0.5) {
        assert(!monitor.Observe(now, true, false, 60, 60, 0));
    }
    // BeginSession must clear phaseResyncRequested alongside refreshRequested.
    DisplayTelemetry telemetry;
    telemetry.phaseResyncRequested.store(true);
    telemetry.BeginSession();
    assert(!telemetry.phaseResyncRequested.load());
    std::cout << "PASS: Frame Gen startup/fade warmup, dark-seed deferral and rate-limited phase-lock self-healing\n";
}

// Drive the real counter through the 0.5s poll and the 45 FPS rule in
// GameScreen.updateDisplayPacing. Each 120/60 Hz switch empties the counter.
struct PacingRun { unsigned switches{}, late{}; bool high = true; };
static PacingRun RunPacing(double gameHz, double freeze, double phase, bool complete, double resetAt = 0) {
    using namespace Claw;
    constexpr double freezeAt = 10, settled = 14, end = 40;
    DisplayTelemetry events;
    events.since.store(1);
    PacingRun run;
    double observed = 0, swap = 1 + 0.5 / gameHz;
    bool frozen = false;
    for (double now = 1.1 + phase; now < end; now += 0.502) {
        for (; swap <= now; swap += 1 / gameHz) {
            if (!frozen && swap >= freezeAt) { frozen = true; swap += freeze; if (swap > now) break; }
            events.game.Record(swap);
        }
        // Restores, speed changes and self-healing reset without a switch.
        if (resetAt && now >= resetAt) { events.since.store(now - 0.3); resetAt = 0; }
        const auto sample = events.Read(now, false);
        const double fps = complete ? sample.pacing : sample.game;
        if (fps > 0 && (fps > 45 || now - 1 >= 1)) observed = fps;
        const bool high = observed == 0 || observed > 45;
        if (high == run.high) continue;
        run.high = high;
        ++run.switches;
        if (now > settled) ++run.late;
        events.since.store(now);
    }
    return run;
}

static void TestPacingAfterReset() {
    using namespace Claw;
    DisplayTelemetry events;
    events.since.store(1);
    for (int i = 1; i <= 240; ++i) events.game.Record(1 + i / 60.0);
    assert(events.Read(1.505, false).game == 30 && !events.Read(1.505, false).pacing);
    assert(!events.Read(2.05, false).pacing && events.Read(2.105, false).pacing == 60);
    // Any reset withholds the sample again, not only the first one.
    events.since.store(3);
    assert(!events.Read(3.5, false).pacing && !events.Read(4.05, false).pacing);
    assert(events.Read(4.105, false).pacing == 60);

    unsigned loops = 0, worst = 0;
    for (int step = 0; step < 50; ++step) {
        const double phase = step * 0.01;
        for (int ms = 300; ms <= 520; ms += 20) {
            // The raw count is the bug: it must keep switching in this model.
            loops += RunPacing(60, ms / 1000.0, phase, false).late > 20;
            const auto run = RunPacing(60, ms / 1000.0, phase, true);
            assert(run.high && !run.late && run.switches <= 2);
            worst = std::max(worst, run.switches);
        }
        for (double hz : {60.0, 59.8, 55.0}) {
            const auto steady = RunPacing(hz, 0, phase, true);
            assert(steady.high && !steady.switches);
            const auto reset = RunPacing(hz, 0, phase, true, 20);
            assert(reset.high && !reset.switches);
        }
        // A real 30 FPS game leaves the initial 120 Hz probe once and stays.
        for (double hz : {30.0, 24.0})
            for (double freeze : {0.0, 0.3, 0.52}) {
                const auto low = RunPacing(hz, freeze, phase, true, 20);
                assert(!low.high && low.switches == 1 && !low.late);
            }
    }
    assert(loops == 50 * 12 && worst == 2);
    std::cout << "PASS: 300-520 ms freezes settle back to 120 Hz, 30 FPS stays at 60 Hz, partial counts never pace\n";
}

int main() {
    TestRotationAndPressure();
    TestPacingAfterReset();
    TestWarmupAndPhaseLock();
    using namespace Claw;
    static_assert(InterpolationGrid({1600, 960}, true) == DisplaySize{800, 480});
    static_assert(InterpolationGrid({1600, 960}, true, true) == DisplaySize{640, 384});
    static_assert(InterpolationGrid({400, 240}, true, true) == DisplaySize{400, 240});
    static_assert(InterpolationGrid({1600, 960}, false) == DisplaySize{1600, 960});
    static_assert(HighRefreshPair(true, 1.0 / 120) && !HighRefreshPair(false, 1.0 / 120));
    static_assert(!HighRefreshPair(true, 1.0 / 80) && !HighRefreshPair(true, 1.0 / 60));
    FrameBudget guard;
    for (int i = 0; i < 10; ++i) {
        assert(!guard.GPU(0.02));
        assert(!guard.Drawable(true));
    }
    for (int i = 0; i < 4; ++i) {
        assert(!guard.GPU(0.0094));
        assert(!guard.Drawable(true));
    }
    assert(!guard.GPU(-0.001) && !guard.Drawable(false));
    for (int i = 1; i <= 5; ++i) {
        assert(guard.GPU(0.0094) == (i == 5));
        assert(guard.Drawable(true) == (i == 5));
    }
    assert(!guard.Behind(1, 60, 60));
    assert(!guard.Behind(1.125, 68, 65));
    assert(!guard.Behind(1.25, 76, 73));
    for (unsigned i = 1; i <= 5; ++i)
        assert(guard.Behind(1.25 + i * 0.125, 76 + i * 8, 73 + i * 5) == (i == 5));
    guard = {};
    assert(!guard.GPU(0.0094) && !guard.Drawable(true));
    TestTopHistory();
    TestPacedDelivery();
    TestLowRateDelivery();
    TestCadence(30, 60);
    TestCadence(30, 120);
    TestCadence(60, 120);
    TestCadence(60, 60);
    TopFrameHistory jitter;
    assert(jitter.Accept(1, 1));
    jitter.encoded = jitter.time;
    for (double dt : {0.033, 0.028, 0.039, 0.031, 0.035}) {
        assert(jitter.Accept(jitter.sequence + 1, jitter.time + dt));
        assert(jitter.Plan(1.0 / 60, false).insert);
        jitter.encoded = jitter.time;
    }
    assert(jitter.Accept(jitter.sequence + 1, jitter.time + 0.2));
    assert(jitter.gap && !jitter.cadence.average && jitter.Plan(1.0 / 60, false).ResetHistory());
    constexpr uint32_t pan[]{4 * 8, 4 * 110, 4 * 112};
    constexpr uint32_t fade[]{4 * 12, 4 * 28, 4 * 2};
    constexpr uint32_t cut[]{4 * 92, 4 * 100, 4 * 100};
    static_assert(!SceneTransition(pan, 4));
    static_assert(SceneTransition(fade, 4) && SceneTransition(cut, 4));
    static_assert(!SceneCut(64 * 1500, 1500));
    static_assert(SceneCut(65 * 1500, 1500) && SceneCut(0, 0));
    static_assert(CanInterpolate(1.0/30, 1.0/60) && CanInterpolate(1.0/60, 1.0/120));
    static_assert(!CanInterpolate(1.0/60, 1.0/60) && !CanInterpolate(0.5, 1.0/120));
    static_assert(!CanInterpolate(0, 0));
    constexpr double frame = 1.0 / 30, tick = 1.0 / 60;
    static_assert(!PlanFrame(false, true, false, false, frame, tick).analyze);
    static_assert(PlanFrame(true, true, false, false, frame, tick).ResetHistory());
    static_assert(!PlanFrame(true, false, true, true, frame, tick).ResetHistory());
    static_assert(!PlanFrame(true, false, true, true, frame, tick).insert);
    static_assert(PlanFrame(true, false, true, false, frame, tick).insert);
    static_assert(!PlanFrame(true, false, true, false, tick, tick).analyze);
    constexpr double tick120 = 1.0 / 120;
    constexpr double frame60 = 1.0 / 60;
    static_assert(EffectiveInterpolationPeriod(tick120, false) >= frame60 - 1e-9);
    static_assert(EffectiveInterpolationPeriod(tick120, true) == tick120);
    static_assert(IsLowFrameRateGame(frame) && IsLowFrameRateGame(1.0 / 40));
    static_assert(!IsLowFrameRateGame(frame60) && !IsLowFrameRateGame(1.0 / 50));
    static_assert(!PlanFrame(true, false, true, false, frame60, tick120, false).analyze);
    static_assert(PlanFrame(true, false, true, false, frame60, tick120, true).insert);
    static_assert(!PlanFrame(true, false, true, false, frame60, frame60, true).analyze);
    static_assert(PlanFrame(true, false, true, false, frame, tick120, false).insert);
    static_assert(PlanFrame(true, false, true, false, frame, tick120, true).insert);
    static_assert(TextureMatches(800, 480, 1, 7, 800, 480, 1, 3));
    static_assert(!TextureMatches(800, 480, 1, 1, 800, 480, 1, 3));
    static_assert(!TextureMatches(800, 480, 2, 7, 800, 480, 1, 3));
    static_assert(!TextureMatches(800, 480, 1, 7, 800, 240, 1, 3));
    for (unsigned scale = 1; scale <= 4; ++scale) {
        const auto display = std::make_shared<MetalPresentation>();
        ConfigureSpatialUpscale(scale, display);
        const auto config = GetSpatialUpscaleConfig();
        assert(config->display == display && SpatialUpscaleInputScale() == int(scale));
        const unsigned w = 400 * scale, h = 240 * scale;
        for (auto viewport : {DisplaySize{1179, 707}, DisplaySize{1500, 900},
                              DisplaySize{1920, 1152}, DisplaySize{1600, 960}}) {
            for (int options = 0; options <= 14; options += 2) {
                const bool enlarge = w < viewport.width && h < viewport.height;
                assert(NeedsSpatial(options, w, h, viewport.width, viewport.height) ==
                       (enlarge && (options & Spatial)));
                const auto grid = WorkingSize({w, h}, viewport);
                const DisplaySize input{w, h};
                assert(grid == (enlarge ? input : viewport));
                assert(TextureMatches(grid.width, grid.height, 1, 3, grid.width, grid.height, 1, 3));
                if (scale == 4 && viewport.width == 1179)
                    assert(!TextureMatches(w, h, 1, 3, grid.width, grid.height, 1, 3));
            }
        }
        assert(NeedsSpatial(Spatial | FXAA, w, h, 1920, 1152));
        assert(NeedsSpatial(Spatial, w, h, 1179, 707) == (scale <= 2));
        assert(!NeedsSpatial(FXAA, w, h, 2560, 1536));
        assert(!NeedsSpatial(Spatial, w, h, w, h));
        assert(!NeedsSpatial(Spatial, w, h, 8192, 8192));
        config->Fail("fixture");
        assert(!SpatialUpscaleInputScale() && SpatialUpscaleStatus() == -1);
    }
    Claw::ConfigureSpatialUpscale(3);
    const auto old = Claw::GetSpatialUpscaleConfig();
    assert(Claw::SpatialUpscaleInputScale() == 2 && Claw::SpatialUpscaleStatus() == 2);
    old->encoded.store(true);
    assert(Claw::SpatialUpscaleStatus() == 1);
    old->Fail("fixture allocation failure");
    old->Fail("later failure must not hide the first cause");
    assert(Claw::SpatialUpscaleFailureReason() == "fixture allocation failure");
    assert(Claw::SpatialUpscaleInputScale() == 0 && Claw::SpatialUpscaleStatus() == -1);
    Claw::ConfigureSpatialUpscale(2);
    old->failed.store(true); // A delayed old command must not affect the replacement.
    assert(Claw::SpatialUpscaleInputScale() == 2 && Claw::SpatialUpscaleStatus() == 2);
    Claw::ConfigureSpatialUpscale(0);
    assert(Claw::SpatialUpscaleStatus() == 0);
    Claw::ConfigureSpatialUpscale(8);
    assert(!Claw::GetSpatialUpscaleConfig());
    constexpr auto top = Claw::SpatialExtent::For2x(800, 480, 1600, 960);
    constexpr auto bottom = Claw::SpatialExtent::For2x(640, 480, 1280, 960);
    static_assert(top && bottom && top.padded_width == 1024 && bottom.padded_width == 1024 &&
                  top.padded_height == 512 && bottom.padded_height == 512);
    static_assert(!Claw::SpatialExtent::For2x(1200, 720, 1600, 960));
    static_assert(!Claw::SpatialExtent::For2x(0, 480, 1600, 960));
    std::cout << "PASS: midpoint cadence, one-second telemetry, viewport matrix, MetalFX configuration, failure fallback, and session callback isolation\n";
}
