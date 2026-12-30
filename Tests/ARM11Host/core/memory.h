// SPDX-License-Identifier: GPL-3.0-or-later
// Sparse guest address space. Adjacent guest pages have independent storage
// so a fast-path access crossing a page boundary cannot rely on contiguity.
#pragma once

#include <array>
#include <functional>
#include <memory>
#include <vector>
#include "common/common_types.h"

namespace Memory {
enum class PageType : u8 {
    Unmapped,
    Memory,
    MemoryWatchpoint,
    RasterizerCachedMemory,
    RasterizerCachedMemoryWatchpoint,
};

struct PageTable {
    static constexpr u32 PageBits = 12;
    static constexpr u32 PageSize = 1u << PageBits;
    using Page = std::array<u8, PageSize>;
    std::vector<std::unique_ptr<Page>> storage;
    std::array<u8*, 1u << (32 - PageBits)> pointers{};
    // Mark a null page RasterizerCachedMemory to route it through the hooks as RAM.
    std::array<PageType, 1u << (32 - PageBits)> attributes{};

    auto& GetPointerArray() {
        return pointers;
    }
};

class MemorySystem {
public:
    std::shared_ptr<PageTable> table = std::make_shared<PageTable>();
    std::function<u64(u32)> on_read;
    std::function<void(u32, u64)> on_write;

    u8* Map(u32 addr) {
        auto& page = table->pointers[addr >> PageTable::PageBits];
        if (!page)
            page = table->storage.emplace_back(std::make_unique<PageTable::Page>())->data();
        return page;
    }

    u8 Read8(u32 addr) const { return Read<u8>(addr); }
    u16 Read16(u32 addr) const { return Read<u16>(addr); }
    u32 Read32(u32 addr) const { return Read<u32>(addr); }
    u64 Read64(u32 addr) const { return Read<u64>(addr); }
    void Write8(u32 addr, u8 value) { Write(addr, value); }
    void Write16(u32 addr, u16 value) { Write(addr, value); }
    void Write32(u32 addr, u32 value) { Write(addr, value); }
    void Write64(u32 addr, u64 value) { Write(addr, value); }

    bool WriteExclusive8(u32 a, u8 v, u8 e) { return WriteExclusive(a, v, e); }
    bool WriteExclusive16(u32 a, u16 v, u16 e) { return WriteExclusive(a, v, e); }
    bool WriteExclusive32(u32 a, u32 v, u32 e) { return WriteExclusive(a, v, e); }
    bool WriteExclusive64(u32 a, u64 v, u64 e) { return WriteExclusive(a, v, e); }

private:
    u8* Byte(u32 addr) const {
        auto* page = table->pointers[addr >> PageTable::PageBits];
        return page ? page + (addr % PageTable::PageSize) : nullptr;
    }

    template <class T>
    T Read(u32 addr) const {
        if (!Byte(addr))
            return static_cast<T>(on_read(addr));
        u64 value{};
        for (u32 i = 0; i < sizeof(T); ++i) {
            const u8* p = Byte(addr + i);
            value |= static_cast<u64>(p ? *p : on_read(addr + i) & 0xff) << (8 * i);
        }
        return static_cast<T>(value);
    }

    template <class T>
    void Write(u32 addr, T value) {
        if (!Byte(addr)) {
            on_write(addr, value);
            return;
        }
        for (u32 i = 0; i < sizeof(T); ++i) {
            const u8 byte = static_cast<u8>(value >> (8 * i));
            if (u8* p = Byte(addr + i))
                *p = byte;
            else
                on_write(addr + i, byte);
        }
    }

    template <class T>
    bool WriteExclusive(u32 addr, T value, T expected) {
        if (Read<T>(addr) != expected)
            return false;
        Write(addr, value);
        return true;
    }
};
} // namespace Memory
