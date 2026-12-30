// SPDX-License-Identifier: GPL-3.0-or-later
// Frozen float version of App/ThreeDSDisplay.metal (d6f732e). Test reference only; never built into the app.
#include <metal_stdlib>
using namespace metal;

constexpr sampler linearEdge(coord::normalized, address::clamp_to_edge, filter::linear);
inline float luma(float3 c) { return dot(c, float3(0.299f, 0.587f, 0.114f)); }

// Perceptually encoded guest RGB. Keep flat areas and thin HUD lines intact.
kernel void clawColor(texture2d<float, access::sample> src [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      constant uint& fxaa [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    const uint2 size(dst.get_width(), dst.get_height());
    if (any(p >= size)) return;
    const float2 uv = (float2(p) + 0.5f) / float2(size);
    const float3 center = src.sample(linearEdge, uv).rgb;
    if (!fxaa) { dst.write(float4(center, 1), p); return; }
    const float2 px = 1.0f / float2(src.get_width(), src.get_height());
    float nw = luma(src.sample(linearEdge, uv + px * float2(-1,-1)).rgb);
    float ne = luma(src.sample(linearEdge, uv + px * float2( 1,-1)).rgb);
    float sw = luma(src.sample(linearEdge, uv + px * float2(-1, 1)).rgb);
    float se = luma(src.sample(linearEdge, uv + px * float2( 1, 1)).rgb);
    float lo = min(luma(center), min(min(nw, ne), min(sw, se)));
    float hi = max(luma(center), max(max(nw, ne), max(sw, se)));
    if (hi - lo < max(0.04f, hi * 0.125f)) { dst.write(float4(center, 1), p); return; }
    float2 dir = float2(sw + se - nw - ne, nw + sw - ne - se);
    float reduce = max((nw + ne + sw + se) * 0.03125f, 0.0078125f);
    dir = clamp(dir / (min(abs(dir.x), abs(dir.y)) + reduce), -6.0f, 6.0f) * px;
    float3 a = 0.5f * (src.sample(linearEdge, uv - dir / 6.0f).rgb +
                       src.sample(linearEdge, uv + dir / 6.0f).rgb);
    float3 b = 0.5f * a + 0.25f * (src.sample(linearEdge, uv - dir * 0.5f).rgb +
                                  src.sample(linearEdge, uv + dir * 0.5f).rgb);
    dst.write(float4(luma(b) < lo || luma(b) > hi ? a : b, 1), p);
}

inline float4 tile(texture2d<float, access::sample> src, float2 uv, float2 px) {
    return float4(luma(src.sample(linearEdge, uv + px * float2(-2,-2)).rgb),
                  luma(src.sample(linearEdge, uv + px * float2( 2,-2)).rgb),
                  luma(src.sample(linearEdge, uv + px * float2(-2, 2)).rgb),
                  luma(src.sample(linearEdge, uv + px * float2( 2, 2)).rgb));
}

// One search per 8x8 block. Vectors point from current pixels back into the
// previous frame in pixels. The descriptor scales both axes by +1.
// Discount strong matches so a pan does not look like a scene cut.
kernel void clawFlow(texture2d<float, access::sample> prev [[texture(0)]],
                     texture2d<float, access::sample> curr [[texture(1)]],
                     texture2d<float, access::write> motion [[texture(2)]],
                     device atomic_uint* sad [[buffer(0)]], uint2 block [[thread_position_in_grid]]) {
    uint2 size(curr.get_width(), curr.get_height());
    uint2 origin = block * 8u;
    if (any(origin >= size)) return;
    float2 px = 1.0f / float2(size);
    float2 uv = (float2(origin) + 4.0f) * px;
    float4 reference = tile(curr, uv, px);
    float4 original = tile(prev, uv, px);
    float best = dot(abs(reference - original), float4(0.25f));
    const float raw = best;
    int2 offset(0);
    for (int stride = 8; stride > 0 && best > 0.012f; stride >>= 1) {
        int2 base = offset;
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                if (x == 0 && y == 0) continue;
                int2 candidate = base + int2(x,y) * stride;
                float4 other = tile(prev, uv + float2(candidate) * px, px);
                float cost = dot(abs(reference - other), float4(0.25f)) +
                             0.001f * float(abs(candidate.x) + abs(candidate.y));
                if (cost < best) { best = cost; offset = candidate; }
            }
        }
    }
    // Reject weak matches: unrelated scenes can have a low minimum by chance.
    float residual = best < 0.10f ? best : raw;
    atomic_fetch_add_explicit(sad, uint(round(residual * 255.0f)), memory_order_relaxed);
    // Global luma detects fades even when matching finds another dark block.
    const float4 weight(255.0f / 4.0f);
    atomic_fetch_add_explicit(sad + 1, uint(round(dot(original, weight))), memory_order_relaxed);
    atomic_fetch_add_explicit(sad + 2, uint(round(dot(reference, weight))), memory_order_relaxed);
    for (uint y = 0; y < 8; ++y)
        for (uint x = 0; x < 8; ++x) {
            uint2 at = origin + uint2(x,y);
            if (all(at < size)) motion.write(float4(float2(offset), 0, 0), at);
        }
}
