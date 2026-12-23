// SolarFall.metal
// rootshell
// Rain, snow, and sleet in front of the scene, and the bolt far behind it.

#include "SolarShared.h"
#include "../WeatherShared.h"
using namespace solar;

/// Mirrors SolarFall in SolarGPUTypes.swift.
struct SolarFall {
    float4 batch;   // kind, count, wind across the screen, wind speed
    float4 color;   // display rgb, gustiness
};

struct SolarFallVertex {
    float4 position [[position]];
    float2 local;
    float3 color [[flat]];
    float alpha [[flat]];
    float softness [[flat]];
    float snow [[flat]];
    float sceneY;
};

vertex SolarFallVertex solarFallVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SolarUniforms &u [[buffer(0)]],
                                       constant SolarFall &fall [[buffer(1)]]) {
    weather::Fall wind = { u.view.xy, u.clock.y, fall.batch.z, fall.batch.w, fall.color.w };
    weather::Drop drop = weather::drop(vid, iid, fall.batch.x, fall.batch.y, wind);
    SolarFallVertex out;
    out.position = drop.position;
    out.local = drop.local;
    out.color = fall.color.rgb;
    out.alpha = drop.alpha;
    out.softness = drop.softness;
    out.snow = drop.snow ? 1.0f : 0.0f;
    out.sceneY = drop.centre.y * u.view.y;
    return out;
}

/// Drops cover little area, so they keep more of themselves than the sky does,
/// by the same share however far the effect is turned down.
fragment half4 solarFall(SolarFallVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]]) {
    float alpha = weather::dropShape(in.local, in.softness, in.snow > 0.5f) * in.alpha * (in.snow > 0.5f ? 1.0f : 1.45f)
                * coverage(in.sceneY, u) * rsqrt(clamp(u.composition.x, 0.30f, 1.0f));
    alpha = min(alpha, 1.0f);
    return half4(half3(settled(themed(in.color, u) * alpha, in.position.xy)), half(alpha));
}

struct SolarBoltVertex {
    float4 position [[position]];
    float2 pixel;
    float2 a [[flat]];
    float2 b [[flat]];
    float width [[flat]];
    float brightness [[flat]];
};

vertex SolarBoltVertex solarBoltVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SolarUniforms &u [[buffer(0)]],
                                       constant weather::BoltSegment *segments [[buffer(1)]]) {
    weather::BoltCorner corner = weather::boltCorner(vid, segments[iid], u.stage.xy, u.stage.y);
    SolarBoltVertex out;
    out.position = clip(corner.pixel, 1.0f, u);
    out.pixel = corner.pixel;
    out.a = corner.a;
    out.b = corner.b;
    out.width = corner.width;
    out.brightness = segments[iid].style.y;
    return out;
}

fragment half4 solarBolt(SolarBoltVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]]) {
    float3 color = weather::boltLight(in.pixel, in.a, in.b, in.width) * in.brightness * u.flash.w;
    return half4(half3(settled(saturate(color) * highlight(u.composition.x), in.position.xy)), 0.0h);
}
