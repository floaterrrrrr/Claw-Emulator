// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "DisplayPolicy.hpp"
#include <cassert>
#include <iostream>

int main(int argc, char** argv) {
    @autoreleasepool {
        assert(argc == 2);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            std::cout << "SKIP: Metal shader compilation passed, no host GPU for execution\n";
            return 0;
        }
        NSError* error = nil;
        NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
        auto lib = [device newLibraryWithURL:url error:&error];
        assert(lib && "Could not open the compiled display library");
        auto pipeline = [&](NSString* name) {
            NSError* failure = nil;
            auto result = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:name]
                                                              error:&failure];
            assert(result && "Failed creating the 3DS compute pipeline");
            return result;
        };
        auto color = pipeline(@"clawColor");
        auto flow = pipeline(@"clawFlow");
        if (![device hasUnifiedMemory]) {
            std::cout << "SKIP: shader pipelines created, shared texture test needs unified memory\n";
            return 0;
        }
        auto queue = [device newCommandQueue];
        auto texture = [&](MTLPixelFormat format) {
            auto spec = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                width:16 height:16 mipmapped:NO];
            spec.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            spec.storageMode = MTLStorageModeShared;
            return [device newTextureWithDescriptor:spec];
        };
        auto prev = texture(MTLPixelFormatBGRA8Unorm);
        auto curr = texture(MTLPixelFormatBGRA8Unorm);
        auto filtered = texture(MTLPixelFormatBGRA8Unorm);
        auto vectors = texture(MTLPixelFormatRG16Float);
        auto sad = [device newBufferWithLength:3 * sizeof(uint32_t) options:MTLResourceStorageModeShared];
        assert(prev && curr && filtered && vectors && sad);
        uint32_t pixels[256]{};
        auto region = MTLRegionMake2D(0, 0, 16, 16);
        [prev replaceRegion:region mipmapLevel:0 withBytes:pixels bytesPerRow:64];
        // Translate a high-contrast tile right and down by 8 pixels. A
        // correct current-to-previous search returns (-8,-8), not (+8,+8).
        for (int test = 0; test < 4; ++test) {
            const uint32_t value = test == 1 ? 0xffffffffu : 0xff000000u;
            for (auto& pixel : pixels) pixel = value;
            if (test == 2) {
                // A subtle ramp disambiguates the last pixel of translation
                // without tripping the FXAA threshold inside the tile.
                auto pattern = [](int x, int y) -> uint32_t {
                    if (x < 0 || y < 0 || x >= 8 || y >= 8) return 0xff222222u;
                    return 0xff000000u | (170u + x * 4u + y * 2u) * 0x010101u;
                };
                for (int i = 0; i < 256; ++i) pixels[i] = pattern(i % 16, i / 16);
                [prev replaceRegion:region mipmapLevel:0 withBytes:pixels bytesPerRow:64];
                for (int i = 0; i < 256; ++i) pixels[i] = pattern(i % 16 - 8, i / 16 - 8);
            } else if (test == 3) {
                for (int i = 0; i < 256; ++i)
                    pixels[i] = i / 16 < i % 16 ? 0xffffffff : 0xff000000;
            }
            [curr replaceRegion:region mipmapLevel:0 withBytes:pixels bytesPerRow:64];
            std::fill_n(static_cast<uint32_t*>(sad.contents), 3, 0u);
            auto cmd = [queue commandBuffer];
            auto aa = [cmd computeCommandEncoder];
            [aa setComputePipelineState:color];
            [aa setTexture:curr atIndex:0];
            [aa setTexture:filtered atIndex:1];
            uint32_t enabled = 1;
            [aa setBytes:&enabled length:sizeof(enabled) atIndex:0];
            [aa dispatchThreadgroups:MTLSizeMake(2, 2, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
            [aa endEncoding];
            auto search = [cmd computeCommandEncoder];
            [search setComputePipelineState:flow];
            [search setTexture:prev atIndex:0];
            [search setTexture:filtered atIndex:1];
            [search setTexture:vectors atIndex:2];
            [search setBuffer:sad offset:0 atIndex:0];
            [search dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
            [search endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted]; // Test-only readback.
            assert(cmd.status == MTLCommandBufferStatusCompleted);
            [filtered getBytes:pixels bytesPerRow:64 fromRegion:region mipmapLevel:0];
            if (test == 3) {
                unsigned softened = 0;
                for (auto pixel : pixels) softened += (pixel & 255) != 0 && (pixel & 255) != 255;
                assert(softened > 0 && "FXAA failed to soften diagonal edges");
                continue;
            }
            if (test < 2)
                for (auto pixel : pixels) assert(pixel == value && "FXAA changed a flat region");
            assert(Claw::SceneTransition(static_cast<uint32_t*>(sad.contents), 4) == (value == 0xffffffffu));
            [vectors getBytes:pixels bytesPerRow:64 fromRegion:region mipmapLevel:0];
            if (test == 2) {
                // IEEE 754 half -8 = 0xc800, both channels, interior of translated tile.
                assert(pixels[12 * 16 + 12] == 0xc800c800u);
            } else {
                for (auto pixel : pixels) assert(pixel == 0 && "A uniform scene has no directional motion");
            }
        }
        std::cout << "PASS: compiled FXAA, optical flow and scene-cut readback\n";
    }
}
