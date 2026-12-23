// AquariumFish.metal
// rootshell
// Swimming and shading for the fish. Skins come from AquariumFishSkin.

#include "AquariumLighting.h"

struct AQFishSurface {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 forward;
    float4 uv;                  // texture coordinates; z fin; w side
    float part [[flat]];
    float species [[flat]];
    float seed [[flat]];
};

/// Bends a resting fish into its pose. The body carries a wave that grows toward
/// the tail, and curls into turns; each fin then moves about its own root.
static void aqSwim(AQVertex v, AQInstance it, thread float3 &p, thread float3 &n) {
    // Species order matches AquariumSpecies. Tangs, butterflyfish and angelfish
    // row with their pectorals and hold the body steadier than a clownfish does.
    constexpr float sway[5] = { 0.150f, 0.085f, 0.080f, 0.070f, 0.115f };
    constexpr float waves[5] = { 2.9f, 3.1f, 2.7f, 2.5f, 3.6f };
    constexpr float stroke[5] = { 0.62f, 0.72f, 0.58f, 0.50f, 0.40f };
    int kind = clamp(int(it.parameters.x + 0.5f), 0, 4);
    float phase = it.parameters.z, effort = it.parameters.w;
    float turn = it.detail.x, rowing = it.detail.y, breath = it.detail.z, hover = it.detail.w;
    p = v.position.xyz;
    n = v.normal.xyz;
    int fin = int(v.uv.z + 0.5f);
    float r = v.uv.y, s = v.uv.x, side = v.uv.w;

    if (v.position.w < 0.5f) {
        // Gill covers lift with each breath.
        p.z += side * v.normal.w * (0.010f + 0.012f * breath);
    } else if (fin == 4) {
        // Paired fins sweep back on the power stroke and feather on return;
        // hovering, they scull out of step.
        float offset = side < 0 ? 2.2f * hover : 0.0f;
        float beat = rowing + offset - r * 0.9f;
        float open = 0.30f + stroke[kind] * (0.30f + 0.70f * max(hover, 0.35f)) * sin(beat);
        float twist = 0.55f * cos(beat) * (0.4f + 0.6f * hover);
        float3 q = p - v.pivot.xyz;
        float c = cos(side * open), k = sin(side * open);
        q = float3(c * q.x + k * q.z, q.y, -k * q.x + c * q.z);
        n = float3(c * n.x + k * n.z, n.y, -k * n.x + c * n.z);
        float ct = cos(twist * side), st = sin(twist * side);
        q.yz = float2(ct * q.y - st * q.z, st * q.y + ct * q.z);
        n.yz = float2(ct * n.y - st * n.z, st * n.y + ct * n.z);
        q.z += side * 0.10f * v.pivot.w * r * r * sin(beat - 1.2f);
        p = v.pivot.xyz + q;
    } else if (fin == 5) {
        float lag = sin(rowing * 0.5f + side * 0.8f - r * 1.4f);
        p.z += side * v.pivot.w * r * (0.10f + 0.10f * lag);
        p.x -= v.pivot.w * r * r * (0.10f + 0.20f * effort);
    } else if (fin == 2 || fin == 3) {
        // Ripples run back along the soft rays; the fin folds down at speed.
        float soft = smoothstep(0.30f, 0.75f, s);
        float ripple = sin(phase * 0.8f + rowing * 0.4f - s * 6.5f - r * 1.1f);
        float amount = v.pivot.w * r * r * (0.05f + 0.16f * soft);
        p.z += amount * ripple;
        n.x -= amount * cos(ripple) * 1.2f * n.z;
        float fold = (0.10f + 0.26f * effort) * r * (1.0f - 0.55f * soft);
        p.x -= v.pivot.w * fold * 0.5f;
        p.y -= (p.y - v.pivot.y) * fold * 0.42f;
    }

    // Distance behind the head, in body lengths.
    float back = (0.95f - p.x) / 1.8f;
    float grow = 0.035f - 0.10f * back + 0.34f * back * back;
    float dgrow = -0.10f + 0.68f * back;
    float strength = sway[kind] * 1.8f * (0.22f + 0.78f * effort) + 0.020f * hover;
    float wave = waves[kind] * 1.15f * back * 2.0f - phase;
    // The tail fin is flexible and trails the stroke that drives it.
    float flex = fin == 1 ? 0.75f * r : 0.0f;
    float z = strength * grow * sin(wave - flex);
    float dz = strength * (dgrow * sin(wave - flex) + grow * waves[kind] * 2.3f * cos(wave - flex));
    // Turning, the whole body curves into an arc.
    float from = back - 0.30f;
    z += turn * 0.62f * from * from * sign(from) * (from > 0 ? 1.0f : -0.6f);
    dz += turn * 1.24f * abs(from) * (from > 0 ? 1.0f : 0.6f) * sign(from);
    p.z += z;
    n.x += dz / 1.8f * n.z;
}

vertex AQFishSurface aquariumFishVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        const device AQVertex *vertices [[buffer(0)]], const device AQInstance *instances [[buffer(1)]],
                                        constant AQUniforms &u [[buffer(2)]]) {
    AQVertex v = vertices[vid];
    AQInstance it = instances[iid];
    float3 p, n;
    aqSwim(v, it, p, n);
    AQFishSurface out;
    out.world = (it.model * float4(p, 1)).xyz;
    out.normal = normalize((it.model * float4(n, 0)).xyz);
    out.forward = normalize(it.model[0].xyz);
    out.position = u.viewProjection * float4(out.world, 1);
    out.uv = v.uv;
    out.part = v.position.w;
    out.species = it.parameters.x;
    out.seed = it.parameters.y;
    return out;
}
vertex float4 aquariumFishShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                       const device AQVertex *vertices [[buffer(0)]], const device AQInstance *instances [[buffer(1)]],
                                       constant AQUniforms &u [[buffer(2)]]) {
    float3 p, n;
    aqSwim(vertices[vid], instances[iid], p, n);
    return u.keyProjection * instances[iid].model * float4(p, 1);
}

struct AQFishLight { float3 key; float3 V; float3 L; };

static AQFishLight aqFishLight(float3 world, float3 N, constant AQUniforms &u, texture2d<float> caustics,
                               depth2d<float> shadow, depth2d<float> reefShadow) {
    float key = aqMovingShadow(world + N * 0.018f, shadow, u) * aqReefShadow(world + N * 0.03f, reefShadow, u);
    float3 light = u.lightColor.rgb * u.light.w * mix(1.0f, aqCausticLight(float3(min(aqCaustic(world, caustics, 2.4f, u), 2.4f)), u), 0.70f) * 0.86f;
    return { light * key, normalize(u.camera.xyz - world), u.light.xyz };
}
static float aqGloss(float3 N, float3 V, float3 L, float rough) {
    float3 H = normalize(L + V);
    float a = rough * rough, a2 = a * a, nh = saturate(dot(N, H));
    float d = nh * nh * (a2 - 1) + 1;
    return a2 / (M_PI_F * d * d) * saturate(dot(N, L)) / max(4.0f * mix(1.0f, saturate(dot(N, V)), 0.7f), 0.2f);
}

fragment half4 aquariumFishFragment(AQFishSurface in [[stage_in]], constant AQUniforms &u [[buffer(2)]],
                                    texture2d_array<float> skins [[texture(0)]], texture2d_array<float> reliefs [[texture(1)]],
                                    texture2d<float> caustics [[texture(6)]], depth2d<float> shadow [[texture(7)]],
                                    depth2d<float> reefShadow [[texture(8)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear, max_anisotropy(4));
    uint species = uint(in.species + 0.5f);
    float3 N = normalize(in.normal);
    float3 color;
    if (in.part > 1.5f) {
        // Eye: a clear dome over a flat iris, so the pupil shifts with the view.
        AQFishLight light = aqFishLight(in.world, N, u, caustics, shadow, reefShadow);
        float2 at = in.uv.xy;
        float3 across = normalize(in.forward - N * dot(in.forward, N)), up = cross(N, across);
        at += 0.16f * float2(dot(light.V, across), dot(light.V, up)) * saturate(1.0f - dot(at, at));
        float r = length(at), a = atan2(at.y, at.x);
        constexpr float3 irises[5] = { float3(0.30f, 0.115f, 0.022f), float3(0.030f, 0.036f, 0.060f), float3(0.050f, 0.046f, 0.044f),
                                       float3(0.032f, 0.052f, 0.11f), float3(0.16f, 0.25f, 0.25f) };
        float grain = 0.75f + 0.25f * sin(a * 23.0f + 4.0f * sin(a * 5.0f) + r * 9.0f);
        float3 iris = irises[species] * grain * mix(1.25f, 0.45f, smoothstep(0.58f, 0.95f, r));
        // A thin metallic rim around the pupil, broken where the lid shades it.
        iris += irises[species] * 1.1f * aqBand(r, 0.60f, 0.012f, 0.045f) * (0.55f + 0.45f * sin(a * 2.0f + 0.6f));
        float3 base = mix(float3(0.0030f, 0.0036f, 0.0055f), iris, smoothstep(0.555f, 0.600f, r));
        base *= mix(1.0f, 0.12f, smoothstep(0.80f, 0.98f, r));
        float wrap = saturate(dot(N, light.L) * 0.7f + 0.3f);
        // The brow shades the upper third.
        float brow = mix(1.0f, 0.55f, smoothstep(0.25f, 0.95f, at.y));
        color = base * (light.key * wrap + aqEnvironment(N, u)) * brow;
        float fresnel = 0.02f + 0.30f * pow(1.0f - saturate(dot(N, light.V)), 4.0f);
        float3 R = reflect(-light.V, N);
        color += aqEnvironment(R, u) * fresnel * 0.8f;
        // One small wet glint.
        color += (light.key * 0.55f + u.lightColor.rgb * u.light.w * 0.20f) * smoothstep(0.950f, 0.985f, dot(R, normalize(light.L + float3(0, 0.25f, 0.55f)))) * 0.60f;
    } else {
        float4 skin = skins.sample(s, in.uv.xy, species);
        float4 relief = reliefs.sample(s, in.uv.xy, species);
        float3 T = normalize(-in.forward + N * dot(in.forward, N));
        float3 B = cross(N, T) * in.uv.w;
        if (dot(B, float3(0, -1, 0)) < 0) B = -B;
        float2 tilt = (relief.xy * 2.0f - 1.0f) * 0.9f;
        float3 bumped = normalize(N - T * tilt.x - B * tilt.y);
        AQFishLight light = aqFishLight(in.world, N, u, caustics, shadow, reefShadow);
        float nv = saturate(dot(bumped, light.V));
        // Each fish is a little lighter or warmer than the next.
        float3 pigment = skin.rgb * (1.0f + float3(0.16f, 0.10f, 0.05f) * sin(in.seed * 7.3f + float3(0, 0.7f, 1.9f)));
        float wrap = saturate((dot(bumped, light.L) + 0.16f) / 1.16f);
        // Light bleeds a little past the terminator, warmer for the trip.
        float3 bleed = pow(pigment + 0.003f, float3(0.80f)) * saturate(0.30f - abs(dot(N, light.L) + 0.02f)) * 0.40f;
        // The flank sees dim water, the belly dimmer sand; only the back sees the sky.
        float3 around = aqEnvironment(bumped, u) * mix(0.42f, 1.0f, smoothstep(-0.7f, 0.6f, bumped.y));
        // A deep flank turns away from the bright water overhead as it goes down.
        float fall = mix(1.16f, 0.60f, smoothstep(0.12f, 0.92f, in.uv.y));
        around *= fall;
        color = pigment * (light.key * wrap * 1.35f + around * 1.05f) * relief.w + bleed * light.key * relief.w;
        // Guanine crystals under the scales mirror the water in shifting blues and golds.
        float3 film = 0.66f + 0.34f * cos(6.2832f * (nv * 1.10f + float3(0.02f, 0.28f, 0.55f) + 0.20f * tilt.x));
        float3 mirror = mix(float3(0.34f), pigment * 1.6f + 0.05f, 0.60f) * film;
        float gloss = aqGloss(bumped, light.V, light.L, relief.z + 0.10f);
        float3 R = reflect(-light.V, bumped);
        float3 seen = aqEnvironment(R, u);
        color += mirror * skin.a * (light.key * gloss * 0.45f + seen * 0.42f * fall) * relief.w;
        // Wet skin: a soft sheen along the back that breaks up over the scales.
        float coat = 0.012f + 0.22f * pow(1.0f - nv, 5.0f);
        color += (light.key * aqGloss(normalize(mix(N, bumped, 0.65f)), light.V, light.L, 0.34f) * 0.040f + seen * coat) * relief.w;
    }
    return half4(half3(aqSubmerge(color, in.world, u)), aqShaftsBefore(in.world, u));
}

fragment half4 aquariumFinSurfaceFragment(AQFishSurface in [[stage_in]], constant AQUniforms &u [[buffer(2)]],
                                          texture2d_array<float> fins [[texture(2)]], texture2d<float> caustics [[texture(6)]],
                                          depth2d<float> shadow [[texture(7)]], depth2d<float> reefShadow [[texture(8)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear, max_anisotropy(4));
    uint slice = uint(in.species + 0.5f) * 5 + uint(in.uv.z + 0.5f) - 1;
    float4 fin = fins.sample(s, in.uv.xy, slice);
    if (fin.a < 0.01f) discard_fragment();
    float3 N = normalize(in.normal), V = normalize(u.camera.xyz - in.world);
    if (dot(N, V) < 0) N = -N;
    // The membrane is pleated between its rays, so light runs along each one.
    float3 across = normalize(cross(N, normalize(in.forward + 0.3f * N)));
    constexpr float counts[5] = { 22, 32, 22, 17, 7 };
    float pleat = in.uv.x * counts[clamp(int(in.uv.z + 0.5f) - 1, 0, 4)] * 2 * M_PI_F;
    float sharp = saturate(1.4f - fwidth(pleat) * 0.55f);
    N = normalize(N + across * sin(pleat + 1.7f * sin(in.uv.x * 9.0f + in.seed)) * 0.38f * sharp * smoothstep(0.0f, 0.25f, in.uv.y));
    AQFishLight light = aqFishLight(in.world, N, u, caustics, shadow, reefShadow);
    float facing = dot(N, light.L);
    // Median fins stand edge-on to the light, so most of what reaches the eye
    // has scattered through the membrane and picked up its color.
    float lit = saturate((facing + 0.55f) / 1.55f);
    float through = (0.55f + 0.45f * saturate(-facing)) * (1.15f - fin.a * 0.45f);
    float3 color = fin.rgb * (light.key * (lit * 0.85f + through * 0.80f) + aqEnvironment(N, u) * 0.70f + aqEnvironment(-N, u) * 0.50f);
    float edge = pow(1.0f - saturate(dot(N, V)), 3.0f);
    color += (light.key * aqGloss(N, V, light.L, 0.42f) * 0.05f + aqEnvironment(reflect(-V, N), u) * (0.02f + 0.14f * edge)) * fin.a;
    float alpha = saturate(fin.a + edge * 0.18f * fin.a);
    return half4(half3(aqSubmerge(color, in.world, u) * alpha), half(alpha));
}
