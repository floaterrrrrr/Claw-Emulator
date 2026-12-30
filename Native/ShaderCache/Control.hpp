// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <atomic>
#include <cstdint>
#include <mutex>
#include <shared_mutex>

namespace Claw::ShaderCache {
// Never wait for cache maintenance on a render thread. Leases are held
// across disk access and speculative compilation, not ordinary draws.
// A clear invalidates queued work and existing disk owners before draining
// running jobs. Old owners cannot republish deleted files on shutdown.
class Control {
    std::atomic<bool> enabled{true}, clearing{};
    std::atomic<uint64_t> epoch{1};
    std::shared_mutex jobs;
    std::mutex maintenance;
public:
    uint64_t Epoch() const { return epoch.load(); }
    bool Allowed(uint64_t token) const {
        return enabled.load() && !clearing.load() && token == Epoch();
    }
    void Enable(bool value) { enabled.store(value); }
    std::shared_lock<std::shared_mutex> Acquire(uint64_t token) {
        if (!Allowed(token)) return {};
        std::shared_lock lease(jobs, std::try_to_lock);
        if (!lease || !Allowed(token)) return {};
        return lease;
    }
    template<class Remove>
    bool Clear(Remove remove) {
        std::lock_guard serialize(maintenance);
        clearing.store(true);
        ++epoch;
        struct Resume {
            std::atomic<bool>& flag;
            ~Resume() { flag.store(false); }
        } resume{clearing};
        std::unique_lock drain(jobs);
        return remove();
    }
};
inline Control control;
} // namespace Claw::ShaderCache
