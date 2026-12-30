// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstdint>
#include <cstring>
#include "core/arm/fastinterp/fastinterp_types.h"

namespace Core::FastInterp {

// ============================================================================
// TLB-Style Block Cache
// ============================================================================
// Fixed-size, 4-way set-associative block cache (chosen over unordered_map for
// O(1) lookups with no per-entry allocation), with LRU replacement.

/// Number of sets in the cache (power of 2)
/// 4096 sets * 4 ways * ~808 bytes per block = ~13 MB per core
constexpr size_t CACHE_SETS = 4096;

/// Number of ways per set (associativity)
constexpr size_t CACHE_WAYS = 4;

/// Total number of cache entries
constexpr size_t CACHE_SIZE = CACHE_SETS * CACHE_WAYS;

/// Invalid tag marker (a guest PC of 0xFFFFFFFF can never be a real block start)
constexpr u32 INVALID_TAG = 0xFFFFFFFF;

/// Decides when a cached block must be compared with guest memory again.
///
/// Within one epoch, the only writer that can change code is this CPU's own
/// direct store. Such stores test Contains() and advance the epoch on a hit.
/// Every other writer (SVC, DMA, GPU, cheat, state restore, remap, the other
/// core) runs outside Dispatch or behind a slow access, and each of those
/// boundaries advances the epoch. No such writer has to report its range, so
/// one that uses a raw host pointer cannot leave stale code behind.
class CodeTracker {
public:
    u64 Epoch() const {
        return epoch_;
    }
    void Advance() {
        ++epoch_;
    }

    /// Record a host page that backs decoded code. Host pages identify physical
    /// memory, so a store through any virtual alias finds the same entry.
    void Mark(const u8* page) {
        pages_[Index(page)] = 1;
    }
    /// Collisions only cause an unnecessary comparison, never a missed one.
    bool Contains(const u8* page) const {
        return pages_[Index(page)] != 0;
    }

    /// Only valid together with BlockCache::Clear().
    void Clear() {
        pages_.fill(0);
        Advance();
    }

private:
    // One entry per 4 KiB page of 256 MiB, the largest FCRAM.
    static constexpr size_t PAGES = size_t{1} << 16;
    static size_t Index(const u8* page) {
        return (reinterpret_cast<std::uintptr_t>(page) >> FASTINTERP_PAGE_BITS) & (PAGES - 1);
    }

    u64 epoch_{1};
    std::array<u8, PAGES> pages_{};
};

/// Set-associative block cache with LRU replacement
class BlockCache {
public:
    BlockCache() {
        Clear();
    }

    /// Clear all cache entries
    void Clear() {
        tags_.fill(INVALID_TAG);
        for (auto& block : blocks_) {
            block.inst_count = 0;
            block.chain_target = nullptr; // Prevent dangling pointers
        }
        std::memset(lru_state_.data(), 0, lru_state_.size());
    }

    /// Invalidate cache entries whose decoded range intersects [start_addr, start_addr+length)
    void InvalidateRange(u32 start_addr, std::size_t length) {
        if (length == 0) {
            return;
        }
        constexpr u64 address_space = u64{1} << 32;
        const u64 end_addr = length >= address_space - start_addr
                                 ? address_space : static_cast<u64>(start_addr) + length;
        // A final halfword/word at the top of memory has an exclusive end
        // of zero in the guest. Count it as 2^32 when testing for overlap.
        const auto overlaps = [start_addr](const BasicBlock& block) {
            return block.end_pc > start_addr || block.end_pc < block.start_pc;
        };

        // CRO relocation and instruction-cache SVCs frequently patch only one
        // word. Every overlapping decoded block starts within this bounded
        // window. Probe those exact hashed PCs rather than
        // fetching 16K block headers spread over ~13 MB for each patched word.
        const u32 first_start = start_addr >= MAX_BLOCK_GUEST_BYTES
                                    ? start_addr - MAX_BLOCK_GUEST_BYTES + 1
                                    : 0;
        if (length <= 256) {
            for (u64 pc = first_start; pc < end_addr && pc < INVALID_TAG; ++pc) {
                const u32 base = GetSetIndex(static_cast<u32>(pc)) * CACHE_WAYS;
                for (u32 way = 0; way < CACHE_WAYS; ++way) {
                    const u32 index = base + way;
                    if (tags_[index] == pc && overlaps(blocks_[index])) {
                        InvalidateEntry(index);
                    }
                }
            }
            return;
        }

        // Larger invalidations scan the compact tag array first. Only possible
        // overlaps fetch a block header; unrelated instructions stay cached.
        for (size_t i = 0; i < CACHE_SIZE; ++i) {
            if (tags_[i] == INVALID_TAG || tags_[i] < first_start || tags_[i] >= end_addr) {
                continue;
            }
            if (overlaps(blocks_[i])) {
                InvalidateEntry(i);
            }
        }
    }

    /// Look up a block by PC (returns nullptr if not found)
    BasicBlock* Lookup(u32 pc) {
        if (pc == INVALID_TAG)
            return nullptr;
        u32 set_idx = GetSetIndex(pc);
        u32 base = set_idx * CACHE_WAYS;

        for (u32 way = 0; way < CACHE_WAYS; ++way) {
            if (tags_[base + way] == pc) {
                UpdateLRU(set_idx, way);
                return &blocks_[base + way];
            }
        }
        return nullptr;
    }

    /// Look up a block, allocating an LRU victim on miss; sets was_hit
    BasicBlock* LookupOrAllocate(u32 pc, bool& was_hit) {
        u32 set_idx = GetSetIndex(pc);
        u32 base = set_idx * CACHE_WAYS;

        for (u32 way = 0; way < CACHE_WAYS; ++way) {
            if (tags_[base + way] == pc) {
                UpdateLRU(set_idx, way);
                was_hit = true;
                return &blocks_[base + way];
            }
        }

        was_hit = false;
        u32 victim_way = GetLRUVictim(set_idx);
        BasicBlock& block = blocks_[base + victim_way];

        tags_[base + victim_way] = pc;
        block.start_pc = pc;
        block.end_pc = pc;
        block.inst_count = 0;
        block.exec_count = 0;
        block.code_valid = false;
        block.flags = 0;
        block.chain_target = nullptr;

        UpdateLRU(set_idx, victim_way);
        return &block;
    }

private:
    void InvalidateEntry(size_t index) {
        tags_[index] = INVALID_TAG;
        // Poison surviving chain pointers, preserving the execution guard.
        blocks_[index].inst_count = 0;
        blocks_[index].chain_target = nullptr;
    }

    /// Hash a PC to a set index. Multiply-xor-shift spreads the aligned,
    /// clustered PCs of real code across sets better than bit extraction.
    static u32 GetSetIndex(u32 pc) {
        constexpr u32 HASH_MULT = 0x9E3779B9; // 2^32 / golden ratio
        u32 hash = pc * HASH_MULT;
        hash ^= (hash >> 16);
        return (hash >> 4) & (CACHE_SETS - 1);
    }

    /// Update LRU state when way is accessed
    void UpdateLRU(u32 set_idx, u32 accessed_way) {
        // Simple pseudo-LRU using a 4-bit field per set
        // Bit i is set if way i was recently used
        u8& lru = lru_state_[set_idx];
        lru |= (1 << accessed_way);
        if (lru == 0x0F) {
            // All ways recently used, clear except accessed
            lru = (1 << accessed_way);
        }
    }

    /// Get LRU victim for eviction
    u32 GetLRUVictim(u32 set_idx) {
        u8 lru = lru_state_[set_idx];
        // Find first way that wasn't recently used
        for (u32 way = 0; way < CACHE_WAYS; ++way) {
            if (!(lru & (1 << way))) {
                return way;
            }
        }
        // All recently used, pick way 0
        return 0;
    }

    // Tags hold the full PC, so a match needs no start_pc re-check. Split from
    // the blocks (structure-of-arrays): a 4-way set probe touches one cache
    // line of tags instead of 4 far-apart block headers.
    std::array<u32, CACHE_SIZE> tags_;
    std::array<BasicBlock, CACHE_SIZE> blocks_;
    std::array<u8, CACHE_SETS> lru_state_;
};

} // namespace Core::FastInterp
