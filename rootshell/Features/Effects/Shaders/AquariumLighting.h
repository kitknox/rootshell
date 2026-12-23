// AquariumLighting.h
// rootshell
// Per-frame light for everything that moves: caustics, shadows and water.

#pragma once
#include "AquariumShaderCommon.h"

constant float aqNear = 1.0f;
constant float aqFar = 70.0f;
constant float aqCausticTile = 4.6f;
constant float3 aqForward = float3(0, -0.084075f, -0.996459f);
constant float3 aqUp = float3(0, 0.996459f, -0.084075f);

/// Ray through a screen position, with unit length along the view axis.
static inline float3 aqRay(float2 full, constant AQUniforms &u) {
    float2 ndc = float2(full.x * 2 - 1, 1 - full.y * 2);
    return aqForward + float3(1, 0, 0) * ndc.x * u.frame.x / 16.057f + aqUp * ndc.y * u.frame.y / 16.057f;
}
static inline float aqViewDistance(float depth) {
    return aqNear * aqFar / (aqFar - depth * (aqFar - aqNear));
}

/// Focused sunlight reaching `world`; averages 1.
static inline float aqCaustic(float3 world, texture2d<float> map, float lod, constant AQUniforms &u) {
    constexpr sampler s(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    float2 p = aqSurfacePoint(world, u.light.xyz) / aqCausticTile;
    float sharp = map.sample(s, p, level(lod + 0.8f)).r;
    float broad = map.sample(s, float2(p.x * 0.31f - p.y * 0.22f, p.x * 0.22f + p.y * 0.31f) + 0.37f, level(4.5f)).r;
    return sharp * mix(0.55f, broad, 0.75f);
}
/// The same light split slightly by color, as water does.
static inline float3 aqCausticColor(float3 world, texture2d<float> map, float lod, constant AQUniforms &u) {
    constexpr sampler s(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    float2 p = aqSurfacePoint(world, u.light.xyz) / aqCausticTile;
    float2 split = float2(0.0022f, 0.0012f);
    float3 sharp = float3(map.sample(s, p - split, level(lod + 0.9f)).r, map.sample(s, p, level(lod + 0.9f)).r, map.sample(s, p + split, level(lod + 0.9f)).r);
    float broad = map.sample(s, float2(p.x * 0.31f - p.y * 0.22f, p.x * 0.22f + p.y * 0.31f) + 0.37f, level(4.5f)).r;
    return sharp * mix(0.55f, broad, 0.75f);
}
static inline float3 aqCausticLight(float3 c, constant AQUniforms &u) {
    return max(1.0f + (c - 1.0f) * u.lightColor.w * 1.05f, 0.15f);
}

/// Shadow cast by fish, kelp and anemone.
static inline float aqMovingShadow(float3 world, depth2d<float> map, constant AQUniforms &u) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float4 p = u.keyProjection * float4(world, 1);
    float2 uv = p.xy * float2(0.5f, -0.5f) + 0.5f;
    if (any(uv < 0.002f) || any(uv > 0.998f) || p.z > 1) return 1;
    float r = u.frame.w * 1.4f, sum = 0;
    sum += map.sample_compare(s, uv, p.z - 0.0012f) * 2;
    sum += map.sample_compare(s, uv + float2(r, r * 0.4f), p.z - 0.0012f);
    sum += map.sample_compare(s, uv + float2(-r * 0.4f, r), p.z - 0.0012f);
    sum += map.sample_compare(s, uv + float2(-r, -r * 0.4f), p.z - 0.0012f);
    sum += map.sample_compare(s, uv + float2(r * 0.4f, -r), p.z - 0.0012f);
    return sum / 6;
}
/// Shadow the reef casts on things that move.
static inline float aqReefShadow(float3 world, depth2d<float> map, constant AQUniforms &u) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float4 p = u.skyProjection * float4(world, 1);
    float2 uv = p.xy * float2(0.5f, -0.5f) + 0.5f;
    if (any(uv < 0) || any(uv > 1) || p.z > 1) return 1;
    return (map.sample_compare(s, uv + 0.0008f, p.z - 0.002f) + map.sample_compare(s, uv - 0.0008f, p.z - 0.002f)) * 0.5f;
}
/// Share of the light shafts that lies between the eye and `world`. Opaque
/// things leave it in the scene's alpha, so shafts behind a fish stay behind it.
static inline half aqShaftsBefore(float3 world, constant AQUniforms &u) {
    return half(saturate((length(world - u.camera.xyz) - 8.5f) / 22.0f) * 0.8f);
}
/// Fades a lit color into the water between it and the eye.
static inline float3 aqSubmerge(float3 color, float3 world, constant AQUniforms &u) {
    float3 ray = world - u.camera.xyz;
    float distance = length(ray);
    float3 left = aqTransmit(distance, u);
    return color * left + aqWater(ray / distance, u) * (1.0f - left);
}
