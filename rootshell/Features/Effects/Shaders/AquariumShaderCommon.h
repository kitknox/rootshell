// AquariumShaderCommon.h
// rootshell
// Records, noise and water optics shared by the aquarium shaders.
// All temporal frequencies are integer multiples of 1/256. The Swift clock can
// wrap at 512*pi without a discontinuity or loss of long-session float precision.

#pragma once
#include <metal_stdlib>
using namespace metal;

struct AQVertex { float4 position; float4 normal; float4 uv; float4 pivot; };
struct AQInstance { float4x4 model; float4 parameters; float4 detail; };
struct AQReefItem { float4x4 model; float4 shape; float4 base; float4 accent; };
struct AQBranch { float4 start; float4 end; float4 growth; };
struct AQFrond { float4 root; float4 direction; float4 style; };
struct AQUniforms {
    float4x4 viewProjection;
    float4x4 keyProjection;
    float4x4 skyProjection;
    float4 camera;       // eye; w time
    float4 light;        // toward the light; w strength
    float4 sky;          // reef sample: sky direction; w weight
    float4 lightColor;   // rgb; w caustics
    float4 water;        // rgb scatter; w haze density
    float4 fill;         // rgb ambient; w shafts
    float4 grade;        // exposure, saturation, bloom, warm-up fade
    float4 composition;  // intensity, reading protection, light theme, current
    float4 frame;        // half width, half height, upward shift, shadow texel
    float4 plate;        // shown plate scale xy; next plate scale xy
    float4 blend;        // next plate share, visible height fraction
};
struct AQScreen { float4 position [[position]]; float2 uv; };

constant float aqSurfaceHeight = 5.7f;
constant float aqFloorHeight = -2.75f;
constant float3 aqLuma = float3(0.2126f, 0.7152f, 0.0722f);

// MARK: Noise

static inline uint3 aqPcg(uint3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    return v;
}
static inline float3 aqHash3(int3 p) { return float3(aqPcg(uint3(p))) * (1.0f / 4294967295.0f); }
static inline float aqHash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031f);
    q += dot(q, q.yzx + 33.33f);
    return fract((q.x + q.y) * q.z);
}
static inline float aqLattice(int3 i, float3 f, int3 o) {
    return dot(aqHash3(i + o) * 2.0f - 1.0f, f - float3(o));
}
/// Gradient noise, roughly -1...1.
static inline float aqNoise(float3 p) {
    float3 fl = floor(p), f = p - fl;
    int3 i = int3(fl);
    float3 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    return mix(mix(mix(aqLattice(i, f, int3(0,0,0)), aqLattice(i, f, int3(1,0,0)), u.x),
                   mix(aqLattice(i, f, int3(0,1,0)), aqLattice(i, f, int3(1,1,0)), u.x), u.y),
               mix(mix(aqLattice(i, f, int3(0,0,1)), aqLattice(i, f, int3(1,0,1)), u.x),
                   mix(aqLattice(i, f, int3(0,1,1)), aqLattice(i, f, int3(1,1,1)), u.x), u.y), u.z) * 1.15f;
}
static inline float aqFbm(float3 p, int octaves) {
    float sum = 0, gain = 0.5f;
    for (int i = 0; i < octaves; ++i) {
        sum += aqNoise(p) * gain;
        p = float3(p.y * 1.6f + p.z * 1.2f, p.z * 1.6f - p.x * 1.2f, p.x * 1.6f - p.y * 1.2f) + 7.31f;
        gain *= 0.5f;
    }
    return sum;
}
/// Nearest and second-nearest feature distances, and the nearest cell's random value.
static inline float3 aqCells(float3 p) {
    float3 fl = floor(p), f = p - fl;
    int3 i = int3(fl);
    float2 best = float2(8);
    float id = 0;
    for (int z = -1; z <= 1; ++z) for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x) {
        int3 o = int3(x, y, z);
        float3 h = aqHash3(i + o);
        float3 d = float3(o) + 0.12f + h * 0.76f - f;
        float q = dot(d, d);
        if (q < best.x) { best.y = best.x; best.x = q; id = fract(h.x * 17.0f + h.y * 5.0f); }
        else if (q < best.y) best.y = q;
    }
    return float3(sqrt(best), id);
}
static inline float aqBand(float x, float center, float width, float feather) {
    return 1.0f - smoothstep(width, width + feather, abs(x - center));
}

// MARK: Water

/// Share of light left after crossing `distance` of water. Red goes first, and
/// whatever color the water scatters travels farthest.
static inline float3 aqTransmit(float distance, constant AQUniforms &u) {
    float3 w = u.water.rgb / max(max(u.water.r, max(u.water.g, u.water.b)), 1e-4f);
    float3 sigma = u.water.w * (0.80f + 0.85f * (1.0f - w));
    float d = max(distance - 13.0f, 0.0f);
    return exp(-sigma * d * (0.72f + d * 0.085f));
}
/// Color of open water along a view direction: deep below, lit from above.
static inline float3 aqWater(float3 dir, constant AQUniforms &u) {
    float up = dir.y;
    float rise = smoothstep(-0.30f, 0.26f, up);
    float3 color = u.water.rgb * mix(0.13f, 0.88f, rise * rise);
    float glow = saturate(dot(normalize(dir.xz + float2(0, -1e-4f)), normalize(float2(u.light.x * 0.55f, -1.0f))));
    float lobe = exp(-(1.0f - glow) * 26.0f) * smoothstep(-0.22f, 0.24f, up);
    return color + (u.water.rgb * 0.75f + u.lightColor.rgb * 0.055f) * lobe * u.light.w;
}
/// Light arriving from a direction at a point in the water: the bright window
/// overhead, dimmer water around it, sand glow below.
static inline float3 aqEnvironment(float3 dir, constant AQUniforms &u) {
    float window = smoothstep(0.50f, 0.86f, dir.y);
    float3 above = u.fill.rgb * 1.15f + u.lightColor.rgb * (0.10f + 1.15f * window) * u.light.w;
    float3 beside = u.water.rgb * 1.1f + u.fill.rgb * 0.40f;
    float3 below = (u.fill.rgb * 0.55f + u.lightColor.rgb * 0.20f * u.light.w) * float3(0.62f, 0.60f, 0.50f);
    return dir.y > 0 ? mix(beside, above, smoothstep(0.0f, 0.75f, dir.y)) : mix(beside, below, smoothstep(0.0f, 0.8f, -dir.y));
}
/// Point on the water surface a light ray through `world` came from.
static inline float2 aqSurfacePoint(float3 world, float3 light) {
    return world.xz + light.xz * ((aqSurfaceHeight - world.y) / max(light.y, 0.35f));
}
