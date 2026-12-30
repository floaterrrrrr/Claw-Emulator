// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "common/common_types.h"

namespace Vulkan::TriangleFan {

/// Larger fans stay on the software path. Their list could outgrow the stream buffer.
constexpr u32 MAX_VERTICES = 1u << 20;

/// Fans of one or two vertices draw nothing by themselves, but the guest can
/// continue them in its next draw. Only the software assembler keeps them.
constexpr bool CanConvert(u32 num_vertices) {
    return num_vertices >= 3 && num_vertices <= MAX_VERTICES;
}

constexpr u32 ListIndexCount(u32 num_vertices) {
    return num_vertices < 3 ? 0 : (num_vertices - 2) * 3;
}

/// The PICA has no primitive restart, so 0xFFFF is an ordinary vertex. Metal can
/// treat a 16-bit 0xFFFF as a restart even when Vulkan has it disabled.
constexpr bool NeedsWideIndices(u32 max_index) {
    return max_index >= 0xFFFF;
}

/// Writes ListIndexCount(num_vertices) indices as (v0, v1, v2), (v0, v2, v3), ...
/// This is the order of Pica::PrimitiveAssembler, which keeps the winding and
/// leaves v0 as the first vertex of each triangle.
template <typename Out, typename Source>
constexpr void WriteList(Out* out, u32 num_vertices, Source&& source) {
    if (num_vertices < 3) {
        return;
    }
    const Out first = static_cast<Out>(source(0));
    Out previous = static_cast<Out>(source(1));
    for (u32 i = 2; i < num_vertices; ++i) {
        const Out current = static_cast<Out>(source(i));
        *out++ = first;
        *out++ = previous;
        *out++ = current;
        previous = current;
    }
}

} // namespace Vulkan::TriangleFan
