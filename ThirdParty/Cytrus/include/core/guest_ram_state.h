// Copyright 2026 Claw contributors
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <cstddef>
#include <vector>
#include "common/common_types.h"

namespace Memory {

/// Saves or loads one RAM block of a save state.
///
/// `stored` is the size of the block in the state and `usable` is the part this console has. They
/// differ only when an Old 3DS session loads a state with New 3DS RAM. The rest of the block is
/// then read and dropped: the fields after it stay aligned, and the unused half of FCRAM is not
/// written, so it keeps taking up no physical memory.
///
/// `transfer(void*, std::size_t)` moves raw bytes to or from the archive.
template <typename Transfer>
void TransferGuestRam(Transfer&& transfer, u8* ram, std::size_t stored, std::size_t usable) {
    const std::size_t kept = std::min(stored, usable);
    transfer(ram, kept);

    std::size_t remaining = stored - kept;
    if (remaining == 0) {
        return;
    }
    std::vector<u8> dropped(std::min<std::size_t>(remaining, 64 * 1024));
    while (remaining > 0) {
        const std::size_t amount = std::min(remaining, dropped.size());
        transfer(dropped.data(), amount);
        remaining -= amount;
    }
}

} // namespace Memory
