#!/usr/bin/env python3
"""Check the contracts between Swift, Vulkan, Metal and the offline library."""
from pathlib import Path
import plistlib

root = Path(__file__).resolve().parents[1]
def read(path):
    return (root / path).read_text(encoding="utf8")

display = read("Native/MetalPresentation.mm")
shader = read("App/ThreeDSDisplay.metal")
settings = read("App/ClawSettings.swift")
screen = read("App/GameScreen.swift")
for source in (screen, settings, read("App/ThreeDSDisplay.swift")):
    assert "Frame Gen \u03b2" not in source and "FG \u03b2" not in source
# On a second launch, the previous core can still report ready during audio setup.
poll = screen.split("restorePollTimer = Timer.scheduledTimer", 1)[1].split("self.hideRestoreCurtain()", 1)[0]
assert "self.loaded" in poll.split("else { return }", 1)[0], "Gate restore polling on the current launch"
assert poll.index("self.pollStateRequest()") < poll.index("self.engine.restoreDisplayReady()")
core = read("Native/ClawCore.mm")
assert core.index("controls.process(system, paused)") < core.index("controls.prepareForRun(system)") < core.index("system.RunLoop()")
assert "LoadDefaultDiskResources" not in core[:core.index("controls.process(system, paused)")]
cache = read("ThirdParty/Cytrus/video_core/renderer_vulkan/vk_shader_disk_cache.cpp")
pipeline = read("ThirdParty/Cytrus/video_core/renderer_vulkan/vk_graphics_pipeline.cpp")
assert "DeferUntilFirstBind()" in cache and "wait_built || deferred_from_disk" in pipeline
assert "pipeline->WaitDone()" in read("ThirdParty/Cytrus/video_core/renderer_vulkan/vk_pipeline_cache.cpp")
interop = read("Native/MetalFXScaler.mm")
vk = read("ThirdParty/Cytrus/video_core/renderer_vulkan/vk_present_window.cpp")
assert plistlib.loads((root / "App/Info.plist").read_bytes())["CADisableMinimumFrameDurationOnPhone"]
assert "#available(iOS 26.0, *)" in settings and "Claw3DSFrameGenerationSupported()" in settings
assert "if (@available(iOS 26.0, *))" in display
assert "[MTLFXFrameInterpolatorDescriptor supportsDevice:device]" in display
assert "!SupportsInterpolation(device)" in display and "if (!fx) return;" in display
for name in ["clawColor", "clawFlow"]:
    assert f"kernel void {name}(" in shader and f'compile(@"{name}")' in display, name
for slot, fmt, usage in [("motion", "RG16Float", "ShaderWrite"), ("depth", "Depth32Float", "RenderTarget")]:
    assert f"desc.{slot}TextureFormat = MTLPixelFormat{fmt}" in display, slot
    assert f"fx.{slot}TextureUsage | MTLTextureUsage{usage}" in display, slot
    assert f"fx.{slot}Texture = {slot}" in display, slot
for token in ["fx.colorTextureUsage", "fx.outputTextureUsage", "fx.prevColorTexture",
              "fx.shouldResetHistory = candidate.ResetHistory()", "SceneTransition(", "history.Plan(", "TextureMatches(",
              "MTLStorageModePrivate", "MTLHazardTrackingModeTracked"]:
    assert token in display, token
assert display.index("Color(command, slot.image") < display.index("scaler.colorTexture = image")
assert "waitUntilCompleted" not in display and "dispatch_sync(" not in display
assert "nativeScale" in screen and "displayLink(withTarget:" in screen
assert "top.runEffects(false)" in screen and "Claw3DSAppliedThermalState() < 2" in screen
assert interop.index("display->Capture(") < interop.index("[snapshot encodeSignalEvent:")
assert "frame->upscaled && frame->metalfx->OutputImage()" in vk
assert "resolution_factor.SetValue(4)" not in vk
assert "CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)" in screen
run = screen.split("func runEffects(", 1)[1].split("@objc private func displayTick", 1)[0]
assert run.index("link = clock") < run.index("updateDisplayPacing(") < run.index("clock.add(")
# Refresh pacing must never use the count of a second that a reset cut short.
pacing = screen.split("func updateDisplayPacing(", 1)[1].split("func installEffects(", 1)[0]
assert "gameFPS > 0 && (gameFPS > 45 || CACurrentMediaTime() - linkStarted >= 1)" in pacing
assert "gameFPS: stats.pacing," in screen and "gameFPS: stats.game," not in screen
assert "observedGameFPS == 0 || observedGameFPS > 45" in read("App/ThreeDSDisplay.swift")
assert "double(sample.pacing)" in core and "since.store(" not in core and "since.store(" not in display
assert 'forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone"' in screen
# A game the system paused must always show a way to resume, whatever the skin.
interrupt = screen.split("private func interruptPlayback()", 1)[1].split("private func", 1)[0]
assert interrupt.index("interrupted = true") < interrupt.index("setPaused(true)")
assert "if !value { interrupted = false }" in screen
notice = screen.split("private func layoutPauseNotice(", 1)[1].split("private func", 1)[0]
assert "!interrupted || !paused" in notice and "hud" not in notice
assert "layoutPauseNotice(safe: displaySafe)" in screen and "action: #selector(resumeFromNotice)" in screen
interpolate = display.split("void Interpolate(", 1)[1].split("bool Present(", 1)[0]
assert "owner->pacer.Publish(plan.insert)" in interpolate
assert interpolate.index("[analysis commit]") < interpolate.index("[command commit]")
assert "dispatch_group_notify(finished, worker" in interpolate
assert "dispatch_async(delivery, submit)" in display and "paced ? outputQueue : queue" in display
assert "afterMinimumDuration:duration" in display and "paced ? 1.0 / 120.0" in display
assert display.index("owner->pacer.Tick()") < display.index("const int i = owner->latest.exchange")
# Keep the native counters and their C bridge, independent of release UI.
assert "midpointStats" in read("Native/ClawCore.h") and "count(events.generated)" in core
assert "utilities.graphics = ThreeDSDisplay.pauseSubtitle(" in screen
# The other systems never report a resolution, so their text is set at launch.
launch = screen.split("init(game: Game, resolution: Int", 1)[1].split("required init?(coder:", 1)[0]
assert 'if game.platform != .threeDS {\n            utilities.graphics = "' in launch
assert "utilities.graphics.isEmpty" not in screen
for token in ("stats.midpointStats", "stats.spatialStatus", "top.refreshDiagnostics"):
    assert token not in screen, token
for counter in ("emitted", "skip_overwritten", "skip_gap", "skip_drawable", "skip_budget"):
    assert counter in core
assert "done.GPUStartTime" in interpolate and "done.GPUEndTime" in interpolate
assert "budget.GPU(cost)" in interpolate and "CACurrentMediaTime()" not in interpolate
assert "DisplayNow() >= retryAt.load()" in display
resize = screen.split("private func resizeEffects()", 1)[1].split("func runEffects(", 1)[0]
assert "Claw3DSResetDisplay()" not in resize
assert resize.index("lastTargetRefresh = nil") < resize.index("updateDisplayPacing(")
assert display.index("!capture.Needed(") < display.index("[copy copyFromTexture:image toTexture:slot.image]")
assert "shaderPressure.Observe(" in display and "recovery.Cooldown()" in display
assert "Claw3DSConsumeRefreshRequest()" in screen and "isLowPowerModeEnabled" in screen
assert "displayTelemetry.refreshRequested.store(true)" in display
assert "recovery.Midpoint(" in display and "recovery.Reduce(" in display
assert "if (enable && high && !outputQueue)" in display
# The low-rate path uses one serial queue, three available drawables and
# no guest-age veto. Only the high-rate path publishes to the overlap pacer.
assert "maximumDrawableCount" not in display
assert "LowRateDelivery" not in display and "DeliverLow(" not in display
assert "owner->history.cadence.Schedule(time, effectivePeriod)" in interpolate
assert "owner->Present(layer, token, plan, nil, -1)" in interpolate
assert "owner->history.cadence.Ready(time, effectivePeriod)" in display
assert "owner->Present(layer, token, {}, nil, -1)" in display
submit = display.split("void Submit(", 1)[1].split("[command commit]", 1)[0]
assert "displayTelemetry.game" not in submit and "sourceTime" not in submit
assert "if (shown.presentedTime <= 0)" in submit and "stream.Record(when)" in submit
assert "1.0 / 60.0" in display.split("const double duration = paced", 1)[1].split(";", 1)[0]
renderer = read("ThirdParty/Cytrus/video_core/renderer_vulkan/renderer_vulkan.cpp")
assert "displayTelemetry.game.AdvanceLCD()" in renderer and "slot.source.lcd" in display
assert "LowRateActive(" not in vk and "LowRateActive(" in renderer
assert "!main_frame && !secondary_frame" in renderer and "retryCapture" not in renderer
assert "Storage::Owned(" in read("Native/ShaderCache/MetalArchive.hpp")
assert "ShaderCacheSettings(enabled: $predictiveShaderCachingEnabled)" in settings
rows = read("App/ConsoleComponents.swift").split("struct ShaderCacheSettings:", 1)[1].split("struct ClawSettingsRow", 1)[0]
assert rows.index("Predictive Shader Caching") < rows.index("Clear Shader Cache")
assert ".tint(accent)" in rows and ".orange" not in rows and "role: .destructive" in rows
assert "Claw3DSSetPredictiveShaderCaching" in rows and "Claw3DSClearShaderCache()" in rows
assert "control.Acquire(file_epoch)" in cache and "control.Allowed(cache_epoch)" in cache
assert "control.Acquire(epoch)" in pipeline and "control.Acquire(driver_epoch)" in read("ThirdParty/Cytrus/video_core/renderer_vulkan/vk_pipeline_cache.cpp")
assert "displayTelemetry.BeginSession()" in core
upscale = vk.split("void PresentWindow::PrepareUpscale(", 1)[1].split("}", 1)[0]
assert upscale.index("NeedsEncode()") < upscale.index("scheduler.WaitWorker()") < upscale.index("->Encode(")
assert "addPresentedHandler:" in display and "shown.presentedTime <= 0" in display
assert "synthetic ? displayTelemetry.generated : displayTelemetry.real" in display
assert "displayTelemetry.game.Latest()" in display
assert "slot.frame != lastFrame + 1" not in display
assert display.index("!history.Accept(") < display.index("previous = current;")
assert "if (plan.insert) owner->gpuSeconds.store(cost)" in interpolate
assert "history gap %.0fms" in display and "last gap %.0fms" in display
gpu = read("ThirdParty/Cytrus/video_core/gpu.cpp")
swap = gpu.split("void GPU::SetBufferSwap(", 1)[1].split("void GPU::SetColorFill", 1)[0]
assert "EndGameFrame()" in swap.split("if (screen_id == 0) {", 1)[1].split("}", 1)[0]
assert "displayTelemetry.game.Record" in read("ThirdParty/Cytrus/core/perf_stats.cpp")
assert "!bottom_only && !swapchain.NeedsRecreation()" in vk
assert "controls.speedMultiplier.load() == 1" in read("Native/ClawCore.mm")
assert "fx.motionVectorScaleX = fx.motionVectorScaleY = 1.0f" in display
assert "fx.prevColorTexture = candidate.ResetHistory() ? current : previous" in display
assert "desc.inputWidth = desc.outputWidth = workSize.width" in display
assert "desc.inputHeight = desc.outputHeight = workSize.height" in display
for name in ("current", "previous", "motion", "depth", "generated"):
    assert f"{name} = Texture(device, workSize," in display
assert "maximumDrawableCount = 3" in screen and "inFlight.load() >= 3" in display
assert display.index("if (owner->pending.load())") < display.index("const int i = owner->latest.exchange")
assert shader.index("atomic_fetch_add_explicit") > shader.index("int2 candidate")
# Metal needs the grid position and the threadgroup size to have the same dimension.
assert "uint2 block [[thread_position_in_grid]]" in shader and "uint2 group_size [[threads_per_threadgroup]]" in shader
assert "[[max_total_threads_per_threadgroup(64)]]" in shader and "threadgroup uint3 partial[64]" in shader
assert "uint2 local [[thread_position_in_threadgroup]]" in shader
# Neighbors outside the threadgroup or the image hold no vector.
assert "at.x < 0 || at.y < 0 || at.x > last.x || at.y > last.y" in shader
# Scene cuts, warmup and pacing read these sums. They must not see the smoothing.
assert shader.index("partial[thread_index] = sums;") < shader.index("medianVector(near, chosen)")
assert "os_log_info(" not in display
assert "QOS_CLASS_USER_INTERACTIVE" in display
assert "FrameGenWarmup" in display and "PhaseLockMonitor" in display
assert "Claw3DSConsumePhaseResyncRequest()" in screen and "Claw3DSConsumePhaseResyncRequest" in read("Native/ClawCore.h")
assert "!displayTelemetry.LowRateActive(now)" in display
assert "resumeEffectsIfNeeded()" in screen
print("PASS: 3DS shader bindings, capability guards, display pacing and Vulkan fallback")
