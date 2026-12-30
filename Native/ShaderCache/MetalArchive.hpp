// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "CacheIdentity.hpp"
#include "Storage.hpp"
#include <unistd.h>
#include <cstdio>

namespace Claw::ShaderCache {

// Only used from the launch utility task. Color (including runtime FXAA)
// and flow have no resolution-specific constants. MetalFX owns its private
// pipelines and continues to create its resources at the live viewport size.
class MetalArchive {
    static constexpr unsigned long long MaxBytes = 16 * 1024 * 1024;
    NSURL* url = nil;
    id<MTLBinaryArchive> archive = nil;
    bool building = false;

    static bool ValidSize(NSURL* path) {
        NSDictionary* attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path.path
                                                                             error:nullptr];
        return [attrs[NSFileType] isEqual:NSFileTypeRegular] && attrs.fileSize > 0 &&
               attrs.fileSize <= MaxBytes;
    }

public:
    explicit MetalArchive(id<MTLDevice> device) {
        NSFileManager* files = NSFileManager.defaultManager;
        NSURL* root = [files URLForDirectory:NSCachesDirectory inDomain:NSUserDomainMask
                           appropriateForURL:nil create:YES error:nullptr];
        NSURL* dir = [root URLByAppendingPathComponent:@"ClawMetal" isDirectory:YES];
        if (!dir || ![files createDirectoryAtURL:dir withIntermediateDirectories:YES
                                      attributes:nil error:nullptr]) return;
        auto version = Tag("clawColor-clawFlow-v3", AppVersion() ^ device.registryID);
        version = Tag(device.name.UTF8String ?: "", version);
        version = Tag(NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String ?: "", version);
        NSString* file = [NSString stringWithFormat:@"presentation-%016llx.bin",
                                   static_cast<unsigned long long>(version)];
        url = [dir URLByAppendingPathComponent:file];
        auto descriptor = [MTLBinaryArchiveDescriptor new];
        if (ValidSize(url)) {
            descriptor.url = url;
            archive = [device newBinaryArchiveWithDescriptor:descriptor error:nullptr];
        }
        if (!archive) {
            descriptor.url = nil;
            archive = [device newBinaryArchiveWithDescriptor:descriptor error:nullptr];
            building = archive != nil;
        }
    }

    id<MTLComputePipelineState> Compile(id<MTLFunction> function) {
        if (!function || !archive) return nil;
        auto pipeline = [MTLComputePipelineDescriptor new];
        pipeline.computeFunction = function;
        if (building && ![archive addComputePipelineFunctionsWithDescriptor:pipeline error:nullptr]) {
            archive = nil;
            return nil;
        }
        pipeline.binaryArchives = @[archive];
        auto state = [function.device newComputePipelineStateWithDescriptor:pipeline
            options:MTLPipelineOptionFailOnBinaryArchiveMiss reflection:nullptr error:nullptr];
        if (!state) {
            // A mismatched archive must never prevent ordinary compilation.
            if (!building) ::unlink(url.fileSystemRepresentation);
            archive = nil;
        }
        return state;
    }

    void Publish() {
        if (!building || !archive) return;
        NSURL* dir = url.URLByDeletingLastPathComponent;
        NSURL* temp = [dir URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        auto files = NSFileManager.defaultManager;
        if (![archive serializeToURL:temp error:nullptr] || !ValidSize(temp) ||
            std::rename(temp.fileSystemRepresentation, url.fileSystemRepresentation) != 0) {
            [files removeItemAtURL:temp error:nullptr];
            return;
        }
        // Only retire previous presentation archives after successful replacement.
        for (NSURL* old in [files contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil
                                                   options:0 error:nullptr]) {
            NSString* name = old.lastPathComponent;
            if (![name isEqual:url.lastPathComponent] &&
                Storage::Owned(name.UTF8String ?: "", Storage::Kind::Presentation) &&
                ValidSize(old)) ::unlink(old.fileSystemRepresentation);
        }
    }
};
} // namespace Claw::ShaderCache
