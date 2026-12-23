// AquariumFishSkin.metal
// rootshell
// Paints each fish once, into textures: pigment, reflective scales, relief and
// fins. Body coordinates are standard lengths: t from the snout to the tail
// base, y up from the midline. Species order matches AquariumSpecies.

#include "AquariumShaderCommon.h"

enum AQSpecies { AQClown = 0, AQTang = 1, AQButterfly = 2, AQAngel = 3, AQChromis = 4 };

struct AQSkinVertex {
    float4 position [[position]];
    float3 local;
    float2 uv;
};
vertex AQSkinVertex aquariumSkinVertex(uint vid [[vertex_id]], const device AQVertex *vertices [[buffer(0)]]) {
    AQVertex v = vertices[vid];
    AQSkinVertex out;
    out.position = float4(v.uv.xy * float2(2, -2) + float2(-1, 1), 0, 1);
    // Only the near side is painted; the far side mirrors it.
    if (v.uv.w < 0 || v.position.w > 0.5f) out.position = float4(0, 0, 0, -1);
    out.local = v.position.xyz;
    out.uv = v.uv.xy;
    return out;
}

static float2 aqBody(float3 local) { return float2((0.95f - local.x) / 1.8f, local.y / 1.8f); }
static float aqSegment(float2 p, float2 a, float2 b) {
    float2 d = b - a;
    return length(p - a - d * saturate(dot(p - a, d) / dot(d, d)));
}

/// Overlapping rounded scales whose free edges face the tail. Returns the
/// distance in from the free edge, position along the scale, and a random value.
static float3 aqScales(float2 g) {
    float front = 1e9f;
    float3 best = float3(0.5f, 0, 0);
    int row = int(floor(g.y));
    for (int j = row - 1; j <= row + 1; ++j) {
        float shift = (j & 1) ? 0.5f : 0.0f;
        int column = int(floor(g.x - shift));
        for (int i = column - 1; i <= column + 1; ++i) {
            float2 c = float2(float(i) + shift, float(j) + 0.5f);
            float2 d = (g - c) * float2(0.92f, 0.94f);
            float r = length(d);
            if (r < 1.0f && c.x < front) {
                front = c.x;
                best = float3(1.0f - r, d.x, aqHash(float2(i, j)));
            }
        }
    }
    return best;
}

struct AQSkin { float3 pigment; float shine; float height; float rough; float hollow; };

static float3 aqEyePlace(int s) {
    constexpr float3 eyes[5] = { float3(0.100f, 0.052f, 0.0285f), float3(0.132f, 0.092f, 0.0215f), float3(0.160f, 0.066f, 0.0235f),
                                 float3(0.138f, 0.096f, 0.0215f), float3(0.104f, 0.040f, 0.0345f) };
    return eyes[s];
}

/// Pigment before scales and shading. Living skin is never one flat color: it
/// darkens toward the back, blotches, and bleeds a little at every border.
static float3 aqPigment(int species, float2 p, float2 uv, thread float &shine) {
    float t = p.x, y = p.y;
    float n = aqFbm(float3(p * 22.0f, float(species) * 7.0f), 3);
    float blotch = aqFbm(float3(p * 7.0f, float(species) * 3.0f + 50.0f), 4);
    float fine = aqFbm(float3(p * 70.0f, 3.0f), 2);
    float back = smoothstep(0.15f, 1.0f, 1.0f - uv.y + 0.10f * blotch);   // 1 along the back
    float edge = 0.0050f * n + 0.0022f * fine;
    float soft = 0.0035f + 0.0030f * saturate(0.5f + n);
    float3 color;
    shine = 0.35f;
    if (species == AQClown) {
        color = mix(float3(0.74f, 0.255f, 0.040f), float3(0.66f, 0.140f, 0.012f), smoothstep(0.0f, 0.45f, back));
        color = mix(color, float3(0.300f, 0.040f, 0.004f), smoothstep(0.45f, 1.0f, back) * 0.85f);
        color = mix(color, float3(0.50f, 0.115f, 0.014f), smoothstep(0.13f, 0.0f, t) * 0.6f);
        color *= 1.0f + 0.38f * blotch + 0.16f * fine;
        // Three white bars; the middle one bulges toward the head.
        float a = t - (0.205f - 0.9f * (y - 0.03f) * (y - 0.03f) + edge * 1.6f);
        float bulge = 0.046f * exp(-(y - 0.005f) * (y - 0.005f) / 0.0040f);
        float b0 = t - (0.500f - bulge + edge * 1.6f), b1 = t - (0.582f - 0.10f * abs(y) + edge * 1.6f);
        float c = t - (0.902f + edge * 1.4f);
        float bar = min(min(abs(a) - (0.032f + 0.06f * abs(y)), max(-b0, b1)), abs(c) - 0.016f);
        float inkWidth = 0.0060f + 0.0075f * saturate(0.4f + n) + 0.010f * smoothstep(0.5f, 1.0f, back);
        color = mix(color, float3(0.016f, 0.011f, 0.010f), (1.0f - smoothstep(inkWidth, inkWidth + soft * 1.8f, bar)) * 0.94f);
        float white = 1.0f - smoothstep(-soft, 0.0010f, bar);
        float3 chalk = mix(float3(0.56f, 0.585f, 0.60f), float3(0.33f, 0.36f, 0.40f), smoothstep(0.4f, 1.0f, back));
        color = mix(color, chalk * (1.0f + 0.16f * blotch + 0.10f * fine), white);
        shine = mix(0.24f, 0.50f, white);
    } else if (species == AQTang) {
        color = mix(float3(0.020f, 0.105f, 0.44f), float3(0.006f, 0.036f, 0.235f), smoothstep(0.1f, 0.9f, back));
        color = mix(color, float3(0.055f, 0.165f, 0.47f), smoothstep(0.62f, 1.0f, uv.y) * 0.6f);
        color = mix(color, float3(0.020f, 0.060f, 0.27f), smoothstep(0.14f, 0.0f, t) * 0.7f);
        color *= 1.0f + 0.42f * blotch + 0.18f * fine;
        // The black "palette": along the back from the eye, with an arm that
        // curls forward beneath an oval of blue.
        float lower = mix(0.082f, 0.096f, smoothstep(0.14f, 0.30f, t));
        lower = mix(lower, 0.060f, smoothstep(0.38f, 0.56f, t));
        lower = mix(lower, -0.062f, smoothstep(0.56f, 0.74f, t));
        lower = mix(lower, -0.040f, smoothstep(0.76f, 0.94f, t));
        // It opens from a point at the eye, and leaves a blue edge along the back.
        float upper = min((uv.y - (0.125f + 0.04f * n)) * 0.35f, 0.104f + (t - 0.127f) * 1.15f - y);
        float ink = min(y - lower + edge * 1.4f, upper);
        float armT = saturate((t - 0.345f) / 0.36f);
        float armCenter = mix(-0.036f, -0.030f, armT) - 0.024f * sin(armT * M_PI_F);
        float armShape = mix(0.007f, 0.050f, armT * armT) - abs(y - armCenter);
        armShape = min(min(armShape, (t - 0.335f) * 0.7f), (0.90f - t) * 0.5f);
        // The two run together in one smooth curve behind the oval.
        float blend = saturate(0.5f + 0.5f * (armShape - ink) / 0.020f);
        ink = mix(ink, armShape + edge * 1.4f, blend) + 0.020f * blend * (1.0f - blend);
        float black = smoothstep(-0.007f, 0.007f, ink);
        color = mix(color, float3(0.0070f, 0.0080f, 0.019f) * (1.0f + 0.5f * blotch), black * 0.95f);
        // The tail's yellow wedge reaches onto its base.
        float wedge = (t - 0.930f) * 0.75f - abs(y) + 0.012f + edge;
        color = mix(color, float3(0.70f, 0.445f, 0.018f) * (1.0f + 0.25f * blotch), smoothstep(-0.003f, 0.006f, wedge));
        shine = mix(0.40f, 0.12f, black);
    } else if (species == AQButterfly) {
        color = mix(float3(0.58f, 0.565f, 0.49f), float3(0.27f, 0.27f, 0.235f), smoothstep(0.25f, 1.0f, back));
        color *= 1.0f + 0.18f * blotch + 0.10f * fine;
        float yellow = smoothstep(-0.13f, 0.12f, (t - 0.70f) + (y + 0.02f) * 0.55f + 0.05f * n);
        color = mix(color, float3(0.70f, 0.415f, 0.022f) * (1.0f + 0.28f * blotch), yellow);
        // Two fields of fine chevrons meeting at right angles.
        float field = (y - 0.055f) - (t - 0.42f) * 0.62f;
        float rise = (t * 0.74f + y * 0.67f), fall = (t * 0.60f - y * 0.80f);
        float first = abs(fract(rise / 0.052f + 0.13f * n) - 0.5f) * 0.052f;
        float second = abs(fract(fall / 0.043f + 0.13f * n) - 0.5f) * 0.043f;
        float line = field > 0 ? first : second;
        float where = smoothstep(0.235f, 0.29f, t) * (1.0f - smoothstep(0.66f, 0.80f, t)) * smoothstep(0.0f, 0.020f, abs(field));
        where *= smoothstep(0.05f, 0.16f, uv.y) * smoothstep(0.02f, 0.14f, 1.0f - uv.y);
        float thick = 0.0030f + 0.0022f * saturate(0.5f + n);
        color = mix(color, float3(0.075f, 0.066f, 0.075f), (1.0f - smoothstep(thick, thick + 0.0042f, line)) * where * 0.78f);
        // Black band hiding the eye.
        float center = 0.158f + 0.20f * max(y - 0.05f, 0.0f) + 0.10f * max(0.03f - y, 0.0f);
        float band = abs(t - center + edge) - mix(0.022f, 0.012f, smoothstep(0.05f, 0.19f, y));
        color = mix(color, float3(0.016f, 0.014f, 0.016f), (1.0f - smoothstep(-0.003f, 0.006f, band)) * 0.95f);
        color = mix(color, float3(0.34f, 0.31f, 0.27f), smoothstep(0.085f, 0.01f, t) * 0.75f);
        shine = 0.60f - 0.3f * yellow;
    } else if (species == AQAngel) {
        float slant = y + 0.10f * (t - 0.5f) - 0.10f * (t - 0.5f) * (t - 0.5f);
        float wave = slant / 0.0300f + 0.42f * aqFbm(float3(p * 9.0f, 31.0f), 2) + 0.14f * n;
        float stripe = smoothstep(-0.30f, 0.34f, sin(wave * 2 * M_PI_F) + 0.22f + 0.25f * n);
        float3 blue = mix(float3(0.014f, 0.036f, 0.20f), float3(0.030f, 0.080f, 0.32f), saturate(0.5f + blotch));
        float3 gold = mix(float3(0.74f, 0.42f, 0.022f), float3(0.52f, 0.250f, 0.010f), back) * (1.0f + 0.28f * blotch);
        color = mix(blue, gold, stripe * smoothstep(0.06f, 0.16f, uv.y + 0.02f * n));
        // Pale face, black mask through the eye, black shoulder patch, each edged in blue.
        float face = 1.0f - smoothstep(0.200f, 0.222f, t + 0.42f * (y + 0.02f) * (y + 0.02f) + edge);
        float3 pale = mix(float3(0.42f, 0.455f, 0.44f), float3(0.34f, 0.32f, 0.11f), smoothstep(0.08f, 0.22f, y)) * (1.0f + 0.2f * blotch);
        color = mix(color, pale, face);
        float3 electric = float3(0.030f, 0.170f, 0.58f);
        float mask = abs(t - (0.136f + 0.55f * max(y - 0.09f, 0.0f) + 0.18f * max(0.05f - y, 0.0f)) + edge) - mix(0.018f, 0.028f, smoothstep(-0.12f, 0.08f, y));
        color = mix(color, electric, 1.0f - smoothstep(0.004f, 0.011f, mask));
        color = mix(color, float3(0.008f, 0.009f, 0.020f), 1.0f - smoothstep(-0.003f, 0.004f, mask));
        float2 shoulder = float2((t - 0.262f - 0.9f * (y + 0.03f) * (y + 0.03f) + edge) / 0.034f, (y + 0.045f) / 0.150f);
        float patch = (pow(pow(abs(shoulder.x), 2.6f) + pow(abs(shoulder.y), 2.6f), 1.0f / 2.6f) - 1.0f) * 0.030f;
        color = mix(color, electric, 1.0f - smoothstep(0.004f, 0.011f, patch));
        color = mix(color, float3(0.010f, 0.011f, 0.028f), 1.0f - smoothstep(-0.003f, 0.004f, patch));
        shine = 0.30f;
    } else {
        color = mix(float3(0.30f, 0.48f, 0.47f), float3(0.045f, 0.235f, 0.205f), smoothstep(0.0f, 0.85f, back));
        color = mix(color, float3(0.075f, 0.25f, 0.33f), smoothstep(0.2f, 0.0f, t) * 0.5f);
        color *= 1.0f + 0.30f * blotch + 0.12f * fine;
        float streak = 1.0f - smoothstep(0.0015f, 0.006f, aqSegment(p, float2(0.018f, 0.006f), float2(0.070f, 0.034f)));
        color = mix(color, float3(0.05f, 0.25f, 0.55f), streak * 0.6f);
        shine = 0.95f;
    }
    return max(color, 0.0015f);
}

static AQSkin aqSkin(int species, float2 p, float2 uv) {
    AQSkin skin;
    float t = p.x, y = p.y;
    float3 eye = aqEyePlace(species);
    skin.pigment = aqPigment(species, p, uv, skin.shine);

    float2 fromGill = float2(t - eye.x - 0.045f, (y - eye.y + 0.055f) * 0.80f);
    float gill = (fromGill.x > 0.02f ? length(fromGill) : 1.0f) - 0.108f;
    float inner = length(fromGill * float2(1.0f, 0.95f)) - 0.066f;
    // Both plates show only along their rear edges, fading above and below.
    float arcFade = smoothstep(0.022f, 0.070f, fromGill.x), innerFade = smoothstep(0.010f, 0.050f, fromGill.x);
    float trunk = smoothstep(-0.004f, 0.022f, fromGill.x > 0.02f ? gill : (t - eye.x - 0.09f));

    constexpr float2 density[5] = { float2(46, 26), float2(120, 74), float2(40, 25), float2(74, 44), float2(33, 18) };
    float3 scale = aqScales(float2(t, uv.y) * density[species]);
    float3 small = aqScales(float2(t, uv.y) * density[species] * 1.9f + 7.0f);
    float free = smoothstep(0.0f, 0.13f, scale.x);
    float cheek = (1.0f - trunk) * smoothstep(0.05f, 0.12f, t);
    float relief = species == AQTang ? 0.35f : (species == AQChromis ? 0.55f : 0.72f);
    skin.height = trunk * relief * (0.0019f * (scale.y * 0.5f + 0.5f) * free) + cheek * 0.0008f * smoothstep(0.0f, 0.2f, small.x);
    skin.hollow = 1.0f - trunk * relief * 0.24f * (1.0f - free);
    skin.pigment *= 1.0f + trunk * relief * (0.26f * (scale.z - 0.5f) + 0.10f * scale.y);
    if (species == AQChromis) {
        // Every scale carries its own bright spot.
        float spot = exp(-dot(float2(scale.y - 0.15f, scale.x - 0.62f), float2(scale.y - 0.15f, scale.x - 0.62f)) * 9.0f);
        skin.pigment = mix(skin.pigment, float3(0.17f, 0.52f, 0.60f), spot * trunk * 0.45f);
        skin.hollow *= 1.0f - 0.22f * trunk * (1.0f - free);
    }
    skin.shine *= 0.75f + 0.5f * scale.z * trunk;

    // Gill cover, cheek plate, mouth, nostril, socket and lateral line.
    float cover = exp(-gill * gill / 0.000014f) * arcFade;
    skin.hollow *= 1.0f - 0.55f * cover * smoothstep(-0.0065f, 0.004f, gill + 0.002f);
    skin.height += 0.0034f * arcFade * (1.0f - smoothstep(-0.0015f, 0.0035f, gill)) * smoothstep(-0.05f, -0.01f, gill);
    skin.hollow *= 1.0f - 0.12f * innerFade * exp(-inner * inner / 0.000020f);
    skin.height -= 0.0008f * innerFade * exp(-inner * inner / 0.000020f);
    // Muscle under the skin: faint blocks along the flank, softer lumps on the head.
    float block = t * 30.0f + abs(y - 0.03f) * 26.0f;
    skin.height += trunk * 0.0010f * sin(block * M_PI_F) * smoothstep(0.35f, 0.8f, t) + 0.0040f * aqFbm(float3(p * 11.0f, 77.0f), 3);
    float mouth = aqSegment(p + float2(0, 0.005f), float2(0), float2(0.021f, -0.009f));
    skin.hollow *= 1.0f - 0.70f * exp(-mouth * mouth / 0.0000035f);
    skin.height -= 0.0022f * exp(-mouth * mouth / 0.000008f);
    float nostril = length(p - float2(eye.x * 0.56f, eye.y * 0.92f + 0.002f));
    skin.hollow *= 1.0f - 0.75f * (1.0f - smoothstep(0.0020f, 0.0050f, nostril));
    float socket = length(p - eye.xy) / eye.z;
    skin.hollow *= 1.0f - 0.62f * exp(-pow((socket - 0.98f) / 0.16f, 2.0f));
    // Belly and fin roots sit in each other's shade.
    skin.hollow *= mix(1.0f, 0.70f, smoothstep(0.80f, 1.0f, uv.y)) * mix(1.0f, 0.82f, smoothstep(0.07f, 0.0f, uv.y));
    float arc = uv.y - (0.265f + 0.10f * smoothstep(0.25f, 0.9f, t));
    float pore = smoothstep(0.35f, 0.1f, abs(fract(t * density[species].x * 0.5f) - 0.5f));
    float line = trunk * exp(-arc * arc / 0.00006f) * (0.45f + 0.55f * pore);
    skin.hollow *= 1.0f - 0.16f * line;
    skin.height -= 0.0010f * line;
    skin.rough = mix(0.34f, 0.50f, trunk * (1.0f - free)) + 0.05f * aqNoise(float3(p * 60.0f, 1.0f));
    return skin;
}

struct AQSkinMaps { float4 pigment [[color(0)]]; float4 relief [[color(1)]]; };

fragment AQSkinMaps aquariumSkinFragment(AQSkinVertex in [[stage_in]], constant int &species [[buffer(0)]]) {
    float2 p = aqBody(in.local);
    float2 du = dfdx(in.uv), dv = dfdy(in.uv), dpx = dfdx(p), dpy = dfdy(p);
    AQSkin skin = aqSkin(species, p, in.uv);
    float across = aqSkin(species, p + dpx, in.uv + du).height - skin.height;
    float down = aqSkin(species, p + dpy, in.uv + dv).height - skin.height;
    float2 slope = float2(across / max(length(dfdx(in.local)), 1e-5f), down / max(length(dfdy(in.local)), 1e-5f)) * 1.8f;
    AQSkinMaps out;
    out.pigment = float4(saturate(skin.pigment), saturate(skin.shine));
    out.relief = float4(clamp(slope * 1.1f, -1.0f, 1.0f) * 0.5f + 0.5f, saturate(skin.rough), saturate(skin.hollow));
    return out;
}

// MARK: Fins

/// Pigment and opacity across a fin: s along its root, r out along a ray.
static float4 aqFinPaint(int species, int fin, float s, float r) {
    float n = aqFbm(float3(s * 9.0f, r * 4.0f, float(species * 7 + fin)), 3);
    bool median = fin == 2 || fin == 3;
    float rim = r + 0.075f * n;
    float4 c;
    if (species == AQClown) {
        c = float4(mix(float3(0.62f, 0.150f, 0.014f), float3(0.78f, 0.290f, 0.050f), r), mix(0.90f, 0.58f, r));
        if (fin == 2) {
            // The middle bar runs up into the dorsal fin.
            float bar = 1.0f - smoothstep(0.055f, 0.075f, abs(s - 0.425f + 0.05f * r));
            float ink = 1.0f - smoothstep(0.080f, 0.095f, abs(s - 0.425f + 0.05f * r));
            c.rgb = mix(c.rgb, float3(0.012f), ink * (1.0f - bar));
            c.rgb = mix(c.rgb, float3(0.54f, 0.57f, 0.59f), bar);
        }
        float start = fin == 4 ? 0.80f : (fin == 1 ? 0.70f : 0.74f);
        c.rgb = mix(c.rgb, float3(0.012f, 0.010f, 0.012f), smoothstep(start, start + 0.13f, rim) * 0.92f);
        c.a = mix(c.a, fin == 4 ? 0.62f : 0.80f, smoothstep(start, start + 0.13f, rim));
        if (fin == 4) c.a *= 0.72f;
        c = mix(c, float4(0.40f, 0.46f, 0.52f, 0.30f), smoothstep(0.94f, 1.0f, rim) * 0.7f);
    } else if (species == AQTang) {
        c = float4(0.018f, 0.085f, 0.40f, mix(0.94f, 0.72f, r));
        if (median) {
            c.rgb = mix(float3(0.006f, 0.010f, 0.030f), c.rgb, smoothstep(0.10f, 0.26f, rim));
            c.rgb = mix(c.rgb, float3(0.005f, 0.006f, 0.014f), smoothstep(0.80f, 0.90f, rim));
        } else if (fin == 1) {
            float edge = min(s, 1.0f - s);
            c = float4(mix(float3(0.70f, 0.45f, 0.018f), float3(0.80f, 0.58f, 0.07f), r), mix(0.94f, 0.66f, r));
            c.rgb = mix(float3(0.006f, 0.008f, 0.022f), c.rgb, smoothstep(0.075f, 0.105f, edge + 0.01f * n));
            c.rgb = mix(float3(0.03f, 0.12f, 0.46f), c.rgb, smoothstep(0.018f, 0.030f, edge));
            c.a = mix(c.a, 0.45f, smoothstep(0.93f, 1.0f, rim));
        } else if (fin == 4) {
            c = mix(float4(0.022f, 0.085f, 0.36f, 0.66f), float4(0.62f, 0.44f, 0.05f, 0.44f), smoothstep(0.40f, 0.85f, rim));
            c.rgb = mix(c.rgb, float3(0.01f, 0.015f, 0.04f), smoothstep(0.14f, 0.04f, s));
        }
    } else if (species == AQButterfly) {
        c = float4(0.56f, 0.56f, 0.52f, 0.66f);
        if (median) {
            c.rgb = mix(c.rgb, float3(0.72f, 0.44f, 0.026f), smoothstep(0.30f, 0.62f, s + 0.10f * n));
            c.a = mix(0.92f, 0.66f, r);
            if (fin == 2) {
                float spot = length(float2((s - 0.75f) * 5.4f, (r - 0.45f) * 1.3f));
                c.rgb = mix(c.rgb, float3(0.012f, 0.010f, 0.014f), 1.0f - smoothstep(0.17f, 0.21f, spot));
            }
            c.rgb = mix(c.rgb, float3(0.02f, 0.016f, 0.014f), smoothstep(0.90f, 0.93f, rim) * smoothstep(0.35f, 0.55f, s));
        } else if (fin == 1) {
            c = float4(0.72f, 0.48f, 0.040f, mix(0.90f, 0.62f, r));
            c.rgb = mix(c.rgb, float3(0.03f, 0.022f, 0.016f), aqBand(rim, 0.80f, 0.022f, 0.02f));
            c = mix(c, float4(0.52f, 0.54f, 0.54f, 0.24f), smoothstep(0.83f, 0.90f, rim));
        } else if (fin == 4) {
            c = float4(0.52f, 0.54f, 0.52f, 0.24f);
        }
    } else if (species == AQAngel) {
        c = float4(0.020f, 0.052f, 0.25f, mix(0.94f, 0.74f, r));
        if (fin == 2) {
            float stripe = smoothstep(-0.1f, 0.2f, sin((r * 2.4f - s * 0.9f + 0.05f * n) * 2 * M_PI_F));
            float3 lines = mix(c.rgb, float3(0.62f, 0.38f, 0.040f), stripe);
            c.rgb = mix(lines, float3(0.68f, 0.35f, 0.022f), smoothstep(0.62f, 0.86f, s + 0.2f * r));
            c.rgb = mix(c.rgb, float3(0.04f, 0.18f, 0.55f), smoothstep(0.92f, 0.98f, rim));
        } else if (fin == 3) {
            float stripe = smoothstep(0.25f, 0.6f, sin((r * 4.2f + s * 1.4f + 0.06f * n) * 2 * M_PI_F));
            c.rgb = mix(float3(0.012f, 0.026f, 0.13f), float3(0.045f, 0.20f, 0.54f), stripe);
        } else if (fin == 1) {
            c = float4(mix(float3(0.66f, 0.31f, 0.018f), float3(0.76f, 0.45f, 0.055f), r), mix(0.92f, 0.62f, r));
        } else if (fin == 4) {
            c = float4(0.030f, 0.060f, 0.20f, 0.40f);
        } else {
            c = float4(0.24f, 0.32f, 0.44f, 0.74f);
        }
    } else {
        c = float4(mix(float3(0.13f, 0.38f, 0.40f), float3(0.30f, 0.50f, 0.54f), r), mix(0.66f, 0.36f, r));
        if (fin == 1) {
            float edge = min(s, 1.0f - s);
            c.rgb = mix(float3(0.05f, 0.36f, 0.46f), c.rgb, smoothstep(0.03f, 0.16f, edge));
            c.a = mix(0.90f, 0.50f, smoothstep(0.04f, 0.26f, edge));
        } else if (fin == 4) {
            c.a = 0.18f;
        }
    }
    c.rgb *= 1.0f + 0.34f * n;
    return c;
}

vertex AQScreen aquariumFinVertex(uint vid [[vertex_id]]) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
}
fragment float4 aquariumFinFragment(AQScreen in [[stage_in]], constant int &slice [[buffer(0)]]) {
    int species = slice / 5, fin = slice % 5 + 1;
    float s = in.uv.x, r = in.uv.y;
    constexpr int counts[5] = { 22, 32, 22, 17, 7 };
    float rays = float(counts[fin - 1] + (species == AQTang || species == AQAngel ? 7 : 0));
    // The front of the back fin is spines; the rest are soft rays that fork.
    bool spiny = fin == 2 && s < 0.50f;
    // Rays are never quite evenly spaced.
    float phase = s * rays + 0.22f * aqNoise(float3(s * rays * 0.45f, 3.0f, float(slice)));
    float to = abs(fract(phase) - 0.5f) * 2.0f;           // 1 on a ray, 0 between
    float fork = smoothstep(0.45f, 0.62f, r) * (spiny ? 0.0f : 1.0f);
    float split = abs(fract(phase * 2.0f + 0.5f) - 0.5f) * 2.0f;
    float ray = max(pow(to, spiny ? 9.0f : 7.0f) * (1.0f - 0.6f * fork), pow(split, 6.0f) * fork);
    float joints = 0.84f + 0.16f * sin(r * 90.0f + s * 31.0f) * (spiny ? 0.0f : 1.0f);
    float4 c = aqFinPaint(species, fin, s, r);
    // Rays carry the pigment; the membrane between them is much clearer.
    c.rgb *= mix(1.08f, 0.66f * joints, ray);
    c.a = mix(c.a * (species == AQChromis || fin >= 4 ? 0.58f : 0.78f), saturate(c.a * 1.35f + 0.06f), ray);
    // Blood vessels and old scars cloud the membrane.
    c.rgb *= 1.0f + 0.30f * aqFbm(float3(s * 14.0f, r * 5.0f, float(slice) + 9.0f), 3);
    // Skin dips between ray tips, deeply between spines.
    float dip = (1.0f - to * to) * (spiny ? 0.24f : 0.055f);
    // Edges fray: small tears, and rays that wore down unevenly.
    float wear = aqNoise(float3(s * 26.0f, 2.0f, float(slice)));
    float end = 1.0f - dip - 0.045f * wear * wear - 0.10f * smoothstep(0.52f, 0.72f, aqNoise(float3(s * 9.0f, 7.0f, float(slice) * 3.0f)));
    c.a *= 1.0f - smoothstep(end - 0.06f, end, r);
    // Thickest where it grows from the body; paired fins fade into the flank.
    c.a = fin >= 4 ? c.a * smoothstep(0.0f, 0.14f, r) : mix(1.0f, c.a, smoothstep(0.0f, 0.22f, r));
    float sides = min(s, 1.0f - s);
    c.a *= fin >= 4 || fin == 1 ? smoothstep(0.0f, 0.012f, sides) : 1.0f;
    return float4(saturate(c.rgb), saturate(c.a));
}
