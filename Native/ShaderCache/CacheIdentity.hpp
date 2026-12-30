// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <cstdint>
#include <initializer_list>
#include <cstring>
#include <span>
#include <string_view>
#if defined(__APPLE__) && CLAW_ENABLE_METALFX
#include <CoreFoundation/CoreFoundation.h>
#endif

namespace Claw::ShaderCache {
// Non-cryptographic checksum over local cache bytes. Never used to select a shader.
inline uint64_t Digest(std::span<const uint8_t> bytes, uint64_t seed = 14695981039346656037ULL) {
    constexpr uint64_t prime = 1099511628211ULL;
    uint64_t hash = seed ^ bytes.size();
    while (bytes.size() >= 8) {
        uint64_t word;
        std::memcpy(&word, bytes.data(), sizeof(word));
        hash = (hash ^ word) * prime;
        bytes = bytes.subspan(8);
    }
    for (auto byte : bytes) hash = (hash ^ byte) * prime;
    return hash;
}

inline uint64_t Tag(std::string_view text, uint64_t seed) {
    return Digest({reinterpret_cast<const uint8_t*>(text.data()), text.size()}, seed);
}

inline uint64_t AppVersion() {
    static const auto version = [] {
        uint64_t key = 2; // Claw shader ABI
#if defined(__APPLE__) && CLAW_ENABLE_METALFX
        if (auto bundle = CFBundleGetMainBundle()) {
            for (auto name : {CFSTR("CFBundleShortVersionString"), CFSTR("CFBundleVersion")}) {
                auto value = CFBundleGetValueForInfoDictionaryKey(bundle, name);
                char text[128]{};
                if (value && CFGetTypeID(value) == CFStringGetTypeID() &&
                    CFStringGetCString(static_cast<CFStringRef>(value), text, sizeof(text),
                                       kCFStringEncodingUTF8))
                    key = Tag(text, key);
            }
        }
#endif
        return key;
    }();
    return version;
}

inline uint64_t DeviceVersion(uint64_t app, std::string_view engine, uint32_t vendor,
                              uint32_t device, uint32_t driver, std::span<const uint8_t> uuid) {
    const uint32_t ids[]{vendor, device, driver};
    return Digest(uuid, Digest({reinterpret_cast<const uint8_t*>(ids), sizeof(ids)}, Tag(engine, app)));
}
} // namespace Claw::ShaderCache
