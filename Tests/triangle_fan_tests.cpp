// SPDX-License-Identifier: GPL-3.0-or-later
#include "video_core/renderer_vulkan/triangle_fan.h"
#include <array>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>

using namespace Vulkan::TriangleFan;
using Triangles = std::vector<std::array<u32, 3>>;

static void Check(bool ok, const char* what) {
    if (!ok) {
        std::printf("FAIL: %s\n", what);
        std::exit(1);
    }
}

// The fan case of Pica::PrimitiveAssembler::SubmitVertex.
static Triangles Software(const std::vector<u32>& vertices) {
    Triangles out;
    std::array<u32, 2> buffer{};
    int buffer_index = 0;
    bool strip_ready = false;
    for (u32 vertex : vertices) {
        if (strip_ready) out.push_back({buffer[0], buffer[1], vertex});
        buffer[buffer_index] = vertex;
        strip_ready |= buffer_index == 1;
        buffer_index = 1;
    }
    return out;
}

template <typename Out, typename Source>
static Triangles Convert(u32 count, Source source) {
    const u32 size = ListIndexCount(count);
    std::vector<Out> list(size + 4, Out(0xABCD)); // The guard catches writes past the end.
    WriteList(list.data(), count, source);
    for (u32 i = size; i < list.size(); ++i) Check(list[i] == Out(0xABCD), "wrote past the list");
    Triangles out;
    for (u32 i = 0; i < size; i += 3) out.push_back({list[i], list[i + 1], list[i + 2]});
    return out;
}

template <typename Guest>
static void Indexed(const std::vector<Guest>& guest, const char* what) {
    const std::vector<u32> wide(guest.begin(), guest.end());
    const auto source = [&](u32 i) { return guest.at(i); };
    const u32 count = static_cast<u32>(guest.size());
    Check(Convert<u16>(count, source) == Software(wide), what);
    Check(Convert<u32>(count, source) == Software(wide), what);
}

int main() {
    const auto sequence = [](u32 i) { return i; };
    Check(Convert<u16>(5, sequence) == Triangles{{0, 1, 2}, {0, 2, 3}, {0, 3, 4}}, "unindexed fan");
    Check(Convert<u16>(3, sequence) == Triangles{{0, 1, 2}}, "single triangle");
    Indexed<u8>({7, 3, 255, 0, 9}, "u8 fan");
    Indexed<u16>({700, 3, 65534, 0, 9}, "u16 fan");
    Indexed<u16>({4, 4, 4, 5, 4, 6}, "repeated vertices");

    // Fewer than three vertices draw nothing and stay with the software assembler.
    for (u32 count = 0; count < 3; ++count) {
        Check(!CanConvert(count) && ListIndexCount(count) == 0, "degenerate fan is not converted");
        Check(Convert<u16>(count, sequence).empty(), "degenerate fan writes nothing");
    }
    Check(CanConvert(3) && CanConvert(MAX_VERTICES) && !CanConvert(MAX_VERTICES + 1), "limits");
    Check(!CanConvert(0xFFFFFFFF), "a garbage count is not converted");
    Check(u64{ListIndexCount(MAX_VERTICES)} * 4 <= 16u << 20, "largest list fits the stream buffer");

    // 0xFFFF is a vertex, not a restart, and must be stored in 32 bits.
    Check(!NeedsWideIndices(0xFFFE) && NeedsWideIndices(0xFFFF) && NeedsWideIndices(0x10000), "width");
    Indexed<u16>({1, 0xFFFF, 2, 3, 0xFFFF}, "0xFFFF is an ordinary vertex");
    const u32 many = 0x10003;
    Check(Convert<u32>(many, sequence).back() == std::array<u32, 3>{0, many - 2, many - 1},
          "fan past 16 bits");

    // Winding: every triangle of a convex fan turns the way the fan does.
    constexpr std::array<std::array<int, 2>, 6> hexagon{{{2, 0}, {1, 2}, {-1, 2}, {-2, 0}, {-1, -2}, {1, -2}}};
    for (bool clockwise : {false, true}) {
        const auto list = Convert<u16>(6, [&](u32 i) { return clockwise ? (6 - i) % 6 : i; });
        Check(list.size() == 4, "hexagon size");
        for (const auto& t : list) {
            const auto &a = hexagon[t[0]], &b = hexagon[t[1]], &c = hexagon[t[2]];
            const int area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
            Check(clockwise ? area < 0 : area > 0, "winding");
            Check(t[0] == 0, "v0 stays the first vertex");
        }
    }

    std::mt19937 random(1);
    for (int run = 0; run < 2000; ++run) {
        std::vector<u8> bytes(random() % 300);
        std::vector<u16> shorts(random() % 300);
        for (auto& v : bytes) v = static_cast<u8>(random());
        for (auto& v : shorts) v = static_cast<u16>(random());
        Indexed(bytes, "random u8 fan");
        Indexed(shorts, "random u16 fan");
    }
    std::puts("PASS: triangle fans match the software assembler");
}
