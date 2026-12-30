// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <memory>
#include "DisplayPolicy.hpp"

namespace Claw {
// The Vulkan queue only waits for a private copy of the finished guest image.
// Display work never takes ownership of the Vulkan texture or its semaphore.
struct MetalPresentation {
    virtual ~MetalPresentation() = default;
    virtual bool NeedsCapture() const = 0;
    virtual bool Capture(id<MTLCommandBuffer> command, id<MTLTexture> image) = 0;
    virtual bool Tick(CAMetalLayer* layer, double time, double period, bool normalSpeed) = 0;
    virtual void Reset(bool hard = false) = 0;
    virtual const char* FrameStatus() const = 0;
    virtual const char* SpatialStatus() const = 0;
    virtual bool Visible() const = 0;
    virtual int ActiveEffects() const = 0;
};
std::shared_ptr<MetalPresentation> MakeMetalPresentation(id<MTLDevice> device, int options);
void WarmMetalPresentation();
void SetFrameGeneration120Hz(bool enabled);
bool FrameGeneration120HzEnabled();
} // namespace Claw
