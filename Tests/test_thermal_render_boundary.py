#!/usr/bin/env python3
"""Compile the production frame-selection/recreation prefix with GPU mocks.

Checks decisions and synchronization call order, not Metal completion behavior.
"""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'ThirdParty/Cytrus/video_core/renderer_vulkan/renderer_vulkan.cpp').read_text()
start = source.index('Frame* RendererVulkan::PrepareWindowFrame(')
end = source.index('        clear_color.float32[0]', start)
implementation = source[start:end] + '        return frame;\n    }\n    return nullptr;\n}\n'
start = source.index('    const bool critical_heat', source.index('void RendererVulkan::SwapBuffers()'))
end = source.index('\n#endif', start)
throttle = source[start:end].replace('Claw::FastForwardPresentation::Clock::now()', 'now')
implementation += (
    'void RendererVulkan::CheckThrottle(Claw::FastForwardPresentation::Clock::time_point now) {\n'
    + throttle + '\n}\n'
)
setup = r'''
#include "MobilePresentation.hpp"
#include "MobileThermal.hpp"
#include "SpatialUpscaleConfig.hpp"
#include "RestorePresentation.hpp"
#include <cassert>
#include <string>
#define CLAW_ENABLE_METALFX 1
namespace Layout {
struct FramebufferLayout { unsigned width, height; bool bottom_screen_enabled; };
FramebufferLayout SingleFrameLayout(unsigned w, unsigned h, bool b, bool) { return {w,h,b}; }
}
namespace Settings { struct Setting { bool value{}; bool GetValue() { return value; } };
enum class LayoutOption { Single, SeparateWindows };
template <typename T> struct Value { T value{}; T GetValue() const { return value; } };
struct Values {
    Setting use_skip_duplicate_frames;
    Value<double> frame_limit;
    Value<LayoutOption> layout_option;
} values; }
namespace Core { struct PerfStats { static inline bool game_frames_updated = true; }; }
std::string trace;
struct Frame { unsigned width{}, height{}; bool thermal_limited{}; };
struct PresentWindow {
    Frame frame;
    bool needs_presentation_retry = false;
    bool NeedsPresentationRetry() const { return needs_presentation_retry; }
    Layout::FramebufferLayout RenderLayout(Layout::FramebufferLayout out) { return out; }
    Frame* GetRenderFrame() { return &frame; }
    void WaitPresent() { trace += 'W'; }
    void RecreateFrame(Frame* target, unsigned w, unsigned h) {
        trace += 'R'; target->width=w; target->height=h;
        target->thermal_limited=Claw::MobileThermallyLimited();
    }
};
struct RendererVulkan {
    struct Scheduler { void Finish() { trace += 'F'; } void Flush() {} } scheduler;
    struct RenderpassCache { void EndRendering() {} } renderpass_cache;
    struct PerfStats { void EndSwap() {} } perf_stats;
    struct System { PerfStats* perf_stats; } system{&perf_stats};
    struct Rasterizer { void TickFrame() {} } rasterizer;
    Claw::FastForwardPresentation fast_forward_present;
    PresentWindow main_present_window{};
    PresentWindow* secondary_present_window_ptr = nullptr;
    unsigned skipped_swaps = 0;
    bool IsScreenshotPending() const { return false; }
    void EndFrame() { ++skipped_swaps; }
    void CheckThrottle(Claw::FastForwardPresentation::Clock::time_point);
    bool frame_source_changed{};
    Frame* PrepareWindowFrame(PresentWindow&, const Layout::FramebufferLayout&, bool);
};
'''
checks = r'''
int main() {
    using namespace Claw;
    ResetMobileThermal();
    RendererVulkan renderer; PresentWindow window{{400,240,false}};
    Layout::FramebufferLayout out{400,240,false};
    // A changed internal scale recreates each target once after both waits.
    for (unsigned factor : {1u, 2u, 3u, 4u, 2u, 1u}) {
        const bool changed = window.frame.width != 400 * factor;
        mobile_base_presentation_scale.store(factor);
        out = {400 * factor, 240 * factor, false};
        trace.clear();
        renderer.PrepareWindowFrame(window,out,false);
        renderer.PrepareWindowFrame(window,out,false);
        assert(trace == (changed ? "WFR" : "") && window.frame.width == out.width &&
               window.frame.height == out.height);
    }
    ConfigureSpatialUpscale(2);
    mobile_base_presentation_scale.store(4);
    window.frame={1600,960,false}; out={1600,960,false};
    trace.clear();
    renderer.PrepareWindowFrame(window,out,false); assert(trace.empty());
    mobile_applied_thermal_state.store(2);
    renderer.PrepareWindowFrame(window,out,false);
    assert(trace=="WFR" && window.frame.width==800 && window.frame.thermal_limited);
    mobile_applied_thermal_state.store(0);
    renderer.PrepareWindowFrame(window,out,false);
    // Recovery must restore the selected internal resolution.
    assert(trace=="WFRWFR" && window.frame.width==1600 && !window.frame.thermal_limited);
    trace.clear(); mobile_applied_thermal_state.store(3);
    renderer.PrepareWindowFrame(window,out,false);
    assert(trace=="WFR" && window.frame.width==400 && window.frame.height==240);
    renderer.PrepareWindowFrame(window,out,false); assert(trace=="WFR");
    PresentWindow bottom{{640,480,false}}; out={1280,960,true};
    renderer.PrepareWindowFrame(bottom,out,false);
    assert(bottom.frame.width==320 && bottom.frame.height==240);
    // Even an unchanged extent must drop or reattach the Metal capture.
    mobile_base_presentation_scale.store(1); out={400,240,false};
    trace.clear(); ResetMobileThermal();
    renderer.PrepareWindowFrame(window,out,false);
    assert(trace=="WFR" && !window.frame.thermal_limited);
    ConfigureSpatialUpscale(0); mobile_base_presentation_scale.store(2);
    mobile_applied_thermal_state.store(2); window.frame={800,480,false}; out={800,480,false};
    renderer.PrepareWindowFrame(window,out,false);
    assert(window.frame.width==400 && window.frame.height==240);
    ResetMobileThermal(); renderer.PrepareWindowFrame(window,out,false);
    assert(window.frame.width==800 && !window.frame.thermal_limited);
    Settings::values.use_skip_duplicate_frames.value = true;
    Core::PerfStats::game_frames_updated = false;
    assert(renderer.PrepareWindowFrame(window,out,false) == nullptr);
    renderer.frame_source_changed = true;
    assert(renderer.PrepareWindowFrame(window,out,false) == &window.frame);
    renderer.frame_source_changed = false;
    restore_presentation.Begin(); restore_presentation.Warmed();
    assert(renderer.PrepareWindowFrame(window,out,false) == &window.frame);
    for (int i=0; i<5; ++i) restore_presentation.Completed(restore_presentation.Generation());
    assert(renderer.PrepareWindowFrame(window,out,false) == nullptr);
    window.needs_presentation_retry = true;
    assert(renderer.PrepareWindowFrame(window,out,false) == &window.frame);
    window.needs_presentation_retry = false;
    assert(renderer.PrepareWindowFrame(window,out,false) == nullptr);

    using namespace std::chrono_literals;
    const auto now = FastForwardPresentation::Clock::time_point{};
    mobile_applied_thermal_state.store(3);
    renderer.CheckThrottle(now);        assert(renderer.skipped_swaps == 0);
    renderer.CheckThrottle(now + 10ms); assert(renderer.skipped_swaps == 1);
    renderer.main_present_window.needs_presentation_retry = true;
    renderer.CheckThrottle(now + 11ms); assert(renderer.skipped_swaps == 1);
    renderer.main_present_window.needs_presentation_retry = false;
    renderer.CheckThrottle(now + 12ms); assert(renderer.skipped_swaps == 2);
    bottom.needs_presentation_retry = true;
    renderer.secondary_present_window_ptr = &bottom;
    renderer.CheckThrottle(now + 13ms); assert(renderer.skipped_swaps == 3);
    Settings::values.layout_option.value = Settings::LayoutOption::SeparateWindows;
    renderer.CheckThrottle(now + 14ms); assert(renderer.skipped_swaps == 3);
    bottom.needs_presentation_retry = false;
    restore_presentation.Begin(); restore_presentation.Warmed();
    renderer.CheckThrottle(now + 15ms); assert(renderer.skipped_swaps == 3);
    for (int i=0; i<5; ++i) restore_presentation.Completed(restore_presentation.Generation());
    renderer.CheckThrottle(now + 16ms); assert(renderer.skipped_swaps == 4);
    renderer.CheckThrottle(now + 49ms); assert(renderer.skipped_swaps == 4);
}
'''
with tempfile.TemporaryDirectory(prefix='claw-thermal-boundary-') as temp:
    folder = Path(temp)
    (folder / 'test.cpp').write_text(setup + implementation + checks)
    command = shlex.split(os.environ.get('CXX', 'c++'))
    subprocess.run(command + ['-std=c++20', '-O2', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter',
                             '-I' + str(root / 'Native'), str(folder / 'test.cpp'),
                             str(root / 'Native/SpatialUpscaleConfig.cpp'), '-o', str(folder / 'test')], check=True)
    subprocess.run([str(folder / 'test')], check=True)
print('PASS: thermal frame recreation, 30 Hz retry/restore bypass and return to gating')
