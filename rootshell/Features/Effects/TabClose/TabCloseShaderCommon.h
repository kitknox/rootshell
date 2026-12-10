#pragma once
#include <metal_stdlib>
using namespace metal;

// Every tab close shader receives u = (width, height, seconds since the close, seed).
namespace tab_close {
constexpr sampler film(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr constant float pi = M_PI_F;

static inline float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * float3(.1031, .1030, .0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static inline float hash(float3 p) {
    p = fract(p * float3(.1031, .1030, .0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.x + p.y) * p.z);
}

static inline float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1,0)), f.x),
               mix(hash(i + float2(0,1)), hash(i + 1), f.x), f.y);
}

static inline float noise(float3 p) {
    float3 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float near = mix(mix(hash(i), hash(i + float3(1,0,0)), f.x),
                     mix(hash(i + float3(0,1,0)), hash(i + float3(1,1,0)), f.x), f.y);
    float far = mix(mix(hash(i + float3(0,0,1)), hash(i + float3(1,0,1)), f.x),
                    mix(hash(i + float3(0,1,1)), hash(i + 1), f.x), f.y);
    return mix(near, far, f.z);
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

// Scene units are the shorter edge of the capture.
static inline float2 metric(float4 u) { return u.xy / min(u.x,u.y); }

// Black hole timeline, in seconds. TabCloseHoleRenderer ends at holeDuration.
constant float holeCollapse = 1.40;
constant float holeDuration = 1.78;
// The shadow's apparent radius is the critical impact parameter, in Schwarzschild radii.
constant float criticalImpact = 2.598076;

static inline float2 holeCenter() { return float2(.5,.47); }

static inline float holeRadius(float t) {
    float open = 1.0 - pow(1.0 - saturate(t/.60), 3.0);
    float x = saturate((t - (holeCollapse - .34)) / .34);
    // A slight swell before the fall reads as the last of the tab going in.
    float close = (1.0 + .10*sin(pi*min(1.0, x*1.9))) * (1.0 - x*x*x);
    return .118 * open * close;
}

// Slime timeline end. TabCloseSlimeRenderer finishes here.
constant float slimeDuration = 2.0;

// CRT power-off timeline, in seconds. TabCloseCRTRenderer ends at crtDuration.
constant float crtSquashStart = .03;
constant float crtSquashEnd = .27;
constant float crtSweepStart = .31;
constant float crtDot = .45;
constant float crtDuration = .86;

}
