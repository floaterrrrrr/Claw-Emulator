// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <algorithm>
#include <cstddef>

namespace Vulkan {

// MoltenVK pipeline compilation shares a driver-owned shader library cache.
// Keep shader translation on its separate pool, but admit one pipeline job.
constexpr std::size_t PipelineWorkerCount(bool moltenvk, std::size_t requested) {
    return moltenvk ? 1 : std::max(std::size_t{1}, requested);
}

} // namespace Vulkan
