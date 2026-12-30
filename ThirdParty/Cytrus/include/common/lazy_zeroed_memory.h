// Copyright 2026 Claw contributors
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstddef>
#include <new>
#include "common/common_types.h"

#ifdef _WIN32
#include <cstdlib>
#else
#include <sys/mman.h>
#endif

namespace Common {

/// A zero-filled buffer whose pages take up physical memory only after they are touched.
///
/// make_unique<u8[]> writes zeros to the entire buffer, so all of it counts against the memory
/// limit of an iPhone app at once. An anonymous mapping reads as zero without that write.
class LazyZeroedMemory {
public:
    explicit LazyZeroedMemory(std::size_t size_) : size{size_} {
#ifdef _WIN32
        data = static_cast<u8*>(std::calloc(size, 1));
        if (!data) {
            throw std::bad_alloc{};
        }
#else
        void* const mapping =
            mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (mapping == MAP_FAILED) {
            throw std::bad_alloc{};
        }
        data = static_cast<u8*>(mapping);
#endif
    }

    ~LazyZeroedMemory() {
#ifdef _WIN32
        std::free(data);
#else
        munmap(data, size);
#endif
    }

    LazyZeroedMemory(const LazyZeroedMemory&) = delete;
    LazyZeroedMemory& operator=(const LazyZeroedMemory&) = delete;

    u8* get() {
        return data;
    }

    const u8* get() const {
        return data;
    }

private:
    u8* data{};
    std::size_t size{};
};

} // namespace Common
