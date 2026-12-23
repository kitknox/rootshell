// WeatherShared.h
// rootshell
// Falling rain, snow, and sleet, and the lightning channel, shared by Live
// Weather and Solar.

#pragma once
#include <metal_stdlib>
using namespace metal;

namespace weather {

static inline float hash11(float p) {
    p = fract(p * 0.1031f);
    p *= p + 33.33f;
    p *= p + p;
    return fract(p);
}

// MARK: Precipitation (instanced; positions are a pure function of time)

/// What moves the drops.
struct Fall {
    float2 size;      // target, px
    float time;
    float across;     // wind across the screen, -1...1
    float strength;   // wind speed, 0...1
    float gustiness;
};

struct Drop {
    float4 position;
    float2 centre;    // uv
    float2 local;
    float alpha;
    float softness;
    bool snow;
};

/// kind: 0 rain, 1 snow, 2 pellets.
static inline Drop drop(uint vid, uint iid, float kind, float count, Fall fall) {
    float index = float(iid);
    float h1 = hash11(index * 1.37f + kind * 17.1f + 0.5f);
    float h2 = hash11(index * 2.71f + kind * 3.3f + 3.3f);
    float h3 = hash11(index * 0.613f + kind * 5.9f + 7.7f);
    float h4 = hash11(index * 5.17f + kind * 1.3f + 1.9f);
    uint layer = iid % 3u;
    float depth = layer == 0u ? 0.55f : (layer == 1u ? 0.8f : 1.15f);
    float t = fall.time;
    float aspect = fall.size.x / fall.size.y;
    float pixelScale = max(fall.size.y / 900.0f, 0.6f);
    float windX = fall.across * (1.0f + fall.gustiness * 0.45f * sin(t * 0.7f + h3 * 6.283f));
    bool snow = kind > 0.5f && kind < 1.5f;
    bool pellet = kind > 1.5f;

    Drop out;
    float2 center, along;
    float lengthPx, widthPx, alpha, softness = 0.0f;
    if (snow) {
        float speed = 0.075f * depth * (0.8f + 0.4f * h2) * (1.0f + fall.strength * 0.4f);
        float y = fract(h1 + t * speed / 1.2f) * 1.2f - 0.1f;
        float sway = sin(t * (0.5f + h4 * 0.7f) + h1 * 31.0f) * 0.012f * depth;
        center = float2(fract(h3 + windX * 0.3f * y / aspect + sway), y);
        along = float2(0.0f, 1.0f);
        float size = (layer == 0u ? 1.6f : (layer == 1u ? 2.6f : 4.6f)) * (0.75f + 0.5f * h4) * pixelScale;
        lengthPx = size * 2.0f;
        widthPx = size * 2.0f;
        softness = layer == 0u ? 0.3f : (layer == 1u ? 0.45f : 0.75f);
        alpha = (layer == 2u ? 0.75f : 0.6f) * (0.85f + 0.15f * sin(t * 2.3f + h2 * 40.0f));
    } else {
        float speed = (pellet ? 0.9f : 1.25f) * depth * (0.9f + 0.2f * h2);
        float y = fract(h1 + t * speed / 1.25f) * 1.25f - 0.12f;
        float slant = windX * 0.42f;
        center = float2(fract(h3 + slant * y / aspect), y);
        along = normalize(float2(slant, 1.0f));
        lengthPx = (pellet ? 10.0f : 34.0f) * depth * pixelScale * (0.8f + 0.4f * h4);
        widthPx = (pellet ? 2.2f : 1.15f) * (0.7f + 0.5f * depth) * pixelScale;
        alpha = (pellet ? 0.55f : 0.30f) * (0.45f + 0.55f * depth);
    }
    // Instances fade in as the count rises, so intensity changes never pop.
    alpha *= saturate(count - index);

    float2 corner = float2((vid & 1u) ? 1.0f : -1.0f, (vid & 2u) ? 1.0f : -1.0f);
    float2 side = float2(-along.y, along.x);
    float halfLength = lengthPx * 0.5f + 1.0f, halfWidth = widthPx * 0.5f + 1.0f;
    float2 offset = along * corner.y * halfLength + side * corner.x * halfWidth;
    out.position = float4(center.x * 2.0f - 1.0f + offset.x * 2.0f / fall.size.x,
                          1.0f - center.y * 2.0f - offset.y * 2.0f / fall.size.y, 0.0f, 1.0f);
    out.centre = center;
    out.local = float2(corner.x * halfWidth / max(widthPx * 0.5f, 0.5f), corner.y * halfLength / max(lengthPx * 0.5f, 0.5f));
    out.alpha = alpha;
    out.softness = softness;
    out.snow = snow;
    return out;
}

static inline float dropShape(float2 local, float softness, bool snow) {
    if (snow) return 1.0f - smoothstep(1.0f - softness, 1.0f, length(local));
    // A thin motion-blurred streak, brighter at its leading (lower) end.
    float across = 1.0f - smoothstep(0.35f, 1.0f, abs(local.x));
    float along = 1.0f - smoothstep(0.55f, 1.0f, abs(local.y));
    return across * along * mix(0.35f, 1.0f, local.y * 0.5f + 0.5f);
}

// MARK: Lightning channel

/// Mirrors LightningSegment in LightningSchedule.swift and SolarBoltSegment.
struct BoltSegment { float4 ends; float4 style; };

struct BoltCorner {
    float2 pixel, a, b;
    float width;
};

/// `scene` takes the segment's uv to px.
static inline BoltCorner boltCorner(uint vid, BoltSegment segment, float2 scene, float screenHeight) {
    BoltCorner out;
    out.a = segment.ends.xy * scene;
    out.b = segment.ends.zw * scene;
    out.width = segment.style.x * max(screenHeight / 900.0f, 0.8f);
    float reach = out.width * 8.0f;
    float2 axis = out.b - out.a;
    float2 dir = length(axis) > 1e-3f ? normalize(axis) : float2(0.0f, 1.0f);
    float2 side = float2(-dir.y, dir.x);
    float2 corner = float2((vid & 1u) ? 1.0f : -1.0f, (vid & 2u) ? 1.0f : -1.0f);
    out.pixel = (corner.y > 0.0f ? out.b : out.a) + dir * corner.y * reach + side * corner.x * reach;
    return out;
}

/// Display light of the channel and its glow.
static inline float3 boltLight(float2 pixel, float2 a, float2 b, float width) {
    float2 pa = pixel - a, ba = b - a;
    float run = max(length(ba), 1e-2f), along = dot(pa, ba) / run;
    float gap = length(pa - ba * saturate(along / run));
    float core = exp(-(gap * gap) / (width * width));
    float glow = exp(-gap / (width * 3.0f)) * 0.25f;
    // Neighbours hand over across a joint, or their sum would bead there.
    float2 ends = saturate(0.5f + 0.5f * float2(along, run - along) / width);
    return float3(0.86f, 0.90f, 1.0f) * (core + glow) * ends.x * ends.y;
}

} // namespace weather
