// SolarWildlife.metal
// rootshell
// The Solar scene's seabirds, whale, and spray: small jointed meshes posed on
// the CPU, lit by the same sun, moon, and sky as the water.

#include "SolarShared.h"
using namespace solar;

constexpr sampler soft(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler rep(coord::normalized, address::repeat, filter::linear);

static float4 place(float3 world, constant SolarUniforms &u) {
    float z = max(world.z, 0.5f);
    float2 scene = project(float3(world.xy, z), u);
    float4 c = clip(scene, depthFor(z), u);
    return float4(c.xyz * z, z);
}

/// Fades a thing into the air between it and the viewer.
static float3 throughAir(float3 color, float distance, float2 scene, constant SolarUniforms &u, texture2d<float> mirror) {
    float2 uv = clamp(scene / float2(u.stage.x, u.stage.z), 0.002f, 0.992f);
    float thick = 1.0f + 4.0f * saturate(u.weather.z + u.weather.w) + 30.0f * u.weather.y * u.weather.y;
    float veil = 1.0f - exp(-distance * (0.6f + 0.4f * u.air.x) * thick / 1500.0f);
    return mix(color, mirror.sample(soft, uv, level(1.0f)).rgb, veil);
}

/// The sky low down behind the viewer, which lights the sides turned this way.
/// The edge of the picture farthest from the sun stands in for it.
static float3 horizonGlow(constant SolarUniforms &u, texture2d<float> mirror) {
    float3 glow = mirror.sample(soft, float2(u.sun.x > 0.0f ? 0.06f : 0.94f, 0.80f), level(4.0f)).rgb * 0.8f;
    return mix(glow, float3(dot(glow, luma)), 0.45f);
}
/// Sky in any direction, on or off the picture.
static float3 skyToward(float3 r, float blur, constant SolarUniforms &u, texture2d<float> mirror) {
    float2 ahead = project(float3(r.x, max(r.y, 0.01f), max(r.z, 0.15f)), u) / float2(u.stage.x, u.stage.z);
    float3 front = mirror.sample(soft, clamp(ahead, 0.002f, 0.998f), level(blur)).rgb;
    float3 back = mirror.sample(soft, float2(u.sun.x > 0.0f ? 0.05f : 0.95f, 1.0f - saturate(r.y) * 0.95f), level(3.5f)).rgb * 0.85f;
    return mix(back, front, smoothstep(0.0f, 0.35f, r.z));
}

/// Diffuse light on a surface from the sun or moon, the sky, and the sea below.
static float3 daylight(float3 n, constant SolarUniforms &u, float3 horizon = 0.0f) {
    float up = n.y * 0.5f + 0.5f;
    // Eyes discount some of a low sun's red on things they know the colour of.
    float3 sun = mix(u.sunLight.rgb, float3(dot(u.sunLight.rgb, luma)), 0.48f);
    float3 light = sun * saturate(dot(n, u.sun.xyz)) * smoothstep(-0.03f, 0.03f, u.sun.y);
    light += u.moonLight.rgb * saturate(dot(n, u.moon.xyz));
    float3 sky = u.skyLight.rgb * pi;
    float3 sea = float3(0.030f, 0.062f, 0.080f) * (u.sunLight.rgb * saturate(u.sun.y) + sky) + u.sunLight.rgb * 0.018f;
    // Upright faces look at the horizon, usually the brightest part of the sky.
    float level_ = 1.0f - abs(n.y);
    return light + mix(sea, sky, up * up * (3.0f - 2.0f * up)) * (1.0f - 0.55f * level_ * step(1e-9f, horizon.g)) + horizon * pi * 0.46f * level_;
}

// MARK: - Birds

struct BirdVertexIn { float4 position; float4 normal; float4 color; };
struct BirdInstance { float4 origin; float4 forward; float4 up; float4 wing[12]; };

struct BirdVertex {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 color;
    float through;
    float2 scene;
    float2 feather;       // span fraction, chord position (m)
    float height;
};

static BirdVertex birdVertex(BirdVertexIn v, const device BirdInstance &bird, constant SolarUniforms &u, bool reflected) {
    float3 p = v.position.xyz, n = v.normal.xyz;
    float t = v.position.w;
    if (t >= 0.0f) {
        float side = v.normal.w;
        float at = min(t, 1.0f) * 11.0f;
        uint i = min(uint(at), 10u);
        float4 s = mix(bird.wing[i], bird.wing[i + 1], at - float(i));
        // How far this vertex strays from its own station along the span.
        float stray = p.z * side - (bird.up.w + t * bird.forward.w);
        float c = cos(s.z), q = sin(s.z);
        float lift = p.y;
        p = float3(p.x + s.w, s.x + c * lift + q * stray, side * (s.y - q * lift + c * stray));
        n = float3(n.x, c * n.y, -side * q * n.y);
    }
    float3 f = bird.forward.xyz, up = bird.up.xyz, r = cross(up, f);
    float3 world = bird.origin.xyz + f * p.x + up * p.y + r * p.z;
    BirdVertex out;
    out.height = world.y + u.water.x;
    if (reflected) {
        world.y = -2.0f * u.water.x - world.y * 1.0f;
        world.x += sin(world.y * 9.0f + u.clock.x * 3.1f) * 0.05f + sin(world.y * 23.0f - u.clock.x * 4.3f) * 0.025f;
    }
    out.world = world;
    out.normal = f * n.x + up * n.y + r * n.z;
    out.color = v.color.rgb;
    out.through = v.color.a;
    out.feather = float2(t, v.position.x);
    out.scene = project(float3(world.xy, max(world.z, 0.5f)), u);
    out.position = place(world, u);
    return out;
}

vertex BirdVertex solarBirdVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SolarUniforms &u [[buffer(0)]],
                                  const device BirdVertexIn *vertices [[buffer(1)]], const device BirdInstance *birds [[buffer(2)]]) {
    return birdVertex(vertices[vid], birds[iid], u, false);
}
vertex BirdVertex solarBirdReflectionVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SolarUniforms &u [[buffer(0)]],
                                            const device BirdVertexIn *vertices [[buffer(1)]], const device BirdInstance *birds [[buffer(2)]]) {
    return birdVertex(vertices[vid], birds[iid], u, true);
}

fragment half4 solarBird(BirdVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]], texture2d<float> mirror [[texture(2)]]) {
    float distance = length(in.world);
    float3 v = -in.world / distance;
    float3 n = normalize(in.normal);
    if (dot(n, v) < 0.0f) n = -n;
    float3 albedo = in.color;
    if (in.feather.x >= 0.0f) {
        // Barred by the overlap of the flight feathers.
        float bars = 0.5f + 0.5f * cos(in.feather.x * 95.0f);
        albedo *= mix(1.0f, 0.74f + 0.26f * bars, smoothstep(0.02f, -0.06f, in.feather.y));
    }
    float3 color = albedo * daylight(n, u, horizonGlow(u, mirror)) / pi;
    // Low sun glows through the thin trailing feathers.
    float behind = saturate(-dot(n, u.sun.xyz)) * smoothstep(-0.03f, 0.03f, u.sun.y);
    color += (albedo * 0.8f + 0.03f) * in.through * behind * u.sunLight.rgb / pi;
    // A soft sheen along the edges facing the light.
    float3 h = normalize(v + u.sun.xyz);
    float rim = pow(1.0f - saturate(dot(n, v)), 3.0f);
    color += u.sunLight.rgb * (pow(saturate(dot(n, h)), 24.0f) * 0.010f + rim * saturate(dot(-v, u.sun.xyz)) * 0.007f) * smoothstep(-0.03f, 0.03f, u.sun.y);
    color = throughAir(color, distance, in.scene, u, mirror);
    return present(color, in.position.xy, in.scene.y, u);
}

/// A skimming bird's dark shape on the water, broken up by the ripples.
fragment half4 solarBirdReflection(BirdVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]], texture2d<float> mirror [[texture(2)]]) {
    float fade = exp(-max(in.height, 0.0f) * 0.55f) * smoothstep(5.0f, 2.5f, in.height);
    float ripple = 0.55f + 0.45f * sin(in.scene.y / u.view.w * 2.1f + u.clock.x * 5.0f + in.world.x * 1.7f);
    float3 color = in.color * daylight(float3(0, -1, 0), u) / pi;
    float3 display = themed(filmic(color * u.sunLight.w), u);
    float alpha = 0.62f * fade * ripple;
    return half4(half3(display * coverage(in.scene.y, u) * alpha), half(alpha));
}

// MARK: - Whale

struct WhaleVertexIn { float4 place; float4 normal; float4 detail; };

struct WhaleVertex {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 around;        // surface directions for bump detail
    float4 detail;
    float2 scene;
    float part [[flat]];
    float spine;
};

static float4 poseAt(constant float4 *pose, float s) {
    float x = saturate(s) * 23.0f;
    int i = min(int(x), 22);
    float t = x - float(i);
    float4 p0 = pose[max(i - 1, 0)], p1 = pose[i], p2 = pose[i + 1], p3 = pose[min(i + 2, 23)];
    return 0.5f * (2.0f * p1 + (p2 - p0) * t + (2.0f * p0 - 5.0f * p1 + 4.0f * p2 - p3) * t * t + (3.0f * p1 - p0 - 3.0f * p2 + p3) * t * t * t);
}
static float2 turned(float2 v, float a) { float c = cos(a), s = sin(a); return float2(c * v.x - s * v.y, s * v.x + c * v.y); }


vertex WhaleVertex solarWhaleVertex(uint vid [[vertex_id]], constant SolarUniforms &u [[buffer(0)]],
                                    const device WhaleVertexIn *vertices [[buffer(1)]], constant float4 *pose [[buffer(2)]],
                                    constant float4 &origin [[buffer(3)]]) {
    WhaleVertexIn v = vertices[vid];
    float s = v.place.x, part = v.normal.w;
    float3 p = v.place.yzw, n = v.normal.xyz;       // forward, up, right
    if (part == 2.0f) {
        p.xy = turned(p.xy, u.whaleHeading.w);
        n.xy = turned(n.xy, u.whaleHeading.w);
    } else if (part == 1.0f) {
        float side = p.z < 0.0f ? -1.0f : 1.0f;
        float2 joint = float2(0.98f, -0.62f);
        float2 arm = float2(p.z * side, p.y) - joint;
        // The tip trails the root as it sweeps.
        float a = u.whaleHeading.z * (0.75f + 0.25f * v.detail.w);
        arm = turned(arm, a);
        p.z = (arm.x + joint.x) * side; p.y = arm.y + joint.y;
        float2 m = turned(float2(n.z * side, n.y), a);
        n.z = m.x * side; n.y = m.y;
    }
    float4 at = poseAt(pose, s);
    float cr = cos(at.w), sr = sin(at.w);
    p.yz = float2(p.y * cr - p.z * sr, p.y * sr + p.z * cr);
    n.yz = float2(n.y * cr - n.z * sr, n.y * sr + n.z * cr);
    float cp = cos(at.z), sp = sin(at.z);
    float2 q = at.xy + float2(cp * p.x - sp * p.y, sp * p.x + cp * p.y);
    float2 m = float2(cp * n.x - sp * n.y, sp * n.x + cp * n.y);
    float2 h = u.whaleHeading.xy, across = float2(-h.y, h.x);
    float3 world = float3(origin.x + h.x * q.x + across.x * p.z, q.y - u.water.x, origin.y + h.y * q.x + across.y * p.z);
    WhaleVertex out;
    out.world = world;
    out.normal = float3(h.x * m.x + across.x * n.z, m.y, h.y * m.x + across.y * n.z);
    out.around = float3(across.x, 0.0f, across.y);
    out.detail = v.detail;
    out.part = part;
    out.spine = s;
    out.scene = project(float3(world.xy, max(world.z, 0.5f)), u);
    out.position = place(world, u);
    return out;
}

fragment half4 solarWhale(WhaleVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]],
                          texture2d<float> mirror [[texture(2)]], texture3d<float> shape [[texture(3)]]) {
    float distance = length(in.world);
    float3 v = -in.world / distance;
    float3 n = normalize(in.normal);
    if (dot(n, v) < 0.0f) n = -n;
    float2 skin = in.part == 0.0f ? in.detail.xy : in.detail.yx * float2(4.0f, 1.0f);
    float4 coarse = shape.sample(rep, float3(skin * 0.060f, 0.21f + in.part * 0.17f));
    float4 fine = shape.sample(rep, float3(skin * 0.31f, 0.63f));

    float bump = 0.0f, groove = 1.0f;
    if (in.part == 0.0f) {
        // Throat pleats from the chin back to the navel.
        float pleats = smoothstep(0.15f, 0.55f, in.detail.z) * smoothstep(0.012f, 0.05f, in.spine) * smoothstep(0.56f, 0.44f, in.spine);
        float turn = in.detail.w * 17.0f;
        pleats *= saturate(1.6f - fwidth(turn) * 0.9f);
        float wave = cos(turn);
        bump -= sin(turn) * pleats * 0.45f;
        groove = 1.0f - pleats * smoothstep(-0.35f, -0.95f, wave) * 0.72f;
        // Knuckles down the tail stock.
        bump += 0.10f * smoothstep(0.66f, 0.74f, in.spine) * sin(in.detail.y * 9.0f);
    }
    n = normalize(n + in.around * bump + (fine.xyz - 0.5f) * 0.16f);

    float white = smoothstep(0.42f, 0.60f, in.detail.z + ((coarse.b - 0.5f) * 1.5f + (fine.g - 0.5f) * 0.35f) * smoothstep(0.05f, 0.5f, in.detail.z));
    float3 slate = mix(float3(0.020f, 0.024f, 0.031f), float3(0.052f, 0.058f, 0.068f), coarse.g * 0.8f + fine.b * 0.2f);
    float3 albedo = mix(slate, float3(0.50f, 0.52f, 0.52f), white);
    // Old scrapes, and barnacles crowding the chin, flippers, and flukes.
    float scrape = smoothstep(0.90f, 0.99f, shape.sample(rep, float3(skin * float2(0.9f, 0.16f), 0.87f)).a);
    albedo = mix(albedo, float3(0.24f, 0.25f, 0.26f), scrape * 0.35f);
    float crowd = in.part == 0.0f ? smoothstep(0.10f, 0.0f, in.spine) : (in.part == 3.0f ? 0.0f : smoothstep(0.30f, 0.0f, in.detail.x));
    float barnacle = smoothstep(0.80f, 0.92f, shape.sample(rep, float3(skin * 1.7f, 0.39f)).g) * crowd;
    albedo = mix(albedo, float3(0.42f, 0.40f, 0.35f), barnacle);
    albedo *= groove;

    float3 color = albedo * daylight(n, u, horizonGlow(u, mirror)) / pi;
    // Wet skin: a sheet of water that mirrors the sky and catches the sun.
    float height = in.world.y + u.water.x;
    float run = shape.sample(rep, float3(skin.x * 0.9f, height * 0.35f + u.clock.x * 0.35f, 0.51f)).g;
    float gloss = mix(0.30f, 0.16f, run);
    float cosV = saturate(dot(n, v));
    float fresnel = 0.022f + 0.978f * pow(1.0f - cosV, 5.0f);
    float3 r = reflect(-v, n);
    float3 sky = mix(u.skyLight.rgb * 0.25f, skyToward(r, 2.5f, u, mirror), smoothstep(-0.15f, 0.05f, r.y));
    color = color * (1.0f - fresnel) + sky * fresnel * mix(0.65f, 1.0f, run) * (1.0f - 0.7f * barnacle);
    float a2 = gloss * gloss * gloss * gloss;
    for (int i = 0; i < 2; ++i) {
        float3 l = i == 0 ? u.sun.xyz : u.moon.xyz;
        float3 light = i == 0 ? u.sunLight.rgb * smoothstep(-0.03f, 0.03f, u.sun.y) : u.moonLight.rgb;
        float nl = saturate(dot(n, l));
        if (nl <= 0.0f) continue;
        float3 h = normalize(l + v);
        float nh = saturate(dot(n, h));
        float d = a2 / (pi * pow(nh * nh * (a2 - 1.0f) + 1.0f, 2.0f));
        float f = 0.022f + 0.978f * pow(1.0f - saturate(dot(v, h)), 5.0f);
        color += light * min(d * f * 0.25f / max(cosV, 0.18f), 6.0f) * nl;
    }
    // Water still pouring off along the waterline.
    float wash = smoothstep(0.24f, -0.05f, height + (fine.g - 0.5f) * 0.35f);
    color = mix(color, daylight(float3(0, 1, 0), u) * 0.45f / pi, wash * 0.5f * smoothstep(0.40f, 0.70f, fine.r));
    color = throughAir(color, distance, in.scene, u, mirror);
    return present(color, in.position.xy, in.scene.y, u);
}

// MARK: - Spray

struct SprayBurst {
    float4 origin;      // xyz, kind: 0 blow, 1 splash, 2 drip, 3 exit
    float4 direction;   // xyz, age (s)
    float4 style;       // strength, seed, life (s), count
};

struct SprayVertex {
    float4 position [[position]];
    float2 local;
    float3 light;
    float alpha;
    float2 scene;
    float grain [[flat]];
    float drop [[flat]];
};

vertex SprayVertex solarSprayVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SolarUniforms &u [[buffer(0)]],
                                    constant SprayBurst &burst [[buffer(1)]]) {
    float id = float(iid), seed = burst.style.y;
    float h1 = hash11(id * 1.37f + seed), h2 = hash11(id * 2.71f + seed * 1.3f + 3.3f), h3 = hash11(id * 0.613f + seed * 0.7f + 7.7f);
    float h4 = hash11(id * 5.17f + seed * 2.1f + 1.9f), h5 = hash11(id * 3.91f + seed * 1.9f + 5.1f);
    int kind = int(burst.origin.w);
    float strength = burst.style.x, age = burst.direction.w;
    float2 heading = u.whaleHeading.xy, across = float2(-heading.y, heading.x);
    float3 origin = burst.origin.xyz, velocity = 0.0f;
    float start = 0.0f, drag = 1.0f, fall = 9.8f, size = 0.1f, grow = 0.0f, alpha = 1.0f, fade = 1.0f, stretch = 0.0f;
    bool drop = false;
    if (kind == 0) {
        // A bushy V of warm breath from two nostrils, shot up and left to drift.
        start = h1 * h1 * 1.15f;
        float side = h2 < 0.5f ? -1.0f : 1.0f;
        float angle = h3 * 2.0f * pi, cone = 0.05f + 0.16f * sqrt(h4);
        float speed = mix(6.0f, 12.5f, h5) * (1.0f - 0.62f * start / 1.15f) * strength;
        float3 dir = normalize(burst.direction.xyz + float3(across.x, 0.0f, across.y) * side * 0.15f + float3(cos(angle), 0.0f, sin(angle)) * cone);
        velocity = dir * speed;
        drag = 2.7f; fall = 0.30f;
        size = 0.10f + 0.10f * h4; grow = 0.62f + 0.35f * h2;
        alpha = 0.26f * strength; fade = 0.85f + 0.5f * h3;
        if (iid % 5u == 0u) { drop = true; drag = 0.9f; fall = 9.0f; size = 0.022f; grow = 0.0f; alpha = 0.55f; velocity *= 0.8f; stretch = 0.05f; }
    } else if (kind == 1) {
        // The crown a landing throws out: walls of water to either side, torn
        // into fingers, with heavy drops running ahead and mist left behind.
        float along = (h1 - 0.5f) * 8.0f, angle = h2 * 2.0f * pi;
        float2 out = float2(cos(angle), sin(angle));
        // Fingers: neighbours along the body share a push.
        float finger = 0.55f + 0.75f * hash11(floor(along * 2.6f + 40.0f) * 3.7f + sign(out.y) * 11.0f + seed);
        float ends = 1.0f - pow(abs(along) / 4.4f, 2.0f);
        origin.xz += heading * along + across * sign(out.y) * (0.5f + 0.5f * h4);
        float speed = mix(1.5f, 6.5f, h3 * h3) * finger;
        float2 side = across * sign(out.y) * (0.40f + 0.60f * abs(out.y)) + heading * (out.x * 0.35f + along * 0.10f);
        velocity = float3(side.x, 0.0f, side.y) * speed + float3(0.0f, mix(1.5f, 11.0f, pow(h4, 1.5f)) * finger * max(ends, 0.15f), 0.0f);
        velocity *= strength;
        start = h5 * h5 * 0.55f;
        if (iid % 4u == 0u) { drag = 1.7f; fall = 5.0f; size = 0.10f + 0.22f * h1; grow = 0.55f + 0.65f * h2; alpha = 0.20f; fade = 1.15f; }
        else { drop = true; drag = 0.30f; size = mix(0.016f, 0.075f, h1 * h1 * h1); alpha = 0.90f; fade = 0.28f; stretch = 0.040f; }
    } else if (kind == 2) {
        // Curtains running off the lifted flukes.
        float reach = (h1 - 0.5f) * 4.2f;
        origin.xz += across * reach + heading * (h2 - 0.5f) * 0.5f;
        origin.y += 0.25f * abs(reach) - h3 * 0.4f;
        velocity = float3(burst.direction.x, 0.0f, burst.direction.z) * 0.7f;
        start = h4 * 0.95f;
        drop = h5 > 0.18f; drag = 0.2f; size = drop ? mix(0.010f, 0.030f, h3 * h3) : 0.12f; grow = drop ? 0.0f : 0.4f;
        alpha = drop ? 0.55f : 0.10f; fade = 0.6f; stretch = 0.050f;
    } else {
        // Water dragged up by the leaping body, sheeting back down round it.
        float angle = h1 * 2.0f * pi, r = 1.25f + 0.5f * h2;
        float2 out = heading * cos(angle) * 1.5f + across * sin(angle);
        origin.xz += out * r;
        velocity = float3(out.x, 0.0f, out.y) * mix(0.5f, 3.2f, h3) + float3(0.0f, mix(2.0f, 8.8f, h4), 0.0f);
        start = h5 * 0.9f;
        drop = h2 > 0.30f; drag = drop ? 0.4f : 1.4f; fall = drop ? 9.8f : 6.0f;
        size = drop ? mix(0.014f, 0.052f, h3 * h3) : 0.22f; grow = drop ? 0.0f : 0.9f;
        alpha = drop ? 0.80f : 0.24f; fade = drop ? 0.4f : 1.3f; stretch = 0.05f;
    }
    float t = age - start;
    SprayVertex out;
    out.position = float4(4.0f, 4.0f, 0.0f, 1.0f);
    out.local = 0.0f; out.light = 0.0f; out.alpha = 0.0f; out.scene = 0.0f; out.grain = h2; out.drop = drop ? 1.0f : 0.0f;
    if (t <= 0.0f || age > burst.style.z) return out;
    // Closed form of drag plus gravity.
    float e = exp(-drag * t);
    float3 p = origin + velocity * (1.0f - e) / drag;
    p.y -= fall / drag * (t - (1.0f - e) / drag);
    float3 speedNow = velocity * e - float3(0.0f, fall / drag * (1.0f - e), 0.0f);
    float3 breeze = float3(u.wind.x, 0.05f, u.wind.y) * u.wind.z * 0.20f;
    if (!drop) p += breeze * (t - (1.0f - exp(-t * 1.4f)) / 1.4f);
    if (p.y < -u.water.x - 0.15f) return out;
    float radius = size + grow * (1.0f - exp(-t * 1.25f));
    alpha *= smoothstep(0.0f, 0.08f, t) * exp(-t * fade) * smoothstep(burst.style.z, burst.style.z * 0.7f, age);
    if (alpha < 0.003f) return out;
    float2 corner = float2((vid & 1u) ? 1.0f : -1.0f, (vid & 2u) ? 1.0f : -1.0f);
    float2 centre = project(p, u);
    float px = radius / p.z * u.stage.w;
    float2 axis = float2(1.0f, 0.0f), side = float2(0.0f, 1.0f);
    float longer = 1.0f;
    if (drop) {
        float2 moving = float2(speedNow.x, -speedNow.y) / p.z * u.stage.w * stretch;
        float run = length(moving);
        if (run > 0.01f) { axis = moving / run; side = float2(-axis.y, axis.x); }
        // Sub-pixel drops keep their light, not their size.
        float shown = max(px, 0.55f * u.view.w * 0.5f);
        alpha *= saturate(px / shown * 1.35f);
        px = shown;
        longer = 1.0f + run / max(px, 0.1f);
    }
    float2 scene = centre + axis * corner.x * px * longer + side * corner.y * px;
    float4 c = clip(scene, depthFor(p.z), u);
    out.position = c;
    out.local = corner;
    out.scene = scene;
    out.alpha = alpha;
    // Mist scatters forward: it blazes with the sun behind it.
    float3 d = normalize(p);
    float phase = hg(dot(d, u.sun.xyz), 0.72f) * 3.4f + 0.30f;
    float moonPhase = hg(dot(d, u.moon.xyz), 0.72f) * 3.4f + 0.30f;
    out.light = (u.sunLight.rgb * phase * smoothstep(-0.03f, 0.03f, u.sun.y) + u.moonLight.rgb * moonPhase + u.skyLight.rgb * pi * 0.95f) * 0.72f / pi;
    return out;
}

fragment half4 solarSpray(SprayVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]], texture3d<float> shape [[texture(3)]]) {
    float r2 = dot(in.local, in.local);
    float body = in.drop > 0.5f ? smoothstep(1.0f, 0.25f, r2) : pow(saturate(1.0f - r2), 1.6f);
    if (in.drop < 0.5f) {
        float n = shape.sample(rep, float3(in.local * 0.12f + in.grain * 7.0f, in.grain + u.clock.y * 0.02f)).r;
        body *= smoothstep(0.22f, 0.95f, n * 0.9f + body * 0.45f);
    }
    float alpha = body * in.alpha;
    float3 display = themed(filmic(in.light * u.sunLight.w), u);
    return half4(half3(settled(display * coverage(in.scene.y, u) * alpha, in.position.xy)), half(alpha));
}
