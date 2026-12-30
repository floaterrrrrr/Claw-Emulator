// SPDX-License-Identifier: GPL-3.0-or-later
#include "../ClawCore.h"
#include "../Retro/RetroCore.h"
#ifndef RC_CLIENT_SUPPORTS_HASH
#define RC_CLIENT_SUPPORTS_HASH 1
#endif
#include "AchievementList.hpp"
#include <rc_client.h>
#include <rc_consoles.h>
#import <Foundation/Foundation.h>
#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

struct MemoryBlock {
    const uint8_t* ptr{};
    size_t size{};
};

std::mutex g_clientMutex;
rc_client_t* g_client = nullptr;
// The list points into the loaded game, so the game may not be unloaded while
// a background thread is still reading it.
std::mutex g_loadedGameMutex;
std::atomic<uint64_t> g_clientEpoch{1};
std::atomic<bool> g_hardcoreEnabled{false};
std::atomic<bool> g_richPresenceEnabled{true};

std::mutex g_memoryMutex;
std::vector<MemoryBlock> g_memoryBlocks;

std::mutex g_unlockMutex;
ClawRAUnlockCallback g_unlockCallback = nullptr;

struct LoginContext {
    ClawRALoginCallback callback{};
    void* userContext{};
};

struct GameLoadContext {
    ClawRAGameLoadCallback callback{};
    void* userContext{};
};

void AppendRegionBlock(std::vector<MemoryBlock>& blocks, const uint8_t* ptr, size_t size) {
    if (size == 0) return;
    if (!ptr && !blocks.empty() && !blocks.back().ptr) {
        blocks.back().size += size;
    } else if (ptr && !blocks.empty() && blocks.back().ptr &&
               ptr == blocks.back().ptr + blocks.back().size) {
        blocks.back().size += size;
    } else {
        blocks.push_back({ptr, size});
    }
}

const ClawRetroMemDesc* FindDescriptor(const ClawRetroMemSnapshot& snap,
                                       uint32_t realAddress,
                                       size_t& outOffset) {
    for (uint32_t i = 0; i < snap.descriptorCount; ++i) {
        const auto& desc = snap.descriptors[i];
        if (desc.select == 0) {
            if (realAddress >= desc.start && realAddress < desc.start + desc.len) {
                outOffset = static_cast<size_t>(realAddress - desc.start);
                return &desc;
            }
        } else if (((desc.start ^ realAddress) & desc.select) == 0) {
            uint32_t reduced = realAddress - static_cast<uint32_t>(desc.start);
            uint32_t disconnect = static_cast<uint32_t>(desc.disconnect);
            while (disconnect) {
                const uint32_t tmp = (disconnect - 1) & ~disconnect;
                reduced = (reduced & tmp) | ((reduced >> 1) & ~tmp);
                disconnect = (disconnect & (disconnect - 1)) >> 1;
            }
            outOffset = reduced;
            if (reduced < desc.len) return &desc;
        }
    }
    outOffset = 0;
    return nullptr;
}

std::vector<MemoryBlock> BuildMemoryBlocks(uint32_t consoleID, const ClawRetroMemSnapshot& snap) {
    std::vector<MemoryBlock> blocks;
    const rc_memory_regions_t* consoleRegions = rc_console_memory_regions(consoleID);
    if (!consoleRegions || consoleRegions->num_regions == 0) {
        if (snap.systemRAM && snap.systemRAMSize) {
            AppendRegionBlock(blocks, static_cast<const uint8_t*>(snap.systemRAM), snap.systemRAMSize);
        }
        if (snap.saveRAM && snap.saveRAMSize) {
            AppendRegionBlock(blocks, static_cast<const uint8_t*>(snap.saveRAM), snap.saveRAMSize);
        }
        return blocks;
    }

    if (snap.descriptorCount > 0) {
        for (uint32_t i = 0; i < consoleRegions->num_regions; ++i) {
            const rc_memory_region_t& region = consoleRegions->region[i];
            size_t remaining = region.end_address - region.start_address + 1;
            uint32_t realAddress = region.real_address;
            uint32_t disconnectSize = 0;
            while (remaining > 0) {
                size_t offset = 0;
                const ClawRetroMemDesc* desc = FindDescriptor(snap, realAddress, offset);
                if (!desc) {
                    if (disconnectSize && remaining > disconnectSize) {
                        AppendRegionBlock(blocks, nullptr, disconnectSize);
                        remaining -= disconnectSize;
                        realAddress += disconnectSize;
                        disconnectSize = 0;
                        continue;
                    }
                    AppendRegionBlock(blocks, nullptr, remaining);
                    break;
                }
                const uint8_t* ptr = desc->ptr
                    ? static_cast<const uint8_t*>(desc->ptr) + desc->offset + offset
                    : nullptr;
                size_t descSize = desc->len - offset;
                if (desc->disconnect && descSize > desc->disconnect) {
                    disconnectSize = static_cast<uint32_t>(desc->disconnect & (~desc->disconnect + 1));
                    descSize = disconnectSize - (realAddress & (disconnectSize - 1));
                }
                if (remaining > descSize) {
                    if (descSize == 0) {
                        AppendRegionBlock(blocks, nullptr, remaining);
                        remaining = 0;
                    } else {
                        AppendRegionBlock(blocks, ptr, descSize);
                        remaining -= descSize;
                        realAddress += static_cast<uint32_t>(descSize);
                    }
                } else {
                    AppendRegionBlock(blocks, ptr, remaining);
                    remaining = 0;
                }
            }
        }
        return blocks;
    }

    bool foundAligningPadding = false;
    for (uint32_t i = 0; i < consoleRegions->num_regions; ++i) {
        const rc_memory_region_t& region = consoleRegions->region[i];
        const size_t regionSize = region.end_address - region.start_address + 1;
        auto selectRam = [&](uint8_t type, const uint8_t*& outPtr, size_t& outSize) {
            if (type == RC_MEMORY_TYPE_SAVE_RAM) {
                outPtr = static_cast<const uint8_t*>(snap.saveRAM);
                outSize = snap.saveRAMSize;
            } else if (type == RC_MEMORY_TYPE_VIDEO_RAM) {
                outPtr = static_cast<const uint8_t*>(snap.videoRAM);
                outSize = snap.videoRAMSize;
            } else {
                outPtr = static_cast<const uint8_t*>(snap.systemRAM);
                outSize = snap.systemRAMSize;
            }
        };
        if (region.type == RC_MEMORY_TYPE_UNUSED && regionSize >= 0x10000 && !foundAligningPadding) {
            if (consoleRegions->region[consoleRegions->num_regions - 1].end_address > 0x01000000) {
                foundAligningPadding = true;
            }
        }
        auto mapGroup = [](uint8_t t) -> uint8_t {
            if (t == RC_MEMORY_TYPE_SAVE_RAM || t == RC_MEMORY_TYPE_VIDEO_RAM) return t;
            return RC_MEMORY_TYPE_SYSTEM_RAM;
        };
        uint32_t baseAddress = 0;
        const uint8_t group = mapGroup(region.type);
        for (uint32_t j = 0; j <= i; ++j) {
            if (mapGroup(consoleRegions->region[j].type) == group) {
                baseAddress = consoleRegions->region[j].start_address;
                break;
            }
        }
        const size_t offset = region.start_address - baseAddress;
        const uint8_t* dataPtr = nullptr;
        size_t dataSize = 0;
        if (!foundAligningPadding) {
            selectRam(region.type, dataPtr, dataSize);
        }
        if (offset < dataSize) {
            dataSize -= offset;
            if (dataPtr) dataPtr += offset;
        } else {
            dataPtr = nullptr;
            dataSize = 0;
        }
        if (regionSize > dataSize) {
            AppendRegionBlock(blocks, dataPtr, dataSize);
            AppendRegionBlock(blocks, nullptr, regionSize - dataSize);
        } else {
            AppendRegionBlock(blocks, dataPtr, regionSize);
        }
    }
    return blocks;
}

uint32_t ReadMemoryCallback(uint32_t address, uint8_t* buffer, uint32_t numBytes, rc_client_t*) {
    if (!buffer || numBytes == 0) return 0;
    std::lock_guard lock(g_memoryMutex);
    uint32_t bytesRead = 0;
    uint32_t remaining = numBytes;
    uint32_t addr = address;
    for (const auto& block : g_memoryBlocks) {
        if (addr >= block.size) {
            addr -= static_cast<uint32_t>(block.size);
            continue;
        }
        if (!block.ptr) break;
        const uint32_t avail = static_cast<uint32_t>(block.size - addr);
        if (avail >= remaining) {
            std::memcpy(buffer, block.ptr + addr, remaining);
            bytesRead += remaining;
            return bytesRead;
        }
        std::memcpy(buffer, block.ptr + addr, avail);
        buffer += avail;
        bytesRead += avail;
        remaining -= avail;
        addr = 0;
    }
    return bytesRead;
}

void ServerCallCallback(const rc_api_request_t* request,
                        rc_client_server_callback_t callback,
                        void* callbackData,
                        rc_client_t* client) {
    if (!request || !request->url || !callback) return;
    @autoreleasepool {
        NSString* urlString = [NSString stringWithUTF8String:request->url];
        NSURL* url = urlString ? [NSURL URLWithString:urlString] : nil;
        if (!url) {
            rc_api_server_response_t resp{};
            resp.http_status_code = RC_API_SERVER_RESPONSE_CLIENT_ERROR;
            callback(&resp, callbackData);
            return;
        }
        NSMutableURLRequest* urlRequest = [NSMutableURLRequest requestWithURL:url];
        urlRequest.timeoutInterval = 15.0;
        NSString* version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.3.0";
        char clause[64] = {};
        if (client) rc_client_get_user_agent_clause(client, clause, sizeof(clause));
        NSString* userAgent = [NSString stringWithFormat:@"Claw/%@ (iOS) %s", version, clause];
        [urlRequest setValue:userAgent forHTTPHeaderField:@"User-Agent"];
        if (request->post_data && request->post_data[0] != '\0') {
            urlRequest.HTTPMethod = @"POST";
            NSString* bodyStr = [NSString stringWithUTF8String:request->post_data];
            if (!g_richPresenceEnabled.load(std::memory_order_acquire) &&
                bodyStr && [bodyStr containsString:@"r=ping"] && [bodyStr containsString:@"&m="]) {
                NSRange mRange = [bodyStr rangeOfString:@"&m="];
                if (mRange.location != NSNotFound) {
                    NSUInteger afterM = NSMaxRange(mRange);
                    NSRange nextAmp = [bodyStr rangeOfString:@"&" options:0 range:NSMakeRange(afterM, bodyStr.length - afterM)];
                    NSRange removeRange = (nextAmp.location == NSNotFound)
                        ? NSMakeRange(mRange.location, bodyStr.length - mRange.location)
                        : NSMakeRange(mRange.location, nextAmp.location - mRange.location);
                    bodyStr = [bodyStr stringByReplacingCharactersInRange:removeRange withString:@""];
                }
            }
            urlRequest.HTTPBody = bodyStr ? [bodyStr dataUsingEncoding:NSUTF8StringEncoding]
                                          : [NSData dataWithBytes:request->post_data length:std::strlen(request->post_data)];
            NSString* contentType = (request->content_type && request->content_type[0] != '\0')
                ? [NSString stringWithUTF8String:request->content_type]
                : @"application/x-www-form-urlencoded";
            [urlRequest setValue:contentType forHTTPHeaderField:@"Content-Type"];
        } else {
            urlRequest.HTTPMethod = @"GET";
        }

        const uint64_t epoch = g_clientEpoch.load(std::memory_order_acquire);
        NSURLSessionDataTask* task = [NSURLSession.sharedSession dataTaskWithRequest:urlRequest
            completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
                if (epoch != g_clientEpoch.load(std::memory_order_acquire)) return;
                rc_api_server_response_t serverResp{};
                if (error || ![response isKindOfClass:NSHTTPURLResponse.class]) {
                    serverResp.http_status_code = RC_API_SERVER_RESPONSE_RETRYABLE_CLIENT_ERROR;
                    callback(&serverResp, callbackData);
                    return;
                }
                auto* http = static_cast<NSHTTPURLResponse*>(response);
                serverResp.http_status_code = static_cast<int>(http.statusCode);
                serverResp.body = data.length > 0 ? static_cast<const char*>(data.bytes) : "";
                serverResp.body_length = data.length;
                callback(&serverResp, callbackData);
            }];
        [task resume];
    }
}

// rcheevos already leaves warnings out of the summary; drop unsupported too.
uint32_t EarnableTotal(const rc_client_user_game_summary_t& summary) {
    const uint32_t core = summary.num_core_achievements;
    const uint32_t earnable = core - std::min(core, summary.num_unsupported_achievements);
    return std::max(earnable, summary.num_unlocked_achievements);
}

void EventHandlerCallback(const rc_client_event_t* event, rc_client_t* client) {
    if (!event || !client) return;
    if (event->type == RC_CLIENT_EVENT_ACHIEVEMENT_TRIGGERED && event->achievement) {
        if (claw::achievements::IsNotice(*event->achievement)) return;
        ClawRAUnlockCallback unlockCb = nullptr;
        {
            std::lock_guard lock(g_unlockMutex);
            unlockCb = g_unlockCallback;
        }
        if (!unlockCb) return;
        rc_client_user_game_summary_t summary{};
        rc_client_get_user_game_summary(client, &summary);
        const uint32_t achID = event->achievement->id;
        const uint32_t points = event->achievement->points;
        const float rarity = event->achievement->rarity;
        NSString* title = event->achievement->title ? [NSString stringWithUTF8String:event->achievement->title] : @"";
        NSString* desc = event->achievement->description ? [NSString stringWithUTF8String:event->achievement->description] : @"";
        NSString* badge = event->achievement->badge_url ? [NSString stringWithUTF8String:event->achievement->badge_url] : @"";
        const uint32_t unlockedCount = summary.num_unlocked_achievements;
        const uint32_t totalCount = EarnableTotal(summary);
        const uint32_t unlockedPoints = summary.points_unlocked;
        const uint32_t totalPoints = summary.points_core;
        dispatch_async(dispatch_get_main_queue(), ^{
            unlockCb(achID, title.UTF8String, desc.UTF8String, points, rarity,
                     badge.UTF8String, unlockedCount, totalCount, unlockedPoints, totalPoints);
        });
    }
}

void HookOnFrame(void) {
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (client && rc_client_is_game_loaded(client)) {
        rc_client_do_frame(client);
    }
}

void HookOnIdle(void) {
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (client && rc_client_is_game_loaded(client)) {
        rc_client_idle(client);
    }
}

void HookOnReset(void) {
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (client && rc_client_is_game_loaded(client)) {
        rc_client_reset(client);
    }
}

bool HookSerializeProgress(uint8_t** outBytes, size_t* outSize, void (**freeFunc)(void*)) {
    if (!outBytes || !outSize || !freeFunc) return false;
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (!client || !rc_client_is_game_loaded(client)) return false;
    const size_t size = rc_client_progress_size(client);
    if (size == 0) return false;
    uint8_t* buffer = static_cast<uint8_t*>(std::malloc(size));
    if (!buffer) return false;
    if (rc_client_serialize_progress_sized(client, buffer, size) != RC_OK) {
        std::free(buffer);
        return false;
    }
    *outBytes = buffer;
    *outSize = size;
    *freeFunc = std::free;
    return true;
}

bool HookDeserializeProgress(const uint8_t* bytes, size_t size) {
    if (!bytes || size == 0) return false;
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (!client || !rc_client_is_game_loaded(client)) return false;
    return rc_client_deserialize_progress_sized(client, bytes, size) == RC_OK;
}

rc_client_t* EnsureClient() {
    std::lock_guard lock(g_clientMutex);
    if (!g_client) {
        g_client = rc_client_create(ReadMemoryCallback, ServerCallCallback);
        if (g_client) {
            rc_client_set_event_handler(g_client, EventHandlerCallback);
            rc_client_set_hardcore_enabled(g_client, g_hardcoreEnabled.load(std::memory_order_acquire) ? 1 : 0);
            ClawRetroRegisterAchievementCallbacks(
                HookOnFrame, HookOnIdle, HookOnReset, HookSerializeProgress, HookDeserializeProgress);
        }
    }
    return g_client;
}

void LoginDoneCallback(int result, const char* errorMessage, rc_client_t* client, void* userdata) {
    auto* ctx = static_cast<LoginContext*>(userdata);
    if (!ctx) return;
    ClawRALoginCallback cb = ctx->callback;
    void* userCtx = ctx->userContext;
    delete ctx;
    if (!cb) return;
    const bool ok = (result == RC_OK);
    const rc_client_user_t* user = ok && client ? rc_client_get_user_info(client) : nullptr;
    NSString* displayName = (user && user->display_name) ? [NSString stringWithUTF8String:user->display_name] : @"";
    NSString* username = (user && user->username) ? [NSString stringWithUTF8String:user->username] : @"";
    NSString* token = (user && user->token) ? [NSString stringWithUTF8String:user->token] : @"";
    const uint32_t hardcoreScore = user ? user->score : 0;
    const uint32_t softcoreScore = user ? user->score_softcore : 0;
    NSString* err = (!ok && errorMessage) ? [NSString stringWithUTF8String:errorMessage] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        cb(ok, displayName.UTF8String, username.UTF8String, token.UTF8String,
           hardcoreScore, softcoreScore, err ? err.UTF8String : nullptr, userCtx);
    });
}

void GameLoadDoneCallback(int result, const char* errorMessage, rc_client_t* client, void* userdata) {
    auto* ctx = static_cast<GameLoadContext*>(userdata);
    if (!ctx) return;
    ClawRAGameLoadCallback cb = ctx->callback;
    void* userCtx = ctx->userContext;
    delete ctx;
    if (!cb) return;
    const bool ok = (result == RC_OK);
    const rc_client_game_t* game = ok && client ? rc_client_get_game_info(client) : nullptr;
    rc_client_user_game_summary_t summary{};
    if (ok && client) {
        rc_client_get_user_game_summary(client, &summary);
    }
    const uint32_t gameID = game ? game->id : 0;
    NSString* title = (game && game->title) ? [NSString stringWithUTF8String:game->title] : @"";
    const uint32_t unlocked = summary.num_unlocked_achievements;
    const uint32_t total = EarnableTotal(summary);
    const uint32_t unlockedPts = summary.points_unlocked;
    const uint32_t totalPts = summary.points_core;
    NSString* err = (!ok && errorMessage) ? [NSString stringWithUTF8String:errorMessage] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        cb(ok, gameID, title.UTF8String, unlocked, total, unlockedPts, totalPts,
           err ? err.UTF8String : nullptr, userCtx);
    });
}

} // namespace

void ClawRAInitialize(void) {
    (void)EnsureClient();
}

void ClawRASetHardcoreEnabled(bool enabled) {
    g_hardcoreEnabled.store(enabled, std::memory_order_release);
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (client) {
        rc_client_set_hardcore_enabled(client, enabled ? 1 : 0);
    }
}

void ClawRASetRichPresenceEnabled(bool enabled) {
    g_richPresenceEnabled.store(enabled, std::memory_order_release);
}

void ClawRAEnumerateUnlockedAchievements(ClawRAUnlockedItemCallback callback, void* context) {
    if (!callback) return;
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    std::lock_guard gameLock(g_loadedGameMutex);
    if (!client || !rc_client_is_game_loaded(client)) return;
    claw::achievements::ForEach(client, false, [&](const ClawRAAchievement& item) {
        if (!item.earned) return;
        callback(item.achievementID, item.title, item.description, item.points, item.badgeURL,
                 item.unlockState == ClawRAUnlockStateHardcore, item.unlockTime, context);
    });
}

bool ClawRAEnumerateAchievements(ClawRAAchievementCallback callback, void* context) {
    if (!callback) return false;
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    std::lock_guard gameLock(g_loadedGameMutex);
    if (!client || !rc_client_is_game_loaded(client)) return false;
    return claw::achievements::ForEach(client, rc_client_get_hardcore_enabled(client) != 0,
        [&](const ClawRAAchievement& item) { callback(&item, context); });
}

void ClawRASetUnlockCallback(ClawRAUnlockCallback callback) {
    std::lock_guard lock(g_unlockMutex);
    g_unlockCallback = callback;
}

void ClawRALoginWithPassword(const char* username,
                             const char* password,
                             ClawRALoginCallback callback,
                             void* context) {
    rc_client_t* client = EnsureClient();
    if (!client || !username || !password) {
        if (callback) callback(false, "", "", "", 0, 0, "Invalid RetroAchievements credentials.", context);
        return;
    }
    auto* ctx = new LoginContext{callback, context};
    rc_client_begin_login_with_password(client, username, password, LoginDoneCallback, ctx);
}

void ClawRALoginWithToken(const char* username,
                          const char* token,
                          ClawRALoginCallback callback,
                          void* context) {
    rc_client_t* client = EnsureClient();
    if (!client || !username || !token) {
        if (callback) callback(false, "", "", "", 0, 0, "Missing RetroAchievements session token.", context);
        return;
    }
    auto* ctx = new LoginContext{callback, context};
    rc_client_begin_login_with_token(client, username, token, LoginDoneCallback, ctx);
}

void ClawRALogout(void) {
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (client) {
        std::lock_guard gameLock(g_loadedGameMutex);
        rc_client_logout(client);
    }
    std::lock_guard memLock(g_memoryMutex);
    g_memoryBlocks.clear();
}

void ClawRALoadGame(uint32_t consoleID,
                    const char* romPath,
                    ClawRAGameLoadCallback callback,
                    void* context) {
    rc_client_t* client = EnsureClient();
    if (!client || !romPath || !*romPath) {
        if (callback) callback(false, 0, "", 0, 0, 0, 0, "ROM path unavailable.", context);
        return;
    }
    ClawRetroMemSnapshot snap{};
    if (!ClawRetroSnapshotMemory(&snap)) {
        if (callback) callback(false, 0, "", 0, 0, 0, 0, "Core memory is not initialized yet.", context);
        return;
    }
    auto built = BuildMemoryBlocks(consoleID, snap);
    {
        std::lock_guard lock(g_memoryMutex);
        g_memoryBlocks = std::move(built);
    }
    rc_client_set_hardcore_enabled(client, g_hardcoreEnabled.load(std::memory_order_acquire) ? 1 : 0);
    auto* ctx = new GameLoadContext{callback, context};
    std::lock_guard gameLock(g_loadedGameMutex); // Loading unloads the previous game.
    rc_client_begin_identify_and_load_game(client, consoleID, romPath, nullptr, 0, GameLoadDoneCallback, ctx);
}

void ClawRAUnloadGame(void) {
    {
        std::lock_guard lock(g_memoryMutex);
        g_memoryBlocks.clear();
    }
    rc_client_t* client = nullptr;
    {
        std::lock_guard lock(g_clientMutex);
        client = g_client;
    }
    if (client) {
        std::lock_guard gameLock(g_loadedGameMutex);
        rc_client_unload_game(client);
    }
}
