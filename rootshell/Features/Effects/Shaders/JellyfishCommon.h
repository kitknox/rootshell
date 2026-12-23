// JellyfishCommon.h
// rootshell
// Records shared with JellyfishGPUTypes.swift, and the noise the skins use.
//
// View space is in points with y down and z toward the viewer. A body's axes
// are unit vectors in it, and lengths inside a bell are in bell radii.

#ifndef JellyfishCommon_h
#define JellyfishCommon_h

#include <metal_stdlib>
using namespace metal;

struct JFFrame {
    float4 region;   // drawn area: origin and size, points
    float4 target;   // pixels wide, high, and per point; time
    float4 look;     // opacity, ink on a light theme, bloom, spare
    float4 glow;     // the area the glow covers: origin and size, points
};

struct JFBody {
    float4 center;   // x, y; perspective distance; radius (points)
    float4 side;     // axis across the bell; contraction
    float4 front;    // the other axis across it; light at the tentacle tips
    float4 down;     // apex to margin; seed
    float4 gel;      // rgb, optical density
    float4 pigment;  // rgb, optical density
    float4 organ;    // rgb, strength of the light inside the bell
    float4 spark;    // rgb, strength of the resting photocytes
    float4 form;     // lappets, lappet depth, relief, gloss
    float4 sway;     // margin lag across both axes; wobble amount, phase
    float4 optics;   // focus blur (pixels), visibility, light depth, margin sweep
    float4 flash;    // age or -1, strength, turning direction, tentacle stain
};

/// Outer and inner surface at one ring: radius, depth, and outward normal.
struct JFRing { float4 outer; float4 inner; };

struct JFStrand {
    float4 path;     // first node, node count, half width (points), phase
    float4 look;     // position round the bell 0-1, coil (points) or frill, beads, coil turns
};

constant float jfTau = 6.28318530718f;

static inline float jfHash(float n) { return fract(sin(n * 127.1f + 311.7f) * 43758.5453f); }
static inline float3 jfHash3(float3 p) {
    p = fract(p * float3(0.1031f, 0.1030f, 0.0973f));
    p += dot(p, p.yxz + 33.33f);
    return fract((p.xxy + p.yxx) * p.zyx);
}

static inline float jfNoise(float3 p) {
    float3 i = floor(p), f = p - i;
    f = f * f * f * (f * (f * 6 - 15) + 10);
    float2 e = float2(0, 1);
    float a = mix(jfHash3(i + e.xxx).x, jfHash3(i + e.yxx).x, f.x);
    float b = mix(jfHash3(i + e.xyx).x, jfHash3(i + e.yyx).x, f.x);
    float c = mix(jfHash3(i + e.xxy).x, jfHash3(i + e.yxy).x, f.x);
    float d = mix(jfHash3(i + e.xyy).x, jfHash3(i + e.yyy).x, f.x);
    return mix(mix(a, b, f.y), mix(c, d, f.y), f.z);
}

static inline float jfFractal(float3 p) {
    return jfNoise(p) * 0.533f + jfNoise(p * 2.03f + 7.1f) * 0.267f + jfNoise(p * 4.11f + 3.7f) * 0.133f + jfNoise(p * 8.2f) * 0.067f;
}

#endif
