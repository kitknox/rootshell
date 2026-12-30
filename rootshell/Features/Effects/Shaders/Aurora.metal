//
//  Aurora.metal
//  rootshell
//
//  Northern lights as thin folded sheets hanging along the magnetic field.
//  Each curtain is a few hundred soft vertical rays placed along a moving
//  curve and added together, so folds seen edge-on brighten by themselves.
//  All the noise is per ray, in the vertex shader. A pixel costs one lookup,
//  in a buffer coarser than the screen; a second pass turns light into color.
//

#include <metal_stdlib>
using namespace metal;

/// Lengths on screen are in sky heights, from the top centre, down positive.
/// Mirrors AuroraFrameRecord.
struct AuroraFrame {
    float4 camera;   // focal length, cos and sin of the upward tilt, finest ray width
    float4 target;   // half width, height, first and last row of the fade into the terminal
    float4 look;     // gain, 1 on light themes, brightest a dark theme gets
    float4 lines[4]; // color of each emission line: fringe, base, mid, high
};

/// Mirrors AuroraCurtainRecord.
struct AuroraCurtain {
    float4 place;    // distance, first ray's place along the curtain, spacing, strength
    float4 form;     // height, sheet thickness, seed, curl
    float4 folds;    // phases of the four folds, longest first
    float4 drift;    // ray drift, ray time, patch drift, patch time; all wrap at 256
    float4 surge;    // centre, half width, strength
};

struct AuroraRay {
    float4 position [[position]];
    float2 at;                 // across the ray (-1...1), altitude texture coordinate
    half4 light [[flat]];      // strength of each emission line
};

/// Altitudes covered by a ray, below and above its lower edge. Mirrors AuroraProfile.
constant float auroraBelow = 0.08;

static float auroraHash(int2 cell, uint seed) {
    uint h = (uint(cell.x) & 255u) * 0x27d4eb2du ^ (uint(cell.y) & 255u) * 0x165667b1u ^ seed * 0x9e3779b1u;
    h = (h ^ (h >> 15)) * 0x85ebca6bu;
    h = (h ^ (h >> 13)) * 0xc2b2ae35u;
    return float((h ^ (h >> 16)) >> 8) / 16777215.0;
}

/// Value noise that repeats every 256 cells, so its clocks can wrap.
static float auroraNoise(float2 p, uint seed) {
    float2 cell = floor(p), f = p - cell;
    int2 i = int2(cell);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(auroraHash(i, seed), auroraHash(i + int2(1, 0), seed), f.x),
               mix(auroraHash(i + int2(0, 1), seed), auroraHash(i + int2(1, 1), seed), f.x), f.y);
}

static float auroraSurge(float s, constant AuroraCurtain &c) {
    float d = (s - c.surge.x) / c.surge.y;
    return c.surge.z * exp(-d * d);
}

/// Where the curtain stands on the ground, from above: (across, away). The
/// shorter folds loop back over themselves where the curtain is curling.
static float2 auroraFootprint(float s, constant AuroraCurtain &c) {
    uint seed = uint(c.form.z);
    float curl = smoothstep(0.25, 0.8, auroraNoise(float2(s * 0.7 + c.drift.z, c.drift.w), seed + 7));
    curl = c.form.w * (0.3 + 0.9 * curl + 0.5 * auroraSurge(s, c));
    float4 angle = s * float4(0.9, 2.3, 5.1, 11.7) + c.folds;
    float4 across = float4(0.16, 0.20 * curl, 0.20 * curl, 0.045 * curl);
    float4 away = float4(0.42, 0.20 * curl, 0.12 * curl, 0.030 * curl);
    return float2(s + dot(across, sin(angle)), c.place.x + dot(away, cos(angle)));
}

vertex AuroraRay auroraRayVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 constant AuroraFrame &f [[buffer(0)]],
                                 constant AuroraCurtain &c [[buffer(1)]],
                                 constant float2 &bundle [[buffer(2)]]) { // rays per instance, 1 for the soft glow
    float step = c.place.z * bundle.x;
    float s = c.place.y + (float(iid) + 0.5) * step;
    float2 foot = auroraFootprint(s, c), next = auroraFootprint(s + step, c);
    float glow = bundle.y;
    uint seed = uint(c.form.z);

    // Broad bright and dim stretches wander along the curtain; rays ride on them.
    float patch = auroraNoise(float2(s * 1.1 + c.drift.z, c.drift.w + 40.0), seed);
    float surge = auroraSurge(s, c);
    patch = 0.24 + 0.76 * smoothstep(0.15, 0.85, patch) + 1.1 * surge;
    float coarse = auroraNoise(float2(s * 6.0 + c.drift.x, c.drift.y), seed + 1);
    float fine = auroraNoise(float2(s * 23.0 - c.drift.x, c.drift.y * 2.0), seed + 2);
    float ray = mix(coarse, fine, 0.45);
    ray = mix(smoothstep(0.15, 0.85, ray), 0.45, glow);
    float energy = patch * (0.28 + 1.05 * ray * ray);

    float height = c.form.x * (0.6 + 0.35 * coarse + 0.3 * ray + 0.2 * surge);
    float altitude = (vid & 2) ? 1.0 : -auroraBelow;
    // The lower edge sinks a little where the light is strongest.
    float edge = 1.0 - 0.05 * patch;
    float up = edge + height * altitude;

    // Tilted camera looking away from the viewer and up.
    float depth = up * f.camera.z + foot.y * f.camera.y;
    float2 center = f.camera.x * float2(foot.x, foot.y * f.camera.z - up * f.camera.y) / depth + float2(0.0, 0.5);

    // The width is set at the lower edge, then narrows with distance.
    float edgeDepth = edge * f.camera.z + foot.y * f.camera.y;
    float nextDepth = edge * f.camera.z + next.y * f.camera.y;
    float spacing = abs(next.x / nextDepth - foot.x / edgeDepth) * f.camera.x;
    float width = max(max(c.form.y * f.camera.x / edgeDepth, f.camera.w), 1.7 * spacing);
    width = mix(width, max(0.14, 2.0 * spacing), glow);
    float side = (vid & 1) ? 1.0 : -1.0;
    float2 at = float2(center.x + side * width * edgeDepth / depth, center.y);

    // Same light from every metre of curtain, whatever its angle: 16/15 is the area under the bell.
    float amount = c.place.w * energy * length(next - foot) * f.camera.x / edgeDepth / (width * 16.0 / 15.0);
    amount *= mix(1.0, 0.4, glow);

    AuroraRay out;
    out.position = float4(at.x / f.target.x, 1.0 - 2.0 * at.y / f.target.y, 0.5, 1.0);
    out.position *= float4(depth, depth, depth, depth);
    out.at = float2(side, (altitude + auroraBelow) / (1.0 + auroraBelow));
    // Red oxygen glows for a minute or more after it is hit, so the top is
    // smooth and slow; the purple hem only shows where the light is strong.
    float hot = smoothstep(0.5, 1.6, energy);
    out.light = half4(amount * float4(0.25 + 1.2 * hot, 1.0, 1.0, mix(0.6, 1.2, hot) * patch / max(energy, 0.05)));
    if (glow > 0.5) { out.light *= half4(0.3h, 1.0h, 1.0h, 1.0h); }
    return out;
}

fragment half4 auroraRay(AuroraRay in [[stage_in]], texture2d<half> profile [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    half bell = saturate(1.0h - half(in.at.x * in.at.x));
    return in.light * profile.sample(smooth, float2(in.at.y, 0.5)) * (bell * bell);
}

struct AuroraScreen { float4 position [[position]]; };

vertex AuroraScreen auroraScreenVertex(uint vid [[vertex_id]]) {
    float2 corner = float2((vid << 1) & 2, vid & 2);
    return { float4(corner * 2.0 - 1.0, 0.0, 1.0) };
}

/// Light by emission line in, premultiplied color out: added on dark themes,
/// multiplied on light ones, where clear means unchanged in both.
fragment half4 auroraScreen(AuroraScreen in [[stage_in]], constant AuroraFrame &f [[buffer(0)]],
                            texture2d<half, access::read> sky [[texture(0)]]) {
    uint2 pixel = uint2(in.position.xy);
    float4 light = float4(sky.read(pixel));
    float y = in.position.y / float(sky.get_height()) * f.target.y;
    float fade = 1.0 - smoothstep(f.target.z, f.target.w, y);
    light *= f.look.x * fade * fade;
    float3 color = light.x * f.lines[0].rgb + light.y * f.lines[1].rgb + light.z * f.lines[2].rgb + light.w * f.lines[3].rgb;
    // Green under red adds up to grey; real ones keep their color.
    float grey = dot(color, float3(0.299, 0.587, 0.114));
    color = max(mix(float3(grey), color, 1.28), 0.0);

    float4 out;
    if (f.look.y < 0.5) {
        // Rolls off early, so a fold seen edge-on glows instead of glaring.
        float peak = max(max(color.r, color.g), max(color.b, 1e-4));
        float3 rgb = color * (f.look.z * (1.0 - exp(-peak / f.look.z)) / peak);
        out = float4(rgb, max(rgb.r, max(rgb.g, rgb.b)));
    } else {
        // Ink: the hue alone, as bright as the page allows, so mixed colors
        // fade into the paper instead of greying it. Capped for dark text.
        float ink = 0.5 * (1.0 - exp(-1.9 * dot(light, float4(1.0))));
        out = float4(0.94 * color / max(max(color.r, color.g), max(color.b, 1e-4)) * ink, ink);
    }
    // One step of noise hides the 8-bit steps in the faint, wide gradients.
    float grain = fract(52.9829189 * fract(dot(float2(pixel), float2(0.06711056, 0.00583715)))) - 0.5;
    out = saturate(out + grain / 255.0 * step(1e-4, out.a));
    out.rgb = min(out.rgb, out.a);
    return half4(out);
}
