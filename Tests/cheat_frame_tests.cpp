// test_cheat_frame.py appends the production CheatEngine and GPU VBlank methods to this file.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <mutex>
#include <shared_mutex>
#include <string>
#include <vector>

#include "common/common_types.h"

#define CHECK(condition)                                                                           \
    do {                                                                                           \
        if (!(condition)) {                                                                        \
            std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #condition);                      \
            std::exit(1);                                                                          \
        }                                                                                          \
    } while (0)

inline std::string g_order;

namespace Cheats {
class CheatEngine;
}

namespace Core {
struct TimingEventType {
    s64 due{-1};
};

struct Timing {
    s64 now{};
    void ScheduleEvent(s64 cycles, TimingEventType* event) {
        event->due = now + cycles;
    }
};

class System {
public:
    Timing timing;
    Cheats::CheatEngine* cheats{};
    Timing& CoreTiming() {
        return timing;
    }
    Cheats::CheatEngine& CheatEngine() {
        return *cheats;
    }
};
} // namespace Core

namespace Cheats {
constexpr u64 run_interval_ticks = CLAW_CHEAT_EVENT_TICKS;

struct CheatBase {
    bool enabled{true};
    mutable int runs{};
    mutable u32 process{};
    bool IsEnabled() const {
        return enabled;
    }
    void Execute(Core::System&, u32 process_id) const {
        ++runs;
        process = process_id;
        g_order += 'C';
    }
};

class CheatEngine {
public:
    explicit CheatEngine(Core::System& system_) : system{system_} {}
    void ApplyFrame();
    bool HasActiveCheats() const;
    void RunCallback(std::uintptr_t user_data, s64 cycles_late);

    Core::System& system;
    Core::TimingEventType event_storage;
    Core::TimingEventType* event{&event_storage};
    u32 process_id{42};
    std::vector<std::shared_ptr<CheatBase>> cheats_list;
    mutable std::shared_mutex cheats_list_mutex;
};
} // namespace Cheats

namespace Service::GSP {
enum class InterruptId { PDC0, PDC1 };
}

namespace VideoCore {
constexpr u64 FRAME_TICKS = CLAW_FRAME_TICKS;

struct Renderer {
    void SwapBuffers() {
        g_order += 'S';
    }
};

class GPU {
public:
    struct Impl {
        Core::System& system;
        Core::Timing& timing;
        std::unique_ptr<Renderer> renderer = std::make_unique<Renderer>();
        Core::TimingEventType event_storage{};
        Core::TimingEventType* vblank_event{&event_storage};
        void signal_interrupt(Service::GSP::InterruptId, u64) {
            g_order += 'I';
        }
    };
    explicit GPU(Core::System& system) : impl{new Impl{system, system.timing}} {
        impl->timing.ScheduleEvent(FRAME_TICKS, impl->vblank_event);
    }
    void VBlankCallback(std::uintptr_t user_data, s64 cycles_late);
    std::unique_ptr<Impl> impl;
};
} // namespace VideoCore

namespace {
constexpr s64 kSlice = 268111856 / 234;

struct Console {
    Core::System system;
    Cheats::CheatEngine cheats{system};
    std::unique_ptr<VideoCore::GPU> gpu;
    int slices{};
    int cheat_events{};

    Console() {
        system.cheats = &cheats;
        gpu = std::make_unique<VideoCore::GPU>(system);
        system.timing.ScheduleEvent(Cheats::run_interval_ticks, cheats.event);
    }

    // One scheduler slice: advance emulated time, then run the events that are due.
    void RunLoop() {
        ++slices;
        auto& timing = system.timing;
        timing.now += kSlice;
        auto* const vblank = gpu->impl->vblank_event;
        while (vblank->due <= timing.now) {
            gpu->VBlankCallback(0, timing.now - vblank->due);
        }
        while (cheats.event->due <= timing.now) {
            ++cheat_events;
            cheats.RunCallback(0, timing.now - cheats.event->due);
        }
    }
};

void Run() {
    Console console;
    auto on = std::make_shared<Cheats::CheatBase>();
    auto off = std::make_shared<Cheats::CheatBase>();
    off->enabled = false;
    console.cheats.cheats_list = {on, nullptr, off};
    CHECK(console.cheats.HasActiveCheats());

    // 60 emulated frames take about 234 slices.
    while (console.system.timing.now < static_cast<s64>(60 * VideoCore::FRAME_TICKS)) {
        console.RunLoop();
    }
    CHECK(console.slices > 200);
    CHECK(on->runs == 60 && on->process == 42);
    CHECK(off->runs == 0);
    // The old timing event still repeats for save-state compatibility but applies nothing.
    CHECK(console.cheat_events >= 5);
    // Each frame applies cheats, then wakes the game, then presents.
    CHECK(g_order.size() == 60 * 4);
    for (std::size_t i = 0; i < g_order.size(); i += 4) {
        CHECK(g_order.compare(i, 4, "CIIS") == 0);
    }

    // Paused: the worker does not call RunLoop, so nothing advances and no cheat runs.
    CHECK(on->runs == 60);

    // Switching a cheat off or on takes effect at the next frame.
    on->enabled = false;
    CHECK(!console.cheats.HasActiveCheats());
    for (int i = 0; i < 40; ++i) {
        console.RunLoop();
    }
    CHECK(on->runs == 60);
    on->enabled = true;
    for (int i = 0; i < 4; ++i) {
        console.RunLoop();
    }
    CHECK(on->runs == 61 || on->runs == 62);

    // Reset without cheats: an empty list is fine from the first frame.
    Console restarted;
    CHECK(!restarted.cheats.HasActiveCheats());
    g_order.clear();
    for (int i = 0; i < 40; ++i) {
        restarted.RunLoop();
    }
    CHECK(g_order.find('C') == std::string::npos && !g_order.empty());
    std::puts("PASS: cheats run once per emulated frame, before the game wakes, and never when off");
}
} // namespace

int main() {
    Run();
}
