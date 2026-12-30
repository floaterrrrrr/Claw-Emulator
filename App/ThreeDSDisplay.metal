// SPDX-License-Identifier: GPL-3.0-or-later
#include <metal_stdlib>
using namespace metal;

constexpr sampler linearEdge(coord::normalized, address::clamp_to_edge, filter::linear);
// Color math is half. Coordinates and texel offsets stay in float: half has 11
// significant bits, which cannot address a texel in a large texture.
inline half luma(half3 c) { return dot(c, half3(0.299h, 0.587h, 0.114h)); }

// Perceptually encoded guest RGB. Keep flat areas and thin HUD lines intact.
kernel void clawColor(texture2d<half, access::sample> src [[texture(0)]],
                      texture2d<half, access::write> dst [[texture(1)]],
                      constant uint& fxaa [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    const uint2 size(dst.get_width(), dst.get_height());
    if (any(p >= size)) return;
    const float2 uv = (float2(p) + 0.5f) / float2(size);
    const half3 center = src.sample(linearEdge, uv).rgb;
    if (!fxaa) { dst.write(half4(center, 1.0h), p); return; }
    const float2 px = 1.0f / float2(src.get_width(), src.get_height());
    const half nw = luma(src.sample(linearEdge, uv + px * float2(-1,-1)).rgb);
    const half ne = luma(src.sample(linearEdge, uv + px * float2( 1,-1)).rgb);
    const half sw = luma(src.sample(linearEdge, uv + px * float2(-1, 1)).rgb);
    const half se = luma(src.sample(linearEdge, uv + px * float2( 1, 1)).rgb);
    const half middle = luma(center);
    const half lo = min(middle, min(min(nw, ne), min(sw, se)));
    const half hi = max(middle, max(max(nw, ne), max(sw, se)));
    if (hi - lo < max(0.04h, hi * 0.125h)) { dst.write(half4(center, 1.0h), p); return; }
    // The edge direction becomes a texel offset, so it is computed in float.
    const float4 corner(nw, ne, sw, se);
    float2 dir = float2(corner.z + corner.w - corner.x - corner.y,
                        corner.x + corner.z - corner.y - corner.w);
    const float reduce = max((corner.x + corner.y + corner.z + corner.w) * 0.03125f, 0.0078125f);
    dir = clamp(dir / (min(abs(dir.x), abs(dir.y)) + reduce), -6.0f, 6.0f) * px;
    const half3 a = 0.5h * (src.sample(linearEdge, uv - dir / 6.0f).rgb +
                            src.sample(linearEdge, uv + dir / 6.0f).rgb);
    const half3 b = 0.5h * a + 0.25h * (src.sample(linearEdge, uv - dir * 0.5f).rgb +
                                        src.sample(linearEdge, uv + dir * 0.5f).rgb);
    const half blended = luma(b);
    dst.write(half4(blended < lo || blended > hi ? a : b, 1.0h), p);
}

// The motion search compares costs that differ by less than half can hold. With
// half samples, luma or differences, up to 6% of blocks chose another vector in
// Tests/display_shader_tests.cpp, so all of it stays in float.
inline float exactLuma(float3 c) { return dot(c, float3(0.299f, 0.587f, 0.114f)); }
inline float4 tile(texture2d<float, access::sample> src, float2 uv, float2 px) {
    return float4(exactLuma(src.sample(linearEdge, uv + px * float2(-2,-2)).rgb),
                  exactLuma(src.sample(linearEdge, uv + px * float2( 2,-2)).rgb),
                  exactLuma(src.sample(linearEdge, uv + px * float2(-2, 2)).rgb),
                  exactLuma(src.sample(linearEdge, uv + px * float2( 2, 2)).rgb));
}

inline float difference(float4 a, float4 b) {
    return dot(abs(a - b), float4(0.25f));
}

// Blocks search alone, so repeated detail can send neighbors in different
// directions, which tears the generated frame. Take the 3x3 vector median from
// the threadgroup, but only where it also explains this block's own pixels.
// That keeps the edges of moving platforms and still HUD labels sharp.
constant float medianTolerance = 0.05f;
struct Neighbors { short2 vectors[9]; int count; };
inline int spread(Neighbors n, short2 v) {
    int total = 0;
    for (int i = 0; i < n.count; ++i)
        total += abs(int(v.x) - int(n.vectors[i].x)) + abs(int(v.y) - int(n.vectors[i].y));
    return total;
}
inline short2 medianVector(Neighbors n, short2 own) {
    // The block's own vector wins a tie.
    short2 middle = own;
    int least = spread(n, own);
    if (least == 0) return own;
    for (int i = 0; i < n.count; ++i) {
        const int total = spread(n, n.vectors[i]);
        if (total < least) { least = total; middle = n.vectors[i]; }
    }
    return middle;
}

// One search per 8x8 block. Vectors point from current pixels back into the
// previous frame in pixels. The descriptor scales both axes by +1.
// Discount strong matches so a pan does not look like a scene cut.
// The 64 blocks of a threadgroup are added up locally, so the shared counters
// take three atomic writes per threadgroup instead of three per block.
[[max_total_threads_per_threadgroup(64)]]
kernel void clawFlow(texture2d<float, access::sample> prev [[texture(0)]],
                     texture2d<float, access::sample> curr [[texture(1)]],
                     texture2d<half, access::write> motion [[texture(2)]],
                     device atomic_uint* sad [[buffer(0)]], uint2 block [[thread_position_in_grid]],
                     uint thread_index [[thread_index_in_threadgroup]],
                     uint2 local [[thread_position_in_threadgroup]],
                     uint2 group_size [[threads_per_threadgroup]]) {
    threadgroup uint3 partial[64];
    threadgroup short2 searched[64];
    threadgroup short2 smoothed[64];
    const uint2 size(curr.get_width(), curr.get_height());
    const uint2 origin = block * 8u;
    const bool inside = all(origin < size);
    const float2 px = 1.0f / float2(size);
    const float2 uv = (float2(origin) + 4.0f) * px;
    uint3 sums(0u);
    float4 reference(0.0f);
    float match = 0.0f;
    short2 chosen(0);
    // Blocks past the edge add zero. They must still reach the barriers below.
    if (inside) {
        reference = tile(curr, uv, px);
        const float4 original = tile(prev, uv, px);
        float best = difference(reference, original);
        const float raw = best;
        match = raw;
        int2 offset(0);
        for (int stride = 8; stride > 0 && best > 0.012f; stride >>= 1) {
            const int2 base = offset;
            for (int y = -1; y <= 1; ++y) {
                for (int x = -1; x <= 1; ++x) {
                    if (x == 0 && y == 0) continue;
                    const int2 candidate = base + int2(x,y) * stride;
                    const float4 other = tile(prev, uv + float2(candidate) * px, px);
                    const float error = difference(reference, other);
                    const float cost = error + 0.001f * float(abs(candidate.x) + abs(candidate.y));
                    if (cost < best) { best = cost; match = error; offset = candidate; }
                }
            }
        }
        // Reject weak matches: unrelated scenes can have a low minimum by chance.
        const float residual = best < 0.10f ? best : raw;
        // Global luma detects fades even when matching finds another dark block.
        const float4 weight(255.0f / 4.0f);
        sums = uint3(uint(round(residual * 255.0f)),
                     uint(round(dot(original, weight))),
                     uint(round(dot(reference, weight))));
        chosen = short2(offset);
    }
    // The sums above come from the search alone, so scene cuts and pacing do
    // not depend on the smoothing.
    partial[thread_index] = sums;
    searched[thread_index] = chosen;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // The last block of this threadgroup that is inside the image.
    const int2 last = int2(min(group_size - 1u, (size - 1u) / 8u - (block - local)));
    for (int step = 0; step < 2; ++step) {
        if (inside) {
            Neighbors near;
            near.count = 0;
            for (int y = -1; y <= 1; ++y)
                for (int x = -1; x <= 1; ++x) {
                    const int2 at = int2(local) + int2(x,y);
                    if (at.x < 0 || at.y < 0 || at.x > last.x || at.y > last.y) continue;
                    const uint index = uint(at.y) * group_size.x + uint(at.x);
                    near.vectors[near.count++] = step == 0 ? searched[index] : smoothed[index];
                }
            const short2 middle = medianVector(near, chosen);
            if (middle.x != chosen.x || middle.y != chosen.y) {
                const float error = difference(reference, tile(prev, uv + float2(middle) * px, px));
                if (error <= match + medianTolerance) { chosen = middle; match = error; }
            }
        }
        if (step == 0) {
            smoothed[thread_index] = chosen;
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
    }
    if (inside) {
        // Whole pixels up to 15, exact in the RG16Float texture.
        const half4 displacement(half2(chosen), 0.0h, 0.0h);
        for (uint y = 0; y < 8; ++y)
            for (uint x = 0; x < 8; ++x) {
                const uint2 at = origin + uint2(x,y);
                if (all(at < size)) motion.write(displacement, at);
            }
    }
    if (thread_index != 0) return;
    uint3 total(0u);
    const uint count = group_size.x * group_size.y;
    for (uint i = 0; i < count; ++i) total += partial[i];
    atomic_fetch_add_explicit(sad, total.x, memory_order_relaxed);
    atomic_fetch_add_explicit(sad + 1, total.y, memory_order_relaxed);
    atomic_fetch_add_explicit(sad + 2, total.z, memory_order_relaxed);
}
