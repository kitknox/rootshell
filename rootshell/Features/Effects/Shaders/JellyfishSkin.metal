// JellyfishSkin.metal
// rootshell
// Paints each species' tissue once, so a frame only has to sample it.
// Slice 0, outer surface: pigment, cloudiness, relief slope round and down.
// Slice 1, inner surface: pigment, canals, organs, photocytes.
// Across is once round the bell; down runs from the apex to the margin.

#include "JellyfishCommon.h"

/// Must match JellyfishSpecies.
enum JFKind : int { jfNettle = 0, jfMoon = 1, jfCrystal = 2, jfCrown = 3, jfFlowerHat = 4 };

/// Noise sampled on the dome itself closes at the seam and never pinches at the apex.
static float3 jfDome(float2 uv) {
    float phi = uv.x * jfTau, a = uv.y * 1.6f;
    return float3(cos(phi) * sin(a), cos(a), sin(phi) * sin(a));
}
static float jfStroke(float d, float width) { return smoothstep(width, width * 0.35f, abs(d)); }

/// Round spots scattered over the dome: strength of the nearest one.
static float jfSpots(float3 p, float scale, float size, float share) {
    p *= scale;
    float3 cell = floor(p);
    float best = 0;
    for (int z = -1; z <= 1; ++z) for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x) {
        float3 c = cell + float3(x, y, z), h = jfHash3(c + 0.5f);
        float r = size * (0.45f + 0.75f * h.z);
        float d = length(p - c - 0.2f - 0.6f * h);
        best = max(best, smoothstep(r, r * 0.45f, d) * step(h.y, share));
    }
    return best;
}

/// Canals that fork as they near the margin: folding a sector doubles its lines.
static float jfCanals(float2 uv, float count, float width, float first, int forks, float drift) {
    float x = fract(uv.x * count + drift) - 0.5f;
    float d = abs(x), offset = 0.125f, start = first;
    float line = 0;
    for (int i = 0; i < forks; ++i) {
        d = abs(d - offset * smoothstep(start, start + 0.24f, uv.y));
        offset *= 0.5f; start += 0.16f;
    }
    float arc = d * jfTau * max(uv.y, 0.02f) / count;
    line = jfStroke(arc, width * mix(1.5f, 0.75f, uv.y));
    return line;
}

/// Pigment, cloudiness, height.
static float3 jfOuterSkin(int kind, float2 uv) {
    float s = uv.y;
    float3 p = jfDome(uv);
    float soft = jfFractal(p * 3.1f), fine = jfNoise(p * 42);
    float warts = jfSpots(p, 17, 0.42f, 0.7f);
    if (kind == jfNettle) {
        // Sixteen rays that open into Vs toward the margin, over freckles.
        float x = abs(fract(uv.x * 16 + (soft - 0.5f) * 0.22f) - 0.5f) * 2;
        float open = smoothstep(0.24f, 0.98f, s);
        float ray = smoothstep(0.17f, 0.02f, abs(x - open * 0.44f) - 0.04f - 0.03f * open);
        ray *= smoothstep(0.16f, 0.36f, s) * (0.55f + 0.75f * soft) * (1 - 0.35f * smoothstep(0.9f, 1.0f, s));
        float freckles = max(jfSpots(p, 13, 0.30f, 0.55f), jfSpots(p + 4.3f, 24, 0.34f, 0.5f) * 0.7f);
        float crown = smoothstep(0.24f, 0.05f, s) * 0.32f * soft;
        return float3(saturate(ray * 0.95f + freckles * 0.55f + crown), 0.35f + 0.5f * soft, warts * 0.8f + fine * 0.15f);
    }
    if (kind == jfMoon) {
        float streak = jfNoise(float3(p.xz * 26 / max(length(p.xz), 0.05f), s * 2.5f));
        return float3(jfSpots(p, 21, 0.26f, 0.5f) * 0.35f + streak * 0.16f * s, 0.45f + 0.4f * soft + 0.25f * streak * s, warts * 0.35f + fine * 0.1f);
    }
    if (kind == jfCrystal) {
        return float3(0, 0.12f + 0.28f * soft, fine * 0.06f + 0.10f * jfNoise(p * 9));
    }
    if (kind == jfCrown) {
        // A smooth dome, a groove, then a ring of thick blocks down to the lappets.
        float blocks = abs(fract(uv.x * 24) - 0.5f) * 2;
        float skirt = smoothstep(0.62f, 0.70f, s);
        float furrow = smoothstep(0.0f, 0.34f, 1 - blocks);
        return float3(skirt * (0.05f + 0.22f * furrow * soft), 0.35f + 0.4f * soft + 0.3f * skirt * furrow,
                      skirt * furrow * 1.6f - 1.3f * exp(-pow((s - 0.63f) / 0.022f, 2.0f)) + warts * 0.12f);
    }
    // Flower hat: pinstripes of uneven length, opaque at the apex end.
    float n = 56, lane = uv.x * n, id = floor(lane);
    float x = abs(fract(lane) - 0.5f) * 2;
    float reach = 0.16f + 0.42f * jfHash(id + 3) * (fmod(id, 2.0f) < 0.5f ? 0.45f : 1.0f);
    float arc = x * jfTau * max(s, 0.03f) / n;
    float stripe = jfStroke(arc, 0.021f) * smoothstep(reach, reach + 0.08f, s) * smoothstep(1.0f, 0.88f, s);
    return float3(stripe * (0.75f + 0.25f * soft), 0.22f + 0.3f * soft, stripe * 0.6f + fine * 0.08f);
}

/// Pigment, canals, organs, photocytes.
static float4 jfInnerSkin(int kind, float2 uv) {
    float s = uv.y, phi = uv.x * jfTau;
    float3 p = jfDome(uv);
    float2 disc = s * float2(cos(phi), sin(phi));
    float soft = jfFractal(p * 4.3f + 9), fine = jfNoise(p * 34);
    float wander = (soft - 0.5f);
    // Rings of muscle toward the margin.
    float muscle = pow(0.5f + 0.5f * sin(s * 230 + wander * 9), 3.0f) * smoothstep(0.45f, 0.85f, s) * smoothstep(1.0f, 0.93f, s);
    float ring = jfStroke(s - 0.965f, 0.014f);
    if (kind == jfNettle) {
        float septa = jfCanals(uv, 16, 0.013f, 2, 0, wander * 0.10f) * smoothstep(0.18f, 0.35f, s);
        float edge = 0.30f + 0.085f * cos(phi * 4) + (fine - 0.5f) * 0.10f;
        float frill = 0.55f + 0.45f * sin(phi * 46 + s * 60 + soft * 12);
        float gonad = smoothstep(edge, edge - 0.07f, s) * smoothstep(0.03f, 0.13f, s) * (0.45f + 0.55f * frill);
        return float4(smoothstep(0.5f, 0.1f, s) * 0.35f * soft, saturate(septa * 0.75f + muscle * 0.4f + ring * 0.5f), gonad, ring * 0.35f);
    }
    if (kind == jfMoon) {
        float organs = 0, pouch = 0;
        for (int i = 0; i < 4; ++i) {
            float a = (float(i) + 0.5f) * jfTau / 4;
            float2 axis = float2(cos(a), sin(a)), q = disc - axis * 0.335f;
            float r = length(q), turn = atan2(dot(q, float2(-axis.y, axis.x)), dot(q, axis));
            // Horseshoes, open toward the mouth, packed with folds.
            float shape = 0.165f * (1 + 0.10f * cos(turn * 2));
            float open = smoothstep(2.65f, 2.15f, abs(turn));
            float folds = 0.62f + 0.38f * sin(turn * 21 + sin(r * 70) * 1.2f + soft * 5);
            organs += smoothstep(0.052f, 0.018f, abs(r - shape)) * open * folds;
            organs += smoothstep(0.012f, 0.004f, abs(r - shape - 0.052f)) * open * 0.4f;
            pouch += smoothstep(0.21f, 0.06f, r);
        }
        float canals = jfCanals(uv, 8, 0.0085f, 0.44f, 3, wander * 0.09f) * smoothstep(0.30f, 0.52f, s);
        canals = max(canals, jfCanals(uv + float2(0.0625f, 0), 8, 0.007f, 2, 0, wander * 0.05f) * smoothstep(0.42f, 0.55f, s));
        return float4(pouch * 0.28f, saturate(canals * 0.85f + ring + muscle * 0.22f), saturate(organs), ring * 0.22f);
    }
    if (kind == jfCrystal) {
        float canals = jfCanals(uv, 72, 0.0065f, 2, 0, 0) * smoothstep(0.24f, 0.30f, s);
        float gonad = jfCanals(uv, 72, 0.010f, 2, 0, 0) * smoothstep(0.50f, 0.60f, s) * smoothstep(0.90f, 0.80f, s);
        float mouth = smoothstep(0.035f, 0.012f, abs(s - 0.235f - 0.012f * cos(phi * 24)));
        float x = abs(fract(uv.x * 72 + 0.5f) - 0.5f) * jfTau / 72;
        float lamp = smoothstep(0.020f, 0.006f, length(float2(x, s - 0.962f)));
        return float4(0, saturate(canals * 0.8f + ring * 0.9f + mouth * 0.7f + muscle * 0.12f), gonad * 0.22f + mouth * 0.4f, lamp);
    }
    if (kind == jfCrown) {
        float stomach = smoothstep(0.60f, 0.44f, s + (fine - 0.5f) * 0.05f + 0.035f * cos(phi * 8));
        float fibre = 0.22f + 0.78f * jfNoise(float3(cos(phi) * 24, sin(phi) * 24, s * 3)) * (0.7f + 0.6f * soft);
        float gonad = 0;
        for (int i = 0; i < 8; ++i) {
            float a = (float(i) + 0.5f) * jfTau / 8;
            float2 axis = float2(cos(a), sin(a)), q = disc - axis * 0.47f;
            gonad += smoothstep(0.034f, 0.010f, abs(length(q * float2(1, 1)) - 0.075f)) * smoothstep(-0.05f, 0.03f, dot(q, axis) + 0.03f);
        }
        float x = abs(fract(uv.x * 24 + 0.5f) - 0.5f) * jfTau / 24;
        float lamp = smoothstep(0.05f, 0.012f, length(float2(x, (s - 0.90f) * 0.8f)));
        return float4(stomach * fibre, saturate(jfCanals(uv, 24, 0.010f, 2, 0, 0) * smoothstep(0.58f, 0.66f, s) * 0.6f + muscle * 0.5f + ring * 0.4f), saturate(gonad) * 0.75f, lamp);
    }
    float cross = jfStroke(min(abs(fract(uv.x * 6) - 0.5f), 1.0f) * jfTau * max(s, 0.02f) / 6, 0.020f);
    float mouth = smoothstep(0.24f, 0.05f, s + 0.04f * cos(phi * 6)) * (0.6f + 0.4f * fine);
    float x = abs(fract(uv.x * 28) - 0.5f) * jfTau / 28;
    float lamp = smoothstep(0.034f, 0.010f, length(float2(x, s - 0.955f)));
    return float4(mouth * 0.7f, saturate(cross * 0.8f + ring * 0.6f + muscle * 0.35f), mouth * 0.8f, lamp);
}

kernel void jellyfishSkin(texture2d_array<half, access::write> skin [[texture(0)]],
                          constant int &kind [[buffer(0)]], uint3 id [[thread_position_in_grid]]) {
    float2 size = float2(skin.get_width(), skin.get_height());
    float2 uv = (float2(id.xy) + 0.5f) / size;
    if (id.z == 0) {
        float3 here = jfOuterSkin(kind, uv);
        float2 step = float2(1.5f / size.x, 1.5f / size.y);
        float round = jfOuterSkin(kind, uv + float2(step.x, 0)).z - jfOuterSkin(kind, uv - float2(step.x, 0)).z;
        float along = jfOuterSkin(kind, uv + float2(0, step.y)).z - jfOuterSkin(kind, uv - float2(0, step.y)).z;
        // Slopes per bell radius, so relief reads the same at every latitude.
        float2 slope = float2(round / (2 * step.x * jfTau * max(sin(uv.y * 1.57f), 0.05f)), along / (2 * step.y * 1.5f));
        skin.write(half4(half2(here.xy), half2(saturate(slope * 0.03f + 0.5f))), id.xy, 0);
    } else {
        skin.write(half4(saturate(jfInnerSkin(kind, uv))), id.xy, 1);
    }
}
