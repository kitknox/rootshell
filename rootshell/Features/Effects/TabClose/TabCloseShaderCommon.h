#pragma once
#include <metal_stdlib>
using namespace metal;

namespace tab_close {
constexpr sampler film(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr constant float pi = M_PI_F;

static inline float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * float3(.1031, .1030, .0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static inline float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1,0)), f.x),
               mix(hash(i + float2(0,1)), hash(i + 1), f.x), f.y);
}

static inline float fbm(float2 p) {
    float v = 0, weight = .54;
    for (int i = 0; i < 4; ++i) {
        v += noise(p) * weight;
        p = float2(1.72*p.x - 1.13*p.y, 1.13*p.x + 1.72*p.y) + 19.3;
        weight *= .48;
    }
    return v;
}

static inline float2 rotate(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c*p.x - s*p.y, s*p.x + c*p.y);
}

struct ScreenVertex { float4 position [[position]]; float2 uv; };

static inline float2 metric(float4 u) { return u.xy / min(u.x,u.y); }
// Camera-space plane used by TabCloseGlassDynamics.
static inline float floorHeight(float z, float extentY) { return extentY * (.418 - .082*z); }

static inline float2 holeCenter(float t) { return mix(float2(.50,.50),float2(.482,.47),smoothstep(0.0,.55,t)); }
static inline float shadowRadius(float t) {
    return .222 * smoothstep(.015,.39,t) * (1.0-smoothstep(.62,1.01,t));
}

}
