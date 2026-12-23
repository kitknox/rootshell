// ButterflyShared.h
// rootshell
// Types and helpers shared by the butterfly shaders. Structs mirror
// ButterflyGPUTypes.swift.

#ifndef ButterflyShared_h
#define ButterflyShared_h

#include <metal_stdlib>
using namespace metal;

/// Wing units covered by the edge distance stored in a wing picture's alpha.
constant float bfEdgeRange = 0.035;

struct BFPlan {
    float2 origin;
    float2 extent;
    float marginLength;
    int outlineCount;
    int veinCount;
    int marginStart;
    int marginEnd;
    int pad0, pad1, pad2;
    float ends[8];
};

struct BFPigments {
    float4 ground, second, dark, light, accent, sheen; // Linear rgb
    int species;
    int hind;
    int seed;
    int pad;
};

struct BFTile {
    float4 frame;       // points: corner xy, size zw
    float4 key;         // xyz toward the light, w the light theme's share of it
    float4 back;        // xyz toward the light behind
    float4 keyColor, backColor, ambientHigh, ambientLow;
    float4 look;        // x light theme, y pixels per point, w seconds
    float4 ground;      // a dark theme's background, encoded
};

struct BFButterfly {
    float4 right;       // body axes in view space: x right, y up, z to the viewer
    float4 forward;
    float4 up;
    float4 place;       // xy centre in points, z forewing length in points, w presence
    float4 wings[4];    // left and right forewing, left and right hindwing:
                        // stroke angle, tip bend, sweep, trailing lag
    float4 rects[2];    // forewing and hindwing picture corners and sizes
    float4 body;        // x abdomen droop, y gloss, z ripple phase, w ripple size
    float4 shadow;      // xy offset in points, z blur level, w strength
    float4 halo;        // x strength of the glow on a dark theme
    float4 fur, band, limb;
};

struct BFStrand {
    float4 a, b, c, d;  // control points; w holds the radius at each end, then the club, then the tone
};

struct BFMote {
    float4 place;       // xy points, z radius, w brightness
    float4 color;
};

/// Clip-space position of a point in the effect's own coordinates.
inline float4 bfClip(float2 p, float depth, constant BFTile &tile) {
    float2 q = (p - tile.frame.xy) / tile.frame.zw;
    return float4(q.x * 2 - 1, 1 - q.y * 2, saturate(0.5 - depth * 0.16), 1);
}

/// Premultiplied output. The effect is added onto a dark theme, so the
/// some of the background it covers comes off first and colours stay rich.
inline float4 bfInk(float3 encoded, float alpha, constant BFTile &tile) {
    return float4(max(encoded - tile.ground.rgb, 0.0) * alpha, alpha);
}

/// Rolls bright light off instead of clipping it, keeping its hue.
inline float3 bfShoulder(float3 c) {
    float peak = max(max(c.r, c.g), max(c.b, 1e-4));
    float rolled = peak < 0.6 ? peak : 0.6 + 0.4 * (1 - exp(-(peak - 0.6) / 0.4));
    c *= rolled / peak;
    return mix(c, float3(rolled), 0.35 * saturate((peak - 1.4) * 0.5));
}

inline float3 bfLinear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
inline float3 bfEncode(float3 c) {
    c = saturate(c);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}
inline float bfHash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
inline float bfNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(bfHash(i), bfHash(i + float2(1, 0)), f.x), mix(bfHash(i + float2(0, 1)), bfHash(i + 1.0), f.x), f.y);
}
inline float bfFbm(float2 p) {
    float sum = 0, amp = 0.5;
    for (int i = 0; i < 4; i++) { sum += amp * bfNoise(p); p = float2x2(1.6, 1.2, -1.2, 1.6) * p + 7.3; amp *= 0.5; }
    return sum;
}

#endif
