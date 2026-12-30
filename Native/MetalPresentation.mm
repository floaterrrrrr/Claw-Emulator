// SPDX-License-Identifier: GPL-3.0-or-later
#include "MetalPresentation.hpp"
#include "ShaderCache/MetalArchive.hpp"
#include "ShaderCache/Control.hpp"
#include "ParallelLoader/Telemetry.hpp"
#include "MetalPipeline/FrameBudget.hpp"
#include "DisplayTelemetry.hpp"
#include "MetalFXSpatial.hpp"
#include "MobilePresentation.hpp"
#include "MobileThermal.hpp"
#include "ClawCore.h"
#import <QuartzCore/QuartzCore.h>
#include <array>
#include <atomic>
#include <algorithm>
#include <mutex>
#include <cstdio>
#include <cstring>

#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
#define CLAW_FRAME_INTERPOLATION 1
#else
#define CLAW_FRAME_INTERPOLATION 0
#endif

namespace {
std::atomic<bool> allow120HzFrameGen{false};

bool SupportsInterpolation(id<MTLDevice> device) {
#if CLAW_FRAME_INTERPOLATION
    if (@available(iOS 26.0, *))
        return device && [MTLFXFrameInterpolatorDescriptor supportsDevice:device];
#endif
    return false;
}
}

bool Claw3DSFrameGenerationSupported() {
    static const bool supported = SupportsInterpolation(MTLCreateSystemDefaultDevice());
    return supported;
}

namespace Claw {
namespace {
id<MTLTexture> Texture(id<MTLDevice> device, DisplaySize size, MTLPixelFormat format,
                       MTLTextureUsage usage) {
    auto d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
        width:size.width height:size.height mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.hazardTrackingMode = MTLHazardTrackingModeTracked;
    d.usage = usage;
    auto result = [device newTextureWithDescriptor:d];
    if (!result || !TextureMatches(result.width, result.height, result.pixelFormat, result.usage,
                                   size.width, size.height, format, usage)) return nil;
    return result;
}

DisplaySize Size(id<MTLTexture> texture) {
    return {static_cast<unsigned>(texture.width), static_cast<unsigned>(texture.height)};
}

dispatch_queue_t MakeInteractiveQueue(const char* label) {
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    return dispatch_queue_create(label, attr);
}

void Dispatch(id<MTLComputeCommandEncoder> encoder, DisplaySize size) {
    [encoder dispatchThreadgroups:MTLSizeMake((size.width + 7) / 8, (size.height + 7) / 8, 1)
            threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
}

struct Snapshot {
    std::atomic<bool> taken{false};
    id<MTLTexture> image = nil;
    TopScreenEvents::Stamp source{};
    uint64_t generation = 0;
};

struct CachedPipelines {
    id<MTLComputePipelineState> color = nil;
    id<MTLComputePipelineState> flow = nil;
};

struct SharedMetalContext {
    std::mutex mutex;
    id<MTLDevice> device = nil;
    id<MTLLibrary> library = nil;
    id<MTLComputePipelineState> color = nil;
    id<MTLComputePipelineState> flow = nil;

    // Disk I/O and driver work stay outside the live display lock. A game
    // that wins the startup race can use the ordinary on-demand path.
    void Warm(id<MTLDevice> target, bool needsFlow) {
        {
            std::lock_guard lock(mutex);
            if (device == target && color && (!needsFlow || flow)) return;
        }
        id<MTLLibrary> shaders = [target newDefaultLibrary];
        if (!shaders) return;
        Claw::ShaderCache::MetalArchive archive(target);
        auto compile = [&](NSString* name) -> id<MTLComputePipelineState> {
            id<MTLFunction> fn = [shaders newFunctionWithName:name];
            if (!fn) return nil;
            auto cached = archive.Compile(fn);
            return cached ?: [target newComputePipelineStateWithFunction:fn error:nullptr];
        };
        auto warmedColor = compile(@"clawColor");
        id<MTLComputePipelineState> warmedFlow = needsFlow ? compile(@"clawFlow") : nil;
        {
            std::lock_guard lock(mutex);
            if (device && device != target) return;
            device = target;
            if (!library) library = shaders;
            if (!color) color = warmedColor;
            if (!flow) flow = warmedFlow;
        }
        if (warmedColor && (!needsFlow || warmedFlow)) archive.Publish();
    }

    CachedPipelines Pipelines(id<MTLDevice> target, bool needsFlow) {
        if (!target) return {};
        std::lock_guard lock(mutex);
        if (device != target) {
            device = target;
            library = [target newDefaultLibrary];
            color = nil;
            flow = nil;
        }
        if (!library) return {};
        auto compile = [&](NSString* name) -> id<MTLComputePipelineState> {
            id<MTLFunction> fn = [library newFunctionWithName:name];
            return fn ? [target newComputePipelineStateWithFunction:fn error:nullptr] : nil;
        };
        if (!color) color = compile(@"clawColor");
        if (needsFlow && !flow) flow = compile(@"clawFlow");
        return {color, needsFlow ? flow : nil};
    }
};

SharedMetalContext& MetalContextCache() {
    static SharedMetalContext cache;
    return cache;
}

// The display worker owns history, the pair clock and scaler encoding.
// Delivery gets immutable command/texture references after GPU completion.
class Display final : public MetalPresentation, public std::enable_shared_from_this<Display> {
public:
    Display(id<MTLDevice> device_, int options_) : device(device_), options(options_) {}
    bool Initialize() {
        queue = [device newCommandQueue];
        queue.label = @"Claw top screen";
        if (!queue) return false;
        if (options & FrameGeneration) {
            outputQueue = [device newCommandQueue];
            outputQueue.label = @"Claw paced output";
        }
        const auto cached = MetalContextCache().Pipelines(device, (options & FrameGeneration) != 0);
        color = cached.color;
        flow = cached.flow;
        return color != nil;
    }

    bool NeedsCapture() const override {
        if (!enabled.load() || failed.load()) return false;
        const auto token = generation.load();
        if (accelerated.load() || bypassEpoch.load() == token)
            return (options & ~FrameGeneration) != 0;
        return !(options & FrameGeneration) || capture.Needed(token, displayTelemetry.game.Sequence());
    }

    bool Capture(id<MTLCommandBuffer> command, id<MTLTexture> image) override {
        const auto token = generation.load();
        if (!enabled.load() || failed.load() || image.device != device) return false;
        // A spatial-only viewport at or below native resolution uses the
        // Vulkan surface directly. Do not even submit a snapshot blit.
        const auto viewport = bounds.load();
        const int filters = (accelerated.load() || bypassEpoch.load() == token)
            ? options & ~FrameGeneration : options;
        if (!filters) return false;
        if (filters == Spatial && viewport &&
            !NeedsSpatial(options, image.width, image.height, viewport >> 32, uint32_t(viewport))) {
            spatialStatus.store(image.width >= (viewport >> 32) || image.height >= uint32_t(viewport)
                                    ? "native" : "fallback: size");
            return false;
        }
        // Only a new screen-0 swap advances interpolation. A lower-screen
        // redraw must not consume a blit, a slot, or a mailbox position.
        const auto stamp = displayTelemetry.game.Latest();
        const bool paired = filters & FrameGeneration;
        if (paired && !capture.Needed(token, stamp.sequence)) return false;
        for (int i = 0; i < static_cast<int>(slots.size()); ++i) {
            auto& slot = slots[i];
            if (slot.taken.exchange(true)) continue;
            if (Size(slot.image) != Size(image) || slot.image.pixelFormat != image.pixelFormat)
                slot.image = Texture(device, Size(image), image.pixelFormat, MTLTextureUsageShaderRead);
            if (!slot.image) { slot.taken.store(false); failed.store(true); return false; }
            id<MTLBlitCommandEncoder> copy = [command blitCommandEncoder];
            if (!copy) { slot.taken.store(false); failed.store(true); return false; }
            [copy copyFromTexture:image toTexture:slot.image];
            [copy endEncoding];
            if (paired) capture = {token, stamp.sequence};
            slot.source = stamp;
            slot.generation = token;
            auto owner = shared_from_this();
            [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
                if (done.status != MTLCommandBufferStatusCompleted || token != owner->generation.load()) {
                    owner->Release(i);
                    return;
                }
                // The mailbox owns only the newest completed image. Superseded
                // frames and saturated queues never block guest rendering.
                const auto source = owner->slots[i].source;
                // A late completion must never evict a newer snapshot.
                // Serialize publishers only, never the link or the 3DS thread.
                std::lock_guard lock(owner->publishMutex);
                if (token != owner->generation.load() ||
                    (paired && !owner->published.Needed(token, source.sequence))) {
                    owner->Release(i);
                    return;
                }
                if (paired) owner->published = {token, source.sequence};
                const int replaced = owner->latest.exchange(i);
#ifndef NDEBUG
                if (paired) {
                    const double now = DisplayNow();
                    displayTelemetry.captures.Record(now);
                    // Only count a distinct, unconsumed top swap, never a
                    // duplicate bottom redraw or a gap in upstream IDs.
                    if (replaced >= 0 && owner->slots[replaced].generation == token &&
                        owner->slots[replaced].source.sequence > owner->consumed.load() &&
                        owner->slots[replaced].source.sequence < source.sequence)
                        displayTelemetry.overwritten.Record(now);
                }
#endif
                owner->Release(replaced);
            }];
            return true;
        }
        if (paired) displayTelemetry.DebugRecord(displayTelemetry.saturated);
        return false;
    }

    bool Tick(CAMetalLayer* layer, double time, double period, bool normalSpeed) override {
        if (!layer || device != layer.device || period <= 0) return false;
        const double now = DisplayNow();
        const bool allow120 = FrameGeneration120HzEnabled() &&
            !Claw::mobile_external_presentation.load(std::memory_order_relaxed);
        const bool fastForward = !normalSpeed;
        if (accelerated.exchange(fastForward) != fastForward || requested120 != allow120) {
            requested120 = allow120;
            Reset(true);
        }
        const auto resets = externalResets.load(std::memory_order_relaxed);
        if (resets != seenResets) {
            seenResets = resets;
            phaseLock.Reset(true);
            lastPhaseCheck = now;
        }
        const bool pressured = shaderPressure.Observe(now,
            Perf::frames.shaderStalls.load(std::memory_order_relaxed));
        // Only re-probe 120 Hz after shader pressure clears for high-rate games;
        // a 30 FPS title must not whiplash back into 120 Hz on every shader burst.
        if (wasPressured && !pressured && allow120 && !displayTelemetry.LowRateActive(now))
            displayTelemetry.refreshRequested.store(true);
        wasPressured = pressured;
        // A transient allocation/command-buffer failure previously stopped
        // Tick forever. Retry only after the failing GPU work has drained.
        if (failed.load()) {
            if (!failureRetry) failureRetry = now + 5;
            if (now < failureRetry || pressured || !normalSpeed ||
                busy.load() || delivering.load()) return false;
            Reset(true);
            displayTelemetry.refreshRequested.store(true);
        }
        failureRetry = 0;
        if (bypassEpoch.load() == generation.load() && DisplayNow() >= retryAt.load() &&
            !pressured && normalSpeed && displayTelemetry.game.Sequence() != bypassSequence.load()) {
            // Capture may have stopped entirely while Vulkan was visible.
            // Retry from the link, not from a callback that may never run.
            ++displayTelemetry.retries;
            Reset(true);
            if (!displayTelemetry.LowRateActive(now))
                displayTelemetry.refreshRequested.store(true);
        }
        const auto token = generation.load();
        // During clustered shader stalls keep the 30→60 path, but let
        // 60 Hz games pass through without expensive midpoint work.
        const bool high = normalSpeed && !pressured && (options & FrameGeneration) &&
                          HighRefreshPair(allow120, period);
        const auto pixels = layer.drawableSize;
        bounds.store((uint64_t(pixels.width) << 32) | uint32_t(pixels.height));
        enabled.store(true);
        // A static title may not submit another frame for several seconds.
        // Keep the filtered image until a newer one arrives or the route resets.
        const bool visible = Visible();
        if (options & FrameGeneration) displayTelemetry.DebugRecord(displayTelemetry.ticks, now);
        // Self-healing phase lock: if steady source FPS yields degraded midpoints
        // for 2.5s+, trigger one rate-limited interpolator + CADisplayLink resync.
        if ((options & FrameGeneration) && now - lastPhaseCheck >= 0.5) {
            lastPhaseCheck = now;
            const bool monitoring = normalSpeed && !pressured && !failed.load() &&
                bypassEpoch.load() != token && visible &&
                !warming.load(std::memory_order_relaxed) &&
                now - displayTelemetry.since.load() >= 1.5;
            const auto sample = monitoring ? displayTelemetry.Read(now, true) : DisplayTelemetry::Sample{};
            if (phaseLock.Observe(now, monitoring, high, sample.game, sample.display, sample.generated)) {
                os_log_debug(OS_LOG_DEFAULT,
                             "Claw Frame Gen phase desync (%u -> %u, gen %u); triggering clean resync",
                             sample.game, sample.display, sample.generated);
                displayTelemetry.Reset();
                selfHealPending.store(true, std::memory_order_relaxed);
                ResetInternal(true, false);
                displayTelemetry.phaseResyncRequested.store(true);
                return false;
            }
        }
#ifndef NDEBUG
        if (bypassEpoch.load() == token && high) {
            // Direct Vulkan may no longer call Capture. Count guest swaps,
            // never the two link callbacks for one source frame.
            const auto sequence = displayTelemetry.game.Sequence();
            if (cooldownToken == token && sequence > cooldownSequence)
                displayTelemetry.Skipped(displayTelemetry.budget, sequence - cooldownSequence, now);
            cooldownToken = token;
            cooldownSequence = sequence;
        }
#endif
        // Never acquire another drawable while a previous delivery is live.
        // A late tick holds the reserved pair instead of draining the mailbox.
        if (busy.load() || delivering.load() || inFlight.load() >= 3) {
            if (high) displayTelemetry.DebugRecord(displayTelemetry.late, now);
            return visible;
        }
        if ((!pending.load() && latest.load() < 0) || busy.exchange(true)) return visible;
        auto owner = shared_from_this();
        dispatch_async(worker, ^{
            @autoreleasepool {
                if (token != owner->generation.load()) { owner->Finish(); return; }
                if (owner->pending.load() && owner->epoch != token) { owner->Finish(); return; }
                if (owner->stallEpoch.exchange(0) == token) {
                    if (owner->pacer.next == PairPacer::Output::Midpoint)
                        displayTelemetry.DebugRecord(displayTelemetry.drawable);
                    owner->BackOff(token, "stall", false);
                }
                if (owner->pending.load()) {
                    if (!owner->pacer.CanPrepare()) {
                        const auto output = owner->pacer.Tick();
                        bool midpoint = output == PairPacer::Output::Midpoint;
                        if (midpoint && !high) {
                            owner->pacer.Tick(); // Drain the pair with just its real image.
                            displayTelemetry.DebugRecord(displayTelemetry.budget);
                            midpoint = false;
                        }
                        owner->pending.store(midpoint);
                        if (!owner->Present(layer, token, {true, midpoint}, nil, -1, nil, true)) return;
                        // Tick N is reserved for the midpoint. On N+1 hand the
                        // real texture to delivery and prepare the next pair
                        // immediately, even if nextDrawable is still waiting.
                        if (midpoint || !high) { owner->Finish(); return; }
                    } else {
                        const double effectivePeriod = EffectiveInterpolationPeriod(period, high);
                        if (owner->bypassEpoch.load() != token &&
                            !owner->history.cadence.Ready(time, effectivePeriod)) { owner->Finish(); return; }
                        owner->pending.store(false);
                        owner->Present(layer, token, {}, nil, -1);
                        return;
                    }
                }
                const int i = owner->latest.exchange(-1);
                if (i < 0 || owner->slots[i].generation != token) {
                    owner->Release(i);
                    owner->Finish();
                    return;
                }
                if (owner->delivering.load()) {
                    // A change to 30 Hz must return to the legacy cadence
                    // without starting a second delivery on this same tick.
                    auto preview = owner->history;
                    const auto source = owner->slots[i].source;
                    // Overlap only a new analysis pass. A capped/native
                    // pass would write the in-flight real/scaled texture
                    // and could request a second drawable on the same tick.
                    if (!preview.Accept(source.sequence, source.time, source.lcd)) {
                        owner->Release(i);
                        owner->Finish();
                        return;
                    }
                    if (owner->bypassEpoch.load() == token ||
                        owner->warming.load(std::memory_order_relaxed) ||
                        (preview.cadence.average && IsLowFrameRateGame(preview.cadence.average)) ||
                        !preview.Plan(period, high).analyze) {
                        int empty = -1;
                        if (!owner->latest.compare_exchange_strong(empty, i)) owner->Release(i);
                        owner->Finish();
                        return;
                    }
                }
                owner->Prepare(i, layer, time, period, token, normalSpeed, allow120, high);
            }
        });
        return visible;
    }

    void Reset(bool hard = false) override {
        const bool fromSelfHeal = selfHealPending.exchange(false, std::memory_order_relaxed);
        ResetInternal(hard, !fromSelfHeal);
    }
    bool Visible() const override {
        const auto token = generation.load();
        // Expose Vulkan during a blocked acquisition without changing tier
        // or counting the same outstanding call once per display tick.
        if (acquiringEpoch.load() == token && CACurrentMediaTime() - acquireStart.load() > 1.0 / 60)
            return false;
        return !failed.load() && presentedEpoch.load() == token &&
               (bypassEpoch.load() != token || effects.load() != 0);
    }
    int ActiveEffects() const override {
        if (!Visible()) return 0;
        const bool live = displayTelemetry.generated.Count(DisplayNow(), displayTelemetry.since.load()) > 0;
        return effects.load() | (live && !accelerated.load() && bypassEpoch.load() != generation.load()
                                 ? FrameGeneration : 0);
    }
    const char* FrameStatus() const override {
        if (failed.load()) return "fallback: GPU";
        if (accelerated.load()) return "fast-forward";
        const auto token = generation.load();
        const bool bypass = bypassEpoch.load() == token;
        const char* status = bypass ? bypassReason.load() : frameStatus.load();
        if (!bypass && DisplayNow() < cutUntil.load() && std::strcmp(status, "waiting") == 0)
            return "scene-cut";
#ifdef NDEBUG
        return status;
#else
        const bool gap = std::strcmp(status, "history gap") == 0;
        if (!bypass && !gap && std::strcmp(status, "waiting") != 0) return status;
        const auto size = grid.load();
        if (!size) return status;
        // The C stats bridge returns a borrowed pointer consumed on this
        // thread. Never hand Swift a buffer the display worker can mutate.
        thread_local char text[128];
        const double ms = gpuSeconds.load() * 1000;
        const auto gapMs = lastGapMs.load();
        if (gap)
            std::snprintf(text, sizeof(text), "history gap %.0fms · %ux%u", gapMs, size >> 16, size & 65535u);
        else if (bypass && std::strcmp(status, "gpu") == 0)
            std::snprintf(text, sizeof(text), "gpu %.1fms · %ux%u", ms, size >> 16, size & 65535u);
        else if (ms > 0)
            std::snprintf(text, sizeof(text), "%s · %ux%u · midpoint GPU %.1fms", status, size >> 16, size & 65535u, ms);
        else
            std::snprintf(text, sizeof(text), "%s · %ux%u", status, size >> 16, size & 65535u);
        // A single gap can clear between HUD polls. Keep the last measurement
        // in Pause without reporting an ongoing fallback once pairs resume.
        if (!gap && gapMs > 0) {
            const auto used = std::strlen(text);
            std::snprintf(text + used, sizeof(text) - used, " · last gap %.0fms", gapMs);
        }
        return text;
#endif
    }
    const char* SpatialStatus() const override {
        return failed.load() ? "fallback: GPU" : spatialStatus.load();
    }

private:
    void ResetInternal(bool hard, bool external) {
        if (hard) hardReset.store(true, std::memory_order_relaxed);
        if (external) externalResets.fetch_add(1, std::memory_order_relaxed);
        enabled.store(false);
        warming.store((options & FrameGeneration) != 0, std::memory_order_relaxed);
        displayTelemetry.lowRateSource.store(0);
        failed.store(false);
        cutUntil.store(0);
#ifndef NDEBUG
        lastGapMs.store(0);
        grid.store(0);
#endif
        gpuSeconds.store(0);
        generation.fetch_add(1);
        presentedEpoch.store(0);
        effects.store(0);
        frameStatus.store("waiting");
        spatialStatus.store("waiting");
        Release(latest.exchange(-1));
        // Invalidate temporal history once. GPU jobs retain their resources
        // until completion. Hard resets tear down the MetalFX interpolator
        // and textures identically to a Frame Gen OFF -> ON cycle.
        auto owner = shared_from_this();
        dispatch_async(worker, ^{
            if (!owner->busy.exchange(true)) owner->Finish();
        });
    }

    // Only the serial display worker changes the tier or starts a cooldown.
    void BackOff(uint64_t token, const char* reason, bool trySmaller) {
        if (token != generation.load() || bypassEpoch.load() == token) return;
        history = {};
        warmup.Arm(FrameGenWarmup::StartupFrames);
        warming.store((options & FrameGeneration) != 0, std::memory_order_relaxed);
        displayTelemetry.lowRateSource.store(0);
        pacer = {};
        pending.store(false);
        cutUntil.store(0);
        const bool reduce = trySmaller && recovery.Reduce(sourceSize, targetSize, workSize);
        os_log_debug(OS_LOG_DEFAULT, "Claw 120 Hz %ux%u %{public}s GPU %.3f ms, %{public}s",
                     workSize.width, workSize.height, reason, gpuSeconds.load() * 1000,
                     reduce ? "reduce grid" : "native cooldown");
        if (reduce) {
            // Rebuild on the next real image, after the current job completes.
            sourceSize = {};
            return;
        }
        bypassReason.store(reason);
        const double now = DisplayNow();
        retryAt.store(now + recovery.Cooldown());
        bypassSequence.store(displayTelemetry.game.Sequence());
        bypassEpoch.store(token);
        auto visible = token;
        presentedEpoch.compare_exchange_strong(visible, 0);
    }
    void Release(int index) {
        if (index >= 0) slots[index].taken.store(false);
    }
    void Finish() {
        if (epoch != generation.load() || failed.load()) {
            pending.store(false);
            pacer = {};
            spareReal = nil;
            const bool forceRebuild = hardReset.exchange(false, std::memory_order_relaxed);
            const bool keepGrid = !forceRebuild && !failed.load() && !MobileThermallyLimited() &&
                mobile_requested_thermal_state.load() < 2 && interpolator &&
                workSize.width <= 800 && workSize.height <= 480;
            scaled = realColor = syntheticInput = nil;
            scaler = nil;
            if (!keepGrid) {
                previous = current = generated = motion = depth = nil;
                depthClearPass = nil;
                interpolator = nil;
                sad = nil;
            }
            sourceSize = targetSize = {};
            history = {};
            warmup.Arm(FrameGenWarmup::StartupFrames);
            warming.store((options & FrameGeneration) != 0, std::memory_order_relaxed);
            effects.store(0);
            presentedEpoch.store(0);
            for (auto& slot : slots) {
                if (!slot.taken.exchange(true)) {
                    slot.image = nil;
                    slot.taken.store(false);
                }
            }
        }
        busy.store(false);
    }
    void Fail() {
        failed.store(true);
        Finish();
    }
    void SetupInterpolation() {
        interpolator = nil;
        motion = depth = generated = nil;
        depthClearPass = nil;
        sad = nil;
#if CLAW_FRAME_INTERPOLATION
        if (@available(iOS 26.0, *)) {
            if (!generate) return;
            frameStatus.store(!flow ? "shader" : "unsupported");
            if (!flow || !SupportsInterpolation(device)) return;
            auto desc = [MTLFXFrameInterpolatorDescriptor new];
            desc.inputWidth = desc.outputWidth = workSize.width;
            desc.inputHeight = desc.outputHeight = workSize.height;
            desc.colorTextureFormat = desc.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
            desc.motionTextureFormat = MTLPixelFormatRG16Float;
            desc.depthTextureFormat = MTLPixelFormatDepth32Float;
            ++displayTelemetry.initializations;
            id<MTLFXFrameInterpolator> fx = [desc newFrameInterpolatorWithDevice:device];
            os_log_debug(OS_LOG_DEFAULT, "Claw MetalFX interpolator %ux%u init=%{public}s",
                         workSize.width, workSize.height, fx ? "ok" : "nil");
            frameStatus.store(fx ? "textures" : "init");
            if (!fx) return;
            motion = Texture(device, workSize, desc.motionTextureFormat,
                             fx.motionTextureUsage | MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
            depth = Texture(device, workSize, desc.depthTextureFormat,
                            fx.depthTextureUsage | MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
            MTLTextureUsage outputUsage = fx.outputTextureUsage | MTLTextureUsageShaderRead |
                                          MTLTextureUsageShaderWrite;
            if (scaler) outputUsage |= scaler.colorTextureUsage;
            generated = Texture(device, workSize, desc.outputTextureFormat, outputUsage);
            sad = [device newBufferWithLength:3 * sizeof(uint32_t) options:MTLResourceStorageModeShared];
            if (motion && depth && generated && sad) {
                // clawFlow writes current -> previous displacement in work pixels.
                fx.motionVectorScaleX = fx.motionVectorScaleY = 1.0f;
                fx.nearPlane = 0.1f;
                fx.farPlane = 100.0f;
                fx.fieldOfView = 60.0f;
                fx.aspectRatio = float(workSize.width) / float(workSize.height);
                fx.depthReversed = NO;
                fx.motionTexture = motion;
                fx.depthTexture = depth;
                fx.outputTexture = generated;
                depthClearPass = [MTLRenderPassDescriptor renderPassDescriptor];
                depthClearPass.depthAttachment.texture = depth;
                depthClearPass.depthAttachment.loadAction = MTLLoadActionClear;
                depthClearPass.depthAttachment.storeAction = MTLStoreActionStore;
                depthClearPass.depthAttachment.clearDepth = 0.5;
                interpolator = fx;
            } else {
                motion = depth = generated = nil;
                depthClearPass = nil;
                sad = nil;
            }
        }
#endif
    }

    bool Resize(DisplaySize source, DisplaySize target, bool enable, bool bounded) {
        const auto real = WorkingSize(source, target);
        const auto work = PresentationGrid(source, target, enable && bounded, recovery.tier);
        if (sourceSize == source && targetSize == target && generate == enable && workSize == work)
            return true;
        const bool spatial = NeedsSpatial(options, source.width, source.height, target.width, target.height);
        const bool reuse = interpolator && SameInterpolationGrid(workSize, work, enable, generate);
        // When only the output viewport moved, delivery already resamples
        // to the new drawable. No history reset or texture churn is needed.
        if (reuse && sourceSize == source && realSize == real && !spatial && !scaler) {
            targetSize = target;
            return true;
        }
        sourceSize = source;
        targetSize = target;
        generate = enable;
        realSize = real;
        workSize = work;
        budget = {};
        if (enable) {
#ifndef NDEBUG
            grid.store((work.width << 16) | work.height);
#endif
            gpuSeconds.store(0);
        }
        realColor = spareReal = syntheticInput = nil;
        if (!reuse) history = {};
        spatialStatus.store(source.width >= target.width || source.height >= target.height
                                ? "native" : "fallback: scaler");
        scaler = nil;
        scaled = nil;
        if (spatial) {
            scaler = MakeSpatialScaler(device, MTLPixelFormatBGRA8Unorm, source.width, source.height,
                                       target.width, target.height);
            if (scaler) {
                scaled = Texture(device, target, MTLPixelFormatBGRA8Unorm, scaler.outputTextureUsage);
                if (!scaled) scaler = nil;
                else spatialStatus.store("waiting");
            }
        }
        // A new spatial scaler can require additional input usage flags.
        // Preserve history only when all existing color surfaces qualify.
        const auto required = scaler ? scaler.colorTextureUsage : MTLTextureUsageUnknown;
        const bool keep = reuse && (current.usage & required) == required &&
            (previous.usage & required) == required && (generated.usage & required) == required;
        if (!keep) {
            history = {};
            previous = current = nil;
            SetupInterpolation();
        }
        if (!interpolator && !scaler && (workSize == targetSize || !(options & FXAA))) {
            return true;
        }
        MTLTextureUsage usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        if (scaler) usage |= scaler.colorTextureUsage;
#if CLAW_FRAME_INTERPOLATION
        if (@available(iOS 26.0, *)) {
            id<MTLFXFrameInterpolator> fx = interpolator;
            if (fx) usage |= fx.colorTextureUsage;
        }
#endif
        if (!keep) current = Texture(device, workSize, MTLPixelFormatBGRA8Unorm, usage);
        if (!keep && interpolator) {
            previous = Texture(device, workSize, MTLPixelFormatBGRA8Unorm, usage);
            if (!previous) interpolator = nil;
        }
        if (workSize != realSize) {
            realColor = Texture(device, realSize, MTLPixelFormatBGRA8Unorm, usage);
            if (!realColor) return false;
            if (scaler && interpolator) {
                syntheticInput = Texture(device, realSize, MTLPixelFormatBGRA8Unorm, usage);
                if (!syntheticInput) interpolator = nil;
            }
        }
#if CLAW_FRAME_INTERPOLATION
        if (@available(iOS 26.0, *)) {
            id<MTLFXFrameInterpolator> fx = interpolator;
            // Validate the actual allocated pair against the created instance.
            // realColor, scaled and the drawable are never MetalFX history.
            auto matches = [&](id<MTLTexture> t, MTLPixelFormat format, MTLTextureUsage required) {
                return t && TextureMatches(t.width, t.height, t.pixelFormat, t.usage,
                                           workSize.width, workSize.height, format, required);
            };
            if (fx && (!matches(current, fx.colorTextureFormat, fx.colorTextureUsage) ||
                       !matches(previous, fx.colorTextureFormat, fx.colorTextureUsage) ||
                       !matches(depth, fx.depthTextureFormat, fx.depthTextureUsage) ||
                       !matches(motion, fx.motionTextureFormat, fx.motionTextureUsage) ||
                       !matches(generated, fx.outputTextureFormat, fx.outputTextureUsage) ||
                       fx.inputWidth != workSize.width || fx.inputHeight != workSize.height ||
                       fx.outputWidth != workSize.width || fx.outputHeight != workSize.height)) {
                frameStatus.store("texture mismatch");
                interpolator = nil;
            }
        }
#endif
        return current != nil;
    }
    bool Color(id<MTLCommandBuffer> command, id<MTLTexture> src, id<MTLTexture> dst, uint32_t aa) {
        id<MTLComputeCommandEncoder> pass = [command computeCommandEncoder];
        if (!pass) return false;
        [pass setComputePipelineState:color];
        [pass setTexture:src atIndex:0];
        [pass setTexture:dst atIndex:1];
        [pass setBytes:&aa length:sizeof(aa) atIndex:0];
        Dispatch(pass, Size(dst));
        return true;
    }

    void Prepare(int index, CAMetalLayer* layer, double time, double period, uint64_t token,
                 bool normalSpeed, bool allow120, bool high) {
        if (epoch != token) {
            history = {};
            warmup.Arm(FrameGenWarmup::StartupFrames);
            warming.store((options & FrameGeneration) != 0, std::memory_order_relaxed);
            epoch = token;
            recovery.Interrupt();
            // Retain the reduced grid across a pause or a budget retry.
            // A fresh game creates a new Display at the full tier.
            sourceSize = {};
            budget = {};
        }
        const auto& slot = slots[index];
        const CGSize pixels = layer.drawableSize;
        const DisplaySize target{unsigned(pixels.width), unsigned(pixels.height)};
        if (!target.width || !target.height || target.width > 8192 || target.height > 8192) {
            Release(index);
            Finish();
            return;
        }
        const bool enable = normalSpeed && (options & FrameGeneration) && bypassEpoch.load() != token;
        // Retry transient launch allocation failures on the display worker.
        // Re-entering the same cooldown with a nil queue could never recover.
        if (enable && high && !outputQueue) {
            outputQueue = [device newCommandQueue];
            outputQueue.label = @"Claw paced output";
        }
        if (enable && !flow) flow = MetalContextCache().Pipelines(device, true).flow;
        // Bound even the first seed while iOS is negotiating the link.
        if (!Resize(Size(slot.image), target, enable, allow120)) { Release(index); Fail(); return; }
        if (enable && (!interpolator || (high && !outputQueue))) {
            displayTelemetry.DebugRecord(displayTelemetry.budget);
            BackOff(token, interpolator ? "output queue" : frameStatus.load(), false);
            interpolator = nil;
            if (delivering.load()) { Release(index); Finish(); return; }
        }
        if (!scaler && (!interpolator || !normalSpeed) && !(options & FXAA)) {
            // No useful effect at this size. Keep the direct Vulkan surface.
            Release(index);
            presentedEpoch.store(0);
            effects.store(0);
            Finish();
            return;
        }
        // Lower-screen redraws can resubmit an unchanged top image, even
        // after a long pause in guest swaps. Never rotate a duplicate/stale ID.
        if (interpolator && (slot.source.time <= displayTelemetry.since.load() ||
                             !history.Accept(slot.source.sequence, slot.source.time, slot.source.lcd))) {
            Release(index);
            Finish();
            return;
        }
        const double effectivePeriod = EffectiveInterpolationPeriod(period, high);
        const auto average = history.cadence.average;
        const bool ready = !interpolator || warmup.Observe(history.gap > 0, average, period, high);
        warming.store(interpolator && !ready, std::memory_order_relaxed);
        const auto plan = interpolator && ready ? history.Plan(period, high) : FramePlan{};
#ifndef NDEBUG
        consumed.store(slot.source.sequence);
#endif
        if (interpolator && allow120) {
            if (history.gap) displayTelemetry.DebugRecord(displayTelemetry.gap);
            else if (ready && !plan.analyze) displayTelemetry.DebugRecord(displayTelemetry.cadence);
        }
        // A 30 FPS game may run briefly on a 120 Hz link before the first
        // full FPS sample. Its 30→60 path has a different GPU budget.
        // Seeds also go through the clock, including a resize or a gap
        // discovered while the previous real is still being delivered.
        const bool probe = interpolator && high && (!average || !IsLowFrameRateGame(average));
        const bool low = (plan.analyze || (interpolator && !ready)) && average > 0 && IsLowFrameRateGame(average);
        displayTelemetry.lowRateSource.store(low ? slot.source.time : 0);
        if (highRate != probe) {
            budget = {};
            recovery.Interrupt();
            highRate = probe;
        }
        if (interpolator) {
            const char* reason = "waiting";
            if (history.gap) {
                gpuSeconds.store(0);
#ifndef NDEBUG
                lastGapMs.store(history.gap * 1000);
#endif
                reason = "history gap";
            } else if (!ready) {
                reason = "waiting";
            } else if (!plan.analyze) {
                reason = !high && !IsLowFrameRateGame(average)
                    ? (allow120 ? "refresh cap" : "native 60") : "cadence";
            }
            frameStatus.store(reason);
            if (plan.analyze) {
                // The previous real output may still be on the delivery GPU.
                // Its work-grid color becomes read-only history. At higher
                // resolutions rotate the separate full-quality color too.
                if (realColor && delivering.load()) {
                    if (!spareReal)
                        spareReal = Texture(device, realSize, realColor.pixelFormat, realColor.usage);
                    if (!spareReal) {
                        Release(index);
                        displayTelemetry.DebugRecord(displayTelemetry.budget);
                        BackOff(token, "output memory", false);
                        Finish();
                        return;
                    }
                    id<MTLTexture> priorReal = realColor;
                    realColor = spareReal;
                    spareReal = priorReal;
                }
                // current always holds the last encoded real color until
                // a distinct top image is ready to replace it.
                id<MTLTexture> prior = previous;
                previous = current;
                current = prior;
            }
        }
        if (!plan.analyze && !scaler && !(options & FXAA)) {
            presentedEpoch.store(0);
            effects.store(0);
            Release(index);
            Finish();
            return;
        }
        auto command = [queue commandBuffer];
        if (!command) { Release(index); Fail(); return; }
        // No history and no enlargement: fuse FXAA and resampling directly
        // into this tick's drawable without a second full-frame transfer.
        if (!plan.analyze && !scaler && (interpolator || workSize == targetSize)) {
            Present(layer, token, {}, command, index, slot.image);
            return;
        }
        if (!interpolator && scaler && !(options & FXAA) &&
            slot.image.pixelFormat == MTLPixelFormatBGRA8Unorm &&
            (slot.image.usage & scaler.colorTextureUsage) == scaler.colorTextureUsage) {
            Present(layer, token, {}, command, index, slot.image);
            return;
        }
        if (realColor) {
            if (!Color(command, slot.image, realColor, options & FXAA) ||
                (plan.analyze && !Color(command, realColor, current, 0))) {
                Release(index);
                Fail();
                return;
            }
        } else {
            // While the link is capped, use the spare buffer for Spatial.
            // Do not overwrite the last encoded color on a real-only tick.
            id<MTLTexture> dst = interpolator && !plan.analyze ? previous : current;
            if (!Color(command, slot.image, dst, options & FXAA)) {
                Release(index);
                Fail();
                return;
            }
        }
        if (!plan.analyze) {
            Present(layer, token, plan, command, index, interpolator && !realColor ? previous : nil);
            return;
        }
        const DisplaySize blocks{(workSize.width + 7) / 8, (workSize.height + 7) / 8};
        {
            if (plan.ResetHistory()) {
                // The final guest image has no single corresponding depth
                // surface. Use finite, non-reversed depth on a neutral plane.
                MTLRenderPassDescriptor* pass = depthClearPass;
                if (!pass) {
                    pass = [MTLRenderPassDescriptor renderPassDescriptor];
                    pass.depthAttachment.texture = depth;
                    pass.depthAttachment.loadAction = MTLLoadActionClear;
                    pass.depthAttachment.storeAction = MTLStoreActionStore;
                    pass.depthAttachment.clearDepth = 0.5;
                    depthClearPass = pass;
                }
                auto clear = [command renderCommandEncoderWithDescriptor:pass];
                if (!clear) { Release(index); Fail(); return; }
                [clear endEncoding];
            }
            std::fill_n(static_cast<uint32_t*>([sad contents]), 3, 0u);
            auto search = [command computeCommandEncoder];
            if (!search) { Release(index); Fail(); return; }
            [search setComputePipelineState:flow];
            [search setTexture:(plan.ResetHistory() ? current : previous) atIndex:0];
            [search setTexture:current atIndex:1];
            [search setTexture:motion atIndex:2];
            [search setBuffer:sad offset:0 atIndex:0];
            Dispatch(search, blocks);
        }
        Interpolate(layer, token, plan, time, effectivePeriod, command, index, blocks);
    }

    void Interpolate(CAMetalLayer* layer, uint64_t token, FramePlan candidate, double time,
                     double effectivePeriod, id<MTLCommandBuffer> analysis, int slot, DisplaySize blocks) {
#if CLAW_FRAME_INTERPOLATION
        if (@available(iOS 26.0, *)) {
            if (token != generation.load()) { Release(slot); Finish(); return; }
            // The timestamps on this buffer cover only the MetalFX encode,
            // excluding flow, spatial upscale, drawable acquisition and blit.
            auto command = [queue commandBuffer];
            if (!command) { Release(slot); Fail(); return; }
            command.label = @"Claw MetalFX interpolation";
            id<MTLFXFrameInterpolator> fx = interpolator;
            fx.colorTexture = current;
            fx.prevColorTexture = candidate.ResetHistory() ? current : previous;
            fx.deltaTime = float(candidate.ResetHistory() ? 2 * effectivePeriod : history.interval);
            fx.shouldResetHistory = candidate.ResetHistory();
            if (candidate.ResetHistory()) ++displayTelemetry.seeds;
            [fx encodeToCommandBuffer:command];
            auto owner = shared_from_this();
            const auto sequence = history.sequence;
            const auto size = workSize;
            // Cuts suppress presentation only. Submit both passes in order
            // on the tracked analysis queue without a CPU round trip between
            // them. Read shared SAD and publish only once both have finished.
            auto finished = dispatch_group_create();
            dispatch_group_enter(finished);
            [analysis addCompletedHandler:^(id<MTLCommandBuffer> pass) {
                owner->Release(slot);
                Claw::Perf::frames.GPU(pass.GPUStartTime, pass.GPUEndTime, true);
                dispatch_group_leave(finished);
            }];
            dispatch_group_enter(finished);
            [command addCompletedHandler:^(id<MTLCommandBuffer>) {
                dispatch_group_leave(finished);
            }];
            dispatch_group_notify(finished, worker, ^{
                @autoreleasepool {
                    if (token != owner->generation.load()) { owner->Finish(); return; }
                    if (analysis.status != MTLCommandBufferStatusCompleted) { owner->Fail(); return; }
                    auto plan = candidate;
                    const auto* sums = static_cast<const uint32_t*>([owner->sad contents]);
                    const unsigned samples = blocks.width * blocks.height;
                    const bool transition = SceneTransition(sums, samples);
                    const bool deferDark = !transition && plan.ResetHistory() &&
                        owner->warmup.DeferDarkSeed(IsNearlyBlack(sums, samples));
                    if (transition) {
                        if (plan.insert) displayTelemetry.DebugRecord(displayTelemetry.cut);
                        plan.insert = false;
                        owner->cutUntil.store(DisplayNow() + 0.6);
                        // A room fade or hard cut invalidates temporal history.
                        // Re-arm a short steady-frame warmup so post-fade gameplay
                        // re-seeds MetalFX cleanly with shouldResetHistory = YES.
                        owner->history.encoded = 0;
                        owner->warmup.Arm(FrameGenWarmup::TransitionFrames);
                        owner->warming.store(true, std::memory_order_relaxed);
                    } else if (deferDark) {
                        plan.insert = false;
                        owner->history.encoded = 0;
                        owner->warming.store(true, std::memory_order_relaxed);
                    }
                    const auto done = command;
                    const double start = done.GPUStartTime, end = done.GPUEndTime;
                    const double cost = start > 0 && end > start ? end - start : -0.001;
                    os_log_debug(OS_LOG_DEFAULT,
                        "Claw MetalFX frame %llu %ux%u seed=%d midpoint=%d GPU %.3f ms (-1 unavailable)",
                        static_cast<unsigned long long>(sequence), size.width, size.height,
                        plan.ResetHistory() ? 1 : 0, plan.insert ? 1 : 0, cost * 1000);
                    if (done.status != MTLCommandBufferStatusCompleted) {
                        os_log_error(OS_LOG_DEFAULT, "Claw MetalFX interpolation failed: %{public}@",
                                     done.error.localizedDescription);
                        if (plan.insert) displayTelemetry.DebugRecord(displayTelemetry.budget);
                        owner->BackOff(token, "encode error", false);
                        owner->Finish();
                        return;
                    }
                    // A history seed can be far cheaper than interpolation.
                    // Neither seeds nor suppressed cuts are midpoint samples.
                    if (plan.insert) owner->gpuSeconds.store(cost);
                    if (plan.insert && owner->highRate) {
                        const auto shown = displayTelemetry.real.Sequence() + displayTelemetry.generated.Sequence();
                        const bool slow = owner->budget.GPU(cost);
                        if (slow || owner->budget.Behind(time, displayTelemetry.game.Sequence(), shown)) {
                            displayTelemetry.DebugRecord(displayTelemetry.budget);
                            owner->BackOff(token, slow ? "gpu" : "presentation", true);
                            owner->Finish();
                            return;
                        }
                        owner->recovery.Midpoint(cost, !owner->budget.missed && !owner->budget.stalls);
                    }
                    if (!transition && !deferDark) owner->history.encoded = owner->history.time;
                    if (owner->highRate) {
                        // No presentation from an arbitrary GPU callback.
                        // A cut publishes just the real frame.
                        owner->pacer.Publish(plan.insert);
                        owner->pending.store(true);
                        owner->Finish();
                        return;
                    }
                    // Low-rate delivery is serial. A swap stamp includes guest
                    // rendering time and cannot serve as a presentation deadline.
                    // Reserve the following slot for the real before the mailbox.
                    if (plan.insert) owner->history.cadence.Schedule(time, effectivePeriod);
                    owner->Present(layer, token, plan, nil, -1);
                }
            });
            [analysis commit];
            [command commit];
            return;
        }
#endif
        Release(slot);
        Fail();
    }

    // True transfers the prepared output to delivery. False already finished
    // this worker job. Only paced output can overlap the next preparation.
    bool Present(CAMetalLayer* layer, uint64_t token, FramePlan plan,
                 id<MTLCommandBuffer> prepared, int slot, id<MTLTexture> direct = nil, bool paced = false) {
        if (token != generation.load()) { Release(slot); Finish(); return false; }
        if (bypassEpoch.load() == token && !scaler && !(options & FXAA)) {
            Release(slot);
            presentedEpoch.store(0);
            effects.store(0);
            Finish();
            return false;
        }
        auto command = prepared ? prepared : [(paced ? outputQueue : queue) commandBuffer];
        if (!command) { Release(slot); Fail(); return false; }
        const bool synthetic = plan.insert && bypassEpoch.load() != token;
        id<MTLTexture> image = direct ? direct : (realColor ? realColor : current);
        if (synthetic) {
            image = generated;
            if (syntheticInput) {
                // The scaler expects its descriptor's original input size.
                // Never overwrite the native image reserved for the next tick.
                if (!Color(command, generated, syntheticInput, 0)) { Release(slot); Fail(); return false; }
                image = syntheticInput;
            }
        }
        if (scaler) {
            scaler.inputContentWidth = image.width;
            scaler.inputContentHeight = image.height;
            scaler.colorTexture = image;
            scaler.outputTexture = scaled;
            [scaler encodeToCommandBuffer:command];
            image = scaled;
        }
        const int active = (options & FXAA) | (scaler ? Spatial : 0);
        const bool filter = direct && !scaler;
        const auto target = targetSize;
        // Leave ~20% vsync tolerance so 59.94 Hz / ProMotion clock jitter never
        // misses a refresh and backlogs the 3-drawable queue into 30->46/52,
        // while staying above one 120 Hz tick (13.3 ms > 8.33 ms) at 60 Hz.
        const double duration = paced ? 1.0 / 120.0 * 0.8 :
            (synthetic || (slot < 0 && history.encoded)) ? 1.0 / 60.0 * 0.8 : 0;
        auto owner = shared_from_this();
        if (paced) delivering.store(true);
        else pending.store(synthetic);
        inFlight.fetch_add(1);
        auto submit = ^{
            @autoreleasepool {
                owner->Submit(layer, token, command, image, target, active, filter,
                              synthetic, paced, duration, slot);
            }
        };
        if (paced) dispatch_async(delivery, submit);
        else submit();
        return true;
    }

    // The paced queue never reads mutable history, the scaler, or the mailbox.
    // Only the final sample/copy needs a drawable. At most one is outstanding.
    void Submit(CAMetalLayer* layer, uint64_t token, id<MTLCommandBuffer> command,
                id<MTLTexture> image, DisplaySize target, int active, bool filter,
                bool synthetic, bool paced, double duration, int slot) {
        auto owner = shared_from_this();
        auto complete = ^(bool success, bool fatal, bool stalled) {
            owner->Release(slot);
            dispatch_async(owner->worker, ^{
                owner->inFlight.fetch_sub(1);
                if (token == owner->generation.load()) {
                    if (paced && owner->budget.Drawable(stalled))
                        owner->stallEpoch.store(token);
                    if (fatal) owner->failed.store(true);
                    if (success && (owner->bypassEpoch.load() != token || (!synthetic && active))) {
                        owner->effects.store(active);
                        owner->presentedEpoch.store(token);
                    } else if (!success) {
                        if (synthetic) displayTelemetry.DebugRecord(displayTelemetry.drawable);
                        owner->presentedEpoch.store(0);
                        owner->effects.store(0);
                        owner->frameStatus.store("fallback: drawable");
                    }
                }
                if (paced) owner->delivering.store(false);
                else owner->Finish();
            });
        };
        if (token != generation.load()) { complete(false, false, false); return; }
        const double acquire = CACurrentMediaTime();
        if (paced) {
            acquireStart.store(acquire);
            acquiringEpoch.store(token);
        }
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        acquiringEpoch.store(0);
        const bool stalled = !drawable || CACurrentMediaTime() - acquire > 1.0 / 120;
        if (!drawable || Size(drawable.texture) != target || token != generation.load() ||
            (synthetic && (bypassEpoch.load() == token || (paced && stalled)))) {
            complete(false, false, stalled);
            return;
        }
        if (filter || Size(image) != target) {
            if (!Color(command, image, drawable.texture, filter ? options & FXAA : 0)) {
                complete(false, true, stalled);
                return;
            }
        } else {
            auto copy = [command blitCommandEncoder];
            if (!copy) { complete(false, true, stalled); return; }
            [copy copyFromTexture:image toTexture:drawable.texture];
            [copy endEncoding];
        }
        if (token != generation.load()) { complete(false, false, stalled); return; }
        [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
            if (token != owner->generation.load()) return;
            if (shown.presentedTime <= 0) {
                if (synthetic) displayTelemetry.DebugRecord(displayTelemetry.drawable);
                return;
            }
            const double when = DisplayNow() - (CACurrentMediaTime() - shown.presentedTime);
            auto& stream = synthetic ? displayTelemetry.generated : displayTelemetry.real;
            stream.Record(when);
        }];
        if (duration > 0) [command presentDrawable:drawable afterMinimumDuration:duration];
        else [command presentDrawable:drawable];
        [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
            const bool ok = done.status == MTLCommandBufferStatusCompleted;
            if (ok) Claw::Perf::frames.GPU(done.GPUStartTime, done.GPUEndTime);
            complete(ok, !ok, stalled);
        }];
        [command commit];
    }

    id<MTLDevice> device;
    const int options;
    dispatch_queue_t worker = MakeInteractiveQueue("Claw.3DS.Display");
    dispatch_queue_t delivery = MakeInteractiveQueue("Claw.3DS.Delivery");
    id<MTLCommandQueue> queue = nil, outputQueue = nil;
    PairPacer pacer;
    std::atomic<bool> delivering{false};
    std::atomic<uint64_t> stallEpoch{0}, bypassSequence{0};
#ifndef NDEBUG
    std::atomic<uint64_t> consumed{0};
#endif
    CaptureCursor capture, published;
    std::mutex publishMutex;
    ShaderPressure shaderPressure{Perf::frames.shaderStalls.load(std::memory_order_relaxed)};
    InterpolationRecovery recovery;
    PhaseLockMonitor phaseLock; // display link only
    double lastPhaseCheck{}; // display link only
    uint64_t seenResets{}; // display link only
    bool wasPressured{}; // display link only
    double failureRetry{};
#ifndef NDEBUG
    uint64_t cooldownToken{}, cooldownSequence{}; // link thread
#endif
    id<MTLComputePipelineState> color = nil, flow = nil;
    std::array<Snapshot, 3> slots{};
    std::atomic<int> latest{-1}, effects{0}, inFlight{0};
    std::atomic<uint64_t> bounds{};
    std::atomic<const char*> frameStatus{"waiting"}, spatialStatus{"waiting"};
    std::atomic<bool> enabled{false}, busy{false}, pending{false}, failed{false};
    std::atomic<bool> hardReset{false}, selfHealPending{false}, warming{true};
    std::atomic<uint64_t> generation{1}, externalResets{0};
    std::atomic<uint64_t> presentedEpoch{0};
    std::atomic<double> cutUntil{0};
    uint64_t epoch = 0;
    DisplaySize sourceSize{}, targetSize{}, workSize{}, realSize{};
    id<MTLTexture> realColor = nil, spareReal = nil, syntheticInput = nil;
    std::atomic<uint64_t> bypassEpoch{0}, acquiringEpoch{0};
    std::atomic<const char*> bypassReason{"waiting"};
    std::atomic<double> retryAt{0}, gpuSeconds{0};
#ifndef NDEBUG
    std::atomic<unsigned> grid{0};
    std::atomic<double> lastGapMs{0};
#endif
    std::atomic<double> acquireStart{0};
    std::atomic<bool> accelerated{false};
    FrameBudget budget;
    bool requested120 = false; // display-link thread
    bool generate = false, highRate = false; // display worker
    TopFrameHistory history;
    FrameGenWarmup warmup;
    id<MTLTexture> previous = nil, current = nil, motion = nil, depth = nil;
    id<MTLTexture> generated = nil, scaled = nil;
    MTLRenderPassDescriptor* depthClearPass = nil;
    id<MTLBuffer> sad = nil;
    id<MTLFXSpatialScaler> scaler = nil;
    id interpolator = nil;
};
} // namespace

std::shared_ptr<MetalPresentation> MakeMetalPresentation(id<MTLDevice> device, int options) {
    if ((options & FrameGeneration) && !SupportsInterpolation(device)) options &= ~FrameGeneration;
    if ((options & Spatial) && !SupportsSpatialScaler(device)) options &= ~Spatial;
    if (!device || !options) return {};
    auto display = std::make_shared<Display>(device, options);
    return display->Initialize() ? display : nullptr;
}

void WarmMetalPresentation() {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) return;
        if (NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious) return;
        auto job = ShaderCache::control.Acquire(ShaderCache::control.Epoch());
        if (!job) return;
        static std::once_flag once;
        std::call_once(once, [&] { MetalContextCache().Warm(device, SupportsInterpolation(device)); });
    }
}

void SetFrameGeneration120Hz(bool enabled) {
    allow120HzFrameGen.store(enabled, std::memory_order_relaxed);
}

bool FrameGeneration120HzEnabled() {
    return allow120HzFrameGen.load(std::memory_order_relaxed);
}
} // namespace Claw
